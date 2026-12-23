#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""把审过的候选段（candidates_zh.json）+ 样式 → render_subtitle 配置 json。

用法:
  python3 make_config.py --source <原片.mp4> --candidates <candidates_zh.json> \
      --style <style.json | 内联 JSON> --out <config.json> \
      [--key 05] [--output <成片.mp4>] [--plate <底片.mp4>] [--fill-mode vert|flat] \
      [--guard-frac 0.34] [--drop c2,c5] [--only c1,c2] [--detail-shift 0] [--mask]

说明:
  - 每个候选段 → 一个 segment（id 沿用 c1..），行内 {role:"cn", text, zh, box}
  - --drop 的段会写成 disabled:true（保留原片，不擦不画）；--only 只收列出的段（其余完全不出现）
  - --style 必填：样式 JSON 文件路径，或直接内联 JSON 字符串（如 '{"font":"PingFangTC-Medium"}'）
  - --mask：给全片默认样式打开蒙版模式（style.mask=true）。首选方案：整条原字幕用圆角矩形盖住再贴新字，不抠字、无重影
  - --plate 给出底片 mp4 → 自动写 usePlate:true（底片整帧作基底，跳过本地擦除）
  - 生成后仍可手改 config：给单行加 "style":{...} 覆盖（如标题更大字号、小字改灰色）
"""
import argparse
import json
import os
import sys


def load_style(s):
    if os.path.exists(s):
        return json.load(open(s, encoding="utf-8"))
    return json.loads(s)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--source", required=True)
    ap.add_argument("--candidates", required=True)
    ap.add_argument("--style", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--key", default="clip")
    ap.add_argument("--output", default=None)
    ap.add_argument("--plate", default=None)
    ap.add_argument("--fill-mode", choices=["vert", "flat", "harm"], default="vert")
    ap.add_argument("--guard-frac", type=float, default=None)
    ap.add_argument("--drop", default="")
    ap.add_argument("--only", default="")
    ap.add_argument("--detail-shift", type=int, default=1)
    ap.add_argument("--mask", action="store_true",
                    help="蒙版模式（首选）：整条原字幕用圆角矩形盖住再贴新字，不抠字")
    args = ap.parse_args()

    d = json.load(open(args.candidates, encoding="utf-8"))
    style = load_style(args.style)
    if args.mask:
        style["mask"] = True
    cands = d["candidates"]
    drop = {x.strip() for x in args.drop.split(",") if x.strip()}
    only = {x.strip() for x in args.only.split(",") if x.strip()}

    src_abs = os.path.abspath(args.source)
    base = os.path.splitext(os.path.basename(src_abs))[0]
    cfg = {
        "key": args.key,
        "source": src_abs,
        "width": d["width"],
        "height": d["height"],
        "output": os.path.abspath(args.output) if args.output else os.path.join(
            os.path.dirname(src_abs), base + "_繁体_台湾正体_v1.mp4"),
        "eraseFillMode": args.fill_mode,
        "detailShift": args.detail_shift,
        "style": style,
        "segments": [],
    }
    if args.guard_frac is not None:
        cfg["eraseGuardFrac"] = args.guard_frac
    if args.plate:
        cfg["plate"] = os.path.abspath(args.plate)
        cfg["usePlate"] = True

    missing = []
    for c in cands:
        if only and c["id"] not in only:
            continue
        if not c.get("zh"):
            missing.append(c["id"])
            continue
        line = {"role": "cn", "text": c["text"], "zh": c["zh"], "box": c["box"]}
        if c["id"] in drop:
            line["style"] = {"disabled": True}
        cfg["segments"].append({"id": c["id"], "sf": c["sf"], "ef": c["ef"], "lines": [line]})

    if missing:
        sys.exit("这些候选段缺 zh：%s —— 先跑 node scripts/zh_convert.js --json %s 或手工补" % (",".join(missing), args.candidates))
    json.dump(cfg, open(args.out, "w", encoding="utf-8"), ensure_ascii=False, indent=1)
    n_drop = sum(1 for s in cfg["segments"] if any(l.get("style", {}).get("disabled") for l in s["lines"]))
    print("已写 %s：%d 段（保留原片 %d 段） → %s" % (args.out, len(cfg["segments"]), n_drop, cfg["output"]))
    for s in cfg["segments"]:
        l = s["lines"][0]
        tag = "[保留]" if l.get("style", {}).get("disabled") else "      "
        print("  %-4s 帧%5d–%-5d %s %s → %s" % (s["id"], s["sf"], s["ef"], tag, l["text"], l["zh"]))


if __name__ == "__main__":
    main()
