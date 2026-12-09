# Meeting Transcription Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A `transcribe-meeting` skill that turns a local `.mkv` into a local folder with a speaker-labelled `transcript.md`, the raw Transcribe JSON and one frame every 10 s, using Amazon Transcribe.

**Architecture:** AWS side is one KMS-encrypted S3 bucket (`TranscriptionStack`). Everything else runs locally from the skill: ffmpeg extracts audio and frames, the AWS CLI uploads the audio and drives the Transcribe job, and `merge.py` (stdlib Python) turns the JSON into `transcript.md`. The driver runs as one windowless background process.

**Tech Stack:** AWS CDK (TypeScript, jest), `@vwg-community/vws-cdk` KeyStack, Git Bash + AWS CLI v2 + ffmpeg, Python 3 stdlib.

**Spec:** `docs/superpowers/specs/2026-12-09-transcription-pipeline-design.md`

## Global Constraints

- Region `eu-west-1`, account `640664844884`, AWS profile `smartfactory`.
- Bucket encrypted with APP_PROD key via `KeyStack.getKeyFromLookup(this, 'AppKeyLookup', KeyPurpose.APP_PROD)`; block public access; enforce SSL; `RemovalPolicy.RETAIN`; expire all objects after 7 days.
- Stack tags: Environment=production, Project=Transcription, ManagedBy=CDK, Owner=a2i5giv, Purpose=Meeting-Transcription.
- Audio: `-vn -ac 1 -ar 16000` FLAC. Frames: `fps=1/10,scale=1280:-2`, JPEG, named `<mm-ss>.jpg`.
- Transcribe: `IdentifyLanguage=true`, `LanguageOptions=[pt-PT,en-US]`, `ShowSpeakerLabels=true`, `MaxSpeakerLabels=10`, output `out/<name>.json` with `OutputEncryptionKMSKeyId`=app key ARN. Poll every 30 s, give up after 45 min.
- Turn rule: same speaker and gap <4 s → same turn. Line format: `**[mm:ss] spk_N:** text`.
- `<name>` = `YYYYMMDD-HHMMSS-<sanitized basename>` (sanitized = `[A-Za-z0-9._-]` only; other chars → `-`). Output dir `<mkv dir>/<mkv basename>-transcript/`.
- After download: delete `in/<name>.flac`, `out/<name>.json` and the Transcribe job — also on failure/timeout.
- Windows: no console windows from background work. The driver is started via `ProcessStartInfo` with `CreateNoWindow=$true` (never `Start-Process -WindowStyle Hidden`); waiting uses PowerShell `Wait-Process` (no child processes).
- Commits as `José Chumbo <162104829+vwChumbo@users.noreply.github.com>`, no Claude attribution lines.

## Review Focus

1. File names with spaces and dots (`2026-12-09 11-09-54.mkv`) — every path quoted; `<name>` sanitized. Pinned in Task 3 e2e run (real file has spaces).
2. A Transcribe item without `speaker_label` (single speaker / edge items) — merge uses `spk_?` instead of crashing. Test in Task 2.
3. Empty result (silent audio, `items: []`) — merge writes a header-only `transcript.md`, exit 0. Test in Task 2.
4. Job FAILED or 45-min timeout — driver writes `FAILED: <reason>` to `run.log`, still cleans up S3 + job, exits non-zero. Pinned by the `cleanup` trap in Task 3.
5. Expired credentials — first AWS call fails; driver logs `FAILED: AWS credentials expired — refresh smartfactory credentials` and exits before ffmpeg work is wasted (credential check runs first). Task 3.

---

### Task 1: TranscriptionStack

**Files:**
- Create: `lib/transcription-stack.ts`
- Modify: `bin/youtrack-app.ts` (append stack)
- Test: `test/transcription-stack.test.ts`

**Interfaces:**
- Produces: CloudFormation stack `TranscriptionStack` with outputs `BucketName` and `KeyArn` (APP_PROD key ARN). Task 3 reads them via `aws cloudformation describe-stacks --stack-name TranscriptionStack`.

