#!/usr/bin/env bash
# usms-s3-readiness.sh - Lab 10 Exercise 5.
# Validates Lab 09's bucket-policy draft against what really exists (without
# applying it) and writes outputs/lab-10-s3-readiness.txt for the S3 lab.
# Re-runnable and read-only apart from the files it writes in outputs/.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"
# shellcheck disable=SC1091
source "$REPO_ROOT/configs/course.env"
# shellcheck disable=SC1091
source "$REPO_ROOT/configs/lab-10.env" 2>/dev/null || true

BUCKET="${USMS_BUCKET_NAME:-usms-student-data}"
DRAFT=outputs/lab-09-bucket-policy-draft.json
OUT=outputs/lab-10-s3-readiness.txt

# --- 1. locate the draft, or generate an equivalent -------------------------
if [ -f "$DRAFT" ]; then
  DRAFT_SOURCE="found (from Lab 09)"
else
  DRAFT_SOURCE="generated here (Lab 09 draft was missing)"
  POLICY_ARN=$(aws iam list-policies --scope Local \
    --query "Policies[?PolicyName=='USMSStudentDataReadWrite'].Arn | [0]" --output text)
  aws iam list-entities-for-policy --policy-arn "$POLICY_ARN" \
    --query 'PolicyRoles[].RoleName' --output text \
    | python3 -c "
import json, sys
roles = sys.stdin.read().split()
print(json.dumps({
  'Version': '2012-10-17',
  'Id': 'usms-transcripts-bucket-policy-DRAFT',
  'Statement': [{
    'Sid': 'ReadWriteRolesGetObject',
    'Effect': 'Allow',
    'Principal': {'AWS': ['arn:aws:iam::000000000000:role/' + r for r in roles]},
    'Action': 's3:GetObject',
    'Resource': 'arn:aws:s3:::$BUCKET/*'}]}, indent=2))
" > "$DRAFT"
fi

# --- 2. validate: bucket ARNs match, principals are existing roles -----------
EXISTING_ROLES=$(aws iam list-roles --query 'Roles[].Arn' --output text)
VALIDATION=$(python3 - "$DRAFT" "$BUCKET" "$EXISTING_ROLES" << 'PY'
import json, sys
draft, bucket, roles = sys.argv[1], sys.argv[2], set(sys.argv[3].split())
doc = json.load(open(draft))
def as_list(x):
    return [x] if isinstance(x, str) else list(x or [])

problems, principals, resources, wildcards = [], set(), set(), 0
for st in doc.get("Statement", []):
    # Principal and NotPrincipal may be "*" (a string) or {"AWS": str|list}.
    for field in ("Principal", "NotPrincipal"):
        p = st.get(field)
        if p is None:
            continue
        if p == "*" or (isinstance(p, dict) and p.get("AWS") == "*"):
            wildcards += 1          # "everyone" - used by Deny statements, nothing to resolve
            continue
        principals.update(as_list(p.get("AWS")) if isinstance(p, dict) else as_list(p))
    resources.update(as_list(st.get("Resource")))
for r in sorted(resources):
    if r.split("/")[0] != "arn:aws:s3:::" + bucket:
        problems.append("resource %s does not match bucket %s" % (r, bucket))
for p in sorted(principals):
    if p.endswith(":root"):
        continue                    # the account itself, not a role
    if p not in roles:
        problems.append("principal %s is not an existing role" % p)
summary = ("%d statements, %d named principals, %d wildcard principal(s), %d resources"
           % (len(doc.get("Statement", [])), len(principals), wildcards, len(resources)))
print("PASS - " + summary + ", 0 mismatches" if not problems
      else "FAIL - " + summary + " - " + "; ".join(problems))
PY
)

# --- 3. confirm the draft is NOT applied -------------------------------------
if aws s3api get-bucket-policy --bucket "$BUCKET" >/dev/null 2>&1; then
  APPLIED="a bucket policy IS applied - unexpected, the S3 lab owns that step"
else
  APPLIED="no bucket policy - correct, the S3 lab applies it"
fi

# --- 5. write the readiness file ---------------------------------------------
{
  echo "Lab 10 -> S3 configuration lab: readiness of $BUCKET"
  echo "Generated $(date -u +%Y-%m-%dT%H:%M:%SZ) by scripts/utilities/usms-s3-readiness.sh"
  echo
  echo "== Bucket =="
  echo "name                 : $BUCKET"
  echo "arn                  : arn:aws:s3:::$BUCKET"
  echo "objects transcripts/ : $(aws s3api list-objects-v2 --bucket "$BUCKET" --prefix transcripts/ --query 'length(Contents)' --output text)"
  echo "bucket policy        : $APPLIED"
  echo
  echo "== Notification =="
  aws s3api get-bucket-notification-configuration --bucket "$BUCKET" --output json | python3 -c "
import json, sys
for c in json.load(sys.stdin).get('LambdaFunctionConfigurations', []):
    rules = {r['Name'].lower(): r['Value'] for r in c['Filter']['Key']['FilterRules']}
    print('id                   :', c['Id'])
    print('target               :', c['LambdaFunctionArn'])
    print('events               :', ', '.join(c['Events']))
    print('filter               : prefix=%s suffix=%s' % (rules.get('prefix'), rules.get('suffix')))
"
  echo
  echo "== Functions and published versions =="
  for fn in usms-edge-viewer-request usms-edge-origin-response usms-transcript-notifier; do
    printf '%-27s: %s\n' "$fn" "$(aws lambda list-versions-by-function --function-name "$fn" \
      --query "Versions[?Version!='\$LATEST'].Version" --output text | tr '\t' ' ')"
  done
  echo
  echo "== CloudFront =="
  echo "supported on this build: $(aws cloudfront list-distributions >/dev/null 2>&1 && echo yes || echo no)"
  echo "distribution           : ${USMS_CLOUDFRONT_DIST_ID:-not-created}"
  echo
  echo "== Lab 09 bucket-policy draft (validated, NOT applied) =="
  echo "draft                : $DRAFT ($DRAFT_SOURCE)"
  echo "validation           : $VALIDATION"
} > "$OUT"

cat "$OUT"
