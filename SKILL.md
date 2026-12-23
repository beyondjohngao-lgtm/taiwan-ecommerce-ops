---
name: laogao-video-jianfanti
description: （老高·视频字幕简转繁 1.0）把电商短视频画面里烧死的简体字幕，逐帧重绘成台湾正体（繁体 + 台湾惯用语）字幕，输出同名 mp4（保留原片音轨）。适用场景：拿到原片 mp4，要把画面里的简体字幕翻成繁体；只处理字幕这一层（OCR 定位 → 繁化 → 蒙版盖原字 → 贴新字 → 逐帧编码），不包含自动上传虾皮的部分。当用户提到「视频字幕转繁体」「簡體轉繁體字幕」「逐帧 OCR 字幕」「台湾正体字幕」「字幕重绘」时使用。
---

# laogao-video-jianfanti（老高·视频字幕简转繁）v1.0：视频字幕 简体 → 台湾正体

逐帧处理 mp4 画面里的烧录字幕：先把原字幕找出来（OCR 时间线 → 候选段），人工核对文案，再用 **蒙版（mask）+ 贴字** 把它替换成台湾正体字幕，H.264 重编码并合回原音轨。全部本地完成，macOS 自带框架（AVFoundation / CoreText / Vision），不需要 ffmpeg、不需要联网。

## 铁律：字幕一律「蒙版 + 贴字」，不抠字（2026-12-23 用户明确要求）

旧做法「逐字抠掉原字幕 → 贴新字」会在原字描边、光晕处留残影，肉眼是**重影/浮雕感**。从 2026-12-23 起默认方案：

> **把原字幕那一整条（含描边、阴影、原片色带）用一个圆角矩形蒙版整块盖住，再把新字贴上去。**

- 配置里只要给文本行加 `"mask": true`（或在 `make_config.py` 加 `--mask`）。蒙版自动跳过抠字。
- 蒙版尺寸默认 `box` + `maskPad:[14,8,14,8]`，圆角 `maskRadius:10`；颜色 `maskColor` 不给时自动取**首帧**蒙版框上下各 8 行的中位色（带对比度守卫：亮字配暗底、暗字配亮底），整段固定不闪。
- 颜色/透明度按原片观感选（实测值）：
  - 原片是**深色字 + 浅描边**（白/浅灰底产品图）：`maskColor:[250,250,250]`、`maskAlpha:1.0` → 浅色胶囊，字保留原描边也无妨。
  - 原片是**白字/浅字**（实拍 vlog、教程）：`maskColor:[16,16,20]`、`maskAlpha:0.66~0.82` → 深色半透明胶囊，白字 + 原阴影/描边照旧。
  - 原片自带一条**浅色色带**（例：07 的 g2）：用 `maskBox` 盖住整条色带（甚至整幅宽度），颜色取样自色带本体，`maskRadius:0`。
  - 同一行被 emoji/间隔拆成两段：两行写同一个 `maskBox`（覆盖两段 x 范围），否则会出现两个分开的胶囊把 emoji 压掉一半。
- 例外才回退到擦除（`skipErase:false`、不设 `mask`）：极短、纯色/渐变背景、且字号很小的个别行；或者干脆 `disabled:true` 保留原片。
- 多个字共用同一蒙版框时引擎已改成「先铺所有蒙版 → 再贴所有字」，后铺的蒙版不会盖掉先贴的字。

## 工作流（5 步）

先建工作目录：`<项目>/输入/`（原片）、`<项目>/输出/成片/`、`<项目>/输出/体检/`。所有脚本在 `scripts/`，编好的二进制在 `bin/`（本机 macOS，已编译；别的机器用 `scripts/build.sh` 重编）。

### 1. 逐帧 OCR，生成时间线
```bash
bin/ocr_timeline <原片.mp4> 输出/体检/<key>_逐帧OCR_v1.json
```
（Vision 每帧识别，输出每帧每行的文本 + 像素框；几十秒到几分钟，可后台跑。）

### 2. 聚成候选段
```bash
python3 scripts/ocr_to_candidates.py 输出/体检/<key>_逐帧OCR_v1.json \
    输出/体检/<key>_候选_v1.json
```
要留意的坑：滚动/跳变动画可能被拆成多段或框抖；一句被 emoji 断开成两条；白底黑字画面 OCR 可能漏字。**必须抽帧核对**.

### 3. 简体 → 台湾正体
```bash
node scripts/zh_convert.js --json 输出/体检/<key>_候选_v1.json \
    --out 输出/体检/<key>_候选_zh_v1.json
```
OpenCC `cn→twp` + 台湾术语覆盖表（见 `references/taiwan-terms.md`、`zh_convert.js` 底部 `POST`）。**输出永远人工逐条核对**：
- 脚本会给出「鎖螺絲」（不是「擰」）；句中/句尾的 `了` 可能被转成「瞭」，位置不对就要手工改回「了」；
- 同形字（如「一体成型」保留）不要动；OCR 错字按画面意思修；
- 专名/型号（FS1700、VESA、360°）保持原样。

