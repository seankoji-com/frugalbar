import importlib.util
import json
import plistlib
import subprocess
import tempfile
import unittest
from datetime import datetime, timezone
from pathlib import Path
from unittest.mock import patch

SCRIPT = Path(__file__).with_name("strata-usage-export.py")
SPEC = importlib.util.spec_from_file_location("strata_export", SCRIPT)
exporter = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(exporter)

REPORT = {
    "version": 1,
    "windowStart": "2026-11-25T12:00:00Z",
    "windowEnd": "2026-12-02T12:00:00Z",
    "generatedAt": "2026-12-02T12:00:00Z",
    "routes": [{
        "requested": "review-flash", "servedBy": "strata-review-flash",
        "requests": 20, "inputTokens": 6000, "outputTokens": None,
    }],
}
RAW = json.dumps(REPORT).encode()
NOW = datetime(2026, 12, 2, 13, tzinfo=timezone.utc)


class StrataUsageExportTests(unittest.TestCase):
    def test_chart_requires_complete_quarters_and_recorded_cache_counts(self):
        empty = {"requests": 0, "tokens": 0, "inputTokens": None, "cachedInputTokens": None}
        measured = {"requests": 1, "tokens": 80, "inputTokens": 60, "cachedInputTokens": 0}
        chart = {"end": REPORT["windowEnd"], "buckets": [measured] + [empty] * 23}

        def usable(candidate):
            return exporter.usable_report(json.dumps(dict(REPORT, chart=candidate)).encode(), NOW)

        self.assertTrue(usable(chart))
        self.assertTrue(usable(dict(chart, buckets=[dict(measured, cachedInputTokens=None)] + [empty] * 23)))
        self.assertFalse(usable(dict(chart, buckets=chart["buckets"][1:])))
        self.assertFalse(usable(dict(chart, end="2026-12-02T11:45:00Z")))
        self.assertFalse(usable(dict(chart, buckets=[dict(measured, cachedInputTokens=61)] + [empty] * 23)))

    def test_chart_routing_split_must_fit_inside_the_interval_total(self):
        empty = {"requests": 0, "localRequests": 0, "tokens": 0, "inputTokens": None, "cachedInputTokens": None}
        measured = {"requests": 4, "localRequests": 3, "tokens": 80, "inputTokens": 60, "cachedInputTokens": 0}
        older = {key: value for key, value in measured.items() if key != "localRequests"}

        def usable(first):
            chart = {"end": REPORT["windowEnd"], "buckets": [first] + [empty] * 23}
            return exporter.usable_report(json.dumps(dict(REPORT, chart=chart)).encode(), NOW)

        self.assertTrue(usable(measured))
        self.assertTrue(usable(dict(measured, localRequests=0)))
        self.assertTrue(usable(dict(measured, localRequests=4)))
        self.assertTrue(usable(older))  # An exporter predating the split stays valid.
        self.assertFalse(usable(dict(measured, localRequests=5)))
        self.assertFalse(usable(dict(measured, localRequests=-1)))
        self.assertFalse(usable(dict(measured, localRequests=1.5)))
        self.assertFalse(usable(dict(measured, localRequests=True)))
        self.assertFalse(usable(dict(empty, localRequests=1)))

    def test_chart_token_split_must_fit_the_total_and_the_request_split(self):
        empty = {"requests": 0, "localRequests": 0, "tokens": 0, "localTokens": 0,
                 "inputTokens": None, "cachedInputTokens": None}
        measured = {"requests": 4, "localRequests": 3, "tokens": 130, "localTokens": 100,
                    "inputTokens": 100, "cachedInputTokens": 0}
        uncounted = {"requests": 4, "localRequests": 3, "tokens": None, "localTokens": None,
                     "inputTokens": None, "cachedInputTokens": None}

        def usable(first):
            chart = {"end": REPORT["windowEnd"], "buckets": [first] + [empty] * 23}
            return exporter.usable_report(json.dumps(dict(REPORT, chart=chart)).encode(), NOW)

        self.assertTrue(usable(measured))
        self.assertTrue(usable({k: v for k, v in measured.items() if k != "localTokens"}))
        self.assertTrue(usable(uncounted))
        self.assertFalse(usable(dict(measured, localTokens=131)))
        self.assertFalse(usable(dict(measured, localTokens=-1)))
        self.assertFalse(usable(dict(measured, localTokens=1.5)))
        self.assertFalse(usable(dict(uncounted, localTokens=5)))
        self.assertFalse(usable(dict(measured, localRequests=0)))
        self.assertFalse(usable(dict(measured, localRequests=4)))
        # Every counted request carries tokens, so a side with requests cannot have none.
        self.assertFalse(usable(dict(measured, localTokens=0)))
        self.assertFalse(usable(dict(measured, localTokens=130)))

    def test_only_the_expected_serving_deployment_is_accepted(self):
        self.assertTrue(exporter.usable_report(RAW, NOW))
        fallback = RAW.replace(b"strata-review-flash", b"opencode-go-delta-review-flash")
        self.assertFalse(exporter.usable_report(fallback, NOW))
        self.assertFalse(exporter.usable_report(RAW.replace(b"null", b"0"), NOW))
        self.assertFalse(exporter.usable_report(RAW, datetime(2026, 12, 2, 11, tzinfo=timezone.utc)))

    def test_standby_is_skipped_and_the_primary_supplies_the_export(self):
        hosts = []

        def run(command, *, stdout, **_):
            host = command[-2]
            hosts.append(host)
            stdout.write(RAW if host == "mint" else b"")
            return subprocess.CompletedProcess(command, 0)

        with patch.object(exporter.subprocess, "run", side_effect=run), \
                patch.object(exporter, "datetime", wraps=datetime) as clock:
            clock.now.return_value = NOW
            self.assertEqual(exporter.fetch(b"read-only SQL"), RAW)
        self.assertEqual(hosts, ["nas", "mint"])

    def test_failed_read_preserves_the_last_good_file(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            live = root / "strata-usage.json"
            sql = root / "sample.sql"
            live.write_bytes(RAW)
            sql.write_bytes(b"read-only SQL")
            with patch.object(exporter, "fetch", side_effect=RuntimeError("source unavailable")):
                with self.assertRaisesRegex(RuntimeError, "source unavailable"):
                    exporter.refresh(root, sql)
            self.assertEqual(live.read_bytes(), RAW)
            updated = RAW.replace(b"6000", b"7000")
            with patch.object(exporter, "fetch", return_value=updated):
                exporter.refresh(root, sql)
            self.assertEqual(live.read_bytes(), updated)
            self.assertEqual(list(root.glob(".strata-usage.json.*")), [])

    def test_launch_agent_uses_a_durable_copy_and_runs_hourly(self):
        with tempfile.TemporaryDirectory() as folder:
            home = Path(folder)
            root = home / "Library" / "Application Support" / "FrugalBar"
            with patch.object(exporter.subprocess, "run", side_effect=[
                subprocess.CompletedProcess([], 1), subprocess.CompletedProcess([], 0),
            ]) as run:
                exporter.install(home, root, SCRIPT)
            path = home / "Library" / "LaunchAgents" / f"{exporter.LABEL}.plist"
            job = plistlib.loads(path.read_bytes())
            support = root / "strata-export"
            self.assertEqual(job["ProgramArguments"], ["/usr/bin/python3", str(support / SCRIPT.name)])
            self.assertTrue(job["RunAtLoad"])
            self.assertEqual(job["StartInterval"], 3600)
            self.assertEqual((support / exporter.SQL_NAME).read_bytes(),
                             SCRIPT.with_name(exporter.SQL_NAME).read_bytes())
            self.assertEqual(run.call_args.args[0][1], "bootstrap")

    def test_reinstall_waits_until_launchd_has_removed_the_old_service(self):
        with tempfile.TemporaryDirectory() as folder:
            home = Path(folder)
            root = home / "Library" / "Application Support" / "FrugalBar"
            with patch.object(exporter.subprocess, "run", side_effect=[
                subprocess.CompletedProcess([], status) for status in (0, 0, 0, 1, 0)
            ]) as run, patch.object(exporter.time, "sleep") as sleep:
                exporter.install(home, root, SCRIPT)
            self.assertEqual([call.args[0][1] for call in run.call_args_list],
                             ["print", "bootout", "print", "print", "bootstrap"])
            sleep.assert_called_once_with(0.25)


if __name__ == "__main__":
    unittest.main()
