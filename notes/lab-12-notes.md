# Lab 12 - Notes

**Support path: Path A.** Docker, ECR and ECS all work, and CodeDeploy answers.

- **ECR:** the registry is a sidecar on `127.0.0.1:5100`, so Step 4 was not needed (publishing the range clashed with it). Pushes go through `:4566`.
- **CodePipeline:** Floci 2.4.0 has no ECS deploy provider. The Deploy stage is accepted but fails when run, so `usms-ecs-deploy-action.sh` does the action's steps from the pipeline's own build artifact.
- **CodeBuild:** the stand-in build image has no Docker, so images were pushed by hand (the buildspec's guarded path).
- **Revisions:** my service started this lab on revision 3, so this lab's revisions are 4 (r6, by hand), 5 (r7, deployed from the pipeline's artifact) and 6 (r8, never pushed, deregistered).

**What `privilegedMode` grants.** It runs the build container with elevated Linux privileges, so it can start its own Docker daemon and run `docker build`. A privileged container can do much more on its host than a normal one. That is why who can trigger the build matters, and why the pipeline role's `StartBuild` is scoped to one project.

## Your Turn answers

**Step 12 - my draft of the pipeline policy v2.** My draft (`notes/lab-12-my-pipeline-policy.json`) had 5 statements; the real one has 6. My PassRole statement matched (the two ECS roles, only to `ecs-tasks.amazonaws.com`). The two that differed:
- I put all four ECS calls in one statement scoped to the service ARN. That is wrong for `RegisterTaskDefinition` and `DescribeTaskDefinition`, because registering creates a resource that has no ARN yet. The real v2 splits them: `DescribeServices`/`UpdateService` on the one service, and the task-definition calls on `"*"`.
- I missed `ecs:ListTaskDefinitions`.

**Step 16 - Deploy reading SourceOutput instead of BuildOutput.** The ECS action would look for `imagedefinitions.json` at the root of the **source** zip, which only has `buildspec.yml`, `VERSION`, `src/`, `config/`, `tests/` and the Dockerfile. It would not find it and would fail in the **Deploy** stage, even though the mistake is in the pipeline's wiring. Only `BuildOutput` has `dist/` at its root, which is where `imagedefinitions.json` is written.

**Step 18 - what to do about revision 6.** I **deregistered** it. It names `r8`, an image that was never pushed. If it stayed ACTIVE it would be the family's latest revision, so a script or a person running "deploy the latest revision" (and `verify-lab-12.sh`, which reads the latest) would pick up a broken image. Deregistering does not delete the record: `describe-task-definition --task-definition usms-enrolment:6` still shows it as INACTIVE, so the history of the failed deploy is kept. Six months from now, someone would notice a revision like this with a simple audit that, for every ACTIVE revision, checks that its image tag still exists in ECR with `describe-images`. Revision 6 would fail that check, and once it is deregistered it is no longer a trap.

## Section 14 - Review Questions

### 1. Changes that cannot travel through the ECS deploy action
The action copies the running task definition and changes only the image, so anything else in the task definition cannot reach the service through it. Three examples:
- **More memory or CPU** (for example 512 → 1024). I would register a new revision by hand (or from a template in the repository) with the new size, then point the service at it.
- **A new environment variable or secret** (for example a database URL). Same: a new revision registered deliberately, ideally from a task definition file kept in the repository.
- **A change to the log configuration or health check.** Same again.

