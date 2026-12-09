---
name: transcribe-meeting
description: Use when the user wants a meeting recording (.mkv or other video) transcribed and diarised (who said what), with screenshots, e.g. "transcribe this meeting", "transcript of <file>.mkv". Uses Amazon Transcribe in the smartfactory AWS account; European Portuguese or English, auto-detected.
---

# Transcribe a meeting

`transcribe.sh` (next to this file) extracts the audio and one frame every 10 s locally with ffmpeg, uploads only the audio to the TranscriptionStack bucket, runs Amazon Transcribe with speaker labels, writes `transcript.md`, and deletes everything it left in AWS. A 26-min meeting takes about 5–10 min.

Output lands next to the recording in `<name>-transcript/`: `transcript.md`, `transcribe.json` (raw), `frames/NNNN.jpg` (frame N = second (N-1)·10), `run.log`.

## 1. Launch (windowless, so ffmpeg/aws don't flash console windows)

PowerShell tool, with `<mkv>` as an absolute Windows path:

```powershell
$psi = [System.Diagnostics.ProcessStartInfo]::new()
$psi.FileName = 'C:\Program Files\Git\bin\bash.exe'
$psi.Arguments = '"' + "$HOME\.claude-growup\skills\transcribe-meeting\transcribe.sh" + '" "' + '<mkv>' + '"'
$psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
[System.Diagnostics.Process]::Start($psi).Id
```

## 2. Wait

PowerShell tool with `run_in_background: true`: `Wait-Process -Id <pid> -Timeout 3300`. Don't poll; you are notified when it exits.

## 3. Report

Read the last lines of `<name>-transcript/run.log`:
- `DONE <path>`: report the `transcript.md` path plus the line before it (`<turns> turns, <speakers> speakers, language <code>`) and the elapsed time from the log timestamps.
- `FAILED: AWS credentials expired…`: refresh credentials with the onecloud-aws-credentials skill (alias `smartfactory`), then relaunch.
- Any other `FAILED:` line: report it verbatim.

Speakers are labelled `spk_0`, `spk_1`, …; Transcribe doesn't know names. If the user wants names, infer them from context in the transcript and say which mapping you assumed.
