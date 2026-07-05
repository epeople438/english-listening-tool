#!/usr/bin/env python3
import argparse, json, re
from pathlib import Path

def norm_name(s: str) -> str:
    """Normalize display name / matching key (keep punctuation)."""
    s = s.strip()
    s = re.sub(r"\s+", " ", s)
    s = re.sub(r"[.]+$", "", s).strip()
    return s

def norm_key_loose(s: str) -> str:
    """Loose key for matching (drop most punctuation)."""
    s = norm_name(s).lower()
    s = re.sub(r"[^a-z0-9\u4e00-\u9fff]+", "", s)
    return s

def list_files(dir_path: str, exts):
    p = Path(dir_path)
    out = {}
    if not p.exists():
        return out
    for f in p.iterdir():
        if f.is_file() and f.suffix.lower() in exts:
            stem = norm_name(f.stem)
            # store multiple keys to increase match rate
            out[stem] = f.name
            out[norm_key_loose(stem)] = f.name
    return out

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--mp3_dir", required=True)
    ap.add_argument("--pdf_dir", required=True)
    ap.add_argument("--vtt_dir", required=True)
    ap.add_argument("--out_json", required=True)
    ap.add_argument("--out_js", required=True)
    ap.add_argument("--name_map", required=True)
    args = ap.parse_args()

    mp3s = list_files(args.mp3_dir, {".mp3"})
    pdfs = list_files(args.pdf_dir, {".pdf"})

    vtt_dir = Path(args.vtt_dir)
    vtts_en = sorted([f for f in vtt_dir.glob("*.en.vtt")])

    def prefix_from_id(output_id: str) -> str:
        # remove hash suffix _xxxxxx
        m = re.match(r"^(.*)_[0-9a-fA-F]{6}$", output_id)
        if m:
            return norm_name(m.group(1))
        return norm_name(output_id)

    lessons = []
    name_map_lines = ["output_id\tmp3_file\tpdf_file\tbi_exists\tzh_exists"]

    for vf in vtts_en:
        # file name: <output_id>.en.vtt
        output_id = vf.name[:-7]  # remove ".en.vtt"
        prefix = prefix_from_id(output_id)

        # Try strict key first, then loose key.
        mp3_file = mp3s.get(prefix, "") or mp3s.get(norm_key_loose(prefix), "")
        pdf_file = pdfs.get(prefix, "") or pdfs.get(norm_key_loose(prefix), "")

        bi_file = f"{output_id}.bi.vtt"
        zh_file = f"{output_id}.zh.vtt"
        bi_exists = (vtt_dir / bi_file).exists()
        zh_exists = (vtt_dir / zh_file).exists()

        lessons.append({
            "id": output_id,
            "title": prefix,
            "audio": f"../mp3/{mp3_file}" if mp3_file else "",
            "pdf": f"../pdf/{pdf_file}" if pdf_file else "",
            "vtt_en": f"../vtt/{output_id}.en.vtt",
            # if bilingual missing, fallback to English to avoid player errors
            "vtt_bi": f"../vtt/{bi_file}" if bi_exists else f"../vtt/{output_id}.en.vtt",
        })

        name_map_lines.append(f"{output_id}\t{mp3_file}\t{pdf_file}\t{int(bi_exists)}\t{int(zh_exists)}")

    Path(args.out_json).write_text(json.dumps(lessons, ensure_ascii=False, indent=2), encoding="utf-8")
    Path(args.out_js).write_text("window.LESSONS = " + json.dumps(lessons, ensure_ascii=False) + ";", encoding="utf-8")
    Path(args.name_map).write_text("\n".join(name_map_lines) + "\n", encoding="utf-8")

if __name__ == "__main__":
    main()
