# Resource Dossier: <Name>

> Per-resource remediation memory for a live service. **Read to orient, never to trust blindly.** The Stable Profile is dated; the live resource drifts (new dependents, new config). Re-verify every dependent before acting, then update this file with what changed. Pairs with the blast-radius rule in the `remediating-security-findings` skill: *the log gives fix mechanics, never the blast radius.*

> **Filename is the durable service `<Name>`, never a live AWS id** — ids rot when a resource is replaced (a volume swap mints a new `vol-…`; an AMI rebuild / VPC move mints a new `i-…`). **Locate a dossier by the instance's Name tag / role**, not by id. Keep the live ids below current; record old→new under *Superseded ids* when you replace something.

**Identity:** <service / role one-liner>
**Current AWS ids:** instance `<instance-id>` · volume(s) `<vol-id>`   *(update on replacement)*
**Superseded ids:** <none yet · or e.g. `vol-old → vol-new` (2026-xx, ec2-03), `i-old → i-new` (rebuild)>
**Region / account:** eu-central-1 / 392936877457
**Status:** active · on-hold · resolved   ← overall current state
**Findings touched:** `<code>` `<finding-id>` (…)

---

## Stable Profile  — verified facts, re-verify before trusting

### What it is
<service, role, what runs on it, public/EIP, key network facts>

### Dependents / blast radius
| Dependent | How it connects | Resumes after fix? | Restore path | Last verified |
|---|---|---|---|---|
| <name/id> | <port/tunnel/endpoint> | <auto / manual step> | <how to bring it back; who owns it> | YYYY-MM-DD |

### Resume behaviour & caveats
- <auto-start on boot? IP/endpoint pinning? hard-won surprises the next agent must know> *(last verified: YYYY-MM-DD)*

---

## Remediation Journal  — append-only, one entry per finding/engagement (newest last)

<!-- Copy this block for each new finding worked on this resource. Never edit a resolved entry except to correct an error; promote durable learnings up into the Stable Profile instead. -->

### YYYY-MM-DD · `<finding-code>` `<finding-id>` · `<flagged-resource-id>` · Status: planned
**Recon snapshot (this engagement):** <state of the resource + dependents at the time; note anything changed vs Stable Profile>
**Plan — UNTESTED until Status: resolved:**
1. <step>
**Approval:** <awaiting · or: user approved <what>, YYYY-MM-DD>
**As-built / outcome:** <fill on execution: what actually happened, deviations from plan>
**New caveats / surprises:** <what bit us; what the next agent should expect>
**Result:** <new resource ids · old resources deleted · finding cleared YYYY-MM-DD>

---

## Cross-references
- Log pattern(s): `compliance/REMEDIATION-LOG.md` → <pattern name>
- Related dossiers: <links>
