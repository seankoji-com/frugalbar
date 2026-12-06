# Recorded Strata usage

The popover's Qwen4 card charts six hours of complete 15-minute intervals.
Switch between tokens, requests and cache rate. The dotted line marks the peak
for the selected metric. Cache rate is cached input tokens divided by total
input tokens. An interval with missing token data or no cache-rate denominator
leaves a gap.

Tokens and requests are stacked areas. The top edge is the total, and it is
split into what Qwen4 (`local-flash-next`) served and what was offloaded to DSF
(`review-flash` and `review-free`), for example when a request's context is too
large or Qwen4 is busy. The legend beside the chart gives each side's share of
the six hours. The export records which deployment served each request, not why
it was offloaded. An interval whose tokens were not all counted has no token
split, so it leaves a gap, and the legend shows a dash rather than a partial
share. An export written before the split carries no figures, so the chart
draws the plain total instead of guessing. Rerun
`frugalbar-strata-usage --install` after upgrading to pick up the new exporter.
Late-arriving spend records can update earlier intervals on the next export.
Select the Strata heading for the seven-day route breakdown in History → Tokens.
Both views read `~/Library/Application Support/FrugalBar/strata-usage.json`.

## Enable hourly exports

Run once on your Mac after installing FrugalBar from the tap.

```bash
frugalbar-strata-usage --install
```

From a source checkout, the equivalent command is:

```bash
/usr/bin/python3 scripts/strata-usage-export.py --install
```

When a release changes the exporter, rerun `frugalbar-strata-usage --install`
after upgrading. The popover shows the seven-day totals until the first chart
export arrives. The installer copies both files into FrugalBar's Application
Support directory. The job runs at
login and every hour while the Mac is awake. It tries the configured `nas` and
`mint` SSH aliases and uses the report from the PostgreSQL primary. The SSH
connection and remote Docker command need to work without prompts.

The [SQL exporter](../scripts/strata-usage.sql) reads seven days of successful
spend rows, grouped by requested route and verified Strata deployment. The job
validates the aggregate and replaces the file atomically. If a run fails, it
keeps the previous export and writes the error to
`~/Library/Application Support/FrugalBar/strata-export/last-errors.log`.

To refresh now, run `frugalbar-strata-usage`.
Reload History to see the result immediately.

The card shows recorded successes. Coverage stays unverified because LiteLLM
can lose queued spend rows if its database is unavailable during a restart.
The exporter omits a token total when any counted call in that route has a null
or nonpositive counter. The card shows that total as unknown. Strata usage does
not change the local CLI totals.
