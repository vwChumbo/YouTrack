# Resource Dossier: YouTrack

> Per-resource remediation memory for a live service. **Read to orient, never to trust blindly.** The Stable Profile is dated; the live resource drifts. Re-verify every dependent before acting, then update this file with what changed.

> **Filename is the durable service `<Name>`, never a live AWS id.** Locate by the instance's Name tag / role (`Project: YouTrack`), not by id. Keep live ids below current; record old→new under *Superseded ids*.

**Identity:** YouTrack issue tracker — single EC2 (t3.medium), Docker container from ECR, data on a separate persistent EBS volume. One.Cloud Smart Factory project.
**Current AWS ids:** instance `i-00fd78a3bb460e886` · data volume `vol-0d31bbd6c66c63b92` · private IP 192.168.149.120   *(update on replacement)*
**Superseded ids:** `i-07f47d6f9108e5bb6 → i-00fd78a3bb460e886` (2026-07-21, AL2023 rebuild, EOL finding 7030a22b — old root vol `vol-09d47935626b75b3d` deleted with it). Data volume `vol-0d31bbd6c66c63b92` unchanged (reattached).
**Region / account:** eu-west-1 / 640664844884
**AWS profile:** `smart-factory` (assumes `vws-developer-role`)
**Status:** resolved  (7030a22b EOL cleared; 4× CVE findings remediated via 2026.2 upgrade + old-digest delete — clear on next scan)
**Running version:** YouTrack **2026.2.17765** (ECR digest `052b6f…`) since 2026-07-22 *(was 2026.1.13162)*
**Findings touched:** `securityhub-inspector-in-discontinued-001` `7030a22b…` (EOL OS — AL2) · `securityhub-inspector-unused-image-cve-*` `d04ca589` netty / `4412ac32` jetty / `19924ed0` opennlp / `6490f9df` spring (vendor-container CVEs on old image digest `c4800a`)

---

## Stable Profile  — verified facts, re-verify before trusting

### What it is
- EC2 t3.medium (x86_64, 4GB RAM — t3.small OOMs), PRIVATE_ISOLATED subnet, private IP only (no public IP, One.Cloud SCP), port 8080.
- Runs single Docker container `youtrack` from `640664844884.dkr.ecr.eu-west-1.amazonaws.com/youtrack:latest`, `--restart=always`. **Currently 2026.2.17765.** ECR tags are **IMMUTABLE** (move `latest` via delete-then-push, not overwrite). ECR holds only the current digest — old versions deleted after upgrade to clear digest-pinned Inspector CVE findings.
- **Data lives on a separate 50GB gp3 EBS volume** (`vol-0d31bbd6c66c63b92`), mounted `/var/youtrack-data`, subdirs data/conf/logs/backups → bind-mounted into container (UID/GID 13001). Encrypted with CMK `200688f6-a9eb-4c64-a0d7-940b143496cd` (APP_PROD). Tagged `Backup: weekly-dlm`. This volume is a **standalone CDK `ec2.Volume` with `removalPolicy: SNAPSHOT`** → survives instance replacement.
- Root volume 30GB gp3, part of instance BlockDeviceMappings (disposable — no app state).
- IaC: AWS CDK. `lib/youtrack-stack.ts` (instance, AMI hardcoded via `MachineImage.genericLinux`, userData), `lib/automation-stack.ts` (start/stop schedules + DLM), instance id **hardcoded** in `bin/youtrack-app.ts`.
- Access: **SSM Session Manager only** (no SSH), by **instance-id** (port-forward 8080). Private IP is not the access key → IP changes are cosmetic.

### Dependents / blast radius
| Dependent | How it connects | Resumes after fix? | Restore path | Last verified |
|---|---|---|---|---|
| Smart Factory users | SSM port-forward to instance-id → localhost:8080 | manual (re-run SSM with new instance-id) | new id in stack outputs / CLAUDE.md; self-serve | 2026-07-21 |
| AutomationStack start/stop schedules | explicit `InstanceIds:[<id>]` in EventBridge Scheduler input, id hardcoded `bin/youtrack-app.ts` | **NO — breaks on new id** | update `bin/youtrack-app.ts` + `cdk deploy AutomationStack` | 2026-07-21 |
| DLM weekly snapshots | targets volume by tag `Backup: weekly-dlm` (not instance) | auto (tag follows volume) | none needed | 2026-07-21 |
| YouTrack DB / config | on data volume, bind-mounted into container | auto (volume reattaches, container restarts) | none needed if volume preserved | 2026-07-21 |

