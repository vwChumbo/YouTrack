# Remediation Log

VW One.Cloud / cloudsecurityassurance compliance findings resolved in this account. One `## Pattern` per fix type. Match new findings on the **Pattern description**, not the code alone. Append a row for same-type findings; add a new Pattern only for a genuinely new fix approach.

**Account:** 640664844884 · **Region:** eu-west-1 · **AWS profile:** `smart-factory` (assumes `vws-developer-role`).

---

## Pattern: EOL-OS instance rebuild on newer image-factory AMI (`securityhub-inspector-in-discontinued-001`)

**Pattern description:** A live EC2 instance runs a **discontinued/EOL Amazon Linux** (e.g. AL2, EOL 2026-06-30). Fix = replace the instance with the newest supported Amazon Linux from the One.Cloud image factory (AL2023) by swapping the hardcoded AMI in CDK and redeploying. Application state lives on a **separate persistent EBS data volume** (CDK `ec2.Volume`, `removalPolicy: SNAPSHOT`) that survives instance replacement, so no data migration is needed — but the instance id changes, which breaks anything hardcoding it (here: `AutomationStack` start/stop schedules). Distinct from a standalone-snapshot or in-place-patch finding: this is a **full instance replacement of a live service** with downtime and a data-volume reattach.

### Original finding (canonical description)

```
## ⚠️ Platform End Of Life
> Detected:  02 Jul 2026 - 12:20:27 (UTC)
> Resolve Until:  09 Jul 2026 - 12:20:27 (UTC)
> Severity: MUST
> Urgency: CRITICAL

### Currently:
The Resource arn:aws:ec2:eu-west-1:640664844884:instance/i-07f47d6f9108e5bb6 contains a CRITICAL finding in region eu-west-1 that MUST be resolved, in order to fulfill compliance regulations!

### Expected:
Discontinued Operating System: This resource relies on an operating system that is discontinued and no longer actively supported or maintained by the original developer. Amazon Inspector previously provided full support for this operating system and will continue to scan impacted resources. However, any findings generated are for informational purposes only.

Reference:
Project: Smart Factory
Id: 7030a22b-a995-480b-8e7b-19a359887c9f
Type: securityhub-inspector-in-discontinued-001
```

------

**Resolution steps (reusable):**

1. **Confirm the EOL OS live:** `describe-instances` for the AMI id; via SSM `cat /etc/os-release` → note `SUPPORT_END`. Confirm the source AMI is deregistered (image factory retired it).
2. **Find the replacement AMI:** newest general x86_64 image-factory AMI (owner `879919243408`):
   `aws ec2 describe-images --owners 879919243408 --filters "Name=name,Values=IF*amzn2023*GROUP-PROD*" "Name=architecture,Values=x86_64" --query 'reverse(sort_by(Images,&CreationDate))[0]'` — pick the non-eks/non-arm64 `IF20-amzn2023-GROUP-PROD-*`. Verify `Architecture=x86_64`, `RootDeviceName` matches the CDK root device, `State=available`.
3. **Blast radius (do every time):** find every hardcoded reference to the instance id (`grep -rn i-<old>`), esp. `bin/*.ts` feeding `AutomationStack.instanceId`. Confirm data lives on a separate volume with `removalPolicy: SNAPSHOT`. **Verify the container image is actually present in ECR** (`aws ecr describe-images --repository-name <repo>`) — a running container can be serving from local docker cache while ECR is empty; a rebuild loses that cache. If ECR is missing the image, restore it (see caveat below) *before* the rebuild.
4. **Safety snapshot** of the data volume: `aws ec2 create-snapshot --volume-id <vol>` (wait `completed`).
5. **Clean cutover to avoid the CFN VolumeAttachment double-attach race:** stop instance (`stop-instances` + wait `instance-stopped`) → detach data volume (`detach-volume` + wait `volume-available`). This frees the volume so CFN's replacement attaches it to the new instance cleanly (create-new-attachment succeeds, delete-old is a no-op).
6. **Swap the AMI** in the CDK stack (`MachineImage.genericLinux({ '<region>': '<new-ami>' })`) → `NODE_TLS_REJECT_UNAUTHORIZED=0 AWS_PROFILE=smart-factory npx cdk deploy <Stack> --require-approval never`. `cdk diff` first should show only Instance + VolumeAttachment replace.
7. **Verify the new instance:** OS = AL2023 (`/etc/os-release`), data volume reattached & **not reformatted** (userData `blkid` guard; check preserved subdirs/dates), container healthy, app returns HTTP 200 on its port and loads the **existing DB** (not the setup wizard — check `api/config` 200, no wizard token).
8. **Update the hardcoded instance id** in `bin/*.ts` → `cdk deploy AutomationStack` so start/stop schedules target the new id. Update `CLAUDE.md` (instance id, private IP, AMI, OS) and the resource dossier.
9. **Confirm** finding clears on next Inspector scan (new instance is compliant; old instance already deleted by the CFN replacement). Delete the safety snapshot once satisfied.

