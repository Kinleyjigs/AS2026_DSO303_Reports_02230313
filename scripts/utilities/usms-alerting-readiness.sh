#!/usr/bin/env bash
# usms-alerting-readiness.sh - Lab 13 Exercise 5.
# 1. writes outputs/lab-13-alarm-actions-draft.json (account id from configs/lab-01.env)
# 2. validates it: every alarm must exist, every placeholder SNS ARN must be well formed
# 3. does NOT apply it (put-metric-alarm --alarm-actions is replace-only)
# 4. captures TranscriptLagSeconds for the session -> outputs/lab-13-latency-baseline.json
# 5. writes outputs/lab-13-alerting-readiness.txt
# Re-runnable. Changes nothing in AWS.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"
# shellcheck disable=SC1091
source "$REPO_ROOT/configs/course.env"
# shellcheck disable=SC1091
source "$REPO_ROOT/configs/lab-01.env"
# shellcheck disable=SC1091
source "$REPO_ROOT/configs/lab-13.env" 2>/dev/null || true

: "${USMS_ACCOUNT_ID:?USMS_ACCOUNT_ID not set}"
REGION="${AWS_REGION_COURSE:-us-east-1}"
DRAFT=outputs/lab-13-alarm-actions-draft.json
BASELINE=outputs/lab-13-latency-baseline.json
OUT=outputs/lab-13-alerting-readiness.txt

# --- 1. the draft ------------------------------------------------------------
python3 - "$USMS_ACCOUNT_ID" "$REGION" "$DRAFT" << 'PY'
import json, sys
account, region, out = sys.argv[1], sys.argv[2], sys.argv[3]
def topic(name):
    return "arn:aws:sns:%s:%s:usms-%s" % (region, account, name)
draft = {"applied": False,
         "note": "Draft for the future alerting lab. NOT applied: put-metric-alarm --alarm-actions replaces the whole alarm definition.",
         "actions": [
  {"alarm": "usms-transcript-pipeline-down", "meaning": "transcript pipeline failing or silent - the one incident",
   "urgency": "page", "alarm_actions": [topic("oncall-page")], "ok_actions": [topic("oncall-page")]},
  {"alarm": "usms-transcript-lag-high", "meaning": "a student waited more than 2 s for a notification, persistently",
   "urgency": "ticket", "alarm_actions": [topic("platform-tickets")], "ok_actions": []},
  {"alarm": "usms-notify-silence", "meaning": "no transcript notifications for 15 minutes",
   "urgency": "ticket", "alarm_actions": [topic("platform-tickets")], "ok_actions": []}]}
json.dump(draft, open(out, "w"), indent=2)
PY

# --- 2. validate ---------------------------------------------------------------
NAMES=$(python3 -c "import json;print(' '.join(a['alarm'] for a in json.load(open('$DRAFT'))['actions']))")
# shellcheck disable=SC2086
EXISTING=$( { aws cloudwatch describe-alarms --alarm-names $NAMES --query 'MetricAlarms[].AlarmName' --output text
              aws cloudwatch describe-alarms --alarm-names $NAMES --alarm-types CompositeAlarm \
                --query 'CompositeAlarms[].AlarmName' --output text; } | tr '\t' ' ')
VALIDATION=$(python3 - "$DRAFT" "$EXISTING" << 'PY'
import json, re, sys
draft, existing = json.load(open(sys.argv[1])), set(sys.argv[2].split())
problems, arns = [], 0
for a in draft["actions"]:
    if a["alarm"] not in existing:
        problems.append("alarm %s does not exist" % a["alarm"])
    for arn in a["alarm_actions"] + a["ok_actions"]:
        arns += 1
        if not re.fullmatch(r"arn:aws:sns:[a-z0-9-]+:\d{12}:[A-Za-z0-9_-]+", arn):
            problems.append("malformed ARN %s" % arn)
print("PASS - %d alarms exist, %d SNS ARNs well formed, 0 mismatches" % (len(draft["actions"]), arns)
      if not problems else "FAIL - " + "; ".join(problems))
PY
)

