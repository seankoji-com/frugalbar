#!/usr/bin/env python3
"""Install or run the per-user LiteLLM Strata usage exporter on macOS."""

import argparse
import fcntl
import json
import os
import plistlib
import subprocess
import sys
import tempfile
import time
from datetime import datetime, timedelta, timezone
from pathlib import Path

LABEL = "com.seankoji.frugalbar.strata-usage"
SQL_NAME = "strata-usage.sql"
# A route lists every deployment that served it, so the report grows with the
# gateway's fallback chain (about 7 KB with 24 rows when measured). The four charts
# add about 55 KB. Keep in step with StrataUsageReport.maximumBytes.
MAX_REPORT_BYTES = 131_072
# Interval count and length of each chart. Six hours is the report's `chart`; the
# others are in `charts`. Keep in step with `ranges` in strata-usage.sql and
# StrataUsageReport.Chart.ranges; tests compare all three.
CHARTS = {
    "hour": (30, timedelta(minutes=2)),
    "sixHours": (72, timedelta(minutes=5)),
    "day": (96, timedelta(minutes=15)),
    "week": (168, timedelta(hours=1)),
}
SSH_TARGETS = (("nas", "/usr/local/bin/docker"), ("mint", "docker"))
# Gateway routes the SQL reads. A route can be served by several deployments.
# Keep in step with the `model_group IN` list in strata-usage.sql and
# StrataUsageReport.knownRoutes; tests compare all three.
ROUTES = frozenset({
    "local-flash-next", "review-flash", "review-free", "hindsight-flash", "qwen4-35b-a3b",
})
LOCAL_DEPLOYMENT = "local-flash-next"
LOCAL_DEPLOYMENT_PREFIX = "strata-"


def served_locally(deployment):
    """Qwen4 (Strata) served it. Any other deployment on a known route is an offload.

    The export records which deployment served a request, never why it was offloaded.
    """
    return deployment == LOCAL_DEPLOYMENT or deployment.startswith(LOCAL_DEPLOYMENT_PREFIX)


def positive_count(value):
    return type(value) is int and 0 < value <= 2**63 - 1