### Resume behaviour & caveats
- **🔴 LANDMINE — ECR must hold the YouTrack image or a rebuild loses the service.** A running container serves from the instance's **local docker cache**; ECR can be empty and the live instance never notices. On 2026-07-21 ECR repo `youtrack` was empty (image expired) — the AL2023 rebuild deleted the old cache → new instance couldn't pull → outage. Recovery: pull exact version from Docker Hub on workstation → tag `<ver>`+`latest` → push to ECR. **Before ANY instance replacement / DLM restore, verify `aws ecr describe-images --repository-name youtrack` is non-empty.** Running version is recoverable from `/var/youtrack-data/logs/youtrack-stdout.log`. Consider hardening the ECR lifecycle policy so `:latest` is never expired.
- Container auto-starts on boot: userData runs `docker run` + `--restart=always`. New instance = full userData replay (which pulls `:latest` from ECR). *(verified 2026-07-21)*
- **All 4 data subdirs must persist** — missing conf → YouTrack shows setup wizard on replacement, loses DB link. Guaranteed by the separate volume.
- userData `mkfs` is guarded by `blkid` → **never reformats an already-formatted data volume**. Safe across replacements.
- Data volume + instance must share AZ (eu-west-1a). CDK subnet selection is deterministic (first PRIVATE_ISOLATED) → same AZ on rebuild. Verify on each replacement.
- Instance id is **hardcoded in `bin/youtrack-app.ts`** (no CustomResource lookup — Lambda SCP blocks it). Every instance replacement requires a manual id update + AutomationStack redeploy. *(verified 2026-07-21)*

---

## Remediation Journal  — append-only, one entry per finding/engagement (newest last)

### 2026-07-21 · `securityhub-inspector-in-discontinued-001` `7030a22b-a995-480b-8e7b-19a359887c9f` · `i-07f47d6f9108e5bb6` · Status: resolved
**Recon snapshot (this engagement):** Instance running, OS = Amazon Linux 2, `/etc/os-release` `SUPPORT_END 2026-06-30` (EOL, discontinued — matches finding). Source AMI `ami-0b434d403262ef6c7` now deregistered (image factory retired it). Container healthy (`Up 2 hours`), data volume mounted (`/dev/nvme1n1` → `/var/youtrack-data`, 107M used of 50G). Data volume `vol-0d31bbd6c66c63b92` in-use, encrypted CMK, DLM snapshots current (latest 2026-07-17). No integrations beyond SSM users.
**Fix approach:** Replace AL2 with newest image-factory Amazon Linux (**AL2023**, `ami-085f5805b5747d769` = `IF20-amzn2023-GROUP-PROD-20260710220217-AMI`, x86_64, root /dev/xvda). AL2023 is newest Amazon Linux in factory — no AL2/2025+ exists. userData is AL2023-compatible as-is (`yum`→dnf alias, docker + cloudwatch-agent in AL2023 repos, no `amazon-linux-extras`).
**Plan — UNTESTED until Status: resolved:**
1. Fresh snapshot of `vol-0d31bbd6c66c63b92` (safety net beyond DLM).
2. Stop old instance (clean unmount).
3. Detach data volume from old instance → `available` (avoids CFN double-attach race on replacement).
4. Swap AMI in `lib/youtrack-stack.ts` → `cdk deploy YouTrackStack`. New AL2023 instance boots, reattaches volume (no reformat), container starts, DB reconnects.
5. Verify: volume mounted, container healthy, YouTrack UI reachable, cloud-init clean.
6. Update `bin/youtrack-app.ts` instance id → `cdk deploy AutomationStack`.
7. Update CLAUDE.md (instance id, private IP, AMI id + comment).
8. Confirm finding clears on next Inspector scan; delete safety snapshot.
**Approval:** user approved "run now", 2026-07-21.
**As-built / outcome:** Executed as planned. Safety snapshot `snap-069c932c87eee1a23` taken. Stopped + detached data volume → clean cutover (CFN VolumeAttachment replaced with zero double-attach conflict — create-new attached, delete-old no-op). `cdk deploy YouTrackStack` swapped AMI → new instance `i-00fd78a3bb460e886` (AL2023 2026.12), 62s. Data volume reattached un-reformatted (all 4 subdirs + dates preserved). AL2023 userData ran clean (docker-25.0.16 via dnf, cloudwatch-agent, mount, ECR login all OK). Then `bin/youtrack-app.ts` id updated → `cdk deploy AutomationStack` (schedules retargeted). CLAUDE.md updated.
**New caveats / surprises:** **ECR repo `youtrack` was EMPTY** — `docker run` in userData failed (`manifest unknown`), cloud-init errored, no container. Old instance had been serving from local docker cache only; rebuild deleted it → outage. NOT an AL2023 problem (AL2023 worked perfectly). Also hit a hung local Docker Desktop engine mid-recovery (user restarted it). Recovery: identified running version `2026.1.13162` from data-volume logs → pulled `jetbrains/youtrack:2026.1.13162` from Docker Hub → pushed to ECR as `2026.1.13162`+`latest` → `docker run` on new instance via SSM. YouTrack came up HTTP 200, `api/config` 200, existing DB (no wizard). See LANDMINE note in Stable Profile.
**Result:** New instance `i-00fd78a3bb460e886` (AL2023, `ami-085f5805b5747d769`). Old `i-07f47d6f9108e5bb6` + its root volume deleted by CFN replacement. Data volume `vol-0d31bbd6c66c63b92` preserved. ECR repopulated (`latest`+`2026.1.13162`). Safety snapshot `snap-069c932c87eee1a23` retained (extra insurance post-incident). Finding cleared 2026-07-21 (compliant OS; flagged instance gone).

