# Lab 10: Exercises

### Exercise 1 - Extend the security header set
![alt text](<../../screenshots/Lab 10 screeshots/32.png>)

*Figure 1: Content-Security-Policy added to SECURITY_HEADERS, new code deployed and version 2 published.*

![alt text](<../../screenshots/Lab 10 screeshots/33.png>)

*Figure 2: $LATEST returns 5 security headers, while version 1 still returns the original 4.*

![alt text](<../../screenshots/Lab 10 screeshots/34.png>)

*Figure 3: The distribution config now names usms-edge-origin-response:2, and verify is still PASS=51 FAIL=0.*

I added `Content-Security-Policy: default-src 'self'` to the origin-response function by adding one line to the `SECURITY_HEADERS` object, not a second block of code. Because the headers are stored as data, adding one is a data change and the loop handles it. I uploaded the new code with `update-function-code` and published it as version 2.

Invoking `$LATEST` returned five security headers. Invoking with `--qualifier 1` still returned the original four. This shows that a published version is frozen: changing the code made a new version and did not touch the old one. That is also how a rollback works, by pointing back at version 1. I then changed `templates/lab-10-distribution-config.json` to name `usms-edge-origin-response:2`, and it is still valid JSON with a version-qualified ARN.

### Exercise 2 - A dedicated edge execution role
![alt text](<../../screenshots/Lab 10 screeshots/35.png>)

*Figure 4: usms-edge-exec-role trusts lambda + edgelambda and has only USMSEdgeBasic attached.*

![alt text](<../../screenshots/Lab 10 screeshots/36.png>)

*Figure 5: $LATEST and the new versions use usms-edge-exec-role, while version 1 still reports usms-lambda-exec-role.*

![alt text](<../../screenshots/Lab 10 screeshots/37.png>)

*Figure 6: The notifier still uses usms-lambda-exec-role with USMSLambdaBasic, and verify is still PASS=51 FAIL=0.*

The edge functions never touch the bucket, but `usms-lambda-exec-role` gives them `s3:GetObject`. So I made `usms-edge-exec-role` with a new policy, `USMSEdgeBasic` (`policies/usms-edge-basic-policy.json`), that only allows writing logs. I reused `policies/trust-lambda-edge.json` without changes, so the role trusts both `lambda.amazonaws.com` and `edgelambda.amazonaws.com`.

The log permission is scoped to `/aws/lambda/usms-edge-*`, not `*`. I also allowed `/aws/lambda/us-east-1.usms-edge-*` in any region. On real AWS a Lambda@Edge function writes its logs in the region closest to the viewer, under a name that starts with `us-east-1.`. A policy locked to us-east-1 would silently lose those logs. I did not change or detach anything on the old role, because the notifier still uses it.

I pointed both edge functions at the new role and published new versions: the viewer function's version 2 and the origin-response function's version 3. **What happened to version 1's role:** nothing. Version 1 still reports `usms-lambda-exec-role`. The role is part of a version's configuration, and a version is frozen when it is published, so the role is frozen with it. Only `$LATEST` and versions published afterwards use the new role. Rolling back to version 1 would also bring back the old role and its S3 permission. So after changing a role, the old versions should be retired, or the rollback would undo the security fix.

### Exercise 3 - An edge-readiness report
![alt text](<../../screenshots/Lab 10 screeshots/38.png>)

*Figure 7: usms-edge-report.sh lists all three usms- functions as JSON. Both edge functions are eligible, and the notifier is not.*

![alt text](<../../screenshots/Lab 10 screeshots/39.png>)

*Figure 8: Run from the home folder the output is still valid JSON, followed by a one-line summary per function.*

I wrote `scripts/utilities/usms-edge-report.sh`. It finds every function starting with `usms-` from `list-functions` (no hard-coded list), then reads each one's versions and aliases. It builds the JSON in Python, not by joining strings in bash. Only the JSON goes to stdout and all progress messages go to stderr, so the output can be piped straight into `python3 -m json.tool`. It finds the repo root from `${BASH_SOURCE[0]}`, so it gave the same result when run from my home folder. Missing `Environment` or `VpcConfig` keys are read with `.get()` and a default, so it does not fail under `set -u`.

A function is edge-eligible only if it uses Node.js or Python, has no environment variables, has no VPC, has at least one published version, and stays within the memory and timeout caps (128 MB and 5 s if the name contains "viewer", otherwise 10240 MB and 30 s). I added a `not_eligible_because` list so the report says *why*.

Both edge functions came out `edge_eligible: true`. The notifier came out `false`. The PDF expected two independent reasons, but under the exercise's own rules only one applies: **it has environment variables**. It uses Python, has no VPC, has published versions, and 256 MB / 30 s is inside the non-viewer caps. I reported the one real reason instead of inventing a second. In practice it also belongs in a region because it is triggered by S3 and invoked through an alias, and the edge refuses aliases. Those reasons are just not part of this check.

### Exercise 4 - Design the transcript delivery policy
This is a design document with no commands. It is in `notes/lab-10-edge-design.md`.

### Exercise 5 - Hand the S3 lab a bucket it can start from
![alt text](<../../screenshots/Lab 10 screeshots/40.png>)

*Figure 9: The Lab 09 bucket-policy draft exists, the three roles carrying USMSStudentDataReadWrite are listed, and get-bucket-policy fails, which is correct.*

![alt text](<../../screenshots/Lab 10 screeshots/41.png>)

*Figure 10: The edge trace is uploaded to transcripts/evidence/lab-10-edge-trace.json, and notifier:live processed that key.*

![alt text](<../../screenshots/Lab 10 screeshots/42.png>)

*Figure 11: lab-10-s3-readiness.txt is generated by a script, the draft validates as PASS with 0 mismatches, and the file is git-ignored.*

The Lab 9 draft `outputs/lab-09-bucket-policy-draft.json` already existed, so I did not need to generate one. `list-entities-for-policy` showed the three roles that carry `USMSStudentDataReadWrite`: `usms-ec2-app-role`, `usms-ecs-task-role` and `usms-eks-node-role`.

I wrote `scripts/utilities/usms-s3-readiness.sh` so the readiness file is made by a re-runnable script, not by hand. It checks every resource ARN in the draft against the real bucket, and every principal against the roles that really exist. It reports mismatches and does not fix them. The first version crashed, because the draft has a `"Principal": "*"` deny statement and a `NotPrincipal` list that includes the account root. I changed it to count `*` as a wildcard and to accept the account root. The result was **PASS - 11 statements, 6 named principals, 1 wildcard principal, 2 resources, 0 mismatches**. I did not apply the draft. `get-bucket-policy` still fails with `NoSuchBucketPolicy`, which is correct, because applying it is the S3 lab's job.

I uploaded the allow trace to `transcripts/evidence/lab-10-edge-trace.json`. The notifier logs show a `USMS_NOTIFY` line for that key with `readable: true`, so S3 delivered the event. I also invoked `notifier:live` directly with that key, and it returned `"processed": 1`.

`outputs/lab-10-s3-readiness.txt` lists the bucket name and ARN, 3 objects under `transcripts/`, the notification (`usms-transcript-upload` → `notifier:live`, prefix `transcripts/`, suffix `.json`), the published versions (viewer 1 2, origin-response 1 2 3, notifier 1 2), CloudFront supported with distribution `E0QQMW2BQB9QVJ`, and the validation result. `git check-ignore -v` confirms it is ignored by the `outputs/*` rule.
