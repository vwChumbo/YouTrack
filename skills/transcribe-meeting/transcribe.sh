#!/usr/bin/env bash
# Transcribe + diarise a meeting recording with Amazon Transcribe.
# Usage: transcribe.sh <recording.mkv>
# Writes <recording>-transcript/{transcript.md,transcribe.json,frames/,run.log} next to the input.
# Last line of run.log is "DONE <transcript.md>" or "FAILED: <reason>".
set -euo pipefail

MKV=$1
[ -f "$MKV" ] || { echo "FAILED: no such file: $MKV" >&2; exit 1; }
BASE=$(basename "$MKV"); BASE=${BASE%.*}
OUT="$(cd "$(dirname "$MKV")" && pwd)/$BASE-transcript"
mkdir -p "$OUT/frames"
exec >>"$OUT/run.log" 2>&1

export AWS_PROFILE=${AWS_PROFILE:-smartfactory} AWS_REGION=eu-west-1
# Transcribe job names allow [0-9a-zA-Z._-]; the time suffix keeps reruns unique.
NAME="$(printf '%s' "$BASE" | tr -c '0-9a-zA-Z._-' '_')-$(date +%H%M%S)"
log() { echo "$(date +%T) $*"; }
fail() { log "FAILED: $*"; exit 1; }
trap 'log "FAILED: command failed at line $LINENO"' ERR

log "start $MKV → $OUT (job $NAME)"
aws sts get-caller-identity >/dev/null 2>&1 || fail "AWS credentials expired — refresh smartfactory credentials"

stack_out() {
  aws cloudformation describe-stacks --stack-name TranscriptionStack \
    --query "Stacks[0].Outputs[?OutputKey=='$1'].OutputValue" --output text
}
BUCKET=$(stack_out BucketName)
KEY_ARN=$(stack_out KeyArn)

ff="ffmpeg -hide_banner -loglevel error -y -i"
$ff "$MKV" -vn -ac 1 -ar 16000 -c:a flac "$OUT/audio.flac" &
AUDIO=$!
$ff "$MKV" -an -vf "fps=1/10,scale=1280:-2" -q:v 3 "$OUT/frames/%04d.jpg" &
FRAMES=$!

cleanup() {
  kill "$FRAMES" 2>/dev/null || true  # no-op once frames finished
  aws s3 rm "s3://$BUCKET/in/$NAME.flac" >/dev/null 2>&1 || true
  aws s3 rm "s3://$BUCKET/out/$NAME.json" >/dev/null 2>&1 || true
  # Transcribe drops this 0-byte probe when it checks write access to the output prefix.
  aws s3 rm "s3://$BUCKET/out/.write_access_check_file.temp" >/dev/null 2>&1 || true
  aws transcribe delete-transcription-job --transcription-job-name "$NAME" >/dev/null 2>&1 || true
}
trap cleanup EXIT

wait $AUDIO || fail "ffmpeg audio extraction failed"
log "audio extracted ($(du -h "$OUT/audio.flac" | cut -f1))"

aws s3 cp "$OUT/audio.flac" "s3://$BUCKET/in/$NAME.flac" --only-show-errors
log "uploaded"
aws transcribe start-transcription-job \
  --transcription-job-name "$NAME" \
  --media "MediaFileUri=s3://$BUCKET/in/$NAME.flac" \
  --identify-language --language-options pt-PT en-US \
  --settings ShowSpeakerLabels=true,MaxSpeakerLabels=10 \
  --output-bucket-name "$BUCKET" --output-key "out/$NAME.json" \
  --output-encryption-kms-key-id "$KEY_ARN" >/dev/null
log "transcription job started"

for _ in $(seq 90); do
  STATUS=$(aws transcribe get-transcription-job --transcription-job-name "$NAME" \
    --query TranscriptionJob.TranscriptionJobStatus --output text)
  case $STATUS in
    COMPLETED) break ;;
    FAILED) fail "$(aws transcribe get-transcription-job --transcription-job-name "$NAME" \
      --query TranscriptionJob.FailureReason --output text)" ;;
  esac
  sleep 30
done
[ "$STATUS" = COMPLETED ] || fail "timeout after 45 min"
log "transcription completed"

aws s3 cp "s3://$BUCKET/out/$NAME.json" "$OUT/transcribe.json" --only-show-errors
# Frames are a nice-to-have: a failure here must not throw away a paid-for transcript.
wait $FRAMES || log "WARNING: ffmpeg frame extraction failed"
log "frames: $(ls "$OUT/frames" | wc -l)"
SUMMARY=$(python -I "$(dirname "$0")/merge.py" "$OUT/transcribe.json" "$OUT/transcript.md" "Transcript, $(basename "$MKV")")
log "$SUMMARY"
log "DONE $OUT/transcript.md"
