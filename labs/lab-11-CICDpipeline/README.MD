# Lab 11: Building a CI/CD Pipeline with AWS CodePipeline and CodeBuild

## 1. Objectives
- Create a versioned S3 artifact store and prove versioning by create, perturb, read back.
- Write the enrolment service source tree and a `buildspec.yml`, and run it in CodeBuild and with a local runner.
- Create scoped CodeBuild and CodePipeline service roles, including a conditioned `iam:PassRole`.
- Build a two-stage pipeline (S3 Source, CodeBuild Build), prove from the artifact's contents that it used my source, and diagnose a deliberate failure.

## 2. Prerequisites
- Labs 1 to 6 complete (Labs 7 to 10 also done). Floci running under Docker Compose with `FLOCI_STORAGE_MODE=hybrid`.
- `docker`, `python3` (with PyYAML), `zip` and `unzip` available.
- `verify-lab-05.sh` gave PASS=49 FAIL=0. `verify-lab-04.sh` gave FAIL=1, which is the expected failure the PDF mentions (Lab 5 changed the enrolment security group).

## 7. Step-by-Step Implementation

### Step 1 - Start Floci and confirm where I am
![alt text](<../../screenshots/Lab 11 screenshots/1.png>)

*Figure 1: Floci is up in hybrid storage mode, the storage check passes, and the account is 000000000000.*

### Step 2 - Source every earlier lab's environment
![alt text](<../../screenshots/Lab 11 screenshots/2.png>)

*Figure 2: The env files from Labs 01 to 10 are sourced. Cluster, service, container `enrolment-api`, target group and exec role are all set.*

The container name must be `enrolment-api`, because Lab 12's `imagedefinitions.json` has to match it exactly.

### Step 3 - Probe CI/CD support
![alt text](<../../screenshots/Lab 11 screenshots/3.png>)

*Figure 3: CodeBuild and CodePipeline both answer, so this build is **Path A**. CodeDeploy does not answer, which only matters for Lab 12.*

The probe creates a throwaway CodeBuild project and deletes it again, so it proves that create works, not just list.

### Steps 4 and 5 - Directories and the artifact bucket
![alt text](<../../screenshots/Lab 11 screenshots/4.png>)

*Figure 4: `usms-pipeline-artifacts` created with versioning Enabled, public access blocked and three tags.*

Every stage hands the next one a zip file in this bucket. Nothing streams between stages, so the bucket is the pipeline's memory.

### Step 6 - Prove versioning is on
![alt text](<../../screenshots/Lab 11 screenshots/5.png>)

*Figure 5: Two versions of `probe/versioning.txt` at one key, with only the newer one Latest=True.*

I proved what the bucket does, not just what its settings say, by writing the same key twice and listing two versions. I then deleted both probe versions (the count went back to 0).

### Step 7 - The enrolment service source tree
![alt text](<../../screenshots/Lab 11 screenshots/6.png>)

*Figure 6: VERSION `r3`, `index.html` with the `__RELEASE__` and `__BUILT_AT__` placeholders, a valid `service.json` and `smoke.sh`.*

The placeholders are replaced by the build, so their absence in the artifact is proof that a build actually ran.

### Step 8 - buildspec.yml
![alt text](<../../screenshots/Lab 11 screenshots/7.png>)

*Figure 7: `buildspec.yml` parses with PyYAML, all four phases are present, and the key lines appear once each.*

![alt text](<../../screenshots/Lab 11 screenshots/8.png>)

*Figure 8: Your turn: a second `pre_build` check that stops the build if `service.json` does not say `"port": 80`.*

The build commands live inside the source zip, so changing a build is a normal, versioned source change. The outer heredoc (`<< 'BUILDSPEC'`) is quoted, so `$USMS_RELEASE` reaches the file literally for CodeBuild to expand. The inner `<< META` is unquoted, because that expansion should happen at build time.

### Step 9 - The CodeBuild role
![alt text](<../../screenshots/Lab 11 screenshots/9.png>)

*Figure 9: `usms-codebuild-role` trusts `codebuild.amazonaws.com` and has one policy, `USMSCodeBuildBase`.*

The policy was derived from what the buildspec needs: write its own logs, and read and write the artifact bucket. The explicit Deny on `usms-student-data` records that a build must never touch student records, even though Floci enforces nothing.

### Step 10 - The CodeBuild project
![alt text](<../../screenshots/Lab 11 screenshots/10.png>)

*Figure 10: `usms-enrolment-build` created with an S3 source, image `standard:7.0`, S3 artifacts and a 15-minute timeout.*

### Step 11 - Package and upload the source
![alt text](<../../screenshots/Lab 11 screenshots/11.png>)

*Figure 11: `buildspec.yml` and `VERSION` are at the root of the zip, there is no `app/` folder, and the upload returned a version ID.*

`usms-pack-source.sh` zips the contents of the folder, not the folder itself. CodeBuild looks for `buildspec.yml` at the root of the zip.

