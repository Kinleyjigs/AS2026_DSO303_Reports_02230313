# Lab 10: Edge Functions with AWS Lambda

## 1. Objectives
- Create `usms-student-data`, the bucket that Lab 1's `USMSStudentDataReadWrite` policy has named since the first day, and use it as the CloudFront origin.
- Build two Lambda@Edge functions (viewer-request and origin-response), invoke them with real CloudFront events, publish versions, and check them against the edge restrictions.
- Associate both with a CloudFront distribution and prove they work together with `usms-edge-simulate.sh`.
- Build a regional S3-triggered notifier with an alias and a scoped resource policy, and prove it ran.
- Prove everything survives a restart and save the identifiers to `configs/lab-10.env`.

## 2. Prerequisites
- Labs 1 to 9 complete, with their `configs/lab-NN.env` files present.
- Floci running under Docker Compose with `FLOCI_STORAGE_MODE=hybrid`.
- `python3` on the path (JSON checks and building .zip files) and the AWS CLI v2 pointed at Floci.

### Fix needed before the lab worked
My first invoke of the viewer function timed out after 5 seconds (`Task timed out after 5 seconds`). The reason was networking. Since Lab 2, Floci is also attached to the VPC Docker network (`10.0.0.2`), and it was handing that address to the Lambda containers as the runtime API. The Lambda containers only joined `floci-course_default`, so they could never reach it. I added `FLOCI_SERVICES_LAMBDA_DOCKER_NETWORK` in `docker-compose.yml` so Lambda containers join the VPC network too, then restarted Floci. After that every invoke worked.

## 7. Step-by-Step Implementation

### Step 1 - Start the environment
![alt text](<../../screenshots/Lab 10 screeshots/1.png>)

*Figure 1: Floci is up, created by Compose, in hybrid (durable) storage mode with a real host directory.*

I started Floci with `floci-up.sh` and ran the storage check. Every block reported ok, so the work in this lab will survive a restart.

### Step 2 - Load every lab env file and confirm identity
![alt text](<../../screenshots/Lab 10 screeshots/2.png>)

*Figure 2: Account 000000000000 (Floci, not real AWS), bucket name, Lambda role and account id all set.*

I sourced `course.env` and the env files from Labs 1 to 9, then ran `whoami.sh`. On my setup `USMS_ROLE_LAMBDA` holds the full role ARN instead of just the name, so later commands used the name `usms-lambda-exec-role` directly.

### Steps 3 and 4 - Create the directories and probe Floci
![alt text](<../../screenshots/Lab 10 screeshots/3.png>)

*Figure 3: Support probe. Lambda, layers, S3, logs, CloudFront and IAM are all SUPPORTED.*

I created one folder per function under `labs/lab-10-lambda-edge/`. The probe showed that this Floci build supports CloudFront, so I took **Path A** in Step 15 and created a real distribution record.

### Step 5 - Create the origin bucket
![alt text](<../../screenshots/Lab 10 screeshots/4.png>)

*Figure 4: head-bucket exits 0, the bucket has three tags, and USMSStudentDataReadWrite names this bucket.*

`usms-student-data` now exists. The IAM policy from Lab 1 always named this ARN, and now it points at a real resource. Floci does not evaluate IAM, so this changed IAM's data, not what Floci enforces.

### Step 6 - Add the edge principal to the execution role
![alt text](<../../screenshots/Lab 10 screeshots/5.png>)

*Figure 5: Before: usms-lambda-exec-role trusts only lambda.amazonaws.com and has USMSLambdaBasic attached.*

![alt text](<../../screenshots/Lab 10 screeshots/6.png>)

*Figure 6: After: the trust policy has 2 principals, including edgelambda.amazonaws.com.*

CloudFront copies Lambda@Edge functions to edge locations using a second principal, `edgelambda.amazonaws.com`. I wrote `policies/trust-lambda-edge.json` with both principals. `update-assume-role-policy` replaces the whole document, so both principals had to be listed. Naming only `edgelambda` would have removed `lambda` and broken the role.

### Steps 7 and 8 - Write and create the viewer-request function
![alt text](<../../screenshots/Lab 10 screeshots/7.png>)

