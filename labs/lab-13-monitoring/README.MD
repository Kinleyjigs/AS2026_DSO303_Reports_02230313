# Lab 13: Centralized Logging and Monitoring with CloudWatch and X-Ray

## 1. Objectives
- Inventory the logs and alarms the course already created, set retention on every USMS log group, and add a central log group.
- Write structured log events, test and deploy metric filters, and publish custom metrics with dimensions.
- Grant telemetry permissions, instrument and trace `usms-transcript-notifier`, and build X-Ray segments, subsegments, annotations and a sampling rule by hand.
- Create a metric alarm, an absence alarm and a composite alarm, prove one fires, and build the `usms-overview` dashboard.
- Prove everything survives a restart, record what I observed versus only recorded, and save `configs/lab-13.env`.

## 2. Prerequisites
- Labs 01 to 12 complete with their env files, Floci in hybrid storage mode, `python3` for millisecond timestamps and IDs.
- `usms-transcript-notifier` from Lab 10 with its `live` alias.

## 7. Step-by-Step Implementation

### Step 1 - Start the environment
![alt text](<../../screenshots/Lab 13 screenshots/1.png>)

*Figure 1: Floci is up in hybrid mode and the storage check passes.*

### Step 2 - Source every lab env file
![alt text](<../../screenshots/Lab 13 screenshots/2.png>)

*Figure 2: All 12 env files sourced, account 000000000000, with the bucket, notifier, notifier log group, Lambda role and account ID set.*

### Steps 3 and 4 - Directories and the support probe
![alt text](<../../screenshots/Lab 13 screenshots/3.png>)

*Figure 3: Logs, metric filters, metrics, alarms and dashboards are SUPPORTED; Logs Insights and X-Ray are UNSUPPORTED.*

This decided two paths. X-Ray answers `UnknownOperationException` to every call, so Steps 15 to 18 build the segment documents and validate them structurally instead of sending them. Logs Insights accepts `start-query` but every query ends in `Failed`, so Step 23 uses `filter-log-events` plus Python.

### Step 5 - Inventory the monitoring I already had
![alt text](<../../screenshots/Lab 13 screenshots/4.png>)

*Figure 4: 7 log groups, most with retention None (never expire), Lab 06's alarms, the existing metric namespaces and no dashboards.*

I found more than the PDF expected: two CodeBuild log groups and an ECR log group from Labs 11 and 12, and several target-tracking alarms from Lab 06. Almost every group had retention `None`, which means the logs are kept forever. That is the most common avoidable CloudWatch cost.

### Step 6 - The central log group and retention
![alt text](<../../screenshots/Lab 13 screenshots/5.png>)

*Figure 5: `/usms/central/application` created; 30 days on the central and ECS groups, 14 days on the three Lambda groups.*

A log group is a unit of retention and access, not a unit of component. So the central group holds application events from any compute tier, and the source is told apart by stream name and by fields in the message. `/usms/ecs/enrolment` was already at 7 days and I changed it to 30.

### Step 7 - Structured log events
![alt text](<../../screenshots/Lab 13 screenshots/6.png>)

*Figure 6: Five events in ascending order: requested, two processed, the ERROR line, and my "Your turn" health-check line that no filter should match. `rejectedLogEventsInfo` is null.*

The PDF's command failed with `Error parsing parameter '--log-events'`. The CLI's shorthand syntax (`timestamp=…,message=…`) uses commas and quotes as its own separators, so it cannot carry a JSON message. I wrote the events as a real JSON list with Python and sent them with `file://`. Timestamps are milliseconds since the epoch; seconds would land in 1970 and be silently rejected.

### Step 8 - Test a filter pattern before deploying it
![alt text](<../../screenshots/Lab 13 screenshots/7.png>)

*Figure 7: `USMS_NOTIFY` matches exactly one of the four real notifier lines, so each invocation is counted once.*

![alt text](<../../screenshots/Lab 13 screenshots/8.png>)

