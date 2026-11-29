# Lab 13: Exercises

### Exercise 1 - Extract a value instead of counting events
![alt text](<../../screenshots/Lab 13 screenshots/32.png>)

*Figure 1: `test-metric-filter`: the JSON-dialect pattern matches only the new pure-JSON processed event (line 1).*

![alt text](<../../screenshots/Lab 13 screenshots/33.png>)

*Figure 2: After three emitter runs (0.75, 2.25, 1.50 s), TranscriptSecondsFromLogs reads SampleCount 3, Minimum 0.75, Maximum 2.25, Sum 4.5.*

I added a third filter, `usms-transcript-seconds`, on `/usms/central/application`. It publishes `TranscriptSecondsFromLogs` with `metricValue=$.seconds`, the value from the log line, not a constant 1. The existing `usms-central-errors` filter was not touched.

**Which route I chose, and what it cost.** The `USMS_EVENT {…}` prefix makes the JSON dialect impossible, because that dialect needs the whole message to be JSON. I chose to **change what the emitter writes**: it now writes each event as pure JSON with the marker as a field, `{"marker": "USMS_EVENT", "event": "transcript.processed", "seconds": …}`. I first checked that a plain `USMS_EVENT` text pattern still finds the new lines and that `ERROR` does not falsely match them, so the existing filters keep working. The cost: older prefixed lines are not counted by the new filter, and the Step 23 Python parser (which splits on the prefix) no longer reads the new lines, so a reader of these logs now has to handle two formats. The alternative, the text dialect's positional extraction (`[marker="USMS_EVENT", event, faculty, seconds, …]`), also works on Floci (I tested it), but it needs a space-separated message instead of JSON, which is harder to read and extend.

**Two routes to the same number.** `TranscriptSecondsFromLogs` (from a log line) and Step 11's `TranscriptLagSeconds` (published by code) measure the same thing. The filter costs no code change and works even when the emitting code is not mine, but it depends on the log format staying the same. `put-metric-data` is explicit and survives log-format changes, but needs code and an IAM permission. I would keep `TranscriptLagSeconds`, because it is published deliberately by the code that knows the duration, and keep the log line as the detailed record behind it.

### Exercise 2 - Make the dashboard portable and add a widget
![alt text](<../../screenshots/Lab 13 screenshots/34.png>)

*Figure 3: The dashboard is generated from `USMS_ACCOUNT_ID` and `AWS_REGION_COURSE` (no literal account ID in the generator), uploaded with empty validation messages, now 6 widgets.*

![alt text](<../../screenshots/Lab 13 screenshots/35.png>)

*Figure 4: 6 widgets, no overlaps, and verify back to PASS=49 FAIL=0 after updating the widget count.*

`scripts/utilities/usms-dashboard-generate.sh` writes `templates/lab-13-dashboard.json` from the two config values and, with `--put`, uploads it. It is re-runnable and the file it writes contains values, never commands. The sixth widget, at `y=12` below the others, shows `CentralErrorCount` over the last three hours (`"start": "-PT3H"`) with a horizontal line at 1 error per 5 minutes. There is no alarm on this metric yet, so the line marks where I would start investigating; that number is a judgement, not measured.

`verify-lab-13.sh` checked for exactly 5 widgets, so I changed it to 6. A hard-coded count is **useful** because it catches a widget that silently disappears (for example a bad merge of the JSON), and **annoying** because every deliberate change means editing the check too, and the check cannot tell a deliberate change from a mistake.

### Exercise 3 - Are these thresholds defensible?
![alt text](<../../screenshots/Lab 13 screenshots/36.png>)

*Figure 5: `usms-threshold-report.sh` gives one JSON document from any folder: configuration plus 24 hours of observed data for every `usms-` alarm.*

`scripts/utilities/usms-threshold-report.sh` reads every alarm whose name starts with `usms-` (no hard-coded list), metric and composite alike, and builds the JSON in Python. Diagnostics go to stderr, so stdout is only JSON. It passes the alarm's exact dimensions to `get-metric-statistics`, handles alarms with no dimensions and metrics with no data, and gives the composite `null` where a metric would be.

| Alarm | Threshold | Observed (24 h) | Ever breached? |
| --- | --- | --- | --- |
| usms-transcript-lag-high | Maximum > 2 s | max 2.25 s, 10 samples | **true** |
| usms-enrolment-queue-high (Lab 06) | Average ≥ 100 | **no data** | null (unknown) |
| usms-notify-silence | Sum < 1 | min 0, max 2 | **false**, yet it fired today |
| usms-transcript-pipeline-down | composite | n/a | n/a |

**Findings.** The lag threshold of 2 s is close to what I really observed (2.25 s, and 2.6 s later), so with more traffic it would fire quite often: the threshold should be argued from a larger baseline. Lab 06's `usms-enrolment-queue-high` had **no data at all** in 24 hours, so nobody can say whether its threshold of 100 is sensible; that is the finding the exercise exists to produce. Most interesting, `usms-notify-silence` reports "never breached" from its data points, although it went to ALARM twice today. It fires on **missing** data, which a report that only looks at data points can never see. A threshold report must also consider the missing-data policy.

### Exercise 4 - The USMS observability plan
This is a design document. It is in `notes/lab-13-observability-plan.md`.

### Exercise 5 - Leave alarms the next alerting lab can attach to
![alt text](<../../screenshots/Lab 13 screenshots/37.png>)

*Figure 6: `lab-13-alerting-readiness.txt` generated by a script: alarms and missing-data policies, composite rule, metrics, notifier (live → 5, Active), X-Ray and Insights not supported, the draft validated and NOT applied, and a latency baseline from real emitter runs. AlarmActions is still `[]` and the file is git-ignored.*

`scripts/utilities/usms-alerting-readiness.sh` does the whole exercise in one re-runnable command:
1. It writes `outputs/lab-13-alarm-actions-draft.json`, with one action per alarm: the composite **pages** on-call (`usms-oncall-page`), and the two children open a **ticket** (`usms-platform-tickets`). The SNS ARNs are built from `USMS_ACCOUNT_ID` in `configs/lab-01.env`; the script contains no literal account ID.
2. It validates the draft: all 3 alarms exist and all 4 SNS ARNs are well formed (`PASS … 0 mismatches`).
3. It does **not** apply it. `put-metric-alarm --alarm-actions` replaces the whole alarm definition, so a partial apply would silently drop Step 19's configuration. `AlarmActions` is still `[]` on all three.
4. Before running it I ran the emitter six times with mixed faculties and latencies (0.35 to 2.60 s). The baseline in `outputs/lab-13-latency-baseline.json` holds **16 real samples, maximum 2.6 s**.
5. It writes `outputs/lab-13-alerting-readiness.txt` with everything above, and `git check-ignore` confirms it stays out of Git.

The baseline is the argument for the future notification threshold: the maximum seen (2.6 s) is already above today's 2 s threshold, so the next lab should decide from this data whether 2 s is a page, a ticket, or too low.
