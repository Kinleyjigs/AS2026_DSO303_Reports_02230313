# Lab 12: Deploying to Amazon ECS from the Pipeline

## 1. Objectives
- Create a private ECR repository, log Docker in with a token on standard input, and push an image, reading the registry host from the API.
- Explain image tag versus image digest, and derive a new task definition revision with describe, strip, register.
- Version the two pipeline IAM policies (create and set as default) and add an ECS Deploy stage with get-modify-put, driven by `imagedefinitions.json`.
- Deploy through the pipeline, prove the service moved, and roll a bad release back by hand.
- Specify a blue/green deployment with CodeDeploy, and say honestly that I did not perform one.

## 2. Prerequisites
- Lab 11 complete (`verify-lab-11.sh` PASS=46 FAIL=0), Lab 05 PASS=49 FAIL=0, Floci in hybrid storage mode.
- `docker info` working on my Mac, plus `python3` (with PyYAML), `zip` and `unzip`.

## 7. Step-by-Step Implementation

### Step 1 - Start Floci and read what Lab 11 left me
![alt text](<../../screenshots/Lab 12 screenshots/1.png>)

*Figure 1: Floci is up in hybrid mode, the account is 000000000000, and the Lab 11 readiness file shows the artifact key and `imagedefinitions.json` from Lab 11 Exercise 5.*

### Step 2 - Source every earlier lab's environment
![alt text](<../../screenshots/Lab 12 screenshots/2.png>)

*Figure 2: Env files from Labs 01 to 11 are sourced, and the cluster, service, container `enrolment-api`, pipeline, project and exec role are all set.*

### Step 3 - Probe the deployment surface
![alt text](<../../screenshots/Lab 12 screenshots/3.png>)

*Figure 3: Docker is reachable, ECR create-repository works and returns a repositoryUri, and ECS answers: **Path A**. CodeDeploy also answers on this build.*

### Step 4 - Publish the ECR port range (not needed on this Floci)
![alt text](<../../screenshots/Lab 12 screenshots/4.png>)

*Figure 4: Uncommenting `5100-5104` failed with "Bind for 127.0.0.1:5100 failed: port is already allocated".*

On this Floci version, ECR's registry runs in its own sidecar container (`floci-aws-floci-course-ecr-registry`), which already publishes `127.0.0.1:5100`, so publishing it again on the main container clashed. I put the line back the way it was (the step's own undo) and kept the backup. Floci then hung while starting once, and a clean `floci-down.sh` / `floci-up.sh` fixed it with nothing lost (`verify-lab-11.sh` still passed). Pushes go to the registry through port 4566, as the repository URI shows.

### Step 5 - Create the ECR repository
![alt text](<../../screenshots/Lab 12 screenshots/5.png>)

*Figure 5: `usms-enrolment` created (MUTABLE, scanOnPush, AES256). The URI is `000000000000.dkr.ecr.us-east-1.localhost:4566/usms-enrolment`, read from the API.*

I never typed the registry host. `${ECR_URI%%/*}` strips everything from the first `/`, leaving `000000000000.dkr.ecr.us-east-1.localhost:4566`.

### Step 6 - Log Docker in to the registry
![alt text](<../../screenshots/Lab 12 screenshots/6.png>)

*Figure 6: `docker login` succeeded. The token went in through standard input, so it never appears in `ps` or the shell history.*

### Step 7 - The Dockerfile
![alt text](<../../screenshots/Lab 12 screenshots/7.png>)

*Figure 7: `FROM nginx:1.27-alpine`, `COPY dist/`, `EXPOSE 80`, and a `.dockerignore` that keeps source, tests and the buildspec out of the image.*

The image ships the **built** `dist/` output, not the source, so the running container holds exactly what the tests checked.

### Steps 8 and 9 - Build, push, and prove it is in the registry
![alt text](<../../screenshots/Lab 12 screenshots/8.png>)

*Figure 8: The image is built with release r6, tagged with the ECR name and pushed. The last line is the manifest digest.*

![alt text](<../../screenshots/Lab 12 screenshots/9.png>)

*Figure 9: `describe-images` shows tag r6 and its digest, and the tag → digest line is saved to `outputs/lab-12-image-digest.txt`.*

![alt text](<../../screenshots/Lab 12 screenshots/10.png>)

*Figure 10: Local copies deleted, then pulled back by digest. This proves the image is in the registry, not just in my local cache.*

`docker build` uploads nothing and `docker push` builds nothing; `docker tag` is the step that gives the image its pushable name. The digest comes from the content, so it is the only one of the three names that cannot change underneath you.

### Step 10 - A task definition revision that names my image
![alt text](<../../screenshots/Lab 12 screenshots/11.png>)

*Figure 11: Derived, not rewritten. The old image is the nginx placeholder, the new image is my ECR URI with r6, and revision 4 is registered with the same CPU 256 and memory 512.*

My service was already on revision **3** (Lab 04 ended there), so the new one is **4**, not the 3 the PDF expected. The Python strips the eight read-only fields and changes only the image of the container named `enrolment-api`, found by name, not position.

