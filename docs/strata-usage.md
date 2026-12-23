# Recorded Strata usage

The popover's Qwen4 card opens on the last 60 minutes. The control on the left of
the chart switches the range:

| Range | Interval | Time labels |
| --- | --- | --- |
| 60m | 2 minutes | each half hour |
| 6h | 5 minutes | each hour |
| 24h | 15 minutes | every third hour |
| 1wk | 1 hour | each day, at its midnight |

Switch between tokens, requests and cache rate along the top. A dotted line marks
the peak for the selected metric, and a second, purple one marks Qwen4's own peak
on the tokens and requests charts. Each peak's figure sits level with its line.
Cache rate is cached input tokens divided by total input tokens. An interval with
missing token data or no cache-rate denominator leaves a gap. The week has no
cache rate: reading cached tokens for seven days took about 22 seconds, against 8
for one day, and the export runs every five minutes.

An export written before the other ranges were added holds six hours only. The
card then shows six hours and dims the other ranges until the exporter is
reinstalled.

Tokens and requests are stacked areas. The top edge is the total, and it is
split into what Qwen4 served and what was offloaded, for example when a
request's context is too large or Qwen4 is busy. Qwen4 is every `strata-*`
deployment, whichever route requested it, plus the `local-flash-next`
deployment. Any other deployment on the same routes counts as an offload. The
chart and its legend label that side "DSF", but the export does not say which
provider served it: it can be OpenCode Go, OpenDesign, CommandCode, OpenRouter
or another fallback. The bar under the chart gives each side's share of the
range. The export records which deployment served each request, not why
it was offloaded. An interval whose tokens were not all counted has no token
split, so it leaves a gap in the chart. On the Tokens view the bar then takes
each side's share over the intervals that were fully counted, and says in its
tooltip and spoken label how many intervals were left out. One request that
cannot be counted leaves out its whole interval, so a longer range can lose more
of its span. A request with a missing or zero input counter, or a missing output
counter, cannot be given a token figure. A zero output counter counts only when
the provider usage record also reports zero output and a total equal to the
input. Otherwise the log cannot tell an empty reply from a lost counter. On the
stacked Tokens chart, a shaded band marks each interval left out.
The Requests view always splits, because
every request counts. An export written before the split carries no figures, so
the chart draws the plain total, labelled as combined, instead of guessing.
An export from before the Strata deployments were counted as Qwen4 still
classes `strata-review-flash` as an offload, and its shares are wrong until the
exporter is reinstalled. Rerun
`frugalbar-strata-usage --install` after upgrading to pick up the new exporter.
Late-arriving spend records can update earlier intervals on the next export.
Select the Strata heading for the seven-day route breakdown in History → Tokens.
Both views read `~/Library/Application Support/FrugalBar/strata-usage.json`.

## Enable exports every 5 minutes

Run once on your Mac after installing FrugalBar from the tap.

```bash
frugalbar-strata-usage --install
```

From a source checkout, the equivalent command is:

```bash
/usr/bin/python3 scripts/strata-usage-export.py --install
```

When a release changes the exporter, rerun `frugalbar-strata-usage --install`
after upgrading. Upgrade the app first: an app from before 5-minute intervals
cannot read an export that has them, and one from before the 60m, 24h and 1wk
ranges can refuse an export that has them because the file is larger. A newer app
still charts an older export until the exporter is reinstalled. The popover shows the seven-day totals until the first chart
export arrives. The installer copies both files into FrugalBar's Application
Support directory. The job runs at
login and at minute 01 of each hour and every 5 minutes after it. If the Mac sleeps through
one or more runs, launchd starts one export on wake. If neither host supplies
a usable report, the scheduled job waits a minute and tries once more so the
network has time to reconnect. Rerun `frugalbar-strata-usage --install` to
replace an older schedule. The exporter tries the configured `nas` and
`mint` SSH aliases and uses the report from the PostgreSQL primary. The SSH
connection and remote Docker command need to work without prompts.

The card marks an export as `Older export` once it is 10 minutes old, or 30
minutes for a 15-minute export or one without a chart.

The [SQL exporter](../scripts/strata-usage.sql) reads seven days of successful
spend rows on five LiteLLM routes (`local-flash-next`, `review-flash`,
`review-free`, `hindsight-flash` and `qwen4-35b-a3b`), grouped by requested
route and serving deployment. A route can appear once per deployment that served
it, so the History breakdown can list `review-flash → strata-review-flash` beside
an offload deployment on the same route. Strata traffic on a route outside those
five is not exported until the route is added to the SQL, the exporter and the
app's decoder together. The job validates the aggregate and replaces the file
atomically. The report `version` is unchanged, and an export from before this
change still reads. Its chart classed `strata-review-flash` as an offload, so
rerun `frugalbar-strata-usage --install` to correct the split. If a run fails, it
keeps the previous export and writes the error to
`~/Library/Application Support/FrugalBar/strata-export/last-errors.log`.

To refresh now, run `frugalbar-strata-usage`.
Reload History to see the result immediately.

The card shows recorded successes. Coverage stays unverified because LiteLLM
can lose queued spend rows if its database is unavailable during a restart.
The exporter omits a token total when any counted call in that route has a
counter it cannot use, as described above. The card shows that total as unknown. Strata usage does
not change the local CLI totals.
