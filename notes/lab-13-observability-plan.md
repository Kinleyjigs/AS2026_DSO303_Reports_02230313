# Lab 13 - USMS Observability Plan (Exercise 4)

The registrar's office reported four problems:
- transcripts stopped for six hours and nobody noticed, because the dashboard was green with empty graphs
- once they noticed, they could not tell whether the upload, the function or the bucket had failed
- the audit office could not answer who downloaded a transcript in March, because the logs were gone
- the monitoring bill is larger than the bill for the system being monitored

This plan answers each one.

## 1. The right layer for each complaint

**"Nobody noticed for six hours" → metrics (with an alarm on an absence).** Only a metric can be watched continuously and cheaply by an alarm. Logs need someone to search them, and traces only exist for requests that happened, so neither can notice that *nothing* happened. This is the one complaint that has only one right answer, and this lab built it: `usms-notify-silence`.

**"Could not tell upload, function or bucket" → traces.** A trace follows one request across services and shows which segment failed or was slow. A metric only says "something got worse", and logs are split across three places (S3, the function, the bucket) with no shared key unless every line carries the trace ID, which the instrumented notifier now does.

**"Who downloaded this transcript in March" → logs.** This needs an exact record of one event (who, what, when), kept for a long time. A metric has no "who", and traces are sampled (most requests are never traced) and kept for only 30 days.

**"The bill is too big" → mostly metrics and logs.** Cost comes from log volume kept too long, custom metrics with too many dimension values, and traces sampled too heavily. The fixes are in section 5.

## 2. Log group taxonomy and retention

| Log group | Holds | Retention | Who may read |
| --- | --- | --- | --- |
| `/usms/central/application` | application events from every tier | 30 days | platform team |
| `/usms/ecs/enrolment` | enrolment container output | 30 days | platform team |
| `/aws/lambda/usms-*` | function runtime output | 14 days | platform team |
| `/usms/audit/transcript-access` | one line per transcript read: student, reader, time | **7 years (2557 days)** | registrar and audit office only, not the platform team |

**Longest: the audit group, 7 years.** It exists only for the audit question. The number should come from the university's records-retention policy; 7 years is a common figure for academic records, but I would confirm the real requirement with the registrar before committing to it. Access is limited to the people who answer audit questions, using an IAM policy on that one log group, because a record of who read which transcript is itself sensitive.

**Shortest: Lambda runtime output, 14 days.** It is debugging data. If nobody looked at it within two weeks, nobody will, and it is the noisiest group. 30 days for application events is "long enough for what happened last month". That number seemed reasonable rather than being measured, and I would check how far back people actually search before keeping it.

## 3. Service level indicators

An SLI should be something a student notices.

| SLI | Target | Alarm or graph |
| --- | --- | --- |
| Transcript requests answered successfully | 99.5% over 30 days | **Alarm** (on a fast burn of the error budget) |
| Notification latency (upload to notification), 95th percentile | under 2 s | **Graph**; alarm only on a sustained breach (the lag alarm) |
| Time since the last successful notification during working hours | under 15 minutes | **Alarm** (the silence alarm) |

The targets are a starting point, not measured: 99.5% allows about 3.6 hours of failure a month, and 2 s matches the observed baseline (maximum 2.6 s across 16 samples in Exercise 5). I would alarm on success rate and silence, because both mean a student cannot get a transcript **now**. Latency I would mostly graph, because a slow transcript is annoying but not an emergency. An un-alarmed SLI is not wasted: it shows the trend before it becomes an incident, it is the evidence for whether a target is realistic, and it is what you look at during an incident to see whether things are improving.

## 4. Alarms and missing data

| Alarm | Missing data | Why |
| --- | --- | --- |
| `usms-notify-silence` (no notifications for 15 min) | **breaching** | no data **is** the failure |
| `usms-transcript-lag-high` (max latency > 2 s, 2 of 3 min) | notBreaching | no traffic at night is normal, not slow |
| `usms-transcript-success-rate` (success < 99% for 10 min) | notBreaching | no requests means nothing failed |
| `usms-transcript-pipeline-down` (composite, OR of the above) | n/a | the only one that pages; one incident, one page |

**The silence alarm would have caught the six-hour outage**, within about 15 minutes. A threshold alarm on a value could not, because when transcripts stop there are **no values**: an alarm on latency or errors sees an empty graph, treats it as "not breaching", and stays green, which is exactly what the registrar saw. I saw this work in this lab: when the system went quiet, `usms-notify-silence` fired by itself and the composite followed. One adjustment for real use: 15 minutes of silence is normal at night, so the alarm should only count during working hours, or use a longer window at night.

## 5. Where the monitoring bill goes

In rough order of size, for a system like USMS:
1. **Log storage and ingestion.** This is usually the largest share, because logs grow with traffic and "never expire" keeps paying forever.
2. **Custom metrics.** Each unique combination of dimensions is a billed metric.
3. **Dashboards and alarms.** Small and fixed.
4. **Traces.** Small if sampling is sensible.

**The two changes with the largest effect:**
- **Set retention on every group.** This lab found almost every group on "never expire".
- **Keep dimension cardinality low.** Never use a per-student or per-request value as a dimension.

**Cardinality of every proposed dimension:**

| Dimension | Values | Product |
| --- | --- | --- |
| `Faculty` | about 8 | |
| `Stage` | 3 (viewer-request, notify, origin) | Faculty × Stage ≈ 24 metrics per metric name |
| Student ID | about 30,000 | **must not** be a dimension; it belongs in a log field or an X-Ray annotation |

Traces: the sampling rule (2 per second, then 10%) keeps trace volume flat as traffic grows.

## 6. What I would not build yet

I would not build **X-Ray tracing across every service** yet. Traces help with the "which part failed" complaint, but with only three components, trace IDs written into every log line (which the notifier now does) already let us follow one request through the logs. What would change my mind: if, after the silence alarm fires, it regularly takes more than about 30 minutes to find which component failed, then full tracing would pay for itself.

## What I would measure first

Before committing to the numbers above, I would measure for two weeks:
- the real distribution of notification latency (to set the 2 s target and threshold)
- how often transcripts are uploaded at night (to set the silence window)
- how far back people actually search the logs (to set retention)

If the 95th percentile latency turns out to be well above 2 s even when things are healthy, the target is wrong and the lag alarm would be noise. I would raise it from data rather than alarm on normal behaviour.
