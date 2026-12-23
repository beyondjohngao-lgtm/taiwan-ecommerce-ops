#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""把 ocr_timeline 的逐帧命中聚成候选字幕段（时间 + 像素框 + 文本）。

用法:
  python3 ocr_to_candidates.py <ocr.json> [<candidates.json>] [选项]

输出 JSON:
  {"source","width","height","fps","frames",
   "candidates":[{"id":"c1","text":"...","zh":"","sf":48,"ef":138,
                  "start":1.6,"end":4.6,"nFrames":91,"box":[x0,y0,x1,y1],"conf":0.98}]}

字段:
  sf/ef   起止帧号（含），与 render_subtitle 配置的 sf/ef 一致
  start/end 起止秒（= sf/fps, ef/fps）
  box     像素框 [x0,y0,x1,y1]，左上角为原点（即 config 里 line.box 直接可用）
  text    该段出现次数最多的 OCR 原文（需人工核对，OCR 会有错字）
  zh      留空，由 zh_convert.js --json 填充

只做「聚合」，不做「判断」：同形字是否保留、错字修正、译文用词，全部留给人工/agent 审核。
"""
import argparse
import json
import re
import sys
from collections import Counter
from statistics import median


def norm(t):
    return re.sub(r"\s+", "", t)


def center(b):
    return ((b[0] + b[2]) / 2.0, (b[1] + b[3]) / 2.0)


def main():
    ap = argparse.ArgumentParser(description="OCR 命中 → 候选字幕段")
    ap.add_argument("ocr_json")
    ap.add_argument("out_json", nargs="?")
    ap.add_argument("--min-conf", type=float, default=0.30, help="低于该置信度的命中丢弃（默认 0.30）")
    ap.add_argument("--min-frames", type=int, default=3, help="不足该帧数的短命中去掉（默认 3）")
    ap.add_argument("--max-gap", type=int, default=6, help="同文本间隔超过该帧数切成两段（默认 6）")
    ap.add_argument("--box-jump", type=float, default=None, help="同文本框中心跳变阈值 px（默认 画面高×0.08）")
    args = ap.parse_args()

    d = json.load(open(args.ocr_json, encoding="utf-8"))
    W, H, fps = d["width"], d["height"], float(d["fps"])
    jump = args.box_jump if args.box_jump is not None else H * 0.08
    out_path = args.out_json or re.sub(r"\.json$", "", args.ocr_json) + "_candidates.json"

    hits = [h for h in d.get("hits", []) if h.get("text") and h.get("conf", 1) >= args.min_conf and "box" in h]
    groups = {}
    for h in hits:
        groups.setdefault(norm(h["text"]), []).append(h)

    runs = []
    for key, hs in groups.items():
        hs.sort(key=lambda x: (x["f"], center(x["box"])[1]))
        cur, prev = [], None
        for h in hs:
            if prev is not None and (h["f"] - prev["f"] > args.max_gap or
                                     abs(center(h["box"])[0] - center(prev["box"])[0]) > jump or
                                     abs(center(h["box"])[1] - center(prev["box"])[1]) > jump):
                runs.append(cur)
                cur = []
            cur.append(h)
            prev = h
        if cur:
            runs.append(cur)

    cands = []
    for r in runs:
        n_unique = len({h["f"] for h in r})
        if n_unique < args.min_frames:
            continue
        sf = min(h["f"] for h in r)
        ef = max(h["f"] for h in r)
        raw = Counter(h["text"].strip() for h in r)
        text = raw.most_common(1)[0][0]
        box = [int(round(median([h["box"][i] for h in r]))) for i in range(4)]
        conf = round(sum(h["conf"] for h in r) / len(r), 3)
        cands.append({"text": text, "sf": sf, "ef": ef, "nFrames": n_unique, "box": box, "conf": conf})

    cands.sort(key=lambda c: (c["sf"], c["box"][1], c["box"][0]))
    out = {"source": d.get("file", ""), "width": W, "height": H, "fps": fps, "frames": d.get("frames"),
           "candidates": []}
    for i, c in enumerate(cands, 1):
        out["candidates"].append({
            "id": f"c{i}", "text": c["text"], "zh": "",
            "sf": c["sf"], "ef": c["ef"],
            "start": round(c["sf"] / fps, 3), "end": round(c["ef"] / fps, 3),
            "nFrames": c["nFrames"], "box": c["box"], "conf": c["conf"],
        })

    json.dump(out, open(out_path, "w", encoding="utf-8"), ensure_ascii=False, indent=1)
    print(f"候选段 {len(out['candidates'])} 条（原始命中 {len(hits)} → {len(runs)} 段）→ {out_path}\n")
    print(f"{'id':<5}{'start':>7}{'end':>7} {'拍':>4}  {'box':<22}{'conf':>5}  text")
    print("-" * 96)
    for c in out["candidates"]:
        b = ",".join(str(x) for x in c["box"])
        print(f"{c['id']:<5}{c['start']:>7.2f}{c['end']:>7.2f} {c['nFrames']:>4}  [{b:<18}]{c['conf']:>6.2f}  {c['text']}")
    print("\n下一步: node scripts/zh_convert.js --json " + out_path + " --out " + out_path.replace(".json", "_zh.json"))


if __name__ == "__main__":
    main()