### Step 11 - Deploy revision 4 by hand
![alt text](<../../screenshots/Lab 12 screenshots/12.png>)

*Figure 12: `update-service` points the service at `usms-enrolment:4`, and the watcher settles at one deployment with 2 running.*

Floci really ran this. Both tasks started from my r6 image, so from here the service runs my own application, not someone else's placeholder.

### Step 12 - Version 2 of USMSCodeBuildBase
![alt text](<../../screenshots/Lab 12 screenshots/13.png>)

*Figure 13: v2 is created and set as default, and v1 is kept. It adds `ecr:GetAuthorizationToken` on `*` and push/pull on the `usms-enrolment` repository only.*

`GetAuthorizationToken` has to be on `"*"`: it is a registry-level call with no repository to scope against.

### Step 13 - Let the build run Docker
![alt text](<../../screenshots/Lab 12 screenshots/14.png>)

*Figure 14: `privilegedMode` true and `IMAGE_REPO_URI` set. The source is still S3 (the Lab 11 Floci workaround) and the role is still `usms-codebuild-role`.*

### Step 14 - The buildspec builds an image and writes imagedefinitions.json
![alt text](<../../screenshots/Lab 12 screenshots/15.png>)

*Figure 15: The diff against the Lab 11 buildspec (kept as `buildspec.yml.lab08a`): `IMAGE_REPO_URI`, a guarded docker login, a guarded build and push, `imagedefinitions.json` and `imageUri` in the metadata.*

![alt text](<../../screenshots/Lab 12 screenshots/16.png>)

*Figure 16: Local run: 8 smoke tests pass and `imagedefinitions.json` names my ECR URI. ECR's r6 digest no longer matches the one I recorded in Step 9.*

I did not replace the buildspec wholesale as the PDF does. I merged Lab 12's changes into it, so my Lab 11 exercise work (the JSON-parsed container check, the port check, the `finally` summary and the 8th smoke test) was not lost. The image build only runs when the build can reach a Docker daemon. The CodeBuild stand-in image has no Docker, so in CodeBuild it skips the build and names the release tag I pushed by hand.

**The r6 tag moved.** My Mac does have Docker, so the local test built and pushed r6 again. The new image had a new build time inside it, so r6 got a new digest, and the digest I recorded in Step 9 no longer matched. This is exactly the MUTABLE-tag problem the lab warns about: same name, different bytes.

### Step 15 - Version 2 of USMSCodePipelineBase
![alt text](<../../screenshots/Lab 12 screenshots/17.png>)

*Figure 17: v2 is the default with 6 statements, and the diff against my Step 12 draft shows the two statements that differ.*

The two new capabilities are the ECS calls the deploy action makes, and a second `iam:PassRole` for `usms-ecs-exec-role` and `usms-ecs-task-role`, **only to `ecs-tasks.amazonaws.com`**. Registering a task definition that names those roles hands both of them to ECS.

### Step 16 - Add the Deploy stage
![alt text](<../../screenshots/Lab 12 screenshots/18.png>)

*Figure 18: 3 stages, with artifacts flowing nothing → SourceOutput → BuildOutput, and Deploy (ECS) reading BuildOutput.*

`update-pipeline` is replace-only, so I read the whole document, appended one stage in Python (which refuses to run if the first two stages are not Source and Build), and put the whole thing back. Before touching my real pipeline, I tested on a throwaway pipeline that Floci accepts an ECS Deploy stage at all.

### Step 17 - Run it end to end and prove the service moved
![alt text](<../../screenshots/Lab 12 screenshots/19.png>)

*Figure 19: r7 pushed by hand, then the pipeline ran: Source and Build Succeeded, and **Deploy Failed**.*

![alt text](<../../screenshots/Lab 12 screenshots/20.png>)

*Figure 20: The deploy action's steps done by `usms-ecs-deploy-action.sh`: read `imagedefinitions.json` from the pipeline's build artifact, copy the current task definition, swap only the image, register :5 and update the service.*

![alt text](<../../screenshots/Lab 12 screenshots/21.png>)

*Figure 21: The proof: the task definition went from :4 to :5, the image is r7, everything else is unchanged, and the service settled.*

Floci 2.4.0's CodePipeline has no ECS deploy provider; its code only runs S3, CodeBuild, CodeDeploy, Lambda and nested-pipeline actions. So the Deploy stage is **written and accepted, but not executed by Floci**. To still deploy what the pipeline built, I wrote `scripts/utilities/usms-ecs-deploy-action.sh`. It takes its input only from the pipeline's own latest build artifact (nothing typed by hand) and does exactly the four things the real action does. All three proofs hold: the revision went up (:4 → :5), the image is the release I set (r7), and CPU, memory, both roles and the logging are unchanged.

### Step 18 - The rollback drill
![alt text](<../../screenshots/Lab 12 screenshots/22.png>)

*Figure 22: Release r8, whose image was never pushed. The deploy registered :6, Floci's tasks failed to start with "manifest … r8 not found", and no circuit breaker reacted.*

![alt text](<../../screenshots/Lab 12 screenshots/23.png>)

*Figure 23: Manual rollback to :5 (r7). The service settles with 2 running, and VERSION is set back to r7.*

