# Lab 12: Exercises

### Exercise 1 - A second base image, and a smaller one
![alt text](<../../screenshots/Lab 12 screenshots/28.png>)

*Figure 1: `r7-alt` built on `public.ecr.aws/nginx/nginx:stable-alpine` and pushed. Registry sizes, local sizes and layer counts for r7 and r7-alt.*


I rebuilt the same `dist/` (release r7) on Lab 04's placeholder base image and pushed it as `r7-alt`. I did not change `VERSION` or the Dockerfile: the changed `FROM` line went to `docker build` on standard input only. It was not deployed.

| Tag | Base | Registry size (describe-images) | Local size (docker) | Layers |
| --- | --- | --- | --- | --- |
| r7 | `nginx:1.27-alpine` | 21,820,423 bytes (20.8 MiB) | 49,710,066 bytes | 9 |
| r7-alt | `public.ecr.aws/nginx/nginx:stable-alpine` | 28,749,517 bytes (27.4 MiB) | 67,803,653 bytes | 9 |

Both images have the same number of layers, and my own layer (`COPY dist/`) is only 874 bytes in both. So the whole difference of about 7 MB compressed (18 MB uncompressed) comes from the base image. `docker history` shows the stable-alpine base's main layer is 48.8 MB, a newer nginx build with more modules. The registry number is smaller than the local number because ECR reports the **compressed** layers it stores, while `docker images` reports the **uncompressed** size on disk. Compression explains most of the gap, but not all: the local size also counts the unpacked filesystem, and the two bases differ in content, not just in packing.

**A mistake I made and fixed.** My first attempt used `"$ECR_URI:r7-alt"`. In zsh, `$ECR_URI:r` is a modifier ("remove extension"), so the command pushed to a repository called `usms-enrolment7` instead. I redid it with braces, `"${ECR_URI}:r7-alt"`, and checked with `describe-images` that `r7-alt` is in `usms-enrolment`.

### Exercise 2 - Immutable tags
![alt text](<../../screenshots/Lab 12 screenshots/29.png>)

*Figure 2: With the repository IMMUTABLE, pushing the r7-alt image as r7 is rejected: "tag invalid: The image tag r7 already exists … cannot be overwritten because the tag is immutable". r7 keeps its digest.*

![alt text](<../../screenshots/Lab 12 screenshots/30.png>)

*Figure 3: The new buildspec pushes a unique tag (`r7-local-<timestamp>`) instead of r7, so two builds of the same release never collide, and `imagedefinitions.json` names that exact tag.*

I set `usms-enrolment` to IMMUTABLE with `put-image-tag-mutability` and tried to push a different image as `r7`. The push failed with exit code 1, and the registry's own log shows the manifest PUT never reached it, so **Floci enforces immutability**. `r7` stayed at `sha256:f939a9…`.

With immutable tags, a buildspec that pushes `<release>` fails the second time the same release is built. I changed it so a build that pushes uses a tag nobody has used before: `<release>-<CODEBUILD_BUILD_NUMBER>` in CodeBuild, or `<release>-local-<timestamp>` on a laptop (the local runner sets neither CodeBuild variable). If the push fails, the build now **stops**, because `imagedefinitions.json` would otherwise name an image that does not exist. A build that cannot push (no Docker daemon, like the CodeBuild stand-in here) still names the release tag pushed by hand, so `imagedefinitions.json` is always deployable. Three local builds of r7 produced three different tags with no collision.

**What immutable tags buy and cost.** They buy trust in a name: once `r7` is pushed it always means the same bytes, so a task definition naming `r7` is as good as one naming a digest, and nobody can quietly swap an image after review. The cost is that you can never "fix" a tag in place. Every rebuild needs a new tag, rollbacks must name an exact old tag, and old tags pile up, so you need lifecycle rules to expire them.

**I set it back to MUTABLE**, on purpose: Exercise 5 has to retag `r7` deliberately, which an immutable repository blocks, and `configs/lab-12.env` records MUTABLE. In production I would leave it IMMUTABLE.

### Exercise 3 - Build the blue/green scaffolding
![alt text](<../../screenshots/Lab 12 screenshots/31.png>)

*Figure 4: `usms-enrolment-tg-green` created with Lab 05's exact settings, and the ALB now has two listeners: 80 → blue (prod) and 8080 → green (test).*

![alt text](<../../screenshots/Lab 12 screenshots/32.png>)

*Figure 5: The deployment group document now names the real prod and test listener ARNs. It is valid JSON with no angle-bracket placeholders.*

