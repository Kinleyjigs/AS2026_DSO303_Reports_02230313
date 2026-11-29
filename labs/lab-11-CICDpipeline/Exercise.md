# Lab 11: Exercises

### Exercise 1 - A second build project for the results service
![alt text](<../../screenshots/Lab 11 screenshots/28.png>)

*Figure 1: The results source is packed with `buildspec.yml` at the zip root, uploaded to `source/usms-results-src.zip`, and `usms-results-build` is created with an S3 source using `usms-codebuild-role`.*

![alt text](<../../screenshots/Lab 11 screenshots/29.png>)

*Figure 2: `usms-results-build` SUCCEEDED. Its `build-metadata.json` (service "results", release results-r1) is different from the enrolment artifact (service "enrolment", release r4).*

I made a small results service in `labs/lab-11-cicd/app-results/` with its own `VERSION` (`results-r1`), one HTML page and a `buildspec.yml`. The project template `templates/lab-11-results-build-project.json` is a copy of the Step 10 template, with only the name, source location, artifact name and description changed. It reuses `usms-codebuild-role`, so no new role was made. The standalone build succeeded and its artifact is clearly the results service's.

**Does `USMSCodeBuildBase` already allow this?** Mostly yes. It allows `s3:GetObject` and `s3:PutObject` on every object in `usms-pipeline-artifacts/*`, so the new source and artifact keys are covered. The one gap is the logs: the policy only names the `/aws/codebuild/usms-enrolment-build` log group. On real AWS the results build could not write its logs until `/aws/codebuild/usms-results-build` is added. Floci does not enforce IAM, so here the build still worked.

### Exercise 2 - A finally block and a build report
![alt text](<../../screenshots/Lab 11 screenshots/30.png>)

*Figure 3: `post_build` now has a `finally` block next to `commands`, which writes `dist/build-summary.txt`.*

![alt text](<../../screenshots/Lab 11 screenshots/31.png>)

*Figure 4: Local run with a broken test: one smoke test fails, the `finally` block still runs and writes `tests_exit=1`, and the build still fails with exit 1.*

![alt text](<../../screenshots/Lab 11 screenshots/32.png>)

*Figure 5: The same broken source in Floci's CodeBuild: the build FAILED in POST_BUILD and the artifact was uploaded, but it has no `build-summary.txt`.*

The `post_build` commands now save the smoke tests' exit code to `/tmp/usms-test-exit-status` instead of stopping straight away, and then fail the phase if it was not 0. The `finally` block reads that code and writes one line, `release=… tests_exit=… at=…`, to `dist/build-summary.txt`. I kept the exit-status file outside the source folder so it can never be packed into the next source zip.

**How I tested it, and what I can claim.** The PDF's local runner did not support `finally`, so I changed it. When a phase has a `finally` block, the runner runs the commands in a child `bash -e`, runs `finally` whatever happened, and then fails the phase if the commands failed. I used a child shell because bash switches off `set -e` inside `{ …; } || …`, which would hide the failure. Locally, with `healthz.html` broken, the summary said `tests_exit=1` and the build still failed. That proves `finally` runs but does not rescue the build. In Floci's CodeBuild, the build failed in POST_BUILD and the artifact was still uploaded, but without the summary, because Floci 2.4.0's buildspec parser only reads `commands` and ignores `finally`. So my claim is: **proven locally; recorded, not observed, in CodeBuild.** On real AWS the same buildspec would include the summary. I restored `healthz.html` and re-uploaded the good source afterwards.

### Exercise 3 - Make the configuration check robust
![alt text](<../../screenshots/Lab 11 screenshots/33.png>)

*Figure 6: The `grep` check is replaced by a python3 JSON parse. With `service.json` reformatted to 4-space indents, the build still passes.*

![alt text](<../../screenshots/Lab 11 screenshots/34.png>)

*Figure 7: With the container changed to `enrolment-api-v2`, the build stops with a message naming both the actual and the expected value.*

![alt text](<../../screenshots/Lab 11 screenshots/35.png>)

*Figure 8: The `usms-codebuild-role` trust policy now has two conditions: `aws:SourceAccount` and `aws:SourceArn`.*

The old check, `grep -q '"container": "enrolment-api"'`, depended on the exact spacing of the JSON file. The new check parses the file with `python3` (standard library only) and compares the value, so formatting no longer matters, and the error names both sides: `config/service.json names container 'enrolment-api-v2', expected 'enrolment-api'`. With 4-space indentation the build passed; with the wrong name it stopped in `pre_build`. I restored `service.json` and uploaded the new source.