*Figure 8: Your turn: `ERROR` matches line 4 and the false positive "no ERROR here"; the phrase `"ERROR USMS_EVENT"` matches only line 4.*

Filter patterns are not regular expressions. A plain term matches a whole word anywhere in the line, which is why `ERROR` also matched a successful event whose text happened to contain the word.

### Step 9 - Two metric filters
![alt text](<../../screenshots/Lab 13 screenshots/9.png>)

*Figure 9: `usms-notify-count` on the notifier's group (USMS_NOTIFY → NotifyCount) and `usms-central-errors` on the central group (ERROR → CentralErrorCount), both value 1, default 0.*

### Step 10 - Prove the filter end to end
![alt text](<../../screenshots/Lab 13 screenshots/10.png>)

*Figure 10: Upload plus direct invoke produced a real NotifyCount data point (Sum 2, SampleCount 4) through the filter.*

![alt text](<../../screenshots/Lab 13 screenshots/11.png>)

*Figure 11: Your turn: a window before the upload returns no data points at all, while the window with the upload returns Sum 4.*

**Floci did evaluate the metric filter.** Two `USMS_NOTIFY` lines (the S3-triggered run and my direct invoke) became Sum 2, and SampleCount 4 includes the zeros from `defaultValue=0`. I also published one NotifyCount by hand before I noticed it was not needed; that point is labelled synthetic in the support probe. The earlier window came back **empty, not as zeros**: `defaultValue` only fills periods after the filter exists and while events arrive. `CentralErrorCount` stayed empty at first because my ERROR line was written in Step 7, before the filter existed in Step 9. A new ERROR line sent afterwards was counted, which proves filters are not retroactive.

### Step 11 - Custom metrics and dimensions
![alt text](<../../screenshots/Lab 13 screenshots/12.png>)

*Figure 12: TranscriptsProcessed appears twice (with Faculty,Stage and with none), and two TranscriptLagSeconds observations aggregate to SampleCount 2, Sum 2.33, Maximum 1.91.*

A dimension is part of a metric's name. `TranscriptsProcessed {Faculty=science}` and `TranscriptsProcessed {}` are different metrics, so a total must be published separately.

### Step 12 - Telemetry permissions
![alt text](<../../screenshots/Lab 13 screenshots/13.png>)

*Figure 13: `USMSObservabilityWrite` (logs on `/usms/*` and `/aws/lambda/usms-*`, PutMetricData limited by `cloudwatch:namespace` to USMS/Application, X-Ray put and sampling) attached next to USMSLambdaBasic and on `usms-ec2-app-role`.*

I added a new policy instead of editing `USMSLambdaBasic`, so that S3 read access is not dragged onto every role that emits telemetry. The log ARNs end in `:*` so they cover the streams, and `PutMetricData` (which only accepts `Resource: "*"`) is confined by the namespace condition.

### Step 13 - Instrument the notifier, and use the alias
![alt text](<../../screenshots/Lab 13 screenshots/14.png>)

*Figure 14: Instrumented code published as version 3 and `live` moved to it; the payload now has `trace_id` and `seconds`.*

![alt text](<../../screenshots/Lab 13 screenshots/15.png>)

*Figure 15: Your turn: the same alias returns two shapes of payload. Version 1 has no `trace_id`; after rolling forward, version 3 does.*

My notifier already had versions 1 and 2 from Lab 10, so the instrumented code became **version 3**. The S3 notification and Lab 10's resource policy name the alias, so one `update-alias` call was the deployment and the reverse call was the rollback. Neither trigger was touched.

### Step 14 - Active tracing
![alt text](<../../screenshots/Lab 13 screenshots/16.png>)

*Figure 16: Tracing Active, published as version 4, with `live` → 4 and USMSObservabilityWrite attached.*

Tracing is configuration, and a version freezes configuration, so it needed its own version. I later ran the publish step a second time by accident, which made an identical **version 5**, and `live` now points at 5 (Active). It is the same code and configuration as 4.

### Steps 15 and 16 - X-Ray segments, built by hand
![alt text](<../../screenshots/Lab 13 screenshots/17.png>)

