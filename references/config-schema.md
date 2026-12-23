# render_subtitle 配置文件字段（config.json）

一个片子一份 JSON。路径可以是绝对路径，或相对 config 文件所在目录。

```json
{
  "key": "05",
  "source": "input/原片.mp4",
  "width": 1280, "height": 720,
  "output": "out/原片_繁体_台湾正体_v1.mp4",
  "plate": "out/原片_plate.mp4", "usePlate": false,
  "eraseFillMode": "vert", "detailShift": 1, "eraseGuardFrac": 0.58,
  "style": { },
  "segments": [
    { "id": "c1", "sf": 0, "ef": 160,
      "lines": [
        { "role": "cn", "text": "简体原文", "zh": "繁體輸出", "box": [324,454,900,489],
          "style": { "inkH": 34 } }
      ] }
  ]
}
```

## 顶层字段

| 字段 | 必填 | 默认 | 说明 |
|---|---|---|---|
| `source` | ✓ | | 源片路径（原分辨率，不缩放） |
| `segments` | ✓ | | 字幕段数组 |
| `output` | | `<source目录>/<source主文件名>_繁体_台湾正体_v1.mp4` | 成片路径 |
| `key` | | — | 仅用于临时文件名与日志前缀 |
| `width` / `height` | | 取源片 naturalSize | 通常可省；写了必须与 source 一致 |
| `style` | | `{}` | 全片默认样式（字段见下表）；每行 `style` 覆盖它 |
| `eraseFillMode` | | `vert` | 擦除填充：`vert`（竖插值+纹理细节）/ `flat`（中位色平铺）/ `harm` |
| `detailShift` | | `1` | `vert` 模式下是否从 ROI 上方借纹理（0 关闭） |
| `eraseGuardFrac` | | `0.58` | 掩码占比守卫；超限整行跳过擦除。`style.eraseGuardFrac` 若给出则优先 |
| `plate` | | — | 象寄 remove-text 底片 mp4 |
| `usePlate` | | `false` | `true` 时整帧用底片作基底并跳过本地擦除（需同时给 `plate`） |

## segment / line

| 字段 | 说明 |
|---|---|
| `id` | 段标识，日志与 `--debug` 用 |
| `sf` / `ef` | 起止帧号（含两端）。与 `ocr_to_candidates.py` 输出同口径 |
| `start` / `end` | 也可用秒代替 sf/ef（内部 `round(秒×fps)`） |
| `lines[].role` | 只有 `"cn"` 会被处理；其它值（如 `"en"`）整行忽略（保留原片） |
| `lines[].text` | 简体原文（留档/对照；不做匹配） |
| `lines[].zh` | 要画上去的繁体。`zh == text` 或 `style.disabled:true` → 该行不擦不画，保留原片 |
| `lines[].box` | 原字幕像素框 `[x0,y0,x1,y1]`，左上角原点。OCR 候选的 box 可直接用；人工微调很常见 |
| `lines[].style` | 本行样式覆盖（只写要改的字段） |

## style 字段（顶层 style 与行 style 共用）

