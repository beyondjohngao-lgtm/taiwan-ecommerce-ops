# laogao-video-jianfanti（老高·视频字幕简转繁）v1.0

把电商短视频画面里烧死的简体字幕，逐帧重绘成台湾正体（繁体 + 台湾惯用语）字幕，输出同名 mp4（保留原片音轨）。

只处理字幕这一层：**OCR 定位 → 繁化 → 整块蒙版盖原字 → 贴新字 → 逐帧编码**。全部本地完成，macOS 自带框架（AVFoundation / CoreText / Vision），不需要 ffmpeg、不需要联网。**不包含**自动上传虾皮。

## 核心铁律

字幕一律「**整块蒙版 + 贴新字**」，不抠字。旧做法逐字抠除会在描边/光晕处留重影；蒙版把原字幕整条盖住再贴新字，边缘干净。

## 安装

```bash
git clone https://github.com/beyondjohngao-lgtm/laogao-video-jianfanti.git \
  ~/.workbuddy/skills/laogao-video-jianfanti
```

`bin/` 已带本机（macOS）编译好的二进制；换机器或改源码后重编：

```bash
cd ~/.workbuddy/skills/laogao-video-jianfanti
bash scripts/build.sh
```

依赖：macOS（Vision / AVFoundation / CoreText）、`swiftc`、`python3`（numpy + Pillow）、`node`（转换脚本用，也可改用 OpenCC）。

## 工作流（5 步）

1. `bin/ocr_timeline <原片.mp4> <逐帧OCR.json>` — 逐帧 OCR 时间线
2. `python3 scripts/ocr_to_candidates.py <逐帧OCR.json> <候选.json>` — 聚成候选段
3. `node scripts/zh_convert.js --json <候选.json> --out <候选_zh.json>` — 简体 → 台湾正体（OpenCC twp + 术语覆盖）
4. `python3 scripts/make_config.py --source <原片.mp4> --candidates <候选_zh.json> --style <预设.json> --mask --out <cfg.json>` — 生成配置（加 `--mask` 即蒙版方案）
5. `bin/render_subtitle cfg.json` — 渲染成片；`bin/grab` 抽帧核对

详细步骤、参数、踩坑见 `SKILL.md` 与 `references/`：

- `SKILL.md` — 主流程与铁律
- `references/config-schema.md` — 配置字段全表（含 mask* 字段）
- `references/engine-tuning.md` — 引擎原理与调参（先读 §0 蒙版）
- `references/taiwan-terms.md` — 简体 → 台湾正体术语对照

## 目录

```
SKILL.md                 主说明
bin/                     已编译二进制（render_subtitle / ocr_timeline / grab / probe）
scripts/                 Swift 源码 + python/node 脚本 + build.sh
assets/                  配置模板与预设（mask-light-bg / mask-dark-plate 等）
references/              字段表、调参手册、台湾用词表
```

## 版本

- **v1.0（2026-12-23）**：首个定版，默认蒙版方案；四支电商片实测通过（06/07/08/09）。
