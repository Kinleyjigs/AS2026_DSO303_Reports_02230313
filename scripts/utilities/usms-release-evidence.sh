#!/usr/bin/env bash
# usms-release-evidence.sh - Lab 12 Exercise 5.
# Writes outputs/lab-12-release-evidence.md: release r7 traced from the source
# archive to the running service. Every value comes from a command, and the
# command is printed next to its output.
#
# Usage: usms-release-evidence.sh [execution-id] [section-title]
#   execution-id defaults to the one recorded in outputs/lab-12-deploy-evidence.txt
#   a second run APPENDS a new section, so a "before" and "after" can be compared.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"
# shellcheck disable=SC1091
source "$REPO_ROOT/configs/course.env"

OUT=outputs/lab-12-release-evidence.md
EXEC_ID="${1:-$(sed -n 's/^execution *: *//p' outputs/lab-12-deploy-evidence.txt 2>/dev/null)}"
TITLE="${2:-Evidence chain for release r7}"
PIPE=usms-enrolment-pipeline

[ -n "$EXEC_ID" ] || { echo "no execution id given and none recorded" >&2; exit 1; }

# run "<label>" "<command>" : prints the command and its output as markdown
run() {
  printf '\n### %s\n\n```bash\n%s\n```\n\n```text\n' "$1" "$2"
  eval "$2" 2>&1
  printf '```\n'
}

[ -f "$OUT" ] || printf '# Lab 12 - Release evidence (Exercise 5)\n' > "$OUT"
{
  printf '\n## %s\n\nGenerated %s by scripts/utilities/usms-release-evidence.sh\n' \
    "$TITLE" "$(date -u +%Y-%m-%dT%H:%M:%SZ)"

  run "1. Source archive version the execution consumed" \
"aws codepipeline get-pipeline-execution --pipeline-name $PIPE --pipeline-execution-id $EXEC_ID \\
  --query 'pipelineExecution.{Status:status,SourceVersion:artifactRevisions[0].revisionId}' --output table"

  run "1b. That version exists in the versioned bucket" \
"SRC_VER=\$(aws codepipeline get-pipeline-execution --pipeline-name $PIPE --pipeline-execution-id $EXEC_ID \\
  --query 'pipelineExecution.artifactRevisions[0].revisionId' --output text)
aws s3api list-object-versions --bucket usms-pipeline-artifacts --prefix source/usms-enrolment-src.zip \\
  --query \"Versions[?VersionId=='\$SRC_VER'].{Version:VersionId,Modified:LastModified,Size:Size}\" --output table"

  run "2. Pipeline execution ID" "echo $EXEC_ID"

  run "3. Build ID the execution ran (pipeline action history)" \
"aws codepipeline list-action-executions --pipeline-name $PIPE \\
  --filter pipelineExecutionId=$EXEC_ID \\
  --query 'actionExecutionDetails[].{Stage:stageName,Action:actionName,Status:status,External:output.executionResult.externalExecutionId}' \\
  --output table"

  run "3b. That build's artifact names the release and image" \
"BUILD=\$(aws codepipeline list-action-executions --pipeline-name $PIPE --filter pipelineExecutionId=$EXEC_ID \\
  --query \"actionExecutionDetails[?stageName=='Build'].output.executionResult.externalExecutionId | [0]\" --output text)
echo \"build: \$BUILD\"
aws s3api get-object --bucket usms-pipeline-artifacts --key \"usms-enrolment-build-\${BUILD##*:}.zip\" /tmp/usms-evidence.zip >/dev/null
python3 -c \"import zipfile,sys; z=zipfile.ZipFile('/tmp/usms-evidence.zip'); print(z.read('build-metadata.json').decode()); print(z.read('imagedefinitions.json').decode())\"
rm -f /tmp/usms-evidence.zip"

  run "4. Image digest the tag r7 resolves to NOW" \
"aws ecr describe-images --repository-name usms-enrolment --image-ids imageTag=r7 \\
  --query 'imageDetails[0].{Tag:imageTags[0],Digest:imageDigest,Pushed:imagePushedAt}' --output table"

  run "4b. Digest ledger (every digest ever recorded for a tag)" "cat outputs/lab-12-image-digest.txt"

  run "5. Task definition revision that names r7" \
"aws ecs describe-task-definition --task-definition usms-enrolment:5 \\
  --query 'taskDefinition.{Arn:taskDefinitionArn,Image:containerDefinitions[0].image}' --output table"

  run "6. The service's current task definition" \
"aws ecs describe-services --cluster usms-ecs-cluster --services usms-enrolment-svc \\
  --query 'services[0].{TaskDef:taskDefinition,Running:runningCount,Desired:desiredCount}' --output table"
} >> "$OUT"

echo "appended '$TITLE' to $OUT"