| 字段 | 默认 | 说明 |
|---|---|---|
| `font` | `PingFangTC-Medium` | CoreText 字名。可选：`PingFangTC-Regular/Medium/Semibold`、`STSongti-TC-Bold` |
| `inkH` | `34` | 目标墨迹高度 px（字号由它校准） |
| `widthDelta` | `0` | `targetW = box宽 + widthDelta` |
| `targetW` | 自动 | 显式指定墨迹宽：`0`=自然字距；`>0`=绝对像素；缺省/`"auto"`=box宽+widthDelta |
| `dx` / `dy` | `0` | 字心相对 box 中心的偏移 px |
| `cx` / `cy` | — | 绝对字心坐标；给了就不算 box 中心 |
| `fill` | `[255,255,255]` | 字色 RGB 0–255 |
| `fillDilate` | `0` | 填充外扩 px（>0 时走膨胀填充分支） |
| `strokeR` | `0` | 外描边半径 px（0=无） |
| `strokeColor` | `[14,13,12]` | 描边色 |
| `strokeAlpha` | `1.0` | 描边不透明度 |
| `strokeSameFill` | `false` | 描边用字色 |
| `shadow` | 无 | `{"dx":..,"dy":..,"blur":..,"alpha":..}`；写 `null` 明确关掉默认阴影 |
| `alphaGain` | `1.0` | 全部图层 alpha 增益（>1 更实） |
| `fakeBold` | `0` | 0/1/2：叠影加粗（系统无更粗字重时用） |
| `rotDeg` | `0` | 旋转角（度，正=顺时针？实测：负值逆时针，03 斜字用 -8） |
| `fadeIn` / `fadeOut` | `0` | 淡入/淡出帧数。**保持 0**（开了容易露底） |
| `calibrateSample` | 用文本本身 | 写 `"国"` 用「国」字校准字号 |
| `eraseWhiteThr` | `185` | 亮字阈值：`min(R,G,B) ≥ thr` |
| `eraseChroma` | `85` | 亮字色差容忍：`max-min ≤ chroma` |
| `eraseDilR` | `5` | 擦除掩码膨胀半径 px |
| `erasePad` | `[12,14,12,16]` | box 向外扩的擦除 ROI `[左,上,右,下]` px |
| `eraseGuardFrac` | 顶层值 | 该行掩码占比守卫 |
| `forceErase` | `false` | 无视守卫强制擦（慎用，白底会糊） |
| `relaxMask` | `false` | 不要暗邻居条件（无描边亮字/亮底用） |
| `skipErase` | `false` | 只画不擦 |
| `disabled` | `false` | 本行保留原片（不擦不画） |
| `mask` | `false` | **首选**：蒙版模式。整条原字幕（含描边/阴影）用圆角矩形盖住再贴新字，跳过抠字、无重影 |
| `maskColor` | 自动 | 蒙版颜色 `[r,g,b]`；不写＝首帧在蒙版框上下各 8 行采样中位色（带对比度守卫，亮字自动配暗底/暗字配亮底） |
| `maskAlpha` | `1.0` | 蒙版不透明度。白字压实拍画面常用 `0.66~0.82`；浅底实心用 `1.0` |
| `maskPad` | `[12,8,12,8]` | 蒙版框 = `box` 向外扩 `[左,上,右,下]` px（`maskBox` 给了就不算） |
| `maskRadius` | `8` | 蒙版圆角半径 px（胶囊 10–12；整条色带 0） |
| `maskBox` | — | 直接指定蒙版绝对矩形 `[x0,y0,x1,y1]`。多行共用同一蒙版（如中间夹 emoji 的一句）或盖原片自带色带时用 |

> 蒙版模式示例（白字深色胶囊）：`{"mask":true,"maskColor":[16,16,20],"maskAlpha":0.82,"maskPad":[14,8,14,8],"maskRadius":10}`
> 深字浅色胶囊：`{"mask":true,"maskColor":[250,250,250],"maskAlpha":1.0,"maskPad":[14,8,14,8],"maskRadius":10}`

## 其他

- `make_config.py` 生成基础 config（加 `--mask` 即给全片文本行开蒙版模式）；之后直接编辑 JSON 加行级 `style`（如标题行 `inkH:34, font:"PingFangTC-Semibold"`）是正常工作方式。
- 渲染顺序：① 擦原字（`mask:true` 的行跳过）→ ② 铺所有底板/蒙版 → ③ 贴所有字。所以同一 `maskBox` 被多行共用不会互相覆盖。
- 命令行：`bin/render_subtitle config.json`；`--dry-run` 只编译叠层并打印每行 `size=… 叠层W×H 帧…` 以及 `[mask] 矩形… 色… α… r…`；`--debug <segId> <frame>` 在该帧导出 `dbg_<segId>_f<frame>.png` 调试图到 config 目录。
- 配置写错时的表现：`source` 不存在/尺寸不符 → 立即报错退出；某行 `box` 不合法 → 打印 `WARN … 跳过`；全部行都 disabled → `config 里没有任何需要重绘的 cn 行` 退出。