**userData note:** the existing AL2 userData is AL2023-compatible as-is — `yum` is aliased to `dnf`, `docker` + `amazon-cloudwatch-agent` are in AL2023 repos, and no `amazon-linux-extras` is used. Verify `/var/log/cloud-init-output.log` is clean post-deploy.

**⚠️ Critical caveat — ECR image must exist before rebuild:** In this engagement ECR repo `youtrack` was **empty** — the image had already expired, and the old instance was serving only from its local docker cache. The rebuild deleted that cache → the new instance couldn't pull → service down. Recovery required re-populating ECR: pull the exact running version from Docker Hub on a workstation with both Docker Hub + ECR reach, tag `<version>` + `latest`, push. The running version is recoverable from the data volume logs (`grep "YouTrack 2026.x.y" /var/youtrack-data/logs/youtrack-stdout.log | tail -1`). **Always verify ECR has the image (step 3) before replacing the instance.**

**CMK / key used:** `200688f6-a9eb-4c64-a0d7-940b143496cd` (customer-managed, alias `alias/app-prod-key`) — data volume + snapshots inherit it. No re-encryption needed (volume reused as-is).

**Access note:** AWS profile `smart-factory` (assumes `vws-developer-role`). Full ec2/ssm/cloudformation/ecr access. SSM Session Manager for all instance interaction (no SSH). Docker Hub reachable from workstation; **not** from the instance (private-isolated + Zscaler) → ECR is the only image source for the instance.

### Findings resolved with this pattern

| Finding id | Resource | Description | Date solved |
|---|---|---|---|
| `7030a22b-a995-480b-8e7b-19a359887c9f` | `arn:aws:ec2:eu-west-1:640664844884:instance/i-07f47d6f9108e5bb6` | YouTrack EC2 instance running Amazon Linux 2 (EOL 2026-06-30); rebuilt on AL2023 `ami-085f5805b5747d769`, new id `i-00fd78a3bb460e886`. Dossier: `resources/YouTrack.md` | 2026-07-21 |

---

## Pattern: Associate CMK on an unmanaged CloudWatch log group (`cloudwatch-log-group-encrypted-with-aws-managed-kms-key`)

**Pattern description:** A CloudWatch Logs log group is encrypted with the AWS-managed key / SSE (`kmsKeyId: None`) instead of a customer-managed CMK. Key trait: the log group is **not created by our CDK** (no `LogGroup` construct references it), so there is nothing to add `encryptionKey` to — it is auto-created by an external agent (here: a CloudFormation **private resource-type handler**, `cfn-resources`, the log destination of the `vpc-share-resource` / `SharedVpc` construct from `@vwg-community/vws-cdk`). Fix = associate the existing group with the CMK in place via `aws logs associate-kms-key`. Reversible (`disassociate-kms-key`), no downtime, no teardown. Distinct from CDK-managed log groups (fix those in code with `encryptionKey`).

### Original finding (canonical description)

