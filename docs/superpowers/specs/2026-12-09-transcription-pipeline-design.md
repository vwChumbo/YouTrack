# Meeting transcription with Amazon Transcribe — design

Date: 2026-12-09
Status: draft, awaiting approval

## Why

Meeting recordings (OBS `.mkv`: 1080p H.264 + one stereo AAC track, 1–3 GB)
get turned into a speaker-labelled transcript plus screenshots, which an agent
then reads to draft tickets. Today this runs locally (faster-whisper +
sherpa-onnx, CPU only): ~2 h for a 26-min meeting. Goal: the same result in
minutes by offloading transcription and diarisation to Amazon Transcribe in
account 640664844884.

**What matters most:** time-to-result, without losing transcript quality.

## Goals

1. A Claude Code skill, pointed at a local `.mkv`, produces a local folder with
   `transcript.md` (speaker + timestamp per turn), the raw Transcribe JSON, and
   one frame every 10 s.
2. ~5–10 min end-to-end for a ~30-min meeting.

## Non-goals

- Processing a raw `.mkv` uploaded to S3 by hand (the skill is the only entry point).
- Screenshots in S3 (only the local reader needs them).
- Ticket drafting, speaker naming (output keeps `spk_0`, `spk_1`), frame
  de-duplication, custom vocabulary, real-time transcription, a UI.
- Whisper/GPU path (fallback if Transcribe quality disappoints).

## Anti-goals

- Slower than ~15 min for a normal meeting.
- Leaving recordings or transcripts lying around in AWS.
- Anything violating One.Cloud SCPs (AWS-managed KMS keys, public access).

## Approaches considered

| | Approach | Trade-off |
|---|---|---|
| A | Upload `.mkv`; Step Functions → Lambda (ffmpeg) → Transcribe → Lambda (merge) | Raw `.mkv` uploads work, but uploading 1–3 GB through Zscaler can take longer than transcription; most pieces |
| B | Skill extracts audio locally; upload `.flac` triggers Step Functions → Transcribe → merge Lambda | Results in S3, raw `.flac` uploads work; still a state machine, Lambda, rule, IAM |
| **C (chosen)** | Skill extracts audio + frames locally, uploads `.flac` (~30 MB), starts the Transcribe job itself, polls, merges locally. AWS side is just a bucket | Same speed and quality, almost nothing to deploy; only the skill can produce transcripts |
| D | faster-whisper on a spot GPU | Same total time as Transcribe once spot start + 10 GB image pull are counted, most moving parts |

User picked C (and Transcribe over Whisper).

## Design

### AWS: `TranscriptionStack` (`lib/transcription-stack.ts`)

Separate stack, wired in `bin/youtrack-app.ts`, eu-west-1. Tags:
Environment=production, Project=Transcription, ManagedBy=CDK, Owner=a2i5giv,
Purpose=Meeting-Transcription.

One S3 bucket:
- Encrypted with the APP_PROD key (`KeyStack.getKeyFromLookup`, as YouTrackStack does).
- Block public access, enforce SSL, `RETAIN`.
- Lifecycle: expire all objects after 7 days (safety net; the skill deletes its
  own objects after download).
- Output: bucket name.

No Step Functions, Lambda, or bootstrap-policy change needed (`s3`/`kms` are
already in the CDK execution policy).

### Skill: `transcribe-meeting`

Source in repo `skills/transcribe-meeting/` (`SKILL.md` + scripts), installed
by copying to `~/.claude/skills/transcribe-meeting/`. AWS profile `smartfactory`
(the name the One.Cloud credential refresh writes). On `ExpiredToken`, tell the
user to refresh credentials (onecloud-aws-credentials skill) and retry.

Output dir: `<mkv dir>/<mkv basename>-transcript/`. `<name>` for S3 and the job
= `YYYYMMDD-HHMMSS-<sanitized basename>`.

Steps (one script, run as a single windowless background process per the user's
Windows rule, logging to `<out>/run.log`):

1. **Extract, in parallel** (local ffmpeg):
   - `audio.flac`: `-vn -ac 1 -ar 16000`.
   - `frames/<mm-ss>.jpg`: `-vf fps=1/10,scale=1280:-2`.
2. **Upload** `audio.flac` → `s3://<bucket>/in/<name>.flac`.
3. **Start** `aws transcribe start-transcription-job`:
   - `IdentifyLanguage=true`, `LanguageOptions=[pt-PT, en-US]` (meetings are
     entirely English or entirely European Portuguese with English terms).
   - `Settings.ShowSpeakerLabels=true`, `MaxSpeakerLabels=10`.
   - `OutputBucketName=<bucket>`, `OutputKey=out/<name>.json`,
     `OutputEncryptionKMSKeyId=<app key>`.
4. **Poll** `get-transcription-job` every 30 s until COMPLETED/FAILED; give up after 45 min.
5. **Download** `out/<name>.json` → `transcribe.json`.
6. **Merge** (Python stdlib, `merge.py`): walk `results.items`, attach
   punctuation to the preceding word, group into turns (same speaker and <4 s
   gap → same turn, the rule from the existing local `merge.py`), write
   `transcript.md` with a `**[mm:ss] spk_N:** text` line per turn.
7. **Clean up**: delete both S3 objects and the Transcribe job
   (`delete-transcription-job`).
8. Report the path to `transcript.md`, the detected language and the speaker
   count; on FAILED, report `FailureReason`.

### Permissions

The skill runs as the user's developer role (`vws-developer-role`), verified to
call Transcribe. Transcribe reads/writes S3 with the caller's permissions, so
that role also needs S3 read/write on the bucket and KMS
Encrypt/Decrypt/GenerateDataKey on the APP_PROD key. Verify on first run. If
denied, add a bucket policy and a KMS grant for the developer role in the stack.

### Tests

- `test/transcription-stack.test.ts`: bucket is KMS-encrypted with the app key,
  public access is blocked, SSL is enforced, the 7-day lifecycle is set.
- `merge.py` self-check (`python merge.py --selftest`) against a trimmed sample
  Transcribe JSON: turns split on speaker change and on a >4 s gap, and
  punctuation attaches to the previous word.
- End-to-end: run the skill on `2026-12-09 11-09-54.mkv` (26 min) and record
  the wall-clock time and the speaker count.

## Calls made (not discussed with user — check these)

- 7-day expiry, and the skill deletes its own S3 objects and job after download.
- Frames every 10 s, 1280 px wide JPEG.
- Output folder next to the `.mkv`.
- `MaxSpeakerLabels=10`.

## Left to the builder

- Script language for the skill driver (bash or Python), as long as it runs
  windowless on Windows.
- Exact name sanitization.