![alt text](<../../screenshots/Lab 12 screenshots/24.png>)

*Figure 24: Your turn: revision 6 names the missing r8 image and is deregistered. The latest ACTIVE revision is :5.*

I used only the packer here (not the local runner), because on my Mac the local runner would have pushed r8 and spoiled the test. Floci tried to start the new tasks every few seconds and each attempt failed with a 404 for the missing image, which is the emulator's version of `CannotPullContainerError`. The circuit breaker is stored but never fired: no FAILED rollout, no automatic rollback. Rollback is just pointing the service back at a revision that already exists; there is no undo API.

### Step 19 - Blue/green with CodeDeploy, on paper
![alt text](<../../screenshots/Lab 12 screenshots/25.png>)

*Figure 25: `appspec.yaml` parses (enrolment-api:80, five hooks) and the deployment group document is valid JSON (BLUE_GREEN, Linear10PercentEvery1Minutes, two target groups, two listeners).*

My probe said CodeDeploy answers on this Floci, but I still did **not** run a blue/green deployment. That would mean deleting and recreating `usms-enrolment-svc` with the `CODE_DEPLOY` deployment controller, which would break Lab 05's load balancer registration and Lab 06's scaling. So I specified a blue/green deployment; I did not perform one. I wrote the appspec `Hooks` as a list, which is the format AWS documents for ECS.

### Step 20 - configs/lab-12.env
![alt text](<../../screenshots/Lab 12 screenshots/26.png>)

*Figure 26: 26 exports, all populated: r7 with a sha256 digest, the service on :5, 3 stages, both policies at v2, path A.*

### Step 21 - Commit
The commit contained no `outputs/` file and no compose backup. `docker-compose.yml.bak-*` is in `.gitignore`, and `docker-compose.yml` itself was not committed because the Step 4 change was reverted.

## 8. Verification
![alt text](<../../screenshots/Lab 12 screenshots/27.png>)

*Figure 27: `verify-lab-12.sh` reports PASS=45 FAIL=0, and `lab-12-cleanup.sh` is written but not run.*

I ran it again after all the exercises and it still passed. I changed three things from the PDF's script, each named in its check label:
- Memory is compared with the revision this lab derived from (512 on my setup), not a fixed 1024.
- The project source may be S3 pointing at the pipeline's own source key (the Lab 11 Floci workaround).
- "No secret is tracked" ignores `outputs/.gitkeep`.

The cleanup script asks for `DELETE USMS DEPLOY STAGE`, returns the service to revision 3 (where it was before this lab on my setup), deregisters 4 to 6, deletes the ECR repository and reverts both policies to v1. It must run before `lab-11-cleanup.sh`.

## Floci vs Real AWS (what I saw)
| Feature | Real AWS | On Floci | Status |
| --- | --- | --- | --- |
| ECR create/describe | Full | Full | Observed |
| docker push / pull | HTTPS, IAM-authorised | Works through `:4566` to a registry sidecar on `127.0.0.1:5100` | Observed |
| Publishing 5100-5104 | n/a | Clashes with the sidecar's own port | Floci difference |
| Tag immutability | Enforced | **Enforced** (`tag invalid: … cannot be overwritten`) | Observed |
| scanOnPush | Scans for CVEs | Setting stored, no scan | Recorded only |
| register-task-definition / update-service | Full | Full, and tasks really run my image | Observed |
| Rolling deployment | Overlap, then drain | Settles to 1 deployment, 2 running | Observed |
| Pull failure | `CannotPullContainerError` event | "manifest not found" in Floci's log, no service event | Partly observed |
| Circuit breaker / auto rollback | Trips and rolls back | Never fired | Floci limitation |
| CodePipeline ECS deploy action | Runs | Stage accepted, execution Failed | Floci limitation (done with a script) |
| privilegedMode Docker in CodeBuild | Docker-in-Docker | Our stand-in build image has no Docker | Image pushed by hand |
| CodeDeploy blue/green | Full | API answers; not run (would recreate the service) | Specified only |

**Observed:** an image built and pushed with its digest, a tag that moved, an immutable tag rejecting an overwrite, a revision derived with one field changed, the service running my image, a three-stage pipeline, a deploy of an unpushed image that nothing caught, and a rollback by naming a revision. **Recorded but not enforced:** the ECR push permissions, the second `iam:PassRole`, the single-service ARN and scanOnPush. **Not performed:** blue/green, a tripping circuit breaker and scan results.

## Analysis
I learned that a deployment is really three separate records that have to agree: the tag in the registry, the image named in a task definition revision, and the revision the service points at. The deploy action only ever changes one field, the image, and it does that by copying the running revision, which is why my CPU, memory, roles and logging carried through unchanged. The most important lesson was about tags. During the lab my r6 tag moved without anyone meaning it to, and in Exercise 5 I moved r7 on purpose; in both cases the task definition still said the same tag. Only the digest ledger showed the bytes had changed, and an immutable repository stopped it from happening at all. The rollback drill also showed that a deployment mechanism without a health signal cannot roll itself back: Floci kept failing to start r8 and nothing told me, so the rollback had to be a person naming a known good revision.