```
## ⚠️ CloudwatchLogs log group is encrypted with an AWS managed KMS key or with AWS SSE
> Detected:  21 Jul 2026 - 13:22:28 (UTC)
> Resolve Until:  18 Aug 2026 - 13:22:28 (UTC)
> Severity: MUST
> Urgency: MEDIUM

### Currently:
The Resource cfn-resources contains a MEDIUM finding in region eu-west-1
that MUST be resolved, in order to fulfill compliance regulations!

### Expected:
Please use AWS KMS Encryption with an AWS KMS Customer Managed Key which is under the control of Volkswagen.
You may choose a suitable Key material origin (KMS, External, CloudHSM, etc.) for your use-case.

Reference:
Project: Smart Factory
Id: 9c324f20-4778-4815-919b-d4c31e390446
Type: cloudwatch-log-group-encrypted-with-aws-managed-kms-key
```

------

**Resolution steps (reusable):**

1. **Locate the offending group:** `aws logs describe-log-groups --region <region> --query 'logGroups[].[logGroupName,kmsKeyId]' --output text` — the one with `None` is it.
2. **Confirm it is unmanaged:** `grep -rn <log-group-name>` in the repo returns nothing → not a CDK `LogGroup`; the fix is an in-place association, not a code change. (Read a few events to identify the producer — helps confirm writes will survive.)
3. **Verify the CMK already permits CloudWatch Logs:** if other groups in the same account/region already encrypt with the target CMK, its key policy already allows `logs.<region>.amazonaws.com` — the writer role needs no KMS grant (the CW Logs service encrypts on the group's behalf).
4. **Associate:** `aws logs associate-kms-key --log-group-name <name> --kms-key-id <CMK-ARN> --region <region> --profile smart-factory`.
5. **Verify:** re-run describe; `kmsKeyId` now shows the CMK ARN.

**CMK / key used:** `200688f6-a9eb-4c64-a0d7-940b143496cd` (customer-managed, alias `alias/app-prod-key`, APP_PROD). Already used by all 6 YouTrack log groups → key policy proven to allow CloudWatch Logs.

**Access note:** AWS profile `smart-factory` (assumes `vws-developer-role`) — has `logs:AssociateKmsKey` + `logs:PutRetentionPolicy`. See `../ACCESS-REQUIREMENTS.md`.

### Findings resolved with this pattern

| Finding id | Resource | Description | Date solved |
|---|---|---|---|
| `9c324f20-4778-4815-919b-d4c31e390446` | `cfn-resources` | CloudFormation private resource-type log group (`vpc-share-resource` / SharedVpc handler), auto-created unencrypted; associated CMK `200688f6`. | 2026-07-22 |

---

## Pattern: Set retention on an unmanaged CloudWatch log group (`cloudwatch-log-group-without-retention`)

**Pattern description:** A CloudWatch Logs log group has no retention policy (`retentionInDays: null` → never expires). Same unmanaged-group trait as the CMK pattern above — not created by our CDK, so fix in place with `aws logs put-retention-policy` rather than in code. VW guidance (KSU 0.0): at most 90 days unless a use-case requires longer. Trivial, reversible, no downtime. (For CDK-managed groups, set `retention` on the `LogGroup` construct instead.)

### Original finding (canonical description)

```
## ⚠️ AWS CloudwatchLogs log groups must have a retention config
> Detected:  21 Jul 2026 - 13:22:28 (UTC)
> Resolve Until:  15 Sep 2026 - 13:22:28 (UTC)
> Severity: MUST
> Urgency: MINOR

### Currently:
The Resource cfn-resources contains a MINOR finding in region eu-west-1
that MUST be resolved, in order to fulfill compliance regulations!

### Expected:
Please ensure that all your AWS Cloudwatch Logs log groups have a retention config.
We suggest to classify logs according to KSU 0.0 (at most 90 days) until otherwise required.

Reference:
Project: Smart Factory
Id: 442cc1cd-07fd-4a72-bab1-df3b3070dd11
Type: cloudwatch-log-group-without-retention
```

------

**Resolution steps (reusable):**

1. **Find groups without retention:** `aws logs describe-log-groups --region <region> --query 'logGroups[?retentionInDays==null].logGroupName' --output text`.
2. **Set retention** (≤90 per KSU 0.0): `aws logs put-retention-policy --log-group-name <name> --retention-in-days 90 --region <region> --profile smart-factory`.
3. **Verify:** re-run describe; `retentionInDays` shows the value.

**CMK / key used:** n/a (retention only).

**Access note:** AWS profile `smart-factory` (`vws-developer-role`) — has `logs:PutRetentionPolicy`. See `../ACCESS-REQUIREMENTS.md`.

### Findings resolved with this pattern

| Finding id | Resource | Description | Date solved |
|---|---|---|---|
| `442cc1cd-07fd-4a72-bab1-df3b3070dd11` | `cfn-resources` | CloudFormation private resource-type log group (`vpc-share-resource` / SharedVpc handler), never-expire; set to 90-day retention. | 2026-07-22 |

---

## Pattern: Vendor-container CVE — upgrade image to latest + delete old digest; risk-accept the unfixable remainder (`securityhub-inspector-unused-image-cve-*`)

**Pattern description:** Amazon Inspector flags one or more CVEs in **third-party libraries bundled inside a vendor Docker image** in ECR (here JetBrains YouTrack: netty, jetty, spring-web, opennlp). We cannot patch the libs — only a newer vendor release that bumps them helps. **The finding is pinned to a specific image *digest*** (`repository/youtrack/sha256:<digest>`), so it clears only when that digest leaves ECR — moving the `:latest` tag to a newer image does NOT clear a finding on the old digest. Fix = (a) upgrade the running service to the newest vendor build (via `scripts/update-youtrack-image.sh`), then (b) **delete the old vulnerable digest from ECR** to clear the digest-pinned findings, and (c) **risk-accept** any CVE with no vendor fix (e.g. spring-web CVE-2016-1000027) — it will reappear on the new digest and is covered by `docs/security-exceptions.md` under the network-isolation compensating controls. Distinct from an OS/AMI finding: this is a **container image swap on a live service**, and the major-version YouTrack upgrade runs a **one-way DB migration** (see caveats).

### Original finding (canonical description)

```
## ⚠️ CVE-2026-42581 - io.netty:netty-codec-http, io.netty:netty-codec-http
> Detected:  21 Jul 2026 - 13:22:12 (UTC)
> Resolve Until:  15 Sep 2026 - 13:22:12 (UTC)
> Severity: MUST
> Urgency: MINOR

### Currently:
The Resource arn:aws:ecr:eu-west-1:640664844884:repository/youtrack/sha256:c4800a777a54eb6e675af7130316b189ee91755ee2e797917a59e1c90cff50a1 contains a MINOR finding in region eu-west-1 that MUST be resolved, in order to fulfill compliance regulations!

### Expected:
Netty is an asynchronous, event-driven network application framework. Prior to 4.2.13.Final and 4.1.133.Final, HttpObjectDecoder strips a conflicting Content-Length header when a request carries both Transfer-Encoding: chunked and Content-Length, but only for HTTP/1.1 messages. The guard is absent for HTTP/1.0. ... request smuggling. Fixed in 4.2.13.Final and 4.1.133.Final.

Reference:
Project: Smart Factory
Id: d04ca589-381c-4df1-8081-3e83126679d2
Type: securityhub-inspector-unused-image-cve-2026-42581
```

*(Same engagement covered 3 more digest-pinned CVEs on the same image — see the table below.)*

------

**Resolution steps (reusable):**

1. **Identify the image.** From the finding, extract the ECR digest (`repository/youtrack/sha256:<digest>`). `aws ecr describe-images --repository-name youtrack` — confirm what tags it carries and whether it is the current `latest` / running image.
2. **Check for a newer vendor build.** `scripts/update-youtrack-image.sh --check-only` (or the Docker Hub tags API) → find the newest `YYYY.M.BUILD`. These CVEs only clear if the newer build actually bumps the lib (often unverifiable — the container ships an opaque bundled runtime with **no loose jars** to inspect; rely on the next Inspector scan of the new digest).
3. **Blast radius (do every time — see dossier `resources/YouTrack.md`).** A YouTrack image swap is a **container swap, not an instance replacement** → instance id unchanged → AutomationStack/SSM/`bin/*.ts` unaffected. But a **major-version bump runs a one-way DB upgrade** on the data volume → **take a fresh data-volume snapshot first** (image rollback alone can't undo it).
4. **Upgrade** (needs local Docker + Docker Hub reach; ECR repo has **immutable tags** — to move `latest` you must `batch-delete-image imageTag=latest` then re-push, not overwrite): `./scripts/update-youtrack-image.sh <new-version>` — pushes new version + `latest` to ECR, restarts the container via SSM.
5. **Major-version upgrades gate on the Configuration Wizard.** The new version boots in "upgrade mode" and **waits for an admin to confirm** the migration via `http://localhost:<fwd>/?wizard_token=<token>` (token in `docker logs youtrack` / stdout log) over an SSM port-forward. `/api/config` stays 404 until confirmed. This is a **manual admin step** — the agent cannot click it.
6. **Verify healthy:** container `Up`, HTTP root 200, `/api/config` **200**, log shows *"upgrade mode … switched off"*, data subdirs intact (existing DB, not a fresh wizard).
7. **Teardown to clear the findings (main-thread, irreversible):** re-verify the new digest is `latest`+running and the old digest is orphaned, then `aws ecr batch-delete-image --image-ids imageDigest=sha256:<old>`. **Rollback stays possible** without the ECR copy: pre-upgrade data-volume snapshot + re-pull the old version from Docker Hub.
8. **Risk-accept the remainder:** any CVE the vendor won't fix (spring-web CVE-2016-1000027) reappears on the new digest → keep/extend `docs/security-exceptions.md`. Confirm the rest cleared on the next Inspector scan; if some persist on the new digest, add them to the exception under the same compensating controls.

**🔴 One-way DB upgrade:** YouTrack `2026.1 → 2026.2` upgrades the data-volume DB irreversibly. Only a **pre-upgrade snapshot** restores the old version. Keep it until the new version is proven stable.

**CMK / key used:** n/a for the image (ECR is AES-256, AWS-managed, immutable). Data volume + snapshots use CMK `200688f6` (APP_PROD).

**Access note:** AWS profile `smart-factory` (`vws-developer-role`) — ECR read/write, SSM run-command/port-forward. Local Docker Desktop + Docker Hub reach required for the pull/push (instance itself can't reach Docker Hub — Zscaler/private-isolated). See `../ACCESS-REQUIREMENTS.md`.

### Findings resolved with this pattern

| Finding id | Resource | Description | Date solved |
|---|---|---|---|
| `d04ca589-381c-4df1-8081-3e83126679d2` | `arn:aws:ecr:eu-west-1:640664844884:repository/youtrack/sha256:c4800a777a54eb6e675af7130316b189ee91755ee2e797917a59e1c90cff50a1` | netty-codec-http CVE-2026-42581 (req-smuggling) in YouTrack `2026.1.13162`; upgraded to `2026.2.17765`, deleted old digest. Dossier: `resources/YouTrack.md` | 2026-07-22 |
| `4412ac32-5d0e-4272-b53f-8ca3728075b5` | `arn:aws:ecr:eu-west-1:640664844884:repository/youtrack/sha256:c4800a777a54eb6e675af7130316b189ee91755ee2e797917a59e1c90cff50a1` | jetty-http CVE-2026-2332 (funky-chunks req-smuggling), same image/upgrade. | 2026-07-22 |
| `19924ed0-a90e-4b83-983e-3affea29096c` | `arn:aws:ecr:eu-west-1:640664844884:repository/youtrack/sha256:c4800a777a54eb6e675af7130316b189ee91755ee2e797917a59e1c90cff50a1` | opennlp-tools CVE-2026-42027 (arbitrary class init via model manifest), same image/upgrade. | 2026-07-22 |
| `6490f9df-1af5-4675-ba96-7c4fd6170424` | `arn:aws:ecr:eu-west-1:640664844884:repository/youtrack/sha256:c4800a777a54eb6e675af7130316b189ee91755ee2e797917a59e1c90cff50a1` | spring-web CVE-2016-1000027 (deserialization RCE) — no vendor fix; old digest deleted, ACCEPTED RISK carried forward to new digest (`docs/security-exceptions.md`). | 2026-07-22 |
