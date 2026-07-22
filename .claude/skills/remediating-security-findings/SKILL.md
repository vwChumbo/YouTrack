---
name: remediating-security-findings
description: Use when given a VW One.Cloud / cloudsecurityassurance compliance finding — a markdown block with a finding code (ec2-08, ec2-03, ...), a `rrn::` resource, Severity/Urgency, Resolve Until, and a Reference Id/Type — that must be investigated and remediated.
---

# Remediating Security Findings

## Overview

Workflow for resolving a VW One.Cloud / cloudsecurityassurance compliance finding in an AWS account. Core principle: **check the remediation log before investigating from scratch — if we've solved this finding type before, reuse the proven steps; if not, investigate, get user buy-in on a plan, execute, then record the new pattern.**

The log is the memory. Never let it go stale: nothing is "done" until it's written to `compliance/REMEDIATION-LOG.md`.

## Input format

Findings arrive as a markdown block:
- `## ⚠️ <code> - <title>` (code e.g. `ec2-08`, `ec2-03`)
- `Detected` / `Resolve Until` / `Severity` (MUST/SHOULD) / `Urgency` (MAJOR/...)
- **Currently:** names the resource as a `rrn::<service>:<region>:<account>:<hash>:<resource-id>` — extract the real AWS id (e.g. `snap-...`, `vol-...`) from the tail.
- **Reference:** `Id:` (the finding id, a UUID) and `Type:` (a UUID grouping the finding kind).

Extract before acting: **finding code, AWS resource id, region, finding Id (UUID), Resolve Until.**

## Workflow

```mermaid
flowchart TD
    A[Parse finding] --> B[Preliminary investigation]
    B --> C{Match in REMEDIATION-LOG.md?}

    %% known pattern — delegate reversible work to subagent
    C -->|known pattern| D[Dispatch Sonnet subagent — reversible steps only]
    D --> E{Subagent question or checkpoint?}
    E -->|yes| F[Relay to user, send answer back to subagent]
    F --> E
    E -->|no / finished| G[Subagent hands manifest — new IDs + old to delete + evidence]

    %% new kind — main thread investigates + executes
    C -->|new kind| H[Full investigation]
    H --> I[Offer suggestions + make plan]
    I --> J{User approves plan?}
    J -->|yes| K[Execute reversible work — main thread]
    J -->|no / revise| I

    %% shared teardown — MAIN ONLY, gated
    G --> L[Main RE-VERIFIES replacement independently]
    K --> L
    L --> M{User approves teardown?}
    M -->|yes + safe| N[Main deletes old resource — IRREVERSIBLE]
    M -->|not safe / hold| L
    N --> O[Write to log]
```

1. **Parse** the finding (above).
2. **Account.** Read `CLAUDE.md` for the AWS profile name and account ID to use. If not documented there, ask the user before proceeding. Verify with `aws sts get-caller-identity --profile <profile>` to confirm you're in the right account before acting.
3. **Preliminary investigation** (read-only): inspect the resource and **what depends on it** (a snapshot may back an AMI; a volume may be attached to a running instance; a key may encrypt a live vault). Surprises here change the plan.
   - **If the resource is a live service and the fix needs downtime or equivalent disruption** (in-use volume on a running instance, key in active use, anything requiring stop/detach/swap/restart or a cutover): before planning, investigate the **downtime blast radius** until you can guarantee every dependent comes back to a working state — *as if nothing changed*. Knowing the pattern's mechanics is not enough; recognising "downtime needs approval" is not enough. Inspect the service itself (SSM, config files, live connections — don't trust the resource name) to establish:
     - **Who/what depends on it** — every consumer, peer, client, downstream service.
     - **How each dependent resumes after the fix** — does the service auto-start on boot? do clients auto-reconnect, or are they pinned to something the fix changes (IP, hostname, endpoint)? what manual step, if any, restores each?
     - **What the fix itself alters that breaks dependents** (e.g. stop/start drops an auto-assigned public IP → clients pinned to it break) and how to neutralise it first (pin an Elastic IP / stable DNS, etc.).
     - **A confirmed restore path for every dependent.** Any dependent you cannot bring back yourself (needs a client/owner action, or is unreachable) is a **blocker** → surface it; consider holding (dossier `Status: on-hold`) until resolved.

     **The log gives you the fix mechanics, never the blast radius.** Dependents are unique to each resource and must be investigated fresh **every time**, even when the pattern is a known match — a documented fix never substitutes for this per-resource pass. Do it before you delegate or execute.

   - **Resource dossier (live-service findings).** The dossier is `compliance/resources/<Name>.md`, keyed by the **durable service Name** — **locate it by the instance's Name tag / role, not by a live AWS id** (ids rot: a volume swap mints a new `vol-…`, a rebuild/VPC-move a new `i-…`). **If one exists**, read it to orient cheaply — but it is a **dated hypothesis**, not current truth: re-verify every dependent live and **update the Stable Profile** (incl. the **Current AWS ids**) with anything changed. Never reuse a prior plan blindly — live state moves. **If none exists**, create one from `_RESOURCE-DOSSIER-TEMPLATE.md`. Either way, record this finding as a **new Remediation Journal entry** (`Status: planned`) — the new plan is UNTESTED and stays clearly separate from the proven history in the Stable Profile.