*Figure 17: A hand-built segment: trace ID `1-<8 hex epoch>-<24 hex>`, a 16-hex ID, float epoch-second times, 4 annotations and metadata. `put-trace-segments` fails because this Floci has no X-Ray.*

![alt text](<../../screenshots/Lab 13 screenshots/18.png>)

*Figure 18: The parent with 3 subsegments and a downstream `usms-student-data` segment with `parent_id` and HTTP 200, passing all 10 structural checks.*

The segment documents are byte-for-byte what I would send to real X-Ray. Because sending is impossible here, `scripts/utilities/usms-validate-segments.py` proves they are well formed and consistent: one shared trace ID, correct ID lengths, the downstream naming its parent, subsegments inside the parent's time window, and annotations of only string, number or boolean.

### Step 17 - Search, service graph and the emitter
![alt text](<../../screenshots/Lab 13 screenshots/19.png>)

*Figure 19: X-Ray search and service graph are unsupported. Three emitter runs each wrote a log line and two metric points, the trace was honestly SKIPPED, and the same trace ID is in the log line and the IDs file.*

`usms-emit-telemetry.sh` writes one log line, one metric pair and one trace for the same fictional transcript, joined by trace ID. I made it send its log line as a JSON file, because the PDF's shorthand version would have hit the same quoting error as Step 7.

### Step 18 - Sampling rule
![alt text](<../../screenshots/Lab 13 screenshots/20.png>)

*Figure 20: The sampling rule document is valid with all 11 fields, Priority 1000 beats Default (10000), and it means a reservoir of 2 per second plus 10% of the rest. `create-sampling-rule` is unsupported, so the document is the deliverable.*

### Steps 19 to 21 - Three alarms
![alt text](<../../screenshots/Lab 13 screenshots/21.png>)

*Figure 21: `usms-transcript-lag-high` (Maximum > 2 s, 2 of 3 × 60 s, missing = notBreaching) and `usms-notify-silence` (Sum < 1, 3 of 3 × 300 s, missing = breaching).*

![alt text](<../../screenshots/Lab 13 screenshots/22.png>)

*Figure 22: The lag alarm forced to ALARM with a clear reason and `synthetic: true`; the history records each transition, then it is put back to OK.*

![alt text](<../../screenshots/Lab 13 screenshots/23.png>)

*Figure 23: The composite `usms-transcript-pipeline-down` = ALARM(lag-high) OR ALARM(notify-silence).*

![alt text](<../../screenshots/Lab 13 screenshots/24.png>)

*Figure 24: Driving the silence alarm to ALARM drove the composite to ALARM, with the child named in its reason.*

The two missing-data settings are the point of Step 19. Latency has no data at 3 a.m. and that is fine (`notBreaching`); for notifications, the absence of data **is** the problem (`breaching`). The composite turns two alarms into one incident and one page.

### Step 22 - The dashboard
![alt text](<../../screenshots/Lab 13 screenshots/25.png>)

*Figure 25: `usms-overview` stored and read back: 5 widgets (runbook text, transcripts by faculty, latency max/avg with a threshold line at 2, notify and error counts, the three alarms), 24 columns, no overlaps.*

### Step 23 - Query the logs
![alt text](<../../screenshots/Lab 13 screenshots/26.png>)

*Figure 26: Logs Insights accepted the query but returned Failed with 0 rows, so the same question (events by faculty) was answered with `filter-log-events` plus Python.*

### Step 24 - Restart and read everything back
![alt text](<../../screenshots/Lab 13 screenshots/27.png>)

*Figure 27: After floci-down/floci-up the configuration diff is IDENTICAL, and metric data points are the same before and after.*

Both configuration (log groups, filters, alarms, dashboard, notifier on Active tracing) and time-series data survived the restart on this build.

### Step 25 - configs/lab-13.env
![alt text](<../../screenshots/Lab 13 screenshots/28.png>)

*Figure 28: 28 exports, all populated, and it sources cleanly. XRAY_SUPPORTED=no and INSIGHTS_SUPPORTED=no are recorded honestly.*

