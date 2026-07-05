#!/usr/bin/env python3
import argparse
import sys
import re
from dataclasses import dataclass
from typing import List, Optional

import argostranslate.translate

TIME_RE = re.compile(r"^\d\d:\d\d:\d\d\.\d\d\d\s-->\s\d\d:\d\d:\d\d\.\d\d\d")

@dataclass
class Cue:
    idx: Optional[str]
    time: str
    text: str

def parse_vtt(path: str) -> List[Cue]:
    with open(path, "r", encoding="utf-8") as f:
        lines = [ln.rstrip("\n") for ln in f]

    cues: List[Cue] = []
    i = 0
    # header
    while i < len(lines) and lines[i].strip() != "":
        i += 1
    while i < len(lines) and lines[i].strip() == "":
        i += 1

    while i < len(lines):
        cue_id = None
        if i < len(lines) and lines[i].strip() and not TIME_RE.match(lines[i].strip()):
            cue_id = lines[i].strip()
            i += 1
        if i >= len(lines) or not TIME_RE.match(lines[i].strip()):
            break
        time_line = lines[i].strip()
        i += 1
        text_lines = []
        while i < len(lines) and lines[i].strip() != "":
            text_lines.append(lines[i])
            i += 1
        while i < len(lines) and lines[i].strip() == "":
            i += 1
        cues.append(Cue(idx=cue_id, time=time_line, text="\n".join(text_lines).strip()))
    return cues

def write_vtt(path: str, cues: List[Cue], texts: List[str]) -> None:
    with open(path, "w", encoding="utf-8") as f:
        f.write("WEBVTT\n\n")
        for c, t in zip(cues, texts):
            if c.idx is not None:
                f.write(f"{c.idx}\n")
            f.write(f"{c.time}\n")
            f.write(f"{t}\n\n")

def translate(text: str) -> str:
    # cue-by-cue translation to keep timestamps aligned
    if not text.strip():
        return ""
    return argostranslate.translate.translate(text, "en", "zh")

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--en_vtt", required=True)
    ap.add_argument("--out_zh_vtt", required=True)
    ap.add_argument("--out_bi_vtt", required=True)
    args = ap.parse_args()

    cues = parse_vtt(args.en_vtt)
    zh_texts: List[str] = []
    bi_texts: List[str] = []
    for c in cues:
        zh = translate(c.text)
        zh_texts.append(zh)
        if c.text.strip():
            bi_texts.append(c.text + "\n" + zh)
        else:
            bi_texts.append(zh)

    write_vtt(args.out_zh_vtt, cues, zh_texts)
    write_vtt(args.out_bi_vtt, cues, bi_texts)

if __name__ == "__main__":
    try:
        main()
    except Exception as e:
        print(f"ERROR: {e}", file=sys.stderr)
        sys.exit(1)