### Steps 12 and 13 - Run the build and read it back
![alt text](<../../screenshots/Lab 11 screenshots/12.png>)

*Figure 12: The project reads `buildspec.yml` from the source zip, and build `usms-enrolment-build:6` SUCCEEDED.*

![alt text](<../../screenshots/Lab 11 screenshots/13.png>)

*Figure 13: All 11 phases SUCCEEDED. The log stream is empty (Floci limitation).*

![alt text](<../../screenshots/Lab 11 screenshots/14.png>)

*Figure 14: The artifact read back from S3: `index.html` shows `release: r3` and a real build time, and `build-metadata.json` has the real build ID.*

Getting a real build took three fixes, which are explained in "Problems I hit" below. The artifact is the evidence that the buildspec really ran, because the log stream was empty.

### Step 14 - The local buildspec runner
![alt text](<../../screenshots/Lab 11 screenshots/15.png>)

*Figure 15: All four phases run on my laptop, 7 smoke tests pass, exit 0, and `buildId` is `local`.*

![alt text](<../../screenshots/Lab 11 screenshots/16.png>)

*Figure 16: Your turn proved: with `"port": 8080` the build stops in `pre_build` with my message and exit 1. The port is then put back to 80.*

`usms-buildspec-run.sh` turns the buildspec into a shell script and runs it in two seconds. "The build passed" and "the build passed locally" are different claims, and I say which one I mean. `dist/` was added to `.gitignore`.

### Step 15 - The CodePipeline role
![alt text](<../../screenshots/Lab 11 screenshots/17.png>)

*Figure 17: `USMSCodePipelineBase` (v1, attached once). `iam:PassRole` names only `usms-codebuild-role`, with `iam:PassedToService = codebuild.amazonaws.com`.*

The pipeline does not build anything. It calls `codebuild:StartBuild`, and the build runs as the CodeBuild role, so there are two roles with two different blast radii. To hand a role to a service you need `iam:PassRole`, and the condition pins which service may receive it.

### Steps 16 and 17 - The pipeline definition and the pipeline
![alt text](<../../screenshots/Lab 11 screenshots/18.png>)

*Figure 18: Two stages: Source (S3 → SourceOutput) and Build (CodeBuild, SourceOutput → BuildOutput). Valid JSON with no unexpanded variables.*

![alt text](<../../screenshots/Lab 11 screenshots/19.png>)

*Figure 19: `usms-enrolment-pipeline` created with 2 stages. The stage status is None because Floci did not auto-start the first execution.*

On real AWS, creating a pipeline starts an execution straight away. Floci did not, so I started the first one by hand, and it Succeeded (Source, then Build `usms-enrolment-build:7`).

### Step 18 - Hand the project to the pipeline
![alt text](<../../screenshots/Lab 11 screenshots/20.png>)

*Figure 20: The project switched to CODEPIPELINE. A standalone `start-build` now fails with "No buildspec found".*

![alt text](<../../screenshots/Lab 11 screenshots/21.png>)

*Figure 21: The project switched back to an S3 source, because Floci's pipeline does not pass SourceOutput to CodeBuild.*

On real AWS, a CODEPIPELINE source makes the Build stage build exactly what the Source stage fetched. The cost is that the project cannot be started on its own any more, which Figure 20 shows. I tried the one-off `--source-type-override S3` escape hatch, but Floci ignored it and that build also failed. Floci 2.4.0 never hands the Source stage's zip to CodeBuild (I read this in its source code, and tested it with a throwaway project). So I switched the project back to an S3 source that points at the same key the Source stage reads. The pipeline then builds the same object.

### Step 19 - Run the pipeline and prove it used my source
![alt text](<../../screenshots/Lab 11 screenshots/22.png>)

*Figure 22: VERSION changed to r4 and uploaded. The key has two versions and only the newest is Latest.*

![alt text](<../../screenshots/Lab 11 screenshots/23.png>)

*Figure 23: The execution Succeeded, the pipeline's source version matches the uploaded version ID, and the artifact shows release `r4` from build `usms-enrolment-build:10`.*

A green pipeline is not evidence; the artifact's contents are. `release: r4` proves the pipeline used the source I had just uploaded, `buildId` is a real CodeBuild ID (not `local`), and the files sit at the artifact root with no `dist/` prefix. Floci leaves `sourceVersion` as `local`, so the link to the source version comes from the pipeline's own record instead.

![alt text](<../../screenshots/Lab 11 screenshots/24.png>)

*Figure 24: Your turn: rolled forward to r5. The execution Succeeded and the artifact shows release r5.*

### Step 20 - Break the build on purpose, then fix it
![alt text](<../../screenshots/Lab 11 screenshots/25.png>)

*Figure 25: Container set to `enrolment-api-v2`: Source Succeeded, Build Failed, and build `usms-enrolment-build:12` failed in PRE_BUILD.*

![alt text](<../../screenshots/Lab 11 screenshots/26.png>)

