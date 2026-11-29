# Lab 10 - Notes

- **Support path (Step 4):** every probe was SUPPORTED, including CloudFront, so I took **Path A** in Step 15 and created distribution `E0QQMW2BQB9QVJ`.
- **Lambda networking fix:** invokes timed out until I put the Lambda containers on Floci's VPC Docker network (`FLOCI_SERVICES_LAMBDA_DOCKER_NETWORK` in `docker-compose.yml`).
- **Logs:** `--log-type Tail` came back empty on this build, but the log groups exist and `filter-log-events` works.
- **S3 delivery:** this build did deliver S3 events to the notifier (`USMS_NOTIFY` lines for real uploads).

## Your Turn answers

**Step 9 - deny path.** Without the `x-usms-student` header the function returned a response object (`status 403`, `viewer-request-deny`, a JSON body) instead of the request. There is no `uri` key in it, which is how CloudFront (and `usms-edge-simulate.sh`) can tell a "stop here" from a "continue".

**Step 18 - roll forward and back.** I published version 2 and moved `live` to it, then moved it back to 1. Versions `$LATEST`, 1 and 2 stayed the whole time. Moving an alias never deletes a version, which is why a rollback is instant and why the S3 trigger never had to change.

**Step 21 - filter test.** `notes/ignore-me.json` was not delivered because it fails the `prefix=transcripts/` rule. `transcripts/evidence/ignore-me.txt` was not delivered because it fails the `suffix=.json` rule. Both objects are in the bucket, so the uploads worked, and the filter is what stopped them.

## Section 14 - Review Questions

### 1. Should the whole enrolment API move to Lambda@Edge?
The first strong argument against is that the enrolment API's work is talking to the database, and the database is in one region. An edge function runs near the student, so every database call would cross a continent to reach it. The request would get slower, not faster. The second argument is the edge's limits: no environment variables, no VPC (so no private database access), strict memory and timeout caps at viewer triggers, only Node.js and Python, and every deployment takes minutes to replicate, so a rollback also takes minutes. The colleague would be right for small parts of the API that do not need the database and give the same answer to everyone, such as redirects, header checks or refusing bad requests early. Those can be answered at the edge, and the rest should stay regional.

### 2. CloudFront Functions vs Lambda@Edge
CloudFront Functions use a small JavaScript runtime (`cloudfront-js-2.0`), run only at the two viewer triggers (viewer-request and viewer-response), start in under a millisecond, cannot make network calls or read the request body, and cost much less per request. Lambda@Edge runs Node.js or Python at all four triggers, can run for seconds, can make network calls and read the body, and costs more per request plus compute time.

To add `/index.html` to a URI I would use a **CloudFront Function**, because it is a tiny string change on every request. To check a JWT signature I would use a **CloudFront Function** if the token is HMAC-signed and the key is in KeyValueStore. If it is RSA-signed, or the check needs a library, I would use **Lambda@Edge** at viewer-request. To fetch a per-user redirect from DynamoDB I would use **Lambda@Edge**, because only it can make a network call. Since that call goes to one region, it should be at origin-request or cached, not on every viewer request.

### 3. origin-response vs viewer-response for the headers
Origin-response runs after the origin replies but before CloudFront caches the object, so the headers are stored in the cache with the object. The function runs once per cache miss, and every later cache hit gets the headers for free. Viewer-response runs on every response to every viewer, including cache hits, so it costs far more invocations for the same output. A requirement that would force viewer-response is a header that must be different for each viewer, for example a per-request `Content-Security-Policy` nonce, or a header that depends on the viewer's country or session. A value like that must not be cached and shared, so it has to be added after the cache.

### 4. Is the execution role or the resource policy redundant?
No, because they control two different calls made by two different callers. The resource policy controls the call **into** the function: S3 calls `lambda:InvokeFunction`, and the resource policy says S3 (from this bucket and account) is allowed to. The execution role controls the calls the function makes **out**: the notifier's code calls `s3:HeadObject`/`GetObject` and writes logs, and the role says it may. If I delete the resource policy, S3 can no longer invoke the function. On real AWS the notification would fail silently, with no error and no log, because the function never ran. If I delete the execution role's permissions, the function still gets invoked, but its `head_object` call is denied (`readable: false`) and it cannot write logs. Floci checks neither, so both are only proved by reading them.

### 5. What do --source-arn and --source-account prevent?
Without them, the policy says "S3 may invoke this function", and that means any S3 bucket, in any account. An attacker could create their own bucket, point its notification at my function's ARN, and S3 would invoke my function for them. This is the confused deputy: S3 is a trusted service being used on someone else's behalf. My function would run on their events, cost me money, and could be fed data I never meant to process. `--source-arn` limits it to `usms-student-data`, and `--source-account` limits it to my account (which also matters because bucket names can be deleted and re-created by someone else). The same mechanism in Lab 09 was adding `aws:SourceArn` and `aws:SourceAccount` conditions to the service trust policies of the ECS and Lambda roles. They are the same idea because in both cases a service principal is trusted, and the conditions narrow that trust to one specific resource in one specific account.

### 6. Where is the env-vars mistake actually caught?
`update-function-configuration` succeeded because environment variables are a legal Lambda feature, and Lambda does not know the function will be used at the edge. The rule belongs to CloudFront, so it is only checked when the function version is associated with a distribution (`create-distribution` or `update-distribution`), in a different API call, about a different resource, and possibly much later. Floci does not check it at all. So I cannot trust a successful command to mean the configuration is valid at the edge. I have to check the edge rules myself before associating, by reading the configuration, which is what `edge_eligibility`, `usms-edge-report.sh` and `verify-lab-10.sh` do. This is the same lesson as "a command appearing to succeed is not evidence it did what you meant": the exit code only tells you the API accepted the request, not that the result is correct.
