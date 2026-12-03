# Recorded Strata usage

The popover shows recorded Strata requests, available token totals and the end
of the export window. Select the row to see the breakdown by route in History →
Tokens. Both views read `~/Library/Application Support/FrugalBar/strata-usage.json`.

## Enable hourly exports

Run once on your Mac after installing FrugalBar from the tap.

```bash
frugalbar-strata-usage --install
```

From a source checkout, the equivalent command is:

```bash
/usr/bin/python3 scripts/strata-usage-export.py --install
```

The installer keeps the exporter and its SQL in FrugalBar's Application Support
directory, so the job continues after you remove this worktree. It runs at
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
