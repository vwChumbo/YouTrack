"""Turn an Amazon Transcribe JSON (with speaker labels) into a markdown transcript.

Usage:
  python -I merge.py <transcribe.json> <transcript.md> "<title>"
  python -I merge.py --selftest
"""
import json
import sys

GAP = 4.0  # seconds of silence that starts a new turn for the same speaker


def turns(items):
    """[(speaker, start, end, text)] from Transcribe result items."""
    out = []
    for it in items:
        word = it["alternatives"][0]["content"]
        if it["type"] == "punctuation":
            if out:
                s, a, b, t = out[-1]
                out[-1] = (s, a, b, t + word)
            continue
        spk = it.get("speaker_label") or "spk_?"
        a, b = float(it["start_time"]), float(it["end_time"])
        if out and out[-1][0] == spk and a - out[-1][2] <= GAP:
            s, a0, _, t = out[-1]
            out[-1] = (s, a0, b, t + " " + word)
        else:
            out.append((spk, a, b, word))
    return out


def stamp(sec):
    sec = int(sec)
    h, m, s = sec // 3600, sec % 3600 // 60, sec % 60
    return f"{h}:{m:02d}:{s:02d}" if h else f"{m:02d}:{s:02d}"


def render(title, ts):
    lines = [f"# {title}", ""]
    lines += [f"**[{stamp(a)}] {s}:** {t}\n" for s, a, _, t in ts]
    return "\n".join(lines) + "\n"


def main(src, dst, title):
    with open(src, encoding="utf-8") as f:
        data = json.load(f)
    res = data.get("results", {})
    ts = turns(res.get("items", []))
    with open(dst, "w", encoding="utf-8") as f:
        f.write(render(title, ts))
    lang = res.get("language_code") or data.get("language_code") or "unknown"
    print(f"{len(ts)} turns, {len({s for s, *_ in ts})} speakers, language {lang}")


def selftest():
    def p(c, a, b, s="spk_0"):
        d = {"type": "pronunciation", "alternatives": [{"content": c}], "start_time": str(a), "end_time": str(b)}
        if s:
            d["speaker_label"] = s
        return d

    def pu(c):
        return {"type": "punctuation", "alternatives": [{"content": c}]}

    t = turns([p("Olá", 0.0, 0.5), pu(","), p("tudo", 1.0, 1.5), p("Sim", 2.0, 2.4, "spk_1"), pu(".")])
    assert [(s, x) for s, _, _, x in t] == [("spk_0", "Olá, tudo"), ("spk_1", "Sim.")], t
    assert len(turns([p("a", 0, 1), p("b", 6, 7)])) == 2  # 5 s gap splits
    assert len(turns([p("a", 0, 1), p("b", 4, 5)])) == 1  # 3 s gap joins
    assert turns([p("a", 0, 1, None)])[0][0] == "spk_?"
    assert turns([]) == []
    assert render("T", []).strip() == "# T"
    assert "**[12:34] spk_0:** x" in render("T", [("spk_0", 754.2, 755.0, "x")])
    print("selftest ok")


if __name__ == "__main__" and sys.argv[1:] == ["--selftest"]:
    selftest()
elif __name__ == "__main__":
    if len(sys.argv) != 4:
        sys.exit(__doc__)
    main(*sys.argv[1:])