The cleaner long-term fix is to keep the whole task definition in the repository and have the pipeline register it (CodeDeploy's `taskdef.json`, or CloudFormation), so every field is versioned and reviewed like code.

### 2. GetAuthorizationToken on `*` vs RegisterTaskDefinition on `*`
**Same kind:** both are on `"*"` because there is no resource ARN to name at the moment of the call. The token is registry-wide, and a new task definition revision does not exist until it is registered. In both cases IAM simply has nothing more specific to point at.

**Different kind:** `GetAuthorizationToken` is harmless on its own. The token only lets you call the repositories your other statements already allow, so `"*"` adds almost nothing. `RegisterTaskDefinition` on `"*"` is a real grant of power: combined with `iam:PassRole` it lets the role write *any* container definition (image, command, environment) and attach a powerful role to it, as Exercise 4 shows.

**My answer:** they are **not** the same kind of exception. The first is a technical necessity with no risk. The second is a necessity that carries real risk, which must be controlled somewhere other than this policy (task-role least privilege, image signing, review).

### 3. Digest vs tag
**For digests:** a digest is calculated from the content, so `@sha256:…` always means exactly the same bytes. A task definition that names a digest deploys exactly what was tested, and that never changes, not on a scale-out, a restart or six months later. A tag can be moved, by accident (my r6 moved during this lab) or on purpose (my r7 retag in Exercise 5), and nothing in the task definition shows it.

**Against pinning digests:** security patches. If the base image gets a fix and the tag is rebuilt, a service pinned to a digest **never** picks it up until someone builds and deploys a new revision. With a digest in every task definition, every base-image patch needs a full pipeline run, and an organisation that does not run its pipeline often will keep running vulnerable images, "safely pinned". Digests are also unreadable for people: `:r7` tells you the release, `@sha256:f939…` tells you nothing without a lookup.

### 4. A failure the circuit breaker would not catch
The circuit breaker only watches whether new tasks **start and pass health checks**. It would not catch an application that starts, answers `/` with 200, and is wrong: for example, a release that shows the wrong grades, or that writes bad data to the database. Every task is "healthy", the deployment completes, and the breaker never trips. The mechanisms that catch this are **application-level signals**: CloudWatch alarms on error rates or business metrics, wired to a CodeDeploy deployment with automatic rollback on alarm, plus a blue/green test listener where a smoke test (the `AfterAllowTestTraffic` hook) checks real behaviour before production traffic arrives.

### 5. Replace-only APIs
All four describe **one small document that is meant to be read and understood as a whole**: a pipeline definition, a bucket's notification list, a trust policy, a bucket policy. Each one has a single owner and a single meaning, and its parts depend on each other (stages pass artifacts to each other; policy statements interact through Deny). Replacing the whole document is simple and atomic: what you send is exactly what you get, and there is no hidden merged state. A merge-based `update-pipeline` would have to decide things a replace never has to:
- how to identify "the same stage" (by name? by position?)
- whether a missing stage means "delete it" or "leave it alone"
- how to reorder stages
- what to do with two concurrent edits that change the same action
- how to merge `inputArtifacts` lists

Each of those rules would surprise someone, which is why the replace-only design is easier to reason about, as long as you always do get, modify, put.

### 6. Why create-policy-version does not set the default automatically
Because it protects a **stage, check, then switch** workflow. A new version is created but does not take effect until someone deliberately makes it the default. In between, it can be reviewed, compared with the old version, or tested (for example with the IAM policy simulator), while every principal still runs on the known-good version. If something is wrong, you simply never set it as default, or you set the old one back, which is an instant rollback because the old version is still there. If every new version took effect immediately, a typo in a policy would go live the moment it was saved. That is also why the lab had to remember `--set-as-default`: it is an explicit "I've checked it" step.

### 7. Is the service running unreviewed code?
- **`outputs/lab-12-image-digest.txt` helps most.** It records which digest each tag pointed to and when, and it already shows that tags moved (r6 twice, r7 retagged and restored). It can show whether the bytes behind a tag changed after it was recorded.
- **The pipeline execution history helps partly.** It shows which source version and build each execution used, but in this setup the deploy names a **tag**, so it cannot prove which bytes the tasks actually pulled.
- **`outputs/lab-12-deploy-evidence.txt` does not settle it.** It only records the revision and the tag name the service moved to.

None of them links the running bytes to a **reviewed commit**: the source zip was packed from my working folder, not from a reviewed branch. To settle it in one command, the build should have recorded two things in `build-metadata.json` (and as labels on the image): the **image digest it pushed** and the **reviewed commit SHA (or pull request) it was built from**. The task definition should then name the image **by that digest**. Then one `describe-task-definition` gives a digest, and that digest maps through the build record to one reviewed commit.
