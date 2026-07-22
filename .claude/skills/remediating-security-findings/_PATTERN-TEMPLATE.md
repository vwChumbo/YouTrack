# Remediation Log — Pattern Template

Copy a `## Pattern` block from below into `REMEDIATION-LOG.md` when documenting a remediation.

## Guidelines

- **Group by remediation pattern, not per-finding.** One `## Pattern` section per *fix type*.
- **Before adding a new pattern, scan existing ones.** If the new finding is the **same type** (same finding code / same fix), do **not** write a new section — just append a row to that pattern's **Findings resolved** table.
- **Only the first finding of a pattern** carries the full original chore/finding text (the canonical description). Later ones of the same type are table rows only.
- Resolution steps must be **reusable** — write them generically (placeholders like `<ami>`, `<CMK>`), not hardcoded to one resource, so the next person can re-run them.
- Record the **access path** used (which creds/role), since boundary-capped `CEMSaccesskey` can't do most remediations. Link `../ACCESS-REQUIREMENTS.md`.
- Table columns, fixed: `Finding id` · `Resource` (full `rrn::…` or ARN) · `Description` (short — what the resource actually was, e.g. "data volume of BaseEMS postgres DB instance") · `Date solved` (YYYY-MM-DD).

---

## Pattern: <short fix name> (`<finding-code>`)

**Pattern description:** <!-- 1-2 sentences. Describe the *resource type*, its key dependency or state (e.g. "snapshot backs a disabled AMI", "standalone unattached snapshot", "EBS volume attached to stopped instance"), and the fix approach that makes this pattern distinct. Focus on what an agent needs to decide: is a new finding the same fix type or a different one? Not what the canonical finding says — what actually drives the remediation path. -->

### Original finding (canonical description)

<!-- Paste the full original finding text here, verbatim, exactly as received (Detected / Resolve Until / Severity / Urgency / Currently / Expected / Reference / Id / Type). -->

------

**Resolution steps (reusable):**

1. <step>
2. <step>
3. <verify>

**CMK / key used:** <key + alias, customer-managed> — <note>.

**Access note:** <which creds/role were required>. See `../ACCESS-REQUIREMENTS.md`.

### Findings resolved with this pattern

| Finding id | Resource | Description | Date solved |
|---|---|---|---|
| `<finding-id>` | `<rrn-or-arn>` | <what the resource was> | YYYY-MM-DD |
