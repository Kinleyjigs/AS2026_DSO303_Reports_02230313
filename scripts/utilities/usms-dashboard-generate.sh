#!/usr/bin/env bash
# usms-dashboard-generate.sh - Lab 13 Exercise 2.
# Generates templates/lab-13-dashboard.json from configs instead of literals:
#   account id  <- USMS_ACCOUNT_ID   (configs/lab-01.env)
#   region      <- AWS_REGION_COURSE (configs/course.env)
# Re-runnable: the file it writes contains values, never commands.
# Usage: usms-dashboard-generate.sh [--put]   (--put also uploads it as usms-overview)
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"
# shellcheck disable=SC1091
source "$REPO_ROOT/configs/course.env"
# shellcheck disable=SC1091
source "$REPO_ROOT/configs/lab-01.env"

: "${USMS_ACCOUNT_ID:?USMS_ACCOUNT_ID is not set - source configs/lab-01.env}"
: "${AWS_REGION_COURSE:?AWS_REGION_COURSE is not set - source configs/course.env}"
OUT=templates/lab-13-dashboard.json

python3 - "$USMS_ACCOUNT_ID" "$AWS_REGION_COURSE" "$OUT" << 'PY'
import json, sys
account, region, out = sys.argv[1], sys.argv[2], sys.argv[3]
ns = "USMS/Application"
def alarm_arn(name):
    return "arn:aws:cloudwatch:%s:%s:alarm:%s" % (region, account, name)

widgets = [
    {"type": "text", "x": 0, "y": 0, "width": 24, "height": 2,
     "properties": {"markdown": "# USMS - transcript delivery\nOwner: platform team · "
                                "Runbook: notes/lab-13-runbook.md · Alarms page the composite alarm only."}},
    {"type": "metric", "x": 0, "y": 2, "width": 12, "height": 6,
     "properties": {"title": "Transcripts processed, by faculty", "region": region,
                    "stat": "Sum", "period": 300, "view": "timeSeries", "stacked": False,
                    "metrics": [[ns, "TranscriptsProcessed", "Faculty", "science", "Stage", "notify"],
                                [ns, "TranscriptsProcessed", "Faculty", "engineering", "Stage", "notify"]]}},
    {"type": "metric", "x": 12, "y": 2, "width": 12, "height": 6,
     "properties": {"title": "Notification latency - max and average", "region": region,
                    "period": 60, "view": "timeSeries",
                    "metrics": [[ns, "TranscriptLagSeconds", "Stage", "notify", {"stat": "Maximum", "label": "max"}],
                                [ns, "TranscriptLagSeconds", "Stage", "notify", {"stat": "Average", "label": "avg"}]],
                    "annotations": {"horizontal": [{"label": "alarm threshold", "value": 2}]}}},
    {"type": "metric", "x": 0, "y": 8, "width": 8, "height": 4,
     "properties": {"title": "Notifications in the last 5 minutes", "region": region,
                    "stat": "Sum", "period": 300, "view": "singleValue",
                    "metrics": [[ns, "NotifyCount"], [ns, "CentralErrorCount"]]}},
    {"type": "alarm", "x": 8, "y": 8, "width": 16, "height": 4,
     "properties": {"title": "Pipeline alarms",
                    "alarms": [alarm_arn("usms-transcript-pipeline-down"),
                               alarm_arn("usms-transcript-lag-high"),
                               alarm_arn("usms-notify-silence")]}},
    # Exercise 2: the sixth widget, below the others (they end at y=12)
    {"type": "metric", "x": 0, "y": 12, "width": 24, "height": 6,
     "properties": {"title": "Central errors - last 3 hours", "region": region,
                    "stat": "Sum", "period": 300, "view": "timeSeries", "start": "-PT3H",
                    "metrics": [[ns, "CentralErrorCount"]],
                    "annotations": {"horizontal": [{"label": "investigate at 1 error per 5 min", "value": 1}]}}},
]
json.dump({"widgets": widgets}, open(out, "w"), indent=2)
open(out, "a").write("\n")
print("wrote %s: %d widgets, account and region from configs" % (out, len(widgets)))
PY

python3 -m json.tool "$OUT" > /dev/null || { echo "generated file is not valid JSON" >&2; exit 1; }

if [ "${1:-}" = "--put" ]; then
  aws cloudwatch put-dashboard --dashboard-name usms-overview \
    --dashboard-body "file://$OUT" --query 'DashboardValidationMessages' --output json
fi