- [ ] **Step 1: Write the failing test** — `makeStack()` as in `test/automation-stack.test.ts` (env `640664844884`/`eu-west-1`). Tests:
  - `bucket is KMS-encrypted`: `AWS::S3::Bucket` has `BucketEncryption.ServerSideEncryptionConfiguration[0].ServerSideEncryptionByDefault.SSEAlgorithm === 'aws:kms'` and a `KMSMasterKeyID`.
  - `blocks public access`: all four `PublicAccessBlockConfiguration` flags `true`.
  - `enforces SSL`: `AWS::S3::BucketPolicy` has a Deny statement with `Condition: { Bool: { 'aws:SecureTransport': 'false' } }`.
  - `expires objects after 7 days`: `LifecycleConfiguration.Rules` contains `{ ExpirationInDays: 7, Status: 'Enabled' }`.
  - `retains bucket`: `DeletionPolicy: 'Retain'`.
  - `outputs BucketName and KeyArn`: `template.hasOutput('BucketName', {})`, `template.hasOutput('KeyArn', {})`.
- [ ] **Step 2:** `npx jest test/transcription-stack.test.ts` → FAIL (module not found).
- [ ] **Step 3: Implement `class TranscriptionStack extends cdk.Stack` in `lib/transcription-stack.ts`** — tags per Global Constraints; `s3.Bucket` with `encryption: KMS`, `encryptionKey: appKey`, `blockPublicAccess: BLOCK_ALL`, `enforceSSL: true`, `lifecycleRules: [{ expiration: Duration.days(7) }]`, `removalPolicy: RETAIN`; `CfnOutput`s `BucketName`, `KeyArn` (`appKey.keyArn`). Append to `bin/youtrack-app.ts`: `new TranscriptionStack(app, 'TranscriptionStack', { stackName: 'TranscriptionStack', env: { account, region: 'eu-west-1' } });`
- [ ] **Step 4:** `npx jest` → all suites PASS; `npx cdk synth TranscriptionStack` succeeds.
- [ ] **Step 5: Deploy** — `NODE_TLS_REJECT_UNAUTHORIZED=0 npx cdk deploy TranscriptionStack --profile smartfactory --require-approval never`. Expected: `UPDATE_COMPLETE`/`CREATE_COMPLETE`, outputs printed.
- [ ] **Step 6: Commit** `feat(transcription): add TranscriptionStack bucket`.

### Task 2: merge.py

**Files:**
- Create: `skills/transcribe-meeting/merge.py`

**Interfaces:**
- Produces: CLI `python -I merge.py <transcribe.json> <transcript.md> "<title>"` → writes markdown, prints `<turns> turns, <speakers> speakers, language <code>`. `python -I merge.py --selftest` → asserts, prints `selftest ok`, exit 0.
- Input shape (Transcribe): `results.items[]` each `{type: 'pronunciation'|'punctuation', alternatives:[{content}], start_time?, end_time?, speaker_label?}`; `results.language_code` (may be absent → use top-level `language_code` or `unknown`).

- [ ] **Step 1: Write `selftest()` first** with an inline sample, asserting:
  - `spk_0` "Olá" "," "tudo" (0.0–1.5) then `spk_1` "Sim" "." (2.0–2.4) → two turns; first text `Olá, tudo`, second `Sim.`.
  - same speaker with a 5 s gap → two turns; with a 3 s gap → one turn.
  - pronunciation item without `speaker_label` → speaker `spk_?`.
  - `items: []` → output is header only (`# <title>` line), zero turns.
  - turn at 754.2 s renders `**[12:34] spk_0:**`.
- [ ] **Step 2:** `python -I skills/transcribe-meeting/merge.py --selftest` → FAIL (functions not defined).
- [ ] **Step 3: Implement** `turns(items) -> list[tuple[str, float, float, str]]` (speaker, start, end, text) and `render(title, turns) -> str`, plus `main()`. Punctuation appends to the current turn's text without a leading space; pronunciation adds `" " + content` (strip at render).
- [ ] **Step 4:** selftest → `selftest ok`.
- [ ] **Step 5: Commit** `feat(transcription): add Transcribe JSON → markdown merge`.