*Figure 26: Fixed: the local build passes first, then the new execution Succeeded. The history shows the Failed run followed by the Succeeded one.*

I diagnosed it from the outside in: the pipeline stage (Build failed, so the source was fetched), then the build (`:12`), then the phase (PRE_BUILD), then the command (the container check). I fixed it, ran it locally first, and only then pushed it.

### Step 21 - configs/lab-11.env and commit
![alt text](<../../screenshots/Lab 11 screenshots/27.png>)

*Figure 27: 26 exports, all values populated: versioning=Enabled, source=S3, stages=2, release=r5, path=A.*

I set `USMS_BUILD_ARTIFACT_PREFIX` to `usms-enrolment-build-`, where Floci really writes the artifacts, instead of the PDF's `usms-enrolment-pipeline/BuildOutput/`, because Lab 12 needs the true location. The commit contained 19 files, with nothing from `outputs/`, no `dist/` and no `.zip`.

## 8. Verification
`scripts/utilities/verify-lab-11.sh` reports **PASS=46 FAIL=0** (Path A). I ran it again after all the exercises and it still passed. I changed one check from the PDF: the project source must be `CODEPIPELINE`, **or** `S3` pointing at the exact key the pipeline's Source stage reads (the Floci 2.4.0 workaround). Any other source still fails. "No secret is tracked" ignores `outputs/.gitkeep`, as in earlier labs.

`scripts/cleanup/lab-11-cleanup.sh` is written and passes `bash -n`, but has **not** been run. It asks for `DELETE USMS PIPELINE`, and refuses to run while the pipeline has three stages (meaning Lab 12 has not been cleaned up).

## Problems I hit (and how I fixed them)
| # | What happened | Cause | Fix |
| --- | --- | --- | --- |
| 1 | Build 1 ended in **FAULT** at once | Floci tried to pull `aws/codebuild/standard:7.0` from Docker Hub, where it does not exist (AWS only has it inside real CodeBuild) | I built a small local image with that name (`python:3.12-slim` plus `sleep infinity`). The project still names `standard:7.0`. |
| 2 | Builds 2 to 4 "SUCCEEDED" in 0 seconds with no artifact | Floci treats the project's `"buildspec": "buildspec.yml"` as buildspec **text**, so it ran a build with no commands | I removed the `buildspec` field. Both real AWS and Floci then read `buildspec.yml` from the zip root. |
| 3 | A CODEPIPELINE-source build fails, "No buildspec found" | Floci's pipeline does not pass SourceOutput to CodeBuild, and it ignores source overrides | The project keeps an S3 source pointing at the pipeline's source key. |
| 4 | Pipeline did not run when created | Floci does not auto-start the first execution | I started it with `start-pipeline-execution`. |

## Floci vs Real AWS (what I saw)
| Feature | Real AWS | On Floci | Status |
| --- | --- | --- | --- |
| CodeBuild image `standard:7.0` | Cached, ready in seconds | Not on Docker Hub; needed a local stand-in | Floci limitation |
| Project `source.buildspec` as a file path | Reads that file | Treated as inline buildspec text | Floci bug |
| Build phases | Timed, with contexts on failure | All present, 0 seconds; contexts empty | Partly observed |
| Build logs in CloudWatch | Every line | Log stream created but empty | Floci limitation |
| Build artifact location | `build/usms-enrolment-build.zip` or `<pipeline>/BuildOutput/<random>.zip` | `usms-enrolment-build-<N>.zip` at the bucket root | Floci difference |
| Pipeline auto-start on create | Yes | No | Floci limitation |
| Pipeline execution | Stages transition | Works: Source → Build, Succeeded and Failed both seen | Observed |
| SourceOutput passed to CodeBuild | Yes | No; artifacts kept in memory | Floci limitation |
| `--source-type-override` | One-off override works | Ignored | Recorded, not observed |
| IAM (roles, PassRole, Deny) | Enforced | Stored, not enforced | Proved by reading |

**Observed (Path A):** the source zip layout, the four buildspec phases, the smoke tests passing and failing, an artifact naming my release (r3, r4, r5), a pre_build failure diagnosed to the phase, and two versions at one key. **Recorded but not enforced:** the build role's scope, the explicit Deny, the scoped `iam:PassRole` and the single project ARN. **Not available:** S3-triggered executions (see Exercise 4), approvals, build reports and KMS-encrypted artifacts.

## Analysis
I learned that a pipeline is really a chain of zip files in one S3 bucket, and that every stage only reads what the stage before it wrote. The buildspec lives inside the source, so changing how something is built is a normal reviewed change, not a console setting. Two separate roles (pipeline and build), joined by a conditioned `iam:PassRole`, keep each one's blast radius small. The most useful lesson was "create, perturb, read back": a green pipeline proved nothing on its own, and only the release number inside the artifact proved the pipeline used my source. Floci showed this clearly, because builds 2 to 4 reported SUCCEEDED while doing nothing at all. I only found out by looking inside the artifact.