I added `aws:SourceArn` to `policies/trust-codebuild.json`. It lists **both** projects, `usms-enrolment-build` and `usms-results-build`, because Exercise 1 made the results project share this role. Naming only one would have broken the other on real AWS. The attack this closes is explained in `notes/lab-11-notes.md`.

### Exercise 4 - Trigger the pipeline without polling
![alt text](<../../screenshots/Lab 11 screenshots/36.png>)

*Figure 9: S3 EventBridge notifications turned on, rule `usms-enrolment-source-changed` matching only `source/usms-enrolment-src.zip`, and a target that starts the pipeline as `usms-pipeline-trigger-role`.*

![alt text](<../../screenshots/Lab 11 screenshots/37.png>)

*Figure 10: A new source version was uploaded with no manual start: executions before=5, after=5, so the pipeline was not started.*

**Design.** S3 object events can reach EventBridge in two ways. The newer one is the bucket's own EventBridge setting (`EventBridgeConfiguration`), which sends `detail-type: "Object Created"` for every new object or version. It needs no CloudTrail. The older one is CloudTrail data events, where a trail must log S3 data events for the bucket and the rule matches `detail-type: "AWS API Call via CloudTrail"` with `eventName: PutObject`. That costs money per event and adds a few minutes of delay. I used the first, and wrote the CloudTrail variant down as the alternative.

The rule (`templates/lab-11-eventbridge-pattern.json`) matches `source: aws.s3`, `detail-type: Object Created`, bucket `usms-pipeline-artifacts`, and the one key `source/usms-enrolment-src.zip`, not the whole bucket. Otherwise every build artifact the pipeline writes to the same bucket would start the pipeline again, in a loop. The target (`templates/lab-11-eventbridge-targets.json`) is the pipeline ARN, with the role `usms-pipeline-trigger-role`. That role trusts `events.amazonaws.com` (scoped by `aws:SourceArn` to this rule) and may only call `codepipeline:StartPipelineExecution` on this one pipeline. It is not the pipeline role, because EventBridge only needs to *start* the pipeline. The pipeline role can read and write artifacts and pass the build role, which EventBridge must not get. Note that `put-bucket-notification-configuration` replaces the whole document; the bucket had no notifications, so nothing was lost.

**What ran and what did not.** The role, policy, bucket EventBridge setting, rule and target were all created and read back (Figure 9). When I uploaded a new source version without starting the pipeline, the execution count stayed at 5 (Figure 10). So on Floci 2.4.0 the event was not delivered from S3 through EventBridge to CodePipeline. The documents are written, validated and stored, but the trigger itself is **recorded, not observed**. On real AWS this design would start the pipeline within seconds of the upload.

### Exercise 5 - Prepare the deployment contract for Lab 12
![alt text](<../../screenshots/Lab 11 screenshots/38.png>)

*Figure 11: The build phase writes `dist/imagedefinitions.json`, with the container name taken from `config/service.json` and the image from `IMAGE_URI`. All 8 smoke tests pass locally.*

![alt text](<../../screenshots/Lab 11 screenshots/39.png>)

*Figure 12: The pipeline execution Succeeded, and the artifact has `imagedefinitions.json` at its root.*

![alt text](<../../screenshots/Lab 11 screenshots/40.png>)

*Figure 13: `outputs/lab-11-lab08b-readiness.txt` records the artifact key and the `imagedefinitions.json` contents for Lab 12, and is git-ignored.*

The build phase now runs `export IMAGE_URI="${IMAGE_URI:-public.ecr.aws/nginx/nginx:stable-alpine}"` (the default is the image Lab 04's `enrolment-api` container runs today), then a short `python3` command that reads the container name from `config/service.json` and writes a **one-entry JSON array** to `dist/imagedefinitions.json`. The name is not hard-coded twice. Setting `IMAGE_URI=example/test:1` locally changed the `imageUri`, so the override works. I added an eighth smoke assertion that checks the file is a list with exactly one entry whose name matches the container and whose `imageUri` is not empty.

Through the pipeline, build `usms-enrolment-build:15` produced `usms-enrolment-build-15.zip`, whose root holds `build-metadata.json`, `healthz.html`, `imagedefinitions.json`, `index.html` and `service.json`, with `imagedefinitions.json` = `[{"name": "enrolment-api", "imageUri": "public.ecr.aws/nginx/nginx:stable-alpine"}]`. The readiness file records the execution, source version, build, artifact key (with a note that real AWS would use `usms-enrolment-pipeline/BuildOutput/`) and the ECS target. This is what Lab 12 reads at its start.
