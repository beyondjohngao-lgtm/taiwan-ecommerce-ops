#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""可选：调用象寄（tosoiot）remove-text 生成「去字底片」——白字压白底/亮底、本地阈值擦不干净时用。

用法:
  python3 xj_plate.py <video.mp4> [--out <输出目录>] [--scope subtitle_only|global] [--key <VideoTransKey>]

密钥读取顺序: --key 参数 > 环境变量 XJ_VIDEO_KEY > 文件 ~/.config/xj_video_key（纯文本一行）。
输出: <输出目录>/<视频主文件名>_plate.mp4（默认输出目录 = 视频所在目录），并在同目录 billing.jsonl 记一行台账。

接口（已实测）:
  POST {BASE}/video/v1/h/upload                 multipart 字段名 file-stream → data.url
  POST {BASE}/task/v1/video/remove-text         {video_url, source_language:"CHS", inpainting_options:{erase_scope}}
  POST {BASE}/task/v1/video/remove-text/result  {task_ids:[id]} → data.results[0].video.text_removal_video
  GET  {BASE}/task/v1/consumption/{task_id}     查扣费 credits
原生请求头统一带 X-API-Key: <VideoTransKey>。控制台说 1 次 remove-text 约 1 credit，几十秒到 2 分钟。
注意: subtitle_only 也可能误擦画面内非字幕文字（台标/剧中字幕/墙字）——底片只当整帧基底用之前，必须抽帧核对。
"""
import argparse
import json
import mimetypes
import os
import sys
import time
import urllib.parse
import urllib.request
import uuid

BASE = "https://api.tosoiot.com"


def load_key(arg_key):
    if arg_key:
        return arg_key
    env = os.environ.get("XJ_VIDEO_KEY")
    if env:
        return env.strip()
    p = os.path.expanduser("~/.config/xj_video_key")
    if os.path.exists(p):
        return open(p, encoding="utf-8").read().strip()
    sys.exit("缺象寄 VideoTransKey：用 --key 传，或设环境变量 XJ_VIDEO_KEY，或写入 ~/.config/xj_video_key")


class XJ:
    def __init__(self, key):
        self.key = key

    def _req(self, path, body=None, timeout=60):
        headers = {"X-API-Key": self.key}
        data = None
        if body is not None:
            headers["Content-Type"] = "application/json"
            data = json.dumps(body).encode("utf-8")
        req = urllib.request.Request(BASE + path, data=data, headers=headers,
                                     method="POST" if body is not None else "GET")
        with urllib.request.urlopen(req, timeout=timeout) as r:
            return json.load(r)

    def upload(self, local_path):
        boundary = "----xj" + uuid.uuid4().hex
        fname = os.path.basename(local_path)
        ctype = mimetypes.guess_type(fname)[0] or "video/mp4"
        with open(local_path, "rb") as f:
            payload = f.read()
        body = b"".join([
            ("--" + boundary + "\r\n").encode(),
            ('Content-Disposition: form-data; name="file-stream"; filename="%s"\r\nContent-Type: %s\r\n\r\n' % (fname, ctype)).encode("utf-8"),
            payload,
            ("\r\n--" + boundary + "--\r\n").encode(),
        ])
        req = urllib.request.Request(BASE + "/video/v1/h/upload", data=body, method="POST",
                                     headers={"X-API-Key": self.key, "Content-Type": "multipart/form-data; boundary=" + boundary})
        with urllib.request.urlopen(req, timeout=180) as r:
            j = json.load(r)
        return j["data"]["url"]

    def create_remove_text(self, url, scope, title):
        p = urllib.parse.urlsplit(url)
        q = urllib.parse.urlunsplit((p.scheme, p.netloc, urllib.parse.quote(p.path), "", ""))
        body = {"video_url": q, "source_language": "CHS",
                "inpainting_options": {"erase_scope": scope}, "grouping": False}
        if title:
            body["title"] = title
        j = self._req("/task/v1/video/remove-text", body)
        return j["data"]["results"][0]["task_id"]

    def poll(self, task_id, interval=6, timeout=1200):
        deadline = time.time() + timeout
        last = ""
        while time.time() < deadline:
            j = self._req("/task/v1/video/remove-text/result", {"task_ids": [task_id]})
            res = j.get("data", {}).get("results", [{}])[0]
            st = res.get("status")
            if st != last:
                print("  [poll %s] status=%s code=%s msg=%s" % (time.strftime("%H:%M:%S"), st, res.get("code"), res.get("message")), flush=True)
                last = st
            if st and st not in ("running", "pending", "queued", "waiting"):
                return res
            time.sleep(interval)
        raise TimeoutError("任务超时: " + task_id)

    def consumption(self, task_id):
        try:
            j = self._req("/task/v1/consumption/" + urllib.parse.quote(task_id))
            rs = j.get("data", {}).get("results", [])
            return rs[0] if rs else {}
        except Exception as e:
            return {"_err": str(e)}


def download(url, out_path):
    req = urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0"})
    with urllib.request.urlopen(req, timeout=900) as r, open(out_path, "wb") as f:
        while True:
            b = r.read(1 << 20)
            if not b:
                break
            f.write(b)
    return os.path.getsize(out_path)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("video")
    ap.add_argument("--out", default=None, help="底片输出目录（默认 = 视频所在目录）")
    ap.add_argument("--scope", choices=["subtitle_only", "global"], default="subtitle_only")
    ap.add_argument("--key", default=None, help="象寄 VideoTransKey（也可用 XJ_VIDEO_KEY 环境变量）")
    args = ap.parse_args()

    xj = XJ(load_key(args.key))
    video = os.path.abspath(args.video)
    out_dir = os.path.abspath(args.out) if args.out else os.path.dirname(video)
    os.makedirs(out_dir, exist_ok=True)
    name = os.path.splitext(os.path.basename(video))[0]
    t0 = time.time()
    print("[1/4] 上传 %s" % os.path.basename(video), flush=True)
    url = xj.upload(video)
    print("      url ok (%.1fs)" % (time.time() - t0), flush=True)
    print("[2/4] 创建去文字任务 scope=%s" % args.scope, flush=True)
    tid = xj.create_remove_text(url, args.scope, name)
    print("      task_id =", tid, flush=True)
    print("[3/4] 轮询", flush=True)
    res = xj.poll(tid)
    v = res.get("video") or {}
    src = v.get("text_removal_video") or ""
    if not src:
        print("无 text_removal_video:", json.dumps(res, ensure_ascii=False)[:400])
        sys.exit(2)
    out = os.path.join(out_dir, name + "_plate.mp4")
    sz = download(src, out)
    c = xj.consumption(tid)
    rec = {"ts": time.strftime("%Y-%m-%d %H:%M:%S"), "task_id": tid, "type": "video-text-removal",
           "file": os.path.basename(video), "credits": c.get("consumed_credits"), "note": "remove-text/" + args.scope}
    with open(os.path.join(out_dir, "billing.jsonl"), "a", encoding="utf-8") as f:
        f.write(json.dumps(rec, ensure_ascii=False) + "\n")
    print("[4/4] 底片 %s (%.2f MB) 耗时 %.0fs credits=%s" % (out, sz / 1e6, time.time() - t0, rec["credits"]), flush=True)
    print("在 config 里写: \"plate\": \"%s\", \"usePlate\": true" % out)


if __name__ == "__main__":
    main()