*Figure 7: usms-edge-viewer-request created: nodejs20.x, index.handler, 128 MB, 5 s, State Active, Version $LATEST.*

The handler lowercases the URI (one cache entry per object) and returns a 403 response itself when the `x-usms-student` header is missing. I wrote it with a quoted heredoc (`<< 'EOF'`) so `${studentId.toLowerCase()}` stayed in the file. I zipped it from inside its own folder so `index.mjs` sits at the root of the archive. Memory and timeout are set to the viewer-trigger caps (128 MB, 5 s).

### Step 9 - Invoke with a real CloudFront event
![alt text](<../../screenshots/Lab 10 screeshots/8.png>)

*Figure 8: Allow path: Status 200, URI lowercased, x-usms-edge stamped with student=stu-00417.*

![alt text](<../../screenshots/Lab 10 screeshots/9.png>)

*Figure 9: Deny path: the function returns a 403 response object, so the origin is never reached.*

With the header present, the function returned the request with the URI in lower case and a new `x-usms-edge` header. Without the header, it returned a response object instead (`status 403`, `viewer-request-deny`) with no `uri` key. Status 200 on the invoke only means Lambda ran the code. The 403 is the function's decision, not an error.

### Step 10 - Read the logs
![alt text](<../../screenshots/Lab 10 screeshots/10.png>)

*Figure 10: The log group /aws/lambda/usms-edge-viewer-request exists. The Tail output came back empty because of a Floci limitation.*

`--log-type Tail` returned an empty or garbled `LogResult` on this build, but the durable log group exists. I recorded this in `outputs/lab-10-support-probe.txt`. Step 9's returned payloads are the evidence that the function ran.

### Step 11 - Publish a version
![alt text](<../../screenshots/Lab 10 screeshots/11.png>)

*Figure 11: Version 1 published. The qualified ARN ends in :1, and the table shows $LATEST and 1.*

`$LATEST` can change, so CloudFront only accepts a numbered version. The `grep -qE ':[0-9]+$'` check confirmed the ARN is version-qualified. Floci would accept an unqualified ARN without complaint, so this check replaces the rule real AWS enforces.

### Steps 12 and 13 - The origin-response function
![alt text](<../../screenshots/Lab 10 screeshots/12.png>)

*Figure 12: usms-edge-origin-response created: nodejs20.x, 128 MB, 5 s, State Active.*

![alt text](<../../screenshots/Lab 10 screeshots/13.png>)

*Figure 13: Origin-response adds 4 security headers plus cache-control, the chain header reads viewer-request-allow;student=stu-00417;origin-response, and version 1 is published.*

This function adds `Strict-Transport-Security`, `X-Content-Type-Options`, `X-Frame-Options` and `Referrer-Policy`, plus a cache policy for transcripts. It runs at origin-response, after the origin replies and before caching, so the headers are stored with the object and the function runs once per cache miss instead of on every request. The `x-usms-edge-chain` header carries the first function's stamp, which is the first proof that the two functions work together. The origin's own headers (`content-type`, `etag`, `server`) were kept.

### Step 14 - Check the Lambda@Edge restrictions
![alt text](<../../screenshots/Lab 10 screeshots/14.png>)

*Figure 14: Deliberate mistake: environment variables added to the viewer function. Lambda accepts it.*

![alt text](<../../screenshots/Lab 10 screeshots/15.png>)

*Figure 15: Eligibility check: both functions pass all six checks, with 0 NO lines.*

Adding environment variables succeeded, even on real AWS, because they are a legal Lambda feature. CloudFront would reject them later, when the function is associated, in a different API call. I removed them with `--environment 'Variables={}'` and ran `edge_eligibility` on both functions. Both had no env vars, 128 MB, 5 s, a Node.js runtime, no VPC and a published version.

### Step 15 - Create the CloudFront distribution (Path A)
![alt text](<../../screenshots/Lab 10 screeshots/16.png>)

*Figure 16: Distribution usms-transcript-cdn created: viewer-request → usms-edge-viewer-request:1, origin-response → usms-edge-origin-response:1.*

The distribution is `E0QQMW2BQB9QVJ` (`e0qqmw2bqb9qvj.cloudfront.net`). The cache key is the URI plus the one header `x-usms-student`, with no cookies and no query string. I used an unquoted heredoc here so the two version ARNs and the timestamp were filled in. Floci only stores this as a record. There is no edge location, cache or request path.