4. **Check the log.** Read `compliance/REMEDIATION-LOG.md`. For each `## Pattern` with the same finding code, read its **Pattern description** — the description captures resource type, key dependency, and fix approach. Match on substance, not just code: two `ec2-08` findings are different patterns if one backs an AMI and the other is standalone.
   - **Known pattern (match) → delegate.** Dispatch a Sonnet-class subagent to execute that pattern's documented reusable steps against this resource. You (the main thread) stay the orchestrator — see **Delegating a known pattern** below.
   - **No match → full investigation** (stay on the main thread): root cause, dependencies, blast radius. Then **offer the user remediation options** (trade-offs: preserve vs retire, downtime, which CMK), and **make a plan**. Get explicit approval before executing. For a live-service finding the plan lives in the dossier's open Journal entry — **record the user's explicit approval there** (`Status: approved`) before executing.

### Delegating a known pattern

**Division of labour: the subagent does only REVERSIBLE work; the main thread does every IRREVERSIBLE delete.** The bright line is irreversibility (`delete-volume` / `delete-snapshot` / `deregister-image`), not "disruptive." A detached old volume is recoverable; a deleted one is not. The subagent freely builds the compliant replacement (snapshot, copy, encrypt, create, tag) and may run the disruptive-but-reversible swap (stop/detach/attach/start) once the user has approved the downtime — but it never destroys the old resource.

Dispatch a subagent with `model: sonnet` (subagent_type `general-purpose`). Its prompt = the finding block + the matched pattern name + this instruction set:

- **Run the pattern's reversible steps** on this resource, using the configured AWS profile. Verify each step with command output.
- **Confirm the resource still matches the pattern before mutating.** If preliminary checks diverge (e.g. a "standalone snapshot" pattern but the snapshot backs an AMI), STOP and bubble up — it may be a different pattern.
- **The subagent must NEVER delete/deregister anything**, and must NOT invent answers to open questions. For a disruptive-but-reversible step (stop instance, detach/attach, edit shared infra like backup plans) it **ends its turn** with a checkpoint request (what it verified + what it's about to do) and waits for approval.
- **Finish with a MANIFEST, not a delete.** When the replacement is built, verified, and (if applicable) swapped in + the app confirmed healthy, the subagent ends with a structured handoff: new resource IDs, interim snapshots, the **exact old resources to delete**, and its verification evidence. It does not delete them.
- **Bubble-up loop:** when the subagent ends with a question/checkpoint, relay it to the user (use AskUserQuestion for confirmations), then continue the *same* subagent via **SendMessage** with the answer — context stays intact. If SendMessage is unavailable (agent-teams off), re-dispatch a fresh subagent passing the accumulated facts/plan. Repeat until it hands the manifest.

### Teardown — main thread only (irreversible)

Both paths converge here. Do NOT delegate this.

5a. **Re-verify the replacement independently** — with your *own* commands, do not trust the manifest's claims: new resource shows `Encrypted: true` + correct CMK, is attached/in the right place, and the app/DB is healthy; and the **old resource is truly orphaned** (detached, not referenced by any AMI/block-device-mapping/backup selection).
5b. **Get the user's explicit go** for the deletion (show what you verified + exactly what you'll delete).
5c. **Delete** the old resource + interim snapshots (`delete-volume` / `delete-snapshot` / `deregister-image`). This is what clears the finding.

For a **new-kind** finding (no subagent), the main thread does the reversible execution itself per the approved plan, then the same teardown.

