#!/usr/bin/env bash
# usms-threshold-report.sh - Lab 13 Exercise 3: are these thresholds defensible?
# For every alarm whose name begins usms- (metric AND composite), emit ONE JSON
# document on stdout: the alarm's configuration plus what its metric actually did
# over the last 24 hours, and whether the threshold was ever breached.
# Diagnostics go to stderr. Runs from any directory. Read-only.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck disable=SC1091
source "$REPO_ROOT/configs/course.env"

python3 - << 'PY'
import datetime, json, subprocess, sys

def aws(*args):
    """Run an aws CLI call and return parsed JSON (or None on failure)."""
    r = subprocess.run(["aws", *args, "--output", "json"], capture_output=True, text=True)
    if r.returncode != 0:
        print("aws %s failed: %s" % (args[1], r.stderr.strip()), file=sys.stderr)
        return None
    return json.loads(r.stdout or "null")

now = datetime.datetime.now(datetime.timezone.utc).replace(microsecond=0)
start = (now - datetime.timedelta(hours=24)).strftime("%Y-%m-%dT%H:%M:%SZ")
end = now.strftime("%Y-%m-%dT%H:%M:%SZ")

alarms = aws("cloudwatch", "describe-alarms", "--alarm-name-prefix", "usms-",
             "--alarm-types", "MetricAlarm", "CompositeAlarm") or {}
report = []

OPS = {
    "GreaterThanThreshold":          lambda v, t: v > t,
    "GreaterThanOrEqualToThreshold": lambda v, t: v >= t,
    "LessThanThreshold":             lambda v, t: v < t,
    "LessThanOrEqualToThreshold":    lambda v, t: v <= t,
}

for a in alarms.get("MetricAlarms", []):
    name = a["AlarmName"]
    print("reading %s" % name, file=sys.stderr)
    stat = a.get("Statistic") or "Average"
    args = ["cloudwatch", "get-metric-statistics",
            "--namespace", a["Namespace"], "--metric-name", a["MetricName"],
            "--start-time", start, "--end-time", end,
            "--period", str(a.get("Period", 300)),
            "--statistics", "Minimum", "Maximum", "Average", "SampleCount", "Sum"]
    dims = a.get("Dimensions") or []          # may be empty - that is fine
    if dims:
        args += ["--dimensions"] + ["Name=%s,Value=%s" % (d["Name"], d["Value"]) for d in dims]
    data = (aws(*args) or {}).get("Datapoints", [])

    if data:
        samples = sum(p.get("SampleCount", 0) for p in data)
        total = sum(p.get("Sum", 0) for p in data)
        observed = {"min": min(p["Minimum"] for p in data),
                    "avg": round(total / samples, 4) if samples else None,
                    "max": max(p["Maximum"] for p in data),
                    "samples": samples,
                    "periods_with_data": len(data)}
        # Breached = any period whose value, under the alarm's own statistic, crosses the threshold.
        test = OPS.get(a.get("ComparisonOperator"))
        breached = bool(test) and any(test(p.get(stat, 0), a["Threshold"]) for p in data)
    else:
        observed = {"min": None, "avg": None, "max": None, "samples": 0, "periods_with_data": 0}
        breached = None   # unknown: no data in the window

    report.append({
        "alarm": name, "type": "metric",
        "namespace": a["Namespace"], "metric": a["MetricName"],
        "dimensions": {d["Name"]: d["Value"] for d in dims},
        "statistic": stat, "period": a.get("Period"),
        "evaluation_periods": a.get("EvaluationPeriods"),
        "datapoints_to_alarm": a.get("DatapointsToAlarm"),
        "threshold": a.get("Threshold"), "operator": a.get("ComparisonOperator"),
        "missing_data": a.get("TreatMissingData", "missing"),
        "state": a.get("StateValue"),
        "observed": observed,
        "threshold_ever_breached": breached,
    })

for c in alarms.get("CompositeAlarms", []):
    print("reading %s (composite - no metric)" % c["AlarmName"], file=sys.stderr)
    report.append({
        "alarm": c["AlarmName"], "type": "composite", "rule": c.get("AlarmRule"),
        "namespace": None, "metric": None, "dimensions": None, "statistic": None,
        "period": None, "evaluation_periods": None, "datapoints_to_alarm": None,
        "threshold": None, "operator": None, "missing_data": None,
        "state": c.get("StateValue"),
        "observed": None, "threshold_ever_breached": None,
    })

print(json.dumps(report, indent=2))
PY
