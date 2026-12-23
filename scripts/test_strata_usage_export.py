import importlib.util
import json
import plistlib
import re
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
    def test_chart_requires_complete_intervals_and_recorded_cache_counts(self):
        empty = {"requests": 0, "tokens": 0, "inputTokens": None, "cachedInputTokens": None}
        measured = {"requests": 1, "tokens": 80, "inputTokens": 60, "cachedInputTokens": 0}
        chart = {"end": REPORT["windowEnd"], "buckets": [measured] + [empty] * 71}

        def usable(candidate):
            return exporter.usable_report(json.dumps(dict(REPORT, chart=candidate)).encode(), NOW)

        self.assertTrue(usable(chart))
        self.assertTrue(usable(dict(chart, buckets=[dict(measured, tokens=60)] + [empty] * 71)))
        self.assertFalse(usable(dict(chart, buckets=[dict(measured, tokens=59)] + [empty] * 71)))
        self.assertTrue(usable(dict(chart, buckets=[dict(measured, cachedInputTokens=None)] + [empty] * 71)))
        self.assertFalse(usable(dict(chart, buckets=chart["buckets"][1:])))
        self.assertFalse(usable(dict(chart, end="2026-12-02T11:55:00Z")))
        self.assertFalse(usable(dict(chart, buckets=[dict(measured, cachedInputTokens=61)] + [empty] * 71)))

    def test_every_range_is_checked_against_its_own_interval_count(self):
        empty = {"requests": 0, "tokens": 0, "inputTokens": None, "cachedInputTokens": None}

        def chart(count, end=REPORT["windowEnd"]):
            return {"end": end, "buckets": [empty] * count}

        def usable(charts, **report):
            raw = json.dumps(dict(REPORT, chart=chart(72), charts=charts, **report)).encode()
            return exporter.usable_report(raw, NOW)

        good = {"hour": chart(30), "day": chart(96), "week": chart(168)}
        self.assertTrue(usable(good))
        self.assertTrue(usable(None))
        for name in good:
            self.assertFalse(usable(dict(good, **{name: chart(72)})), name)
            broken = dict(chart(len(good[name]["buckets"])))
            broken["buckets"] = [dict(empty, tokens=5)] + broken["buckets"][1:]
            self.assertFalse(usable(dict(good, **{name: broken})), name)
        self.assertFalse(usable(dict(good, sixHours=chart(72))))
        self.assertFalse(usable(dict(good, month=chart(30))))
        self.assertFalse(usable([chart(30)]))
        # The window ends a minute past the newest complete interval, so the week's chart
        # starts before it. A window that starts five minutes later is a real mismatch.
        late = {name: chart(len(value["buckets"]), "2026-12-02T11:55:00Z") for name, value in good.items()}
        raw = dict(REPORT, chart=chart(72, "2026-12-02T11:55:00Z"), charts=late,
                   windowStart="2026-11-25T11:56:00Z", windowEnd="2026-12-02T11:56:00Z")
        self.assertTrue(exporter.usable_report(json.dumps(raw).encode(), NOW))
        raw["windowStart"] = "2026-11-25T12:00:00Z"
        self.assertFalse(exporter.usable_report(json.dumps(raw).encode(), NOW))

    def test_sql_exporter_and_app_agree_on_the_chart_ranges(self):
        sql = SCRIPT.with_name(exporter.SQL_NAME).read_text()
        units = {"minutes": 60, "hour": 3600, "hours": 3600, "days": 86400}
        ranges = {
            name: (int(span) * units[span_unit], int(step) * units[step_unit])
            for name, span, span_unit, step, step_unit in re.findall(
                r"\('(\w+)', INTERVAL '(\d+) (\w+)', INTERVAL '(\d+) (\w+)'\)", sql)
        }
        self.assertEqual(ranges, {
            name: (count * step.total_seconds(), step.total_seconds())
            for name, (count, step) in exporter.CHARTS.items()
        })
        swift = (SCRIPT.parent.parent / "Sources/QuotaBarCore/History/StrataUsageReport.swift").read_text()
        table = re.search(r"static let ranges: \[Int: StrataUsageRange\] = \[([^\]]*)\]", swift)
        self.assertIsNotNone(table)
        counts = {(name, int(count)) for count, name in re.findall(r"(\d+): \.(\w+)", table.group(1))}
        # 24 is the six hours an exporter not yet reinstalled writes.
        self.assertEqual(counts, {(name, count) for name, (count, _) in exporter.CHARTS.items()}
                         | {("sixHours", 24)})

    def test_cached_tokens_are_read_for_one_day_and_left_out_of_the_week(self):
        sql = SCRIPT.with_name(exporter.SQL_NAME).read_text()
        limit = re.search(r"INTERVAL '(\d+) hours'\) AT TIME ZONE 'UTC'\s+"
                          r"THEN metadata::jsonb #> '\{usage_object,prompt_tokens_details,cached_tokens\}'", sql)
        self.assertIsNotNone(limit)
        count, step = exporter.CHARTS["day"]
        self.assertEqual(int(limit.group(1)) * 3600, count * step.total_seconds())
        self.assertIn("name <> 'week' AND jsonb_typeof(cached)", sql)

    def test_a_full_report_stays_well_inside_the_byte_cap(self):
        big = 10**12
        bucket = {"requests": 10**6, "localRequests": 10**5, "tokens": 2 * big, "localTokens": big,
                  "inputTokens": big, "cachedInputTokens": big}
        charts = {name: {"end": REPORT["windowEnd"], "buckets": [bucket] * count}
                  for name, (count, _) in exporter.CHARTS.items()}
        report = dict(REPORT, chart=charts.pop("sixHours"), charts=charts)
        # PostgreSQL puts a space either side of each colon.
        raw = json.dumps(report, separators=(", ", " : ")).encode()
        self.assertLess(len(raw), exporter.MAX_REPORT_BYTES * 2 // 3)
        self.assertTrue(exporter.usable_report(raw, NOW))

    def test_chart_routing_split_must_fit_inside_the_interval_total(self):
        empty = {"requests": 0, "localRequests": 0, "tokens": 0, "inputTokens": None, "cachedInputTokens": None}
        measured = {"requests": 4, "localRequests": 3, "tokens": 80, "inputTokens": 60, "cachedInputTokens": 0}
        older = {key: value for key, value in measured.items() if key != "localRequests"}

        def usable(first):
            chart = {"end": REPORT["windowEnd"], "buckets": [first] + [empty] * 71}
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
            chart = {"end": REPORT["windowEnd"], "buckets": [first] + [empty] * 71}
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

    def test_every_strata_deployment_is_local_and_other_deployments_are_offloads(self):
        for deployment in ("strata-review-flash", "strata-review-free", "strata-hindsight-flash",
                           "strata-qwen4-35b-a3b", "local-flash-next"):
            self.assertTrue(exporter.served_locally(deployment), deployment)
        for deployment in ("opencode-go-delta-review-flash", "dsf-review-flash", "xstrata-review-flash",
                           "Strata-review-flash", "strata", ""):
            self.assertFalse(exporter.served_locally(deployment), deployment)

    def test_routes_accept_every_strata_deployment_and_any_offload_beside_it(self):
        def row(route, deployment, requests=3):
            return {"requested": route, "servedBy": deployment, "requests": requests,
                    "inputTokens": 100, "outputTokens": 10}

        def usable(*rows):
            return exporter.usable_report(json.dumps(dict(REPORT, routes=list(rows))).encode(), NOW)

        review = row("review-flash", "strata-review-flash")
        offload = row("review-flash", "opencode-go-delta-review-flash")
        self.assertTrue(exporter.usable_report(RAW, NOW))
        self.assertTrue(usable(
            row("hindsight-flash", "strata-hindsight-flash"),
            row("qwen4-35b-a3b", "strata-qwen4-35b-a3b"),
            row("local-flash-next", "local-flash-next"),
            row("review-free", "strata-review-free"),
            review, offload,
        ))
        # An offload deployment is a reading, not a defect; so is one route with several deployments.
        self.assertTrue(usable(offload))
        # A zero output counter is a reading only beside a known input counter.
        self.assertTrue(usable(dict(offload, outputTokens=0)))
        self.assertFalse(usable(dict(offload, inputTokens=None, outputTokens=0)))
        # A route is identified with its deployment, so only the same pair twice is a duplicate.
        self.assertFalse(usable(review, review))
        self.assertFalse(usable(row("review-flash", ""), review))
        self.assertFalse(usable(dict(review, servedBy=None)))
        # A long deployment id, or many of them, is real data and must not stop the export;
        # only the report's byte cap bounds it.
        self.assertTrue(usable(row("review-flash", "x" * 200)))
        many = [row("review-flash", f"offload-deployment-{n:03}-review-flash") for n in range(120)]
        self.assertTrue(usable(*many))
        self.assertFalse(usable(*many, *[row("review-free", f"offload-deployment-{n:04}-" + "y" * 200)
                                         for n in range(500)]))
        self.assertFalse(usable(row("another-route", "strata-another-route")))
        self.assertTrue(exporter.usable_report(RAW.replace(b"null", b"0"), NOW))
        for invalid in (b"-1", b"false", b"0.0"):
            self.assertFalse(exporter.usable_report(RAW.replace(b"null", invalid), NOW))
        self.assertFalse(exporter.usable_report(RAW, datetime(2026, 12, 2, 11, tzinfo=timezone.utc)))

    def test_sql_exporter_and_app_decoder_agree_on_the_route_table(self):
        root = SCRIPT.parent.parent
        sql = SCRIPT.with_name(exporter.SQL_NAME).read_text()
        swift = (root / "Sources/QuotaBarCore/History/StrataUsageReport.swift").read_text()

        in_list = re.search(r"model_group IN \(([^)]*)\)", sql)
        self.assertIsNotNone(in_list)
        self.assertEqual(set(re.findall(r"'([^']+)'", in_list.group(1))), set(exporter.ROUTES))

        known = re.search(r"knownRoutes: Set<String> = \[([^\]]*)\]", swift)
        self.assertIsNotNone(known)
        self.assertEqual(set(re.findall(r'"([^"]+)"', known.group(1))), set(exporter.ROUTES))

        # The whole predicate, not its two comparisons: turning the OR into an AND would put
        # every request on the offload side while each fragment still appeared in the file.
        prefix = exporter.LOCAL_DEPLOYMENT_PREFIX
        predicate = (f"(left(deployment, {len(prefix)}) = '{prefix}' "
                     f"OR deployment = '{exporter.LOCAL_DEPLOYMENT}') AS served_locally")
        self.assertIn(predicate, re.sub(r"\s+", " ", sql))
        self.assertEqual(len(re.findall(r"AS served_locally", sql)), 1)
        self.assertIn(f'localDeploymentPrefix = "{prefix}"', swift)
        self.assertIn(f'localDeployment = "{exporter.LOCAL_DEPLOYMENT}"', swift)
        cap = re.search(r"maximumBytes = ([0-9_]+)", swift)
        self.assertIsNotNone(cap)
        self.assertEqual(int(cap.group(1).replace("_", "")), exporter.MAX_REPORT_BYTES)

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

    def test_manual_refresh_reports_busy_export_without_fetching(self):
        with tempfile.TemporaryDirectory() as folder, patch.object(
            exporter.fcntl, "flock", side_effect=BlockingIOError
        ), patch.object(exporter, "fetch") as fetch, patch.object(exporter.sys, "stderr") as stderr:
            sql = SCRIPT.with_name(exporter.SQL_NAME)
            exporter.refresh(Path(folder), sql, scheduled=True)
            stderr.write.assert_not_called()
            exporter.refresh(Path(folder), sql)
            stderr.write.assert_any_call("Another Strata export is running. This refresh was skipped.")
            fetch.assert_not_called()

    def test_scheduled_wake_retries_once_and_preserves_last_good_export(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            live = root / "strata-usage.json"
            live.write_bytes(RAW)
            sql = SCRIPT.with_name(exporter.SQL_NAME)
            offline = RuntimeError("offline")
            updated = RAW.replace(b"6000", b"7000")
            with patch.object(exporter.time, "sleep") as sleep, patch.object(
                exporter, "fetch", side_effect=[offline, offline, offline, updated]
            ) as fetch:
                with self.assertRaisesRegex(RuntimeError, "offline"):
                    exporter.refresh(root, sql, scheduled=True)
                self.assertEqual(fetch.call_count, 2)
                sleep.assert_called_once_with(60)
                self.assertEqual(live.read_bytes(), RAW)
                exporter.refresh(root, sql, scheduled=True)
                self.assertEqual(fetch.call_count, 4)
                self.assertEqual(live.read_bytes(), updated)

    def test_launch_agent_uses_a_durable_copy_and_catches_up_on_wake(self):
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
            self.assertEqual(job["ProgramArguments"], ["/usr/bin/python3", str(support / SCRIPT.name), "--scheduled"])
            self.assertTrue(job["RunAtLoad"])
            self.assertNotIn("StartInterval", job)
            self.assertEqual(job["StartCalendarInterval"],
                             [{"Minute": m} for m in range(1, 60, 5)])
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
