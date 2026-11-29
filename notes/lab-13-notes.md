# Lab 13 - Notes

**What this Floci supports.** Logs, metric filters (evaluated), custom metrics, alarms (evaluated, including composite) and dashboards (stored). **Not supported:** X-Ray (`UnknownOperationException` on every call) and Logs Insights (`start-query` is accepted but always ends Failed). So the X-Ray steps were done as validated documents, and Step 23 used `filter-log-events` plus Python.

**Notifier versions on my setup:**
- 1 and 2 are Lab 10's.
- 3 is the instrumented code.
- 4 has Active tracing.
- 5 is an accidental identical copy of 4, which is where `live` points.

## Your Turn answers

**Step 7 - a line no filter should match.** `health check ok - enrolment portal responded in 12ms`. It contains neither `USMS_EVENT` nor `ERROR`, so neither filter counts it, and that is the negative case the filters are proved against.

**Step 8 - the ERROR pattern.** `ERROR` matched the failed line (4) but also `USMS_EVENT {"event":"transcript.processed","reason":"no ERROR here"}`, because a filter term matches a whole word anywhere in the line. The quoted phrase `"ERROR USMS_EVENT"` matched only line 4. I would **not** accept the plain `ERROR` pattern in production: a successful event whose text happens to contain the word would raise the error count and could page someone. The phrase, or putting the level in a structured field, is safer.

**Step 10 - does defaultValue do anything?** The window before today's upload came back as an **empty list**, not a list of zeros. `defaultValue=0` only fills periods after the filter exists and while the log group is receiving events. An empty list means "no data at all" (the filter did not exist, or nothing was logged). Zeros mean "the filter ran and nothing matched". My build produced an empty list for the early window, and a real point (Sum 4) for the window with the upload.

**Step 13 - rollback time.** A real rollback of this deployment takes **seconds**: one `update-alias` call back to version 1, and the very next invocation runs the old code. A Lambda@Edge rollback (Lab 10 Step 11) takes **minutes**, because CloudFront must replicate the older version to every edge location before it takes effect.

## Section 14 - Review Questions

### 1. "We have logs, so we do not need metrics"
**First argument: watching.** A metric is cheap to watch continuously. An alarm checks one number every minute, while finding the same fact in logs means scanning and parsing every line, every time. **Second argument: keeping and comparing.** Metrics are small pre-aggregated numbers you can keep for months and compare over time; logs are large, and keeping them long enough to compare last month with this month is expensive. The colleague is right for **one-off questions nobody planned for**. A log can be searched later for something you never thought to measure, while a metric only exists for what you decided to count in advance.

### 2. Metric filter vs put-metric-data
| | Metric filter (Step 9) | put-metric-data (Step 11) |
| --- | --- | --- |
| Retroactive? | No (only events after it exists) | No |
| Cost | Free to create; the metric is billed | The metric is billed, plus the API calls |
| Adding a measurement | Change a filter, no code change | Change and redeploy code |
| Emitting code not mine | **Works**, as long as it logs | Not possible |

For **"how many transcript downloads happened"** I would use a metric filter. The download is already logged, counting lines needs no code change, and it works even if the download is served by code I do not own. For **"how long the render took"** I would publish the metric directly. Only the rendering code knows the exact duration, and a number pulled out of a log line breaks as soon as someone changes the log format.

### 3. notBreaching vs breaching
If `usms-transcript-lag-high` used **breaching**, every quiet night (no transcripts, so no latency data) would look like slowness and raise a false alarm. If `usms-notify-silence` used **notBreaching**, silence would look healthy and the alarm could never fire, which defeats its only purpose. The incident the second catches and the first cannot: the S3 notification is accidentally removed (for example by a replace-only `put-bucket-notification-configuration`), so the function simply stops being invoked. No invocation means no latency data, so the lag alarm stays OK; only the silence alarm notices. During it, the dashboard would show **empty graphs and green alarm widgets**: everything looks calm because nothing is happening, which is exactly the registrar's six-hour outage.

### 4. Metric dimension vs X-Ray annotation
A **dimension** is part of a metric's identity: every distinct value creates a new billed metric. It is built for aggregation (graphs and alarms per value) and only works with a small, fixed set of values. An **annotation** is an indexed field on a trace. It is built for searching individual traces (`annotation.faculty = "science"`), handles many distinct values without extra cost per value, but only covers the requests that were sampled.

| Value | Where | Why |
| --- | --- | --- |
| The transcript's faculty | Dimension (and also an annotation) | About 8 values, and I want per-faculty graphs and alarms |
| The student's ID | Annotation (or a log field), **never** a dimension | About 30,000 values would create 30,000 metrics; it is useful to find one student's trace |
| The origin's HTTP status | Annotation (or the segment's `http` block) | Used to find failing traces. If I want an error count, I count 5xx in one metric instead of making status a dimension |
| The renderer's name | Annotation | A handful of values, useful when investigating one slow render. It does not need its own graph |

### 5. Why tracing needed its own version
A Lambda version **freezes both code and configuration** (Lab 10 Step 11), and tracing mode is configuration. Changing `TracingConfig` only changes `$LATEST`. If I had changed it and left the alias on version 2 (my version 3), the S3 trigger, which invokes `live`, would have kept running the **untraced** version. The setting would look correct in `get-function-configuration` for `$LATEST`, and no trace would ever be produced. Publishing a new version and moving the alias is what actually deploys a configuration change.

### 6. What forcing an alarm proves
`set-alarm-state` proves the alarm **exists, can change state and records its history**, and that anything wired after it (the composite, and in a later lab the SNS action) reacts. It does **not** prove the threshold is right or that the metric would ever cross it. It changes the state, not the data. On real AWS the same test would also prove the **actions** fire: the SNS message is sent, the right people get paged, and the runbook link works. You should test what happens *after* an alarm fires even when you trust the threshold, because the most common failures are in the plumbing: a wrong topic, an unsubscribed email, a runbook that no longer exists. This is the same rule as "a command appearing to succeed is not evidence it did what you meant". An alarm that has never been seen to fire, end to end, is untested. Here I got more than the PDF expected, because the silence alarm also fired **by itself** from real missing data, which tests the evaluation as well, not just the state change.