I read Lab 05's target group with `--query` instead of copying values, then created `usms-enrolment-tg-green` with the same VPC, target type `ip`, HTTP:80, health check `/` on the traffic port, and matcher 200. I added a test listener on port 8080 of `usms-enrolment-alb` forwarding to the green target group, and used Python to replace the two placeholders in `templates/lab-12-codedeploy-deployment-group.json` with the real listener ARNs (prod = port 80, test = port 8080). The document is valid and would be accepted in an account where CodeDeploy runs. I did not change the ECS service's deployment controller, because that requires deleting and recreating the service.

### Exercise 4 - Close the hole in the pipeline policy
![alt text](<../../screenshots/Lab 12 screenshots/33.png>)

*Figure 6: The pipeline role may register any task definition, pass `usms-ecs-task-role` to ECS, and update the enrolment service. That task role carries `USMSStudentDataReadWrite`.*

**The attack.** A compromised pipeline role (for example, a stolen session from a malicious build step) registers a new `usms-enrolment` revision that keeps `taskRoleArn = usms-ecs-task-role` but changes the image, or adds a `command`, to one that copies every object in `usms-student-data` to an outside location. It then calls `UpdateService` on the one service it is allowed to touch. ECS starts that container with the task role, which has read, write and delete on all student records. Every call is allowed by v2 exactly as written.

**Why the PassRole statement does not stop it.** The PassRole statement limits *which* roles can be passed and *to whom*, but passing `usms-ecs-task-role` to `ecs-tasks.amazonaws.com` is exactly what a deploy needs, so the attack uses it legitimately. The danger is not passing the role; it is **what the task does with it**. `RegisterTaskDefinition` cannot be scoped to a family by resource ARN, and I could not find a condition key that limits the image or command in a task definition, so I did not invent one.

**My answer: it cannot be closed with this IAM policy alone, so no v3.** The controls belong elsewhere:
1. **Least privilege on the task role.** The enrolment service should get read-only access to only the prefix it needs, not read/write/delete on the whole bucket. This shrinks what any task, honest or malicious, can do.
2. **Image provenance.** Only images from `usms-enrolment`, signed by the build (ECR image signing with AWS Signer or Notation), plus a check that rejects unsigned images.
3. **Detect and gate.** An AWS Config rule (or a check in the pipeline) that flags any task definition whose image is not from the build's repository, and a manual approval action before Deploy.
4. **Separate duties.** The role that can change task definitions should not also be the role a build step can influence.

### Exercise 5 - Prove a release end to end, for an auditor
![alt text](<../../screenshots/Lab 12 screenshots/34.png>)

*Figure 7: The evidence chain for r7, with each value printed next to the command that produced it.*

![alt text](<../../screenshots/Lab 12 screenshots/35.png>)

*Figure 8: r7 retagged to different bytes. The ledger gains a second line for the same tag, and re-running the chain shows step 4 now resolves to a different digest while the task definition still just says `:r7`.*

`scripts/utilities/usms-release-evidence.sh` builds `outputs/lab-12-release-evidence.md`. It runs each command and writes the command and its output side by side, so every value comes from a command. The chain for r7:

| Link | Value | From |
| --- | --- | --- |
| Source archive S3 version | `3742f140-ab33-4a2a-9b44-a73dba9d18fe` | `get-pipeline-execution` artifactRevisions, checked in `list-object-versions` |
| Pipeline execution | `df4e8420-3b5b-4f77-be30-286c6611cf28` | `outputs/lab-12-deploy-evidence.txt` |
| Build | `usms-enrolment-build:16` (its artifact says release r7 and names `…/usms-enrolment:r7`) | `list-action-executions` |
| Image digest of r7 | `sha256:f939a9bf…` | `describe-images` |
| Task definition | `usms-enrolment:5`, image `…/usms-enrolment:r7` | `describe-task-definition` |
| Service | running `usms-enrolment:5` | `describe-services` |

Then I broke one link on purpose. I pushed the r7-alt bytes as `r7` (the repository was MUTABLE again), recorded it as a second ledger line (`r7 sha256:9233747a… retagged-to-r7-alt-bytes`), did **not** deploy it, and re-ran the evidence script.

**What the document can still prove:** which source version the execution consumed, which build it ran, that the build's artifact asked for "r7", and which revision the service points at.

**What it can no longer prove:** which **bytes** ran. The task definition names a tag, not a digest, and the tag now resolves to different bytes than when the build happened. Any task that starts from now on (a scale-out, a restart) would pull the r7-alt image, while every record above still says "r7". Only the digest ledger reveals that the tag moved. Naming the image by digest (`…/usms-enrolment@sha256:f939a9…`) in the task definition, or making the repository immutable, closes this gap.

Afterwards I pushed the original bytes back to `r7` and recorded a third ledger line ("restored"), because the running service names `r7` and would otherwise pull the wrong image on its next restart.
