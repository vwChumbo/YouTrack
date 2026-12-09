#!/usr/bin/env bash
# Offline check of transcribe.sh failure paths, with aws/ffmpeg stubbed on PATH.
# Usage: bash test_transcribe.sh   → prints "test ok" or the failing case.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir "$T/bin"

cat >"$T/bin/aws" <<'EOF'
#!/usr/bin/env bash
case "$*" in
  *"s3 cp s3://"*) cp "$STUB_JSON" "${@: -2:1}" 2>/dev/null || cp "$STUB_JSON" "$4" ;;
  *TranscriptionJobStatus*) echo COMPLETED ;;
  *describe-stacks*) echo stub ;;
esac
exit 0
EOF
cat >"$T/bin/ffmpeg" <<'EOF'
#!/usr/bin/env bash
out="${@: -1}"
case "$out" in
  *%04d.jpg) [ -n "${STUB_FRAMES_FAIL:-}" ] && exit 1; sleep "${STUB_FRAMES_SLEEP:-0}"; touch "${out%/*}/0001.jpg" "${out%/*}/../frames-finished" ;;
  *) [ -n "${STUB_AUDIO_FAIL:-}" ] && exit 1; touch "$out" ;;
esac
EOF
chmod +x "$T/bin/"*
export PATH="$T/bin:$PATH"

GOOD='{"results":{"language_code":"pt-PT","items":[{"type":"pronunciation","alternatives":[{"content":"Olá"}],"start_time":"0.0","end_time":"0.5","speaker_label":"spk_0"}]}}'

run() {  # run <case-name> <json> [env...] → sets LAST (last log line)
  local name=$1 json=$2; shift 2
  echo "$json" >"$T/$name.json"; touch "$T/$name.mkv"
  env STUB_JSON="$T/$name.json" "$@" bash "$HERE/transcribe.sh" "$T/$name.mkv"
  LAST=$(tail -n1 "$T/$name-transcript/run.log")
}
check() { case "$LAST" in *"$2"*) ;; *) echo "FAIL $1: last line '$LAST'"; exit 1 ;; esac; }

run ok "$GOOD";                       check ok "DONE"
run badjson "not json";               check badjson "FAILED"
run noframes "$GOOD" STUB_FRAMES_FAIL=1
check noframes "DONE"
grep -q "Olá" "$T/noframes-transcript/transcript.md" || { echo "FAIL noframes: no transcript"; exit 1; }
run orphan "$GOOD" STUB_AUDIO_FAIL=1 STUB_FRAMES_SLEEP=5
check orphan "FAILED"
sleep 6; [ -e "$T/orphan-transcript/frames-finished" ] && { echo "FAIL orphan: frames ffmpeg still running"; exit 1; }
echo "test ok"
