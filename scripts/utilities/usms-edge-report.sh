#!/usr/bin/env bash
# usms-edge-report.sh - edge-readiness report for every usms- Lambda function.
#
# Emits ONE JSON document on stdout; all diagnostics go to stderr.
# Runs from any directory. Read-only: changes nothing.
#
# edge_eligible is true only when ALL of these hold:
#   - runtime is Node.js or Python
#   - no environment variables
#   - no VPC configuration
#   - at least one published version
#   - memory <= 128 and timeout <= 5 if the name contains "viewer",
#     otherwise memory <= 10240 and timeout <= 30
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck disable=SC1091
source "$REPO_ROOT/configs/course.env"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

echo "usms-edge-report: listing usms- functions" >&2
aws lambda list-functions \
  --query 'Functions[?starts_with(FunctionName, `usms-`)]' \
  --output json > "$WORK/functions.json" \
  || { echo "usms-edge-report: list-functions failed" >&2; exit 1; }

# Versions and aliases are not in list-functions, so fetch them per function.
# The function list itself comes from the API, never from this file.
for fn in $(python3 -c 'import json,sys; print(" ".join(f["FunctionName"] for f in json.load(open(sys.argv[1]))))' "$WORK/functions.json"); do
  echo "usms-edge-report: reading versions and aliases of $fn" >&2
  aws lambda list-versions-by-function --function-name "$fn" --output json > "$WORK/$fn.versions.json" 2>/dev/null \
    || echo '{"Versions": []}' > "$WORK/$fn.versions.json"
  aws lambda list-aliases --function-name "$fn" --output json > "$WORK/$fn.aliases.json" 2>/dev/null \
    || echo '{"Aliases": []}' > "$WORK/$fn.aliases.json"
done

python3 - "$WORK" << 'PY'
import json, os, sys

work = sys.argv[1]
functions = json.load(open(os.path.join(work, "functions.json")))
report = []

for f in sorted(functions, key=lambda x: x["FunctionName"]):
    name = f["FunctionName"]
    runtime = f.get("Runtime") or ""
    memory = f.get("MemorySize", 0)
    timeout = f.get("Timeout", 0)
    # .get() with fallbacks: Environment and VpcConfig are absent when unset.
    env_vars = len((f.get("Environment") or {}).get("Variables") or {}) > 0
    vpc = len((f.get("VpcConfig") or {}).get("SubnetIds") or []) > 0
    versions = [v for v in json.load(open(os.path.join(work, name + ".versions.json"))).get("Versions", [])
                if v.get("Version") != "$LATEST"]
    aliases = json.load(open(os.path.join(work, name + ".aliases.json"))).get("Aliases", [])

    if "viewer" in name:
        mem_cap, timeout_cap = 128, 5
    else:
        mem_cap, timeout_cap = 10240, 30

    reasons = []
    if not (runtime.startswith("nodejs") or runtime.startswith("python")):
        reasons.append("runtime %s not supported at the edge" % runtime)
    if env_vars:
        reasons.append("has environment variables")
    if vpc:
        reasons.append("has VPC configuration")
    if len(versions) < 1:
        reasons.append("no published version")
    if memory > mem_cap:
        reasons.append("memory %d MB exceeds cap %d" % (memory, mem_cap))
    if timeout > timeout_cap:
        reasons.append("timeout %d s exceeds cap %d" % (timeout, timeout_cap))

    report.append({
        "name": name,
        "runtime": runtime,
        "memory": memory,
        "timeout": timeout,
        "versions": len(versions),
        "aliases": len(aliases),
        "env_vars": env_vars,
        "edge_eligible": not reasons,
        "not_eligible_because": reasons,
    })

print(json.dumps(report, indent=2))
PY