I looked the notifier versions up by their descriptions rather than shell variables, so the file is correct even when generated from a new terminal.

### The absence alarm fired by itself
![alt text](<../../screenshots/Lab 13 screenshots/29.png>)

*Figure 29: With no notifications for 15 minutes, `usms-notify-silence` went to ALARM on its own ("missing datapoints treated as breaching") and the composite followed it.*

![alt text](<../../screenshots/Lab 13 screenshots/30.png>)

*Figure 30: Three real notifier runs produced NotifyCount through the metric filter, and on the next evaluation the silence alarm returned to OK.*

This was the most important observation of the lab. The PDF expected alarms to be "stored, never evaluated", but this Floci **does evaluate** them: when the pipeline went quiet the absence alarm fired, the composite followed, and real activity cleared it. It also means the alarm fires again whenever the lab sits idle for 15 minutes, which is correct behaviour. If `verify-lab-13.sh` fails only on "no alarm stuck in ALARM", one notifier invoke clears it.

## 8. Verification
![alt text](<../../screenshots/Lab 13 screenshots/31.png>)

*Figure 31: `verify-lab-13.sh` reports PASS=49 FAIL=0, and `lab-13-cleanup.sh` is written but not run.*

Two changes from the PDF's script: the Lambda and EC2 role variables are stripped from ARNs to names, and "no secret is tracked" ignores `outputs/.gitkeep`. Exercise 2 later changed the widget check from 5 to 6. The cleanup script asks for `DELETE USMS OBSERVABILITY`, deletes the composite before its children, the filters before the log group, and does not touch the notifier's versions (Lab 10 owns them).

## Floci vs Real AWS (what I saw)
| Feature | Real AWS | On Floci | Status |
| --- | --- | --- | --- |
| Log groups, streams, put-log-events, retention | Full | Full | Observed |
| `--log-events` shorthand with JSON messages | Same parsing problem | Fails to parse | Worked around with `file://` |
| test-metric-filter and metric filters | Evaluated at ingestion | **Evaluated** (real NotifyCount and TranscriptSecondsFromLogs points) | Observed |
| Custom metrics and dimensions | Full | Full | Observed |
| Metric alarms and missing-data policy | Evaluated every period | **Evaluated** (silence alarm fired by itself and cleared) | Observed |
| Composite alarms | Evaluated | **Followed its child to ALARM** | Observed |
| Dashboards | Rendered in the console | Stored and returned, nothing renders | Recorded only |
| Logs Insights | Full | start-query accepted, always Failed | Floci limitation (path B) |
| X-Ray segments, search, service graph, sampling | Full | No X-Ray at all (`UnknownOperationException`) | Documents validated only |
| Active tracing on Lambda | Starts a segment per sampled call | Setting stored, no segments | Recorded only |
| IAM (`USMSObservabilityWrite`) | Enforced | Not enforced | Proved by reading |
| Restart | n/a | Configuration and metric data both persisted | Observed |

**Observed:** retention, structured logs, two working metric filters, custom metrics with dimensions, an alias deployment and rollback, an absence alarm that really fired, a composite that followed it, and persistence across a restart. **Recorded but not observed:** IAM enforcement, active tracing, the dashboard rendering. **Not available:** X-Ray (segments, search, service graph, sampling) and Logs Insights.

## Analysis
I learned that logs, metrics and traces answer different questions: logs say what happened, metrics say how much and how often, and traces say where the time went in one request. A metric filter is the bridge between the first two, but it is only useful if it is tested before deployment, because a filter that matches nothing gives a metric that is always zero and an alarm that never fires, with no error anywhere. The most valuable alarm in this lab was the one watching for an absence. When I left the lab idle, `usms-notify-silence` fired by itself because no notifications arrived, which is exactly the "the dashboard was green because the graphs were empty" failure a value threshold can never catch. I also saw that honest reporting matters: X-Ray and Insights were not available here, so I built and validated the documents and said so, rather than claiming traces I could not produce.