6. **Confirm with the user** the finding is actually resolved.
7. **Write to the log (and dossier) — required, this is the finish line.**
   - **Brand-new kind of finding** → add a new `## Pattern` section using `.claude/skills/remediating-security-findings/_PATTERN-TEMPLATE.md`:
     - **Pattern description (required):** 1-2 sentences. State the *resource type*, its key dependency or state (e.g. "snapshot backs a disabled AMI", "standalone unattached snapshot"), and the fix approach that makes this distinct from other patterns with the same code. Write what an agent needs to decide "same pattern or different?" — not what the canonical finding says.
     - Paste the **full original finding text** as the canonical description.
     - Write the **reusable** resolution steps.
     - Add the first table row.
   - **Same kind as an existing pattern** → do **not** duplicate; **append one row** to that pattern's *Findings resolved* table: `Finding id` (UUID) · `Resource` (full `rrn::…`) · `Date solved` (YYYY-MM-DD).
   - **Live-service findings also update the dossier (required).** Finalise the open Journal entry (as-built outcome, new caveats, `Status: resolved`), promote durable new facts into the Stable Profile, and fill the **Dossier** link in the log row. **If the fix replaced the instance or a volume, update the Identity block** — set the new `vol-…`/`i-…` as current and record the old→new under *Superseded ids* (the filename stays the Name). Not done until **both** the log row and the dossier are written.

## Project-specific facts

- **Account / region / AWS profile:** read from `CLAUDE.md`. If not there, ask the user.
- **Log:** `compliance/REMEDIATION-LOG.md`. **Template:** `.claude/skills/remediating-security-findings/_PATTERN-TEMPLATE.md`.
- **Resource dossiers:** `compliance/resources/<Name>.md` — one per live service, keyed by the **durable service Name** (not a live AWS id, which rots on replacement); live ids are maintained *inside* (Identity block). Holds the blast radius + gated plans + as-built caveats. **Template:** `.claude/skills/remediating-security-findings/_RESOURCE-DOSSIER-TEMPLATE.md`. The dossier's `Status: on-hold` carries findings awaiting a client decision (this replaces the old `PENDING-*.md` convention — a dossier is the same thing, generalised and persistent). Only live-service / downtime findings need a dossier; trivial fixes (e.g. a standalone snapshot) just get a log row.
- **CMK for re-encryption:** read from `CLAUDE.md` (look for a CMK / key alias table). If not documented, ask the user — never assume or reuse a CMK from a previous finding without confirming it applies here.

## Common mistakes

- Writing to the log before the user confirms done, or skipping the log entirely. The log is the deliverable.
- Matching patterns by finding code alone — two findings with the same code can be different patterns (e.g. AMI-backed vs standalone snapshot). Read the **Pattern description** to decide.
- Creating a new `## Pattern` for a finding code that already has one with the same fix approach — append a row instead.
- Omitting the **Pattern description** when creating a new pattern — without it, the next agent can't tell patterns apart.
- Recording only the AWS id in the table — record the **full `rrn::`** resource string from the finding.
- Running irreversible steps without a checkpoint, or claiming success without command-output evidence.
- Delegating a *new* (unmatched) finding to a subagent — only **known** patterns are delegated; new ones stay on the main thread for investigation + planning.
- Letting the delegated subagent perform irreversible steps or answer its own open questions — it must bubble up; you relay to the user and confirm.
- **Letting the subagent delete/deregister the old resource.** The subagent only builds + verifies + hands a manifest; the main thread does every irreversible delete after its own re-verification.
- **Trusting the manifest instead of re-verifying.** The point of main-thread teardown is the independent check — re-run the describe commands yourself (new resource compliant; old resource orphaned) before deleting.
- **Treating "downtime needs approval" as the whole story for a live service.** Before planning the fix, investigate the downtime blast radius until you can guarantee every dependent resumes to a working state *as if nothing changed* — who depends on it, how each reconnects, what the fix alters (IP/hostname/endpoint), and a restore path for each. A dependent you can't restore yourself = blocker → hold (dossier `Status: on-hold`).
- **Trusting a resource dossier as current truth.** It's the last engagement's state + caveats, dated — re-verify every dependent live and update it. New dependents get added; configs drift. Read it to orient, never to skip the fresh blast-radius pass.
- **Blending a new untested plan into the dossier's proven history.** The new finding's plan goes in a **new Journal entry** (`Status: planned`, UNTESTED); only verified facts land in the Stable Profile. Keep the trust boundary clean.
- **Finishing a live-service finding without updating the dossier** (or only writing the log). Not done until both the log row and the dossier's Journal entry + Stable Profile are written.