### 4. 写配置（make_config.py → config.json）
```bash
python3 scripts/make_config.py --source <原片.mp4> \
    --candidates 输出/体检/<key>_候选_zh_v1.json \
    --style assets/presets/mask-light-bg.json --mask \
    --out /tmp/<key>/<key>_cfg.json --output 输出/成片/<filename>_繁体_台湾正体_v1.mp4
```
- `--style` 选预设：`assets/presets/mask-light-bg.json`（深字浅底，06/07 型）、`assets/presets/mask-dark-plate.json`（白字深底胶囊，08/09 型）。旧擦除预设只作回退参考。
- `--drop c3` 保留原片该段；`--only c1,c2` 只做这几段；`--plate` 用象寄底片（`scripts/xj_plate.py`，仅白字压白底无法用蒙版时的最后手段）。
- 生成后用 Read/Edit 直接改 JSON 微调：`targetW`（原片框宽）、`cx/cy`、`inkH`（实测墨迹高）、`maskColor/maskAlpha/maskPad/maskRadius/maskBox`。整行特效（标题卡、徽章条）可写成多条 `bgFill/alphaGain:0/skipErase:true` 的色条 + 白字，见 `references/config-schema.md`。
- 字段完整说明：`references/config-schema.md`；调参坑：`references/engine-tuning.md`。

### 5. 渲染 + 体检
```bash
bin/render_subtitle /tmp/<key>/<key>_cfg.json            # 输出成片
bin/render_subtitle /tmp/<key>/<key>_cfg.json --dry-run  # 只编译叠层检查尺寸/框（会打印每行 mask 矩形与颜色）
bin/render_subtitle /tmp/<key>/<key>_cfg.json --debug c3 120   # 该帧导出调试图到 config 同目录
```
**体检必须做**（否则一半的活都是白干）：
- 抽每个原始切点（每段 `sf` 附近、前一句末帧）逐帧看原片 vs 成片：有没有旧字残留、新字压到人脸/贴纸、蒙版有没有盖到不该盖的东西；
- 蒙版模式也抽 2–3 帧看胶囊边缘/颜色是否自然；
- 上虾皮/抖音等平台前确认**时长 ≤ 60s**（平台硬限制，超一点直接无提示被拒；在 60s 以内的源片直接渲染，超了用 AVFoundation 等比加速，抽帧确认字幕同步）；
- 巡检成片文件体积、分辨率、音轨存在。

## 目录结构

```
~/.workbuddy/skills/laogao-video-jianfanti/
├── SKILL.md                     本文件
├── bin/                         render_subtitle / ocr_timeline / grab / probe（已编译）
├── scripts/                     Swift 源码 + python/node 处理脚本 + build.sh
├── assets/
│   ├── config.template.json
│   └── presets/                 mask-light-bg.json、mask-dark-plate.json（+ 旧擦除预设）
└── references/
    ├── config-schema.md         配置字段全表（含 mask* 字段）
    ├── engine-tuning.md         引擎原理与踩坑（先读 §0 蒙版）
    └── taiwan-terms.md          简体→台湾正体术语/风格对照
```

## 常见问题速查

| 现象 | 处理 |
|---|---|
| 原字描边/光晕残留（重影） | 不要调擦除参数；改用 `"mask": true` 整条盖住 |
| 胶囊颜色太跳/不贴背景 | 不给 `maskColor` 让它自动采样，或按上下边界手动取样；白字就压深色半透明（alpha 0.66–0.82） |
| 一句 emoji 被两块胶囊夹住 | 两条 line 写同一个 `maskBox`（整条合并） |
| 原片自带色带/底栏 | 用 `maskBox` 或 `bgFill` 整块盖住，颜色取色带本体 |
| 繁体字比原框窄/宽 | 调 `targetW`（=原框宽）或 `widthDelta`；太细用 `fakeBold:1~2`、`scaleX` |
| 成片比原片亮/暗、有暗块 | 那是旧擦除的填充痕迹；换蒙版 |
| 时长 > 60s 上传被拒 | 等比加速到 <59.9s（AVFoundation scaleTimeRange；音轨保留 `.spectral`），抽帧核对同步 |

## Resources

- `scripts/ocr_timeline.swift`、`scripts/grab.swift`、`scripts/probe.swift`、`scripts/render_subtitle.swift`：Swift 源码；`scripts/build.sh` 一键编译到 `bin/`。
- `scripts/ocr_to_candidates.py`、`scripts/zh_convert.js`（内置 `vendor/opencc/full.js`，离线）、`scripts/make_config.py`、`scripts/xj_plate.py`（可选底片）。
- `assets/presets/*.json` 可直接当 `--style` 用；`assets/config.template.json` 是最小模板。
- `references/config-schema.md`、`references/engine-tuning.md`、`references/taiwan-terms.md`。

## 版本

- **v1.0（2026-12-23）**：首个定版。默认方案为「整块蒙版 + 贴新字」（不抠字、无重影）；含 OCR 时间线、台湾正体转换（OpenCC twp + 术语覆盖）、蒙版渲染引擎、抽帧体检；四支电商片实测通过（06/07/08/09）。不包含虾皮上传。
