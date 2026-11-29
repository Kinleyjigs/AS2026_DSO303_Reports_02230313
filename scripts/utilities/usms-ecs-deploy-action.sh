#!/usr/bin/env bash
# usms-ecs-deploy-action.sh - performs, by hand, exactly what CodePipeline's
# ECS (standard) deploy action does, for a Floci build whose CodePipeline has
# no ECS deploy provider.
#
# Input is the pipeline's OWN latest build output, so nothing is typed by hand:
#   1. find the build the pipeline's Build stage ran (its externalExecutionId)
#   2. read imagedefinitions.json from that build's artifact
#   3. read the service's CURRENT task definition
#   4. replace the image of the container named in imagedefinitions.json
#   5. register-task-definition -> new revision
#   6. update-service --task-definition <new revision>
#
# Usage: usms-ecs-deploy-action.sh [pipeline] [cluster] [service]
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"
# shellcheck disable=SC1091
source "$REPO_ROOT/configs/course.env"

PIPELINE="${1:-usms-enrolment-pipeline}"
CLUSTER="${2:-usms-ecs-cluster}"
SERVICE="${3:-usms-enrolment-svc}"
BUCKET="usms-pipeline-artifacts"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

BUILD_ID=$(aws codepipeline get-pipeline-state --name "$PIPELINE" \
  --query "stageStates[?stageName=='Build'].actionStates[0].latestExecution.externalExecutionId | [0]" \
  --output text)
case "$BUILD_ID" in
  ""|None) echo "no build found in the pipeline's Build stage" >&2; exit 1 ;;
esac
# Floci 2.4.0 writes the build output as <project>-<N>.zip at the bucket root.
ART_KEY="${BUILD_ID%%:*}-${BUILD_ID##*:}.zip"
echo "1. pipeline build      : $BUILD_ID"
echo "   build artifact      : s3://$BUCKET/$ART_KEY"

aws s3api get-object --bucket "$BUCKET" --key "$ART_KEY" "$WORK/artifact.zip" >/dev/null \
  || { echo "could not download $ART_KEY" >&2; exit 1; }
python3 -c 'import sys,zipfile; open(sys.argv[2],"wb").write(zipfile.ZipFile(sys.argv[1]).read("imagedefinitions.json"))' \
  "$WORK/artifact.zip" "$WORK/imagedefinitions.json" \
  || { echo "imagedefinitions.json is not at the artifact root" >&2; exit 1; }
echo "2. imagedefinitions    : $(tr -d '\n ' < "$WORK/imagedefinitions.json")"

CURRENT_TD=$(aws ecs describe-services --cluster "$CLUSTER" --services "$SERVICE" \
  --query 'services[0].taskDefinition' --output text)
echo "3. current task def    : $CURRENT_TD"
aws ecs describe-task-definition --task-definition "$CURRENT_TD" \
  --query 'taskDefinition' --output json > "$WORK/current.json"

python3 - "$WORK/current.json" "$WORK/imagedefinitions.json" "$WORK/new.json" << 'PY' || exit 1
import json, sys
current, imgdefs, out = sys.argv[1], sys.argv[2], sys.argv[3]
READ_ONLY = ("taskDefinitionArn", "revision", "status", "requiresAttributes",
             "compatibilities", "registeredAt", "registeredBy", "deregisteredAt")
td = json.load(open(current))
for f in READ_ONLY:
    td.pop(f, None)
defs = json.load(open(imgdefs))
if not isinstance(defs, list):
    sys.exit("imagedefinitions.json must be a JSON array")
names = {c["name"]: c for c in td["containerDefinitions"]}
for d in defs:
    if d["name"] not in names:
        sys.exit("no container named %r in the current task definition" % d["name"])
    print("4. %s image          : %s -> %s" % (d["name"], names[d["name"]]["image"], d["imageUri"]))
    names[d["name"]]["image"] = d["imageUri"]
json.dump(td, open(out, "w"))
PY

NEW_TD=$(aws ecs register-task-definition --cli-input-json "file://$WORK/new.json" \
  --query 'taskDefinition.taskDefinitionArn' --output text) || exit 1
echo "5. registered          : $NEW_TD"

aws ecs update-service --cluster "$CLUSTER" --service "$SERVICE" --task-definition "$NEW_TD" \
  --query 'service.taskDefinition' --output text >/dev/null || exit 1
echo "6. service now on      : $(aws ecs describe-services --cluster "$CLUSTER" --services "$SERVICE" \
  --query 'services[0].taskDefinition' --output text)"