### Step 16 - Run the edge chain without CloudFront
![alt text](<../../screenshots/Lab 10 screeshots/17.png>)

*Figure 17: Allow run: viewer-request → origin → origin-response returns 200 with 5 added headers and the chain marker.*

![alt text](<../../screenshots/Lab 10 screeshots/18.png>)

*Figure 18: Deny run: the chain stops at viewer-request with a 403, so the origin is never contacted.*

`scripts/utilities/usms-edge-simulate.sh` invokes the two functions in CloudFront's order, with a simulated bucket reply in the middle. The allow run ended with `x-usms-edge-chain: viewer-request-allow;student=stu-00417;origin-response`, which only real composition can produce. The deny run had a chain of one. I then re-ran the allow case so `outputs/lab-10-edge-trace.json` holds the full chain.

### Steps 17 and 18 - The regional notifier and its alias
![alt text](<../../screenshots/Lab 10 screeshots/19.png>)

*Figure 19: usms-transcript-notifier (python3.12, 256 MB, 30 s) with environment variables, version 1 and alias live → 1.*

![alt text](<../../screenshots/Lab 10 screeshots/20.png>)

*Figure 20: Alias roll-forward and rollback: live → 2, then live → 1, with versions $LATEST, 1 and 2 still present.*

The notifier reacts after an upload, and nobody is waiting for it, so it is regional, not an edge function. It is allowed environment variables, which was the mistake on the edge function in Step 14. The alias `live` is a movable pointer. Moving it to version 2 and back took one command each and deleted nothing. That is why S3 targets the alias, and also why the edge refuses aliases.

### Step 19 - Let S3 invoke the function
![alt text](<../../screenshots/Lab 10 screeshots/21.png>)

*Figure 21: Resource policy on usms-transcript-notifier:live: only s3.amazonaws.com, scoped by SourceArn usms-student-data and SourceAccount 000000000000.*

The execution role says what the function can do. This resource policy says who can call it. `--source-arn` and `--source-account` stop any other bucket in any account from triggering the function (the confused deputy). Floci stores this policy but never checks it.

### Step 20 - Wire the bucket notification
![alt text](<../../screenshots/Lab 10 screeshots/22.png>)