# --- 3. prove it is NOT applied ----------------------------------------------
APPLIED=$(aws cloudwatch describe-alarms --alarm-names usms-transcript-lag-high usms-notify-silence \
  --query 'MetricAlarms[].AlarmActions[]' --output text)
APPLIED_COMP=$(aws cloudwatch describe-alarms --alarm-names usms-transcript-pipeline-down --alarm-types CompositeAlarm \
  --query 'CompositeAlarms[].AlarmActions[]' --output text)

# --- 4. latency baseline (the emitter runs are done by the caller) ----------
S=$(python3 -c "import datetime as d;print((d.datetime.now(d.timezone.utc)-d.timedelta(hours=6)).strftime('%Y-%m-%dT%H:%M:%SZ'))")
E=$(python3 -c "import datetime as d;print((d.datetime.now(d.timezone.utc)+d.timedelta(minutes=2)).strftime('%Y-%m-%dT%H:%M:%SZ'))")
aws cloudwatch get-metric-statistics --namespace USMS/Application --metric-name TranscriptLagSeconds \
  --dimensions Name=Stage,Value=notify --start-time "$S" --end-time "$E" --period 300 \
  --statistics SampleCount Minimum Average Maximum --output json > "$BASELINE"
MAXLAT=$(python3 -c "import json;d=json.load(open('$BASELINE'))['Datapoints'];print(max(p['Maximum'] for p in d) if d else 'no data')")
SAMPLES=$(python3 -c "import json;d=json.load(open('$BASELINE'))['Datapoints'];print(int(sum(p['SampleCount'] for p in d)))")

# --- 5. the readiness file ---------------------------------------------------
{
  echo "Lab 13 -> future alerting lab: readiness"
  echo "generated $(date -u +%Y-%m-%dT%H:%M:%SZ) by scripts/utilities/usms-alerting-readiness.sh"
  echo
  echo "== alarms (name / missing-data policy / state) =="
  aws cloudwatch describe-alarms --alarm-names usms-transcript-lag-high usms-notify-silence \
    --query 'MetricAlarms[].[AlarmName,TreatMissingData,StateValue]' --output text
  echo "composite: $(aws cloudwatch describe-alarms --alarm-names usms-transcript-pipeline-down --alarm-types CompositeAlarm \
    --query 'CompositeAlarms[0].AlarmRule' --output text)"
  echo
  echo "== metrics =="
  echo "namespace: USMS/Application"
  echo "metrics  : $(aws cloudwatch list-metrics --namespace USMS/Application --query 'Metrics[].MetricName' --output text | tr '\t' '\n' | sort -u | tr '\n' ' ')"
  echo
  echo "== notifier =="
  echo "alias live -> $(aws lambda get-alias --function-name usms-transcript-notifier --name live --query FunctionVersion --output text), tracing $(aws lambda get-function-configuration --function-name usms-transcript-notifier --qualifier live --query TracingConfig.Mode --output text)"
  echo
  echo "== capabilities on this build =="
  echo "X-Ray    : $(aws xray get-sampling-rules >/dev/null 2>&1 && echo supported || echo NOT supported)"
  echo "Insights : $(aws logs describe-queries --max-results 1 >/dev/null 2>&1 && echo supported || echo NOT supported)"
  echo
  echo "== alarm-actions draft =="
  echo "draft      : $DRAFT"
  echo "validation : $VALIDATION"
  echo "applied    : $( [ -z "$APPLIED$APPLIED_COMP" ] && echo 'no - AlarmActions empty on all three (correct)' || echo "YES - unexpected: $APPLIED $APPLIED_COMP")"
  echo
  echo "== latency baseline (TranscriptLagSeconds, Stage=notify, last 6 h) =="
  echo "samples    : $SAMPLES"
  echo "max seen   : $MAXLAT s   (current alarm threshold: 2 s)"
} > "$OUT"
cat "$OUT"