### 2026-07-22 · 4× `securityhub-inspector-unused-image-cve-*` · image `sha256:c4800a…` (`2026.1.13162`) · Status: planned
**Findings:** `d04ca589` netty-codec-http CVE-2026-42581 (req-smuggling, fixed netty 4.1.133.Final) · `4412ac32` jetty-http CVE-2026-2332 (funky-chunks req-smuggling) · `19924ed0` opennlp-tools CVE-2026-42027 (arbitrary class init via model manifest) · `6490f9df` spring-web CVE-2016-1000027 (deserialization RCE — **already ACCEPTED RISK**, `docs/security-exceptions.md`, vendor won't fix). All MINOR / MUST / resolve-by 2026-09-15.
**Recon snapshot (this engagement):** ECR holds ONE image `c4800a…` tagged `latest`+`2026.1.13162` (pushed 2026-07-21) — the current running image, NOT a stale leftover ("unused-image" is Inspector terminology). Docker Hub latest = `2026.2.17765` (2026-07-15, feature track); latest 2026.1 maintenance = `2026.1.13874`. CVEs are in **JetBrains vendor-bundled jars** (netty/jetty/spring/opennlp) — unpatchable by us; only a newer YouTrack build that bumps them clears the non-spring three (unverified whether 2026.2 does). Instance `i-00fd78a3bb460e886` running, data volume `vol-0d31bbd6c66c63b92` in-use eu-west-1a, local Docker Desktop up.
**Fix approach (user chose: upgrade to 2026.2 feature track):** Swap the ECR image `latest` → `2026.2.17765` and restart the container (via `scripts/update-youtrack-image.sh 2026.2.17765`). **Container swap, NOT instance replacement** → instance id unchanged → AutomationStack/SSM/`bin/*.ts` all unaffected (blast radius far smaller than the AL2023 rebuild). Spring CVE will persist regardless → extend the existing risk-acceptance exception to cover it (+ any of the other 3 still flagged post-scan).
**🔴 Key risk — one-way DB upgrade:** YouTrack 2026.1 → 2026.2 upgrades the data-volume DB on first start; **not reversible to 2026.1**. Image rollback (ECR still holds `2026.1.13162`) does NOT undo it → only a pre-upgrade data-volume snapshot restores 2026.1. Hence fresh snapshot before the restart is mandatory.
**Plan — UNTESTED until Status: resolved:**
1. Confirm ECR still holds `2026.1.13162` (rollback image) — done, present.
2. **Fresh safety snapshot** of `vol-0d31bbd6c66c63b92`, wait `completed`.
3. Pull `jetbrains/youtrack:2026.2.17765` on workstation → push to ECR as `2026.2.17765` + move `latest`. (Reversible: `latest` can be moved back.)
4. **CHECKPOINT (downtime):** restart container on `i-00fd78a3bb460e886` via SSM → picks up 2026.2. Triggers one-way DB upgrade.
5. Verify: container `Up`, YouTrack HTTP 200, `api/config` 200 (existing DB, NOT setup wizard), version = 2026.2.17765, data intact.
6. Extend `docs/security-exceptions.md` for spring CVE-2016-1000027 (new finding id `6490f9df`) + any other CVE still flagged on next Inspector scan.
7. Update remediation log + this dossier; delete pre-upgrade safety snapshot once satisfied.
**Approval:** approach approved (upgrade to 2026.2); execution/downtime "run now" approved 2026-07-22.
**As-built / outcome (Status: resolved):** Executed as planned. Safety snapshot `snap-03d58b9744b3cc820` taken (completed) on `vol-0d31bbd6c66c63b92`. Pulled `jetbrains/youtrack:2026.2.17765` (Docker Hub, digest `54d25c…`) on workstation → pushed to ECR as `2026.2.17765` (ECR manifest digest `052b6f…`). **ECR tags are IMMUTABLE** — `latest` push was rejected; moved it via `batch-delete-image imageTag=latest` then re-push. Restarted container via SSM (SSM cmd `32fe6f5e…`): pulled `latest`, `docker run` new container. YouTrack booted in upgrade mode `2026.1.13162 → 2026.2.17765`.
**Manual step (agent could not do):** major-version upgrade **gated on the Configuration Wizard** — booted to `/?wizard_token=…`, `/api/config` 404, waited for admin confirm. User confirmed via SSM port-forward. Then log logged *"Upgrade mode … switched off"*, `/api/config` → 200.
**Verified:** container `Up`, HTTP root 200, `/api/config` 200, version 2026.2.17765, data intact (`hub`/`internal`/`youtrack`, 52M — existing DB, no fresh wizard). Instance id **unchanged** `i-00fd78a3bb460e886` (container swap ≠ instance replacement) → AutomationStack/SSM/`bin/*.ts`/user's `~/.bashrc youtrack` alias all still valid, nothing to update.
**Teardown:** re-verified new digest = latest+running, old digest orphaned, snapshot completed → deleted old digest `sha256:c4800a…` (`2026.1.13162`) from ECR. This clears the 4 digest-pinned findings on next Inspector scan. ECR now holds only `052b6f` (`2026.2.17765`+`latest`).
**New caveats / surprises:** (1) **Container has ZERO loose jars** — 2026.2 ships an opaque bundled runtime (jlink/custom image); can't verify bundled netty/jetty/opennlp/spring versions by inspection → rely on next Inspector scan of the new digest. (2) **ECR immutable tags** — moving `latest` requires delete-then-push, not overwrite. (3) **Findings are digest-pinned** — clearing them required deleting the old image, not just re-tagging `latest`.
**Result:** YouTrack upgraded `2026.1.13162 → 2026.2.17765` in place, healthy, existing DB migrated (one-way). Old ECR digest deleted → 4 CVE findings (`d04ca589` netty, `4412ac32` jetty, `19924ed0` opennlp, `6490f9df` spring) clear on next scan. **spring CVE-2016-1000027 will reappear on the new digest** (no vendor fix) → remains ACCEPTED RISK per `docs/security-exceptions.md`. If netty/jetty/opennlp persist on `052b6f` after next scan, add them to the same exception. Pre-upgrade snapshot `snap-03d58b9744b3cc820` **RETAINED** as DB-level rollback until 2026.2 proven stable.

---

## Cross-references
- Log pattern(s): `compliance/REMEDIATION-LOG.md` → EOL OS instance rebuild (`securityhub-inspector-in-discontinued-001`); Vendor-container CVE — upgrade image + delete old digest (`securityhub-inspector-unused-image-cve-*`)
- Risk acceptance: `docs/security-exceptions.md` → spring-web CVE-2016-1000027 (vendor won't fix; survives version upgrades)
- Related dossiers: none