*Figure 22: Notification usms-transcript-upload (s3:ObjectCreated:*, transcripts/*.json → notifier:live) and the first object uploaded.*

The notification targets the `:live` alias and is filtered to the `transcripts/` prefix and `.json` suffix. The first object uploaded was Lab 8's `lab-08-scaling-evidence.json`, stored as `transcripts/evidence/lab-08-scaling-evidence.json`.

### Step 21 - Prove the notifier ran
![alt text](<../../screenshots/Lab 10 screeshots/23.png>)

*Figure 23: Direct invoke of notifier:live with a synthetic S3 event returns "processed": 1.*

![alt text](<../../screenshots/Lab 10 screeshots/24.png>)

*Figure 24: Filter test: notes/ignore-me.json and transcripts/evidence/ignore-me.txt are in the bucket, and the logs show a USMS_NOTIFY line for the real upload but none for either ignore-me object.*

When I first checked, the log group was missing, so I used the fallback (Figure 23). The handler worked on a hand-made S3 event, and `read_error: ClientError` was expected because the synthetic key does not exist. Later the logs showed a `USMS_NOTIFY` line for `lab-08-scaling-evidence.json` with `readable: true`. That means this build **did deliver** the real S3 event, and the function could read the object back. Neither ignore-me upload produced a line. `notes/ignore-me.json` failed the `prefix=transcripts/` rule, and `transcripts/evidence/ignore-me.txt` failed the `suffix=.json` rule.

### Step 22 - Restart Floci and read everything back
![alt text](<../../screenshots/Lab 10 screeshots/25.png>)

*Figure 25: The inventories before and after floci-down/floci-up are IDENTICAL.*

![alt text](<../../screenshots/Lab 10 screeshots/26.png>)

*Figure 26: After the restart, the edge chain still runs and still composes.*

All three functions, version 1, the alias `live → 1`, the objects and the notification survived. Running the simulation again proved the code survived too, not just the names.

### Step 23 - Write configs/lab-10.env
![alt text](<../../screenshots/Lab 10 screeshots/27.png>)

*Figure 27: configs/lab-10.env has 25 exports, all values populated, and it sources cleanly.*

I used an unquoted heredoc so every `$(...)` ran and the file stores real values. I looked up the version ARNs and the role ARN directly instead of using shell variables, so the file is correct even from a new terminal. CloudFront is `yes` with a real distribution id.

### Step 24 - Git check and commit
![alt text](<../../screenshots/Lab 10 screeshots/30.png>)

*Figure 28: Only source, templates, scripts and configs are untracked. outputs/ is ignored by the `outputs/*` rule.*

![alt text](<../../screenshots/Lab 10 screeshots/31.png>)

*Figure 29: The Lab 10 commit contains no outputs/ path and no .zip.*

The `.zip` archives and every output file stay in the git-ignored `outputs/` folder. I listed the paths to commit by name instead of using `git add -A`.

## 8. Verification
![alt text](<../../screenshots/Lab 10 screeshots/28.png>)

*Figure 30: verify-lab-10.sh reports PASS=51 FAIL=0.*

![alt text](<../../screenshots/Lab 10 screeshots/29.png>)

*Figure 31: lab-10-cleanup.sh is written and passes `bash -n`, but has not been run.*

`scripts/utilities/verify-lab-10.sh` runs 51 read-only checks on the environment, bucket, role, the three functions, the notification, the distribution config, and the source and git hygiene. I changed two things from the PDF version:
- `USMS_ROLE_LAMBDA` holds an ARN on my setup, so the script strips it to the role name (`${ROLE_NAME##*/}`). Without this, four role checks failed.
- The "no secret is tracked" check ignores `outputs/.gitkeep`, the same fix as Labs 8 and 9.

`scripts/cleanup/lab-10-cleanup.sh` deletes the notification, distribution, resource policy, alias, functions and the bucket, in that order. It asks you to type `DELETE USMS EDGE FUNCTIONS` first. I did not run it, because the S3 configuration lab and later labs need the bucket.

## Floci vs Real AWS (what I saw)
| Feature | Real AWS | On Floci | Status |
| --- | --- | --- | --- |
| create / update / publish / invoke | Full lifecycle | Works, runs in a container | Observed |
| Versions and aliases | Immutable versions, movable aliases | Both work, `--qualifier` works | Observed |
| `--log-type Tail` | Always returns the log | Empty or garbled `LogResult` | Floci limitation |
| S3 → Lambda notification | Delivered in seconds | Delivered (USMS_NOTIFY lines in the logs) | Observed |
| Resource policy, execution role | Checked on every call | Stored, never checked | Proved by reading |
| CloudFront distribution | Real edge network | Record only, status Deployed | Recorded only |
| Association validation (qualified ARN, no env vars, caps) | Rejected on update | Not validated | Checked by script |
| Lambda@Edge on a request path | Replicated, runs at the edge | Never executed | Simulated with a script |
| Lambda networking | n/a | Needed the Lambda Docker network fix | Floci setup issue |

**What I observed:** functions created and invoked, the CloudFront event shape, requests changed and refused, responses changed, the two functions composing, versions, aliases, the resource policy, the bucket and notification, S3 event delivery, and persistence. **What I only recorded:** the two-principal trust rule, the distribution configuration, the qualified-ARN rule, the no-environment-variables rule and the memory and timeout caps. Latency, caching and cost were not available at all, so I do not claim them as tested.

## Analysis
I learned that the trigger point decides almost everything about an edge function: what it can return, how much memory and time it gets, and how often it runs. Viewer-request runs on every request before the cache, so it is the right place for a cheap check that can refuse a request without touching the origin. Origin-response runs once per cache miss, so it is the cheap place to add headers that everyone then gets from the cache. I also learned the difference between a regional function and an edge function: the notifier is not on anyone's request path, so it belongs in one region with its environment variables and alias. The biggest lesson was that many edge rules are only checked by CloudFront later, in a different call. Floci checks none of them, so I had to check them myself by reading the configuration, and I put those checks in scripts.