def usable_chart(chart, name, window_start, window_end):
    if chart is None:
        return True
    count, step = CHARTS[name]
    end = datetime.strptime(chart["end"], "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc)
    buckets = chart["buckets"]
    # Every chart ends at the newest complete five minutes, so the week's starts up to
    # five minutes before the window's own seven days.
    period = timedelta(minutes=5)
    if not (timedelta(0) <= window_end - end < period and end.timestamp() % 300 == 0
            and end - count * step > window_start - period
            and isinstance(buckets, list) and len(buckets) == count):
        return False
    for bucket in buckets:
        requests = bucket["requests"]
        tokens = bucket["tokens"]
        prompt = bucket["inputTokens"]
        cached = bucket["cachedInputTokens"]
        # Absent in exports from before the local/offload split: unknown, not 0.
        local = bucket.get("localRequests")
        if local is not None and (type(local) is not int or type(requests) is not int
                                  or not 0 <= local <= requests):
            return False
        local_tokens = bucket.get("localTokens")
        if local_tokens is not None:
            if (type(local_tokens) is not int or type(tokens) is not int
                    or not 0 <= local_tokens <= tokens):
                return False
            # Tokens come from requests, and only requests with input tokens and a known
            # output figure are counted, so the token split must agree with the request
            # split in both directions: no local requests <=> no local tokens, and no
            # offloaded requests <=> no offloaded tokens.
            if local is not None and ((local == 0) != (local_tokens == 0)
                                      or (local == requests) != (local_tokens == tokens)):
                return False
        if type(requests) is int and requests == 0:
            if type(tokens) is not int or tokens != 0 or prompt is not None or cached is not None:
                return False
            continue
        if not positive_count(requests) or (prompt is not None and not positive_count(prompt)):
            return False
        if tokens is not None and (not positive_count(tokens) or prompt is None or tokens < prompt):
            return False
        if cached is not None and (type(cached) is not int or prompt is None or not 0 <= cached <= prompt):
            return False
    return True


def usable_report(raw, now):
    """Check the app's report contract before replacing a usable export."""
    if not raw or len(raw) > MAX_REPORT_BYTES:
        return False
    try:
        report = json.loads(raw)
        if type(report["version"]) is not int or report["version"] != 1:
            return False
        start, end, generated = (
            datetime.strptime(report[key], "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc)
            for key in ("windowStart", "windowEnd", "generatedAt")
        )
        routes = report["routes"]
        if not start < end <= generated <= now or not isinstance(routes, list):
            return False
        seen = set()
        for row in routes:
            route = row["requested"]
            deployment = row["servedBy"]
            if (route not in ROUTES or type(deployment) is not str
                    or not deployment
                    or (route, deployment) in seen):
                return False
            seen.add((route, deployment))
            if not positive_count(row["requests"]):
                return False
            for name in ("inputTokens", "outputTokens"):
                value = row[name]
                if name == "outputTokens" and type(value) is int and value == 0 and row["inputTokens"] is not None:
                    continue
                if value is not None and not positive_count(value):
                    return False
        charts = report.get("charts") or {}
        if not isinstance(charts, dict) or not set(charts) <= set(CHARTS) - {"sixHours"}:
            return False
        return (usable_chart(report.get("chart"), "sixHours", start, end)
                and all(usable_chart(chart, name, start, end) for name, chart in charts.items()))
    except (KeyError, TypeError, ValueError):
        return False


def fetch(sql):
    failures = []
    for host, docker in SSH_TARGETS:
        command = [
            "/usr/bin/ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=5",
            "-o", "ServerAliveInterval=5", "-o", "ServerAliveCountMax=2", host,
            f"sudo -n {docker} exec -i litellm-postgres psql "
            "-XqAt -v ON_ERROR_STOP=1 -U litellm -d litellm",
        ]
        try:
            with tempfile.TemporaryFile() as response:
                run = subprocess.run(
                    command, input=sql, stdout=response, stderr=subprocess.DEVNULL,
                    timeout=75, check=False,
                )
                response.seek(0)
                raw = response.read(MAX_REPORT_BYTES + 1)
        except subprocess.TimeoutExpired:
            failures.append(f"{host}: timed out")
            continue
        if run.returncode:
            failures.append(f"{host}: command exited {run.returncode}")
        elif usable_report(raw, datetime.now(timezone.utc)):
            return raw
        else:
            failures.append(f"{host}: standby or invalid report")
    raise RuntimeError("No usable Strata export. " + "; ".join(failures))


def atomic_write(path, contents):
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=path.parent, prefix=f".{path.name}.", delete=False) as file:
        staging = Path(file.name)
        try:
            file.write(contents)
            file.flush()
            os.fsync(file.fileno())
            file.close()
            staging.replace(path)
        finally:
            staging.unlink(missing_ok=True)


def refresh(root, sql_path, *, scheduled=False):
    root.mkdir(parents=True, exist_ok=True)
    with (root / ".strata-usage.lock").open("a") as lock:
        try:
            fcntl.flock(lock.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            if not scheduled:
                print("Another Strata export is running. This refresh was skipped.", file=sys.stderr)
            return
        sql = sql_path.read_bytes()
        try:
            report = fetch(sql)
        except RuntimeError as error:
            if not scheduled:
                raise
            # A wake-up run can beat Wi-Fi or the VPN. Hold the lock through one retry.
            print(f"{datetime.now(timezone.utc).isoformat()} {error}. Retrying in 60s.", file=sys.stderr)
            time.sleep(60)
            report = fetch(sql)
        atomic_write(root / "strata-usage.json", report)


def job_is_loaded(service):
    result = subprocess.run(
        ["/bin/launchctl", "print", service], stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL, check=False,
    )
    return result.returncode == 0


def unload_job(service):
    if not job_is_loaded(service):
        return
    result = subprocess.run(["/bin/launchctl", "bootout", service], check=False)
    if not job_is_loaded(service):
        return
    result.check_returncode()
    for _ in range(20):
        time.sleep(0.25)
        if not job_is_loaded(service):
            return
    raise RuntimeError("LaunchAgent is still unloading. Run the installer again after it stops.")


def install(home, root, source):
    support = root / "strata-export"
    runner = support / source.name
    atomic_write(support / SQL_NAME, source.with_name(SQL_NAME).read_bytes())
    atomic_write(runner, source.read_bytes())
    job = {
        "Label": LABEL,
        "ProgramArguments": ["/usr/bin/python3", str(runner), "--scheduled"],
        "RunAtLoad": True,
        # launchd coalesces missed calendar events on wake. Allow a minute for spend logs.
        "StartCalendarInterval": [{"Minute": minute} for minute in range(1, 60, 5)],
        "StandardErrorPath": str(support / "last-errors.log"),
    }
    path = home / "Library" / "LaunchAgents" / f"{LABEL}.plist"
    domain = f"gui/{os.getuid()}"
    service = f"{domain}/{LABEL}"
    unload_job(service)
    atomic_write(path, plistlib.dumps(job))
    subprocess.run(["/bin/launchctl", "bootstrap", domain, str(path)], check=True)
    print(f"Installed {LABEL}. The first export starts now.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--install", action="store_true", help="Install or update the 5-minute LaunchAgent")
    parser.add_argument("--scheduled", action="store_true", help=argparse.SUPPRESS)
    args = parser.parse_args()
    home = Path.home()
    root = home / "Library" / "Application Support" / "FrugalBar"
    source = Path(__file__).resolve()
    try:
        if args.install:
            install(home, root, source)
        else:
            refresh(root, source.with_name(SQL_NAME), scheduled=args.scheduled)
    except (OSError, RuntimeError, subprocess.CalledProcessError) as error:
        print(f"{datetime.now(timezone.utc).isoformat()} Strata usage export: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