### Task 3: Skill driver, SKILL.md, install, end-to-end run

**Files:**
- Create: `skills/transcribe-meeting/transcribe.sh`, `skills/transcribe-meeting/SKILL.md`
- Modify: `CLAUDE.md` (short "Meeting transcription" section; fix profile name note: refresh writes `smartfactory`)

**Interfaces:**
- Consumes: Task 1 outputs `BucketName`, `KeyArn`; Task 2 `merge.py` CLI.
- Produces: `bash transcribe.sh "<path.mkv>"` → creates `<out dir>`, logs to `<out dir>/run.log`, last line `DONE <path to transcript.md>` or `FAILED: <reason>`; exit 0/1.

- [ ] **Step 1: Implement `transcribe.sh`** (`set -euo pipefail`, `exec >>"$OUT/run.log" 2>&1` after creating `$OUT`), in this order:
  1. Resolve `$OUT`, `$NAME`; `aws sts get-caller-identity` → on failure `FAILED: AWS credentials expired — refresh smartfactory credentials`, exit 1.
  2. Read `BucketName`/`KeyArn` from `describe-stacks`.
  3. ffmpeg audio and frames in parallel (`&` + `wait`), `-hide_banner -loglevel error -y`.
  4. `trap cleanup EXIT` — `cleanup` deletes `in/<name>.flac`, `out/<name>.json`, `delete-transcription-job` (each `|| true`).
  5. Upload, `start-transcription-job` (job name `$NAME`), poll loop (30 s, 90 iterations), on `FAILED` log `FAILED: <FailureReason>` and exit 1; on timeout `FAILED: timeout after 45 min`.
  6. Download to `$OUT/transcribe.json`, `python -I "$(dirname "$0")/merge.py" ...` with title `Transcript, <mkv basename>`, log `DONE $OUT/transcript.md`.
- [ ] **Step 2: Write `SKILL.md`** — frontmatter `name: transcribe-meeting`, description "Use when the user wants a meeting recording (.mkv) transcribed/diarised…". Body: (a) launch command — PowerShell `ProcessStartInfo` with `FileName='C:\Program Files\Git\bin\bash.exe'`, `Arguments` = quoted `~/.claude-growup/skills/transcribe-meeting/transcribe.sh` + quoted mkv path, `CreateNoWindow=$true`, print the PID; (b) wait with the PowerShell tool, `run_in_background: true`: `Wait-Process -Id <pid> -Timeout 3300`; (c) read the last line of `run.log` and report `transcript.md` path, language, speaker count, or the failure line; (d) on credential failure, use the onecloud-aws-credentials skill (`smartfactory`) and rerun.
- [ ] **Step 3: Install** — copy `skills/transcribe-meeting/` to `C:\Users\A2I5GIV\.claude-growup\skills\transcribe-meeting\ (the active Claude config dir; the onecloud-aws-credentials skill lives there too)`.
- [ ] **Step 4: End-to-end run** on `C:\Users\A2I5GIV\Videos\2026-12-09 11-09-54.mkv` via the SKILL.md launch steps. Expected: `run.log` last line `DONE …/2026-12-09 11-09-54-transcript/transcript.md`; `frames/` has ~157 JPEGs; `transcript.md` has ≥2 speakers and Portuguese text; `aws s3 ls s3://<bucket>/ --recursive` empty; `aws transcribe list-transcription-jobs` doesn't list the job. Record wall-clock time from `run.log` timestamps. If Transcribe returns AccessDenied on S3/KMS: add a bucket policy + key grant for the developer role in Task 1's stack, redeploy, rerun.
- [ ] **Step 5: Commit** `feat(transcription): add transcribe-meeting skill` (+ CLAUDE.md note).
