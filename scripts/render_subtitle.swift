import Foundation
import AVFoundation
import CoreText
import CoreGraphics
import AppKit

// ============================================================
// 通用硬字幕繁化渲染器（简体硬字幕 → 台湾正体硬字幕）
//
// 用法: render_subtitle <config.json> [--dry-run] [--debug <segId> <frame>]
//   --dry-run          只编译叠层并打印测量结果，不编码
//   --debug SEG FRAME  导出该帧该段的擦除掩码调试图到 config 同目录
//
// 读: config.json（source / segments[].lines[] / style，字段见 references/config-schema.md）
// 写: config.output 指定的 mp4（缺省 <原片目录>/<原片主文件名>_繁体_台湾正体_v1.mp4）
// ============================================================

let args = CommandLine.arguments
guard args.count >= 2 else {
    print("usage: render_subtitle <config.json> [--dry-run] [--debug <segId> <frame>]")
    exit(1)
}
let cfgPath = args[1]
let cfgDir = (cfgPath as NSString).deletingLastPathComponent
let dryRun = args.contains("--dry-run")
var dbgSeg = ""
var dbgFrame = -1
if let i = args.firstIndex(of: "--debug"), i + 2 < args.count {
    dbgSeg = args[i + 1]
    dbgFrame = Int(args[i + 2]) ?? -1
}

func fail(_ msg: String) -> Never {
    FileHandle.standardError.write((msg + "\n").data(using: .utf8)!)
    exit(1)
}

let cfgData = try! Data(contentsOf: URL(fileURLWithPath: cfgPath))
guard let cfg = try! JSONSerialization.jsonObject(with: cfgData) as? [String: Any] else { fail("config 不是 JSON 对象") }

// ---------- 小工具 ----------
func resolvePath(_ p: String) -> String {
    if p.hasPrefix("/") { return p }
    return (cfgDir as NSString).appendingPathComponent(p)
}
func num(_ v: Any?) -> Double? { return (v as? NSNumber)?.doubleValue }
func intv(_ v: Any?) -> Int? { return (v as? NSNumber)?.intValue }
func rgb(_ v: Any?, _ def: (Int, Int, Int)) -> (Int, Int, Int) {
    if let a = v as? [Any], a.count >= 3,
       let r = intv(a[0]), let g = intv(a[1]), let b = intv(a[2]) { return (r, g, b) }
    return def
}
func intarr(_ v: Any?, _ def: [Int]) -> [Int] {
    if let a = v as? [Any] {
        let r = a.compactMap { intv($0) }
        if r.count == a.count && !r.isEmpty { return r }
    }
    return def
}

// ---------- 源片信息 ----------
guard let srcStr = cfg["source"] as? String else { fail("config 缺 source") }
let SRC = resolvePath(srcStr)
guard FileManager.default.fileExists(atPath: SRC) else { fail("找不到源片: \(SRC)") }
let asset = AVURLAsset(url: URL(fileURLWithPath: SRC))
guard let vtrack = asset.tracks(withMediaType: .video).first else { fail("源片没有视频轨: \(SRC)") }
let natW = Int(vtrack.naturalSize.width.rounded()), natH = Int(vtrack.naturalSize.height.rounded())
var W = intv(cfg["width"]) ?? natW
var H = intv(cfg["height"]) ?? natH
if W != natW || H != natH {
    print("WARN config 尺寸 \(W)x\(H) 与源片 \(natW)x\(natH) 不一致，以 config 为准（渲染要求逐字节读取，不一致会失败）")
}
let fps: Double = vtrack.nominalFrameRate > 0 ? Double(vtrack.nominalFrameRate) : 30.0
let key = (cfg["key"] as? String) ?? ""
let GFILL = (cfg["eraseFillMode"] as? String) ?? "vert"
let DETAIL_SHIFT = intv(cfg["detailShift"]) ?? 1
let usePlate = (cfg["usePlate"] as? Bool) ?? false

let SRC_BASE = ((SRC as NSString).lastPathComponent as NSString).deletingPathExtension
let OUTMP4: String
if let o = cfg["output"] as? String, !o.isEmpty {
    OUTMP4 = resolvePath(o)
} else {
    OUTMP4 = ((SRC as NSString).deletingLastPathComponent as NSString).appendingPathComponent("\(SRC_BASE)_繁体_台湾正体_v1.mp4")
}
let OUTDIR = (OUTMP4 as NSString).deletingLastPathComponent
let OUTTMP = OUTDIR + "/_tmp_rendervideo_\(key.isEmpty ? SRC_BASE : key).mp4"

// ---------- 样式结构 ----------
struct ShadowCfg { var dx: Double; var dy: Double; var blur: Double; var alpha: Double }

struct Style {
    var font: String = "PingFangTC-Medium"
    var inkH: Double = 34
    var widthDelta: Double = 0
    var targetW: Double = -1          // -1 = auto (box 宽 + widthDelta); 0 = 自然字距; >0 = 绝对像素宽
    var dx: Double = 0
    var dy: Double = 0
    var hasCx = false
    var hasCy = false
    var cx: Double = 0
    var cy: Double = 0
    var strokeR: Int = 0
    var strokeSameFill: Bool = false
    var strokeC: (Int, Int, Int) = (14, 13, 12)
    var strokeAlpha: Double = 1.0
    var fillDilate: Int = 0
    var fill: (Int, Int, Int) = (255, 255, 255)
    var alphaGain: Double = 1.0
    var fakeBold: Int = 0
    var scaleX: Double = 1.0          // 水平横向拉伸倍数（1.0=不拉伸），用于近似加粗偏宽的标题字
    var rotDeg: Double = 0
    var fadeIn: Int = 0
    var fadeOut: Int = 0
    var shadow: ShadowCfg? = nil
    var eraseWhiteThr: Int = 185
    var eraseDilR: Int = 5
    var eraseChroma: Int = 85
    var erasePad: [Int] = [12, 14, 12, 16]
    var eraseGuardFrac: Double = 0.58
    var eraseDarkThr: Int = -1
    var eraseDarkChroma: Int = 45
    var eraseMaxComp: Int = 4000
    var forceErase: Bool = false
    var relaxMask: Bool = false
    var skipErase: Bool = false
    var disabled: Bool = false
    var calibrateSample: String = ""   // "" = 用文本本身；"国" = 用「国」字校准字号
    // 底板（bgFill）：先画一个圆角矩形把原字幕板/原文字盖住，再在其上绘字。用于「深色字压浅色底板」等擦除算法无法处理的段落。
    var bgFill: (Int, Int, Int) = (255, 255, 255)
    var hasBg: Bool = false
    var bgAlpha: Double = 1.0
    var bgPad: [Int] = [0, 0, 0, 0]
    var bgRadius: Double = 0
    // 蒙版模式（mask=true，首选）：不擦原字，直接用一个圆角矩形盖住整条原字幕（含描边/阴影），再把新字贴上去。
    // 比逐字抠字干净：绝不会出现原字描边留下的重影。
    var mask: Bool = false
    var maskColor: (Int, Int, Int) = (255, 255, 255)
    var hasMaskColor: Bool = false
    var maskAlpha: Double = 1.0
    var maskPad: [Int] = [12, 8, 12, 8]
    var maskRadius: Double = 8
    var maskBox: [Int]? = nil
}

func applyStyle(_ j: [String: Any], _ s: inout Style) {
    if let v = j["font"] as? String { s.font = v }
    if let v = num(j["inkH"]) { s.inkH = v }
    if let v = num(j["widthDelta"]) { s.widthDelta = v }
    if let v = j["targetW"] {
        if let n = num(v) { s.targetW = n } else if (v as? String) == "auto" { s.targetW = -1 }
    }
    if let v = num(j["dx"]) { s.dx = v }
    if let v = num(j["dy"]) { s.dy = v }
    if let v = num(j["cx"]) { s.cx = v; s.hasCx = true }
    if let v = num(j["cy"]) { s.cy = v; s.hasCy = true }
    if let v = intv(j["strokeR"]) { s.strokeR = v }
    if let v = j["strokeSameFill"] as? Bool { s.strokeSameFill = v }
    if let v = j["strokeColor"] { s.strokeC = rgb(v, s.strokeC) }
    if let v = num(j["strokeAlpha"]) { s.strokeAlpha = v }
    if let v = intv(j["fillDilate"]) { s.fillDilate = v }
    if let v = j["fill"] { s.fill = rgb(v, s.fill) }
    if let v = num(j["alphaGain"]) { s.alphaGain = v }
    if let v = intv(j["fakeBold"]) { s.fakeBold = v }
    if let v = num(j["scaleX"]) { s.scaleX = v }
    if let v = num(j["rotDeg"]) { s.rotDeg = v }
    if let v = intv(j["fadeIn"]) { s.fadeIn = v }
    if let v = intv(j["fadeOut"]) { s.fadeOut = v }
    if j["shadow"] is NSNull {
        s.shadow = nil
    } else if let sh = j["shadow"] as? [String: Any] {
        s.shadow = ShadowCfg(dx: num(sh["dx"]) ?? 0, dy: num(sh["dy"]) ?? 0, blur: num(sh["blur"]) ?? 0, alpha: num(sh["alpha"]) ?? 1)
    }
    if let v = intv(j["eraseWhiteThr"]) { s.eraseWhiteThr = v }
    if let v = intv(j["eraseDilR"]) { s.eraseDilR = v }
    if let v = intv(j["eraseChroma"]) { s.eraseChroma = v }
    if j["erasePad"] != nil { s.erasePad = intarr(j["erasePad"], s.erasePad) }
    if let v = num(j["eraseGuardFrac"]) { s.eraseGuardFrac = v }
    if let v = intv(j["eraseDarkThr"]) { s.eraseDarkThr = v }
    if let v = intv(j["eraseDarkChroma"]) { s.eraseDarkChroma = v }
    if let v = intv(j["eraseMaxComp"]) { s.eraseMaxComp = v }
    if let v = j["forceErase"] as? Bool { s.forceErase = v }
    if let v = j["relaxMask"] as? Bool { s.relaxMask = v }
    if let v = j["skipErase"] as? Bool { s.skipErase = v }
    if let v = j["disabled"] as? Bool { s.disabled = v }
    if let v = j["calibrateSample"] as? String { s.calibrateSample = v }
    if let v = j["bgFill"] { s.bgFill = rgb(v, s.bgFill); s.hasBg = true }
    if let v = num(j["bgAlpha"]) { s.bgAlpha = v }
    if j["bgPad"] != nil { s.bgPad = intarr(j["bgPad"], s.bgPad) }
    if let v = num(j["bgRadius"]) { s.bgRadius = v }
    if let v = j["mask"] as? Bool { s.mask = v }
    if j["maskColor"] != nil { s.maskColor = rgb(j["maskColor"], s.maskColor); s.hasMaskColor = true }
    if let v = num(j["maskAlpha"]) { s.maskAlpha = v }
    if j["maskPad"] != nil { s.maskPad = intarr(j["maskPad"], s.maskPad) }
    if let v = num(j["maskRadius"]) { s.maskRadius = v }
    if j["maskBox"] != nil {
        let a = intarr(j["maskBox"], [])
        if a.count >= 4 && a[2] > a[0] && a[3] > a[1] { s.maskBox = [a[0], a[1], a[2], a[3]] }
    }
}

struct LineSpec {
    var segId: String = ""
    var text: String = ""       // 要绘制的繁体文本
    var font: String = "PingFangTC-Medium"
    var inkH: Double = 34
    var targetW: Double = 300
    var cx: Double = 360
    var cy: Double = 480
    var strokeR: Int = 0
    var strokeSameFill: Bool = false
    var strokeC: (Int, Int, Int) = (14, 13, 12)
    var strokeAlpha: Double = 1.0
    var fill: (Int, Int, Int) = (255, 255, 255)
    var fillDilate: Int = 0
    var alphaGain: Double = 1.0
    var fakeBold: Int = 0
    var scaleX: Double = 1.0
    var rotDeg: Double = 0
    var shadow: ShadowCfg? = nil
    var fadeIn: Int = 0
    var fadeOut: Int = 0
    var calibrateSample: String = ""
    var eraseWhiteThr: Int = 185
    var eraseDilR: Int = 5
    var eraseChroma: Int = 85
    var erasePad: [Int] = [12, 14, 12, 16]
    var eraseGuardFrac: Double = 0.58
    var eraseDarkThr: Int = -1
    var eraseDarkChroma: Int = 45
    var eraseMaxComp: Int = 4000
    var forceErase: Bool = false
    var relaxMask: Bool = false
    var skipErase: Bool = false
    var sf: Int = 0
    var ef: Int = 0
    var rawBox: [Int] = [0, 0, 0, 0]
    var hasBg: Bool = false
    var bgFill: (Int, Int, Int) = (255, 255, 255)
    var bgAlpha: Double = 1.0
    var bgPad: [Int] = [0, 0, 0, 0]
    var bgRadius: Double = 0
    var mask: Bool = false
    var maskColor: (Int, Int, Int) = (255, 255, 255)
    var hasMaskColor: Bool = false
    var maskAlpha: Double = 1.0
    var maskPad: [Int] = [12, 8, 12, 8]
    var maskRadius: Double = 8
    var maskBox: [Int]? = nil
}

// ---------- 解析 segments ----------
var defaultStyle = Style()
if let g = num(cfg["eraseGuardFrac"]) { defaultStyle.eraseGuardFrac = g }
if let d = cfg["style"] as? [String: Any] { applyStyle(d, &defaultStyle) }

guard let segs = cfg["segments"] as? [[String: Any]] else { fail("config 缺 segments") }

func segFrames(_ s: [String: Any]) -> (Int, Int) {
    if let sf = intv(s["sf"]), let ef = intv(s["ef"]) { return (sf, ef) }
    let t0 = num(s["start"]) ?? 0
    let t1 = num(s["end"]) ?? 0
    return (Int((t0 * fps).rounded()), Int((t1 * fps).rounded()))
}

var specs: [LineSpec] = []
for s in segs {
    let sid = (s["id"] as? String) ?? "seg"
    let (sf, ef) = segFrames(s)
    guard let lines = s["lines"] as? [[String: Any]] else { continue }
    for (li, L) in lines.enumerated() {
        let role = (L["role"] as? String) ?? "cn"
        if role != "cn" { continue }   // 非 cn 行（英文/保留行）不处理
        let text = (L["text"] as? String) ?? ""
        let zh = (L["zh"] as? String) ?? text
        var st = defaultStyle
        if let sj = L["style"] as? [String: Any] { applyStyle(sj, &st) }
        let bb = intarr(L["box"], [0, 0, 0, 0])
        guard bb.count >= 4, bb[2] > bb[0], bb[3] > bb[1] else {
            print("WARN \(sid)[\(li)] 缺合法 box，跳过:「\(text)」")
            continue
        }
        if st.disabled || zh == text {
            print("INFO 保留原片 \(sid) [\(li)] 「\(text)」")
            continue
        }
        var sp = LineSpec()
        sp.segId = sid
        sp.text = zh
        sp.sf = sf
        sp.ef = ef
        sp.rawBox = [bb[0], bb[1], bb[2], bb[3]]
        let bw = Double(bb[2] - bb[0] + 1)
        let bcx = Double(bb[0] + bb[2]) / 2.0
        let bcy = Double(bb[1] + bb[3]) / 2.0
        sp.font = st.font
        sp.inkH = st.inkH
        sp.targetW = st.targetW >= 0 ? st.targetW : (bw + st.widthDelta)
        sp.cx = st.hasCx ? st.cx : bcx + st.dx
        sp.cy = st.hasCy ? st.cy : bcy + st.dy
        sp.strokeR = st.strokeR
        sp.strokeSameFill = st.strokeSameFill
        sp.strokeC = st.strokeC
        sp.strokeAlpha = st.strokeAlpha
        sp.fill = st.fill
        sp.fillDilate = st.fillDilate
        sp.alphaGain = st.alphaGain
        sp.fakeBold = st.fakeBold
        sp.scaleX = st.scaleX
        sp.rotDeg = st.rotDeg
        sp.shadow = st.shadow
        sp.fadeIn = st.fadeIn
        sp.fadeOut = st.fadeOut
        sp.calibrateSample = st.calibrateSample
        sp.eraseWhiteThr = st.eraseWhiteThr
        sp.eraseDilR = st.eraseDilR
        sp.eraseChroma = st.eraseChroma
        sp.erasePad = st.erasePad
        sp.eraseGuardFrac = st.eraseGuardFrac
        sp.eraseDarkThr = st.eraseDarkThr
        sp.eraseDarkChroma = st.eraseDarkChroma
        sp.eraseMaxComp = st.eraseMaxComp
        sp.forceErase = st.forceErase
        sp.relaxMask = st.relaxMask
        sp.skipErase = st.skipErase
        sp.hasBg = st.hasBg
        sp.bgFill = st.bgFill
        sp.bgAlpha = st.bgAlpha
        sp.bgPad = st.bgPad
        sp.bgRadius = st.bgRadius
        sp.mask = st.mask
        sp.maskColor = st.maskColor
        sp.hasMaskColor = st.hasMaskColor
        sp.maskAlpha = st.maskAlpha
        sp.maskPad = st.maskPad
        sp.maskRadius = st.maskRadius
        sp.maskBox = st.maskBox
        specs.append(sp)
    }
}
if specs.isEmpty { fail("config 里没有任何需要重绘的 cn 行（全部 disabled / 非 cn）") }

// ---------- CoreText 渲染 ----------
func makeLayer(text: String, font: String, size: CGFloat, kern: CGFloat, rotDeg: Double,
               centerTopLeft: CGPoint, scaleX: CGFloat = 1.0) -> [UInt8] {
    func draw(_ ctx: CGContext, _ x: CGFloat, _ y: CGFloat, _ kern: CGFloat) {
        let ctFont = CTFontCreateWithName(font as CFString, size, nil)
        let attr = NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): ctFont,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 1, green: 1, blue: 1, alpha: 1),
            NSAttributedString.Key(kCTKernAttributeName as String): NSNumber(value: Double(kern)),
        ])
        ctx.setTextDrawingMode(.fill)
        ctx.textPosition = CGPoint(x: x, y: y)
        CTLineDraw(CTLineCreateWithAttributedString(attr), ctx)
    }
    // 探针画布放宽到 3 倍宽度，避免长行（targetW 大、x=100 起笔）在探针里被右边界裁掉导致锚点偏移
    let PW = W * 3
    var probeA = [UInt8](repeating: 0, count: PW * H * 4)
    probeA.withUnsafeMutableBytes { raw in
        let ctx = CGContext(data: raw.baseAddress, width: PW, height: H, bitsPerComponent: 8, bytesPerRow: PW * 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        if scaleX != 1.0 { ctx.scaleBy(x: scaleX, y: 1.0) }
        draw(ctx, 100 / scaleX, 300, kern)
    }
    var px0 = PW, px1 = -1, py0 = H, py1 = -1
    for y in 0..<H {
        let row = y * PW * 4
        for x in 0..<PW where probeA[row + x * 4 + 3] > 8 {
            if x < px0 { px0 = x }; if x > px1 { px1 = x }
            if y < py0 { py0 = y }; if y > py1 { py1 = y }
        }
    }
    guard px1 >= px0 else { return [UInt8](repeating: 0, count: W * H * 4) }
    let icxAnchor = CGFloat(px0 + px1) / 2.0
    let icyAnchorCG = CGFloat(H) - CGFloat(py0 + py1) / 2.0
    var out = [UInt8](repeating: 0, count: W * H * 4)
    out.withUnsafeMutableBytes { raw in
        let ctx = CGContext(data: raw.baseAddress, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.translateBy(x: centerTopLeft.x, y: CGFloat(H) - centerTopLeft.y)
        if rotDeg != 0 { ctx.rotate(by: CGFloat(rotDeg) * .pi / 180.0) }
        ctx.translateBy(x: -icxAnchor, y: -icyAnchorCG)
        if scaleX != 1.0 { ctx.scaleBy(x: scaleX, y: 1.0) }
        draw(ctx, 100 / scaleX, 300, kern)
    }
    return out
}

func alphaBox(_ a: [UInt8]) -> (x0: Int, x1: Int, y0: Int, y1: Int)? {
    var x0 = W, x1 = -1, y0 = H, y1 = -1
    for y in 0..<H {
        for x in 0..<W where a[y * W + x] > 8 {
            if x < x0 { x0 = x }; if x > x1 { x1 = x }
            if y < y0 { y0 = y }; if y > y1 { y1 = y }
        }
    }
    return x1 >= x0 ? (x0, x1, y0, y1) : nil
}
func layerAlpha(_ layer: [UInt8]) -> [UInt8] {
    var a = [UInt8](repeating: 0, count: W * H)
    for i in 0..<(W * H) { a[i] = layer[i * 4 + 3] }
    return a
}

func calibrateSize(font: String, targetInkH: Double, sample: String) -> CGFloat {
    var best: CGFloat = 30, err = Double.infinity
    var s: CGFloat = 8
    while s <= 128 {
        let layer = makeLayer(text: sample, font: font, size: s, kern: 0, rotDeg: 0, centerTopLeft: CGPoint(x: 360, y: 480))
        if let b = alphaBox(layerAlpha(layer)) {
            let h = Double(b.y1 - b.y0 + 1)
            let e = abs(h - targetInkH)
            if e < err { err = e; best = s }
        }
        s += 0.25
    }
    return best
}

func fitKern(font: String, size: CGFloat, text: String, targetW: Double, scaleX: CGFloat = 1.0) -> CGFloat {
    if targetW <= 0 { return 0 }
    let layer = makeLayer(text: text, font: font, size: size, kern: 0, rotDeg: 0, centerTopLeft: CGPoint(x: 360, y: 480), scaleX: scaleX)
    guard let b = alphaBox(layerAlpha(layer)) else { return 0 }
    let w0 = Double(b.x1 - b.x0 + 1)
    let n = text.count
    return n > 1 ? CGFloat((targetW - w0) / Double(n - 1)) / scaleX : 0
}

// ---------- 效果叠加（局部） ----------
struct Overlay { var x0: Int; var y0: Int; var w: Int; var h: Int; var rgba: [UInt8] }

func dilateLocal(_ a: [UInt8], _ w: Int, _ h: Int, _ r: Int) -> [UInt8] {
    if r <= 0 { return a }
    var tmp = a, out = a
    for y in 0..<h {
        for x in 0..<w {
            var m: UInt8 = 0
            var d = -r
            while d <= r { let xx = x + d; if xx >= 0 && xx < w { let v = a[y * w + xx]; if v > m { m = v } }; d += 1 }
            tmp[y * w + x] = m
        }
    }
    for y in 0..<h {
        for x in 0..<w {
            var m: UInt8 = 0
            var d = -r
            while d <= r { let yy = y + d; if yy >= 0 && yy < h { let v = tmp[yy * w + x]; if v > m { m = v } }; d += 1 }
            out[y * w + x] = m
        }
    }
    return out
}
func shiftLocal(_ a: [UInt8], _ w: Int, _ h: Int, _ dx: Int, _ dy: Int) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: w * h)
    for y in 0..<h {
        let sy = y - dy
        if sy < 0 || sy >= h { continue }
        for x in 0..<w {
            let sx = x - dx
            if sx < 0 || sx >= w { continue }
            out[y * w + x] = a[sy * w + sx]
        }
    }
    return out
}
func blurLocal(_ a: [UInt8], _ w: Int, _ h: Int, radius: Int) -> [UInt8] {
    if radius <= 0 { return a }
    var cur = a
    var tmp = a
    for _ in 0..<2 {
        for y in 0..<h {
            for x in 0..<w {
                var sum = 0, n = 0
                let xa = max(0, x - radius), xb = min(w - 1, x + radius)
                for xx in xa...xb { sum += Int(cur[y * w + xx]); n += 1 }
                tmp[y * w + x] = UInt8(sum / n)
            }
        }
        for y in 0..<h {
            for x in 0..<w {
                var sum = 0, n = 0
                let ya = max(0, y - radius), yb = min(h - 1, y + radius)
                for yy in ya...yb { sum += Int(tmp[yy * w + x]); n += 1 }
                cur[y * w + x] = UInt8(sum / n)
            }
        }
    }
    return cur
}

func buildOverlay(_ sp: LineSpec) -> (Overlay, CGFloat) {
    let sample = sp.calibrateSample.isEmpty ? sp.text : sp.calibrateSample
    let size = calibrateSize(font: sp.font, targetInkH: sp.inkH, sample: sample)
    let sx = CGFloat(sp.scaleX)
    let kern = fitKern(font: sp.font, size: size, text: sp.text, targetW: sp.targetW, scaleX: sx)
    let layer = makeLayer(text: sp.text, font: sp.font, size: size, kern: kern, rotDeg: sp.rotDeg,
                          centerTopLeft: CGPoint(x: sp.cx, y: sp.cy), scaleX: sx)
    let A = layerAlpha(layer)
    guard let bb = alphaBox(A) else {
        print("WARN 空叠层 \(sp.segId) 「\(sp.text)」")
        return (Overlay(x0: 0, y0: 0, w: 0, h: 0, rgba: []), size)
    }
    let sh: ShadowCfg? = sp.shadow
    var shPad = 0
    if let s0 = sh {
        let a0: Double = abs(s0.dx)
        let a1: Double = abs(s0.dy)
        let a2: Double = s0.blur * 3.0
        shPad = Int(ceil(a0 + a1 + a2 + 2.0))
    }
    let marg = max(sp.strokeR, sp.fillDilate) + shPad + 3
    let rx0 = max(0, bb.x0 - marg), rx1 = min(W - 1, bb.x1 + marg)
    let ry0 = max(0, bb.y0 - marg), ry1 = min(H - 1, bb.y1 + marg)
    let rw = rx1 - rx0 + 1, rh = ry1 - ry0 + 1
    var aL = [UInt8](repeating: 0, count: rw * rh)
    for y in 0..<rh { for x in 0..<rw { aL[y * rw + x] = A[(ry0 + y) * W + (rx0 + x)] } }
    var ov = [Float](repeating: 0, count: rw * rh * 4) // premult RGBA 0..1
    let gain = Float(sp.alphaGain)
    func over(_ aa: [UInt8], _ mul: Float, _ color: (Float, Float, Float)) {
        for i in 0..<(rw * rh) {
            let sa = min(1.0, Float(aa[i]) / 255.0 * mul * gain)
            if sa <= 0.002 { continue }
            let o: Int = i * 4
            let inv: Float = 1.0 - sa
            let r0: Float = color.0 * sa
            let g0: Float = color.1 * sa
            let b0: Float = color.2 * sa
            ov[o] = r0 + ov[o] * inv
            ov[o + 1] = g0 + ov[o + 1] * inv
            ov[o + 2] = b0 + ov[o + 2] * inv
            ov[o + 3] = sa + ov[o + 3] * inv
        }
    }
    if let s = sh {
        var S = shiftLocal(aL, rw, rh, Int(s.dx.rounded()), Int(s.dy.rounded()))
        S = blurLocal(S, rw, rh, radius: max(1, Int((s.blur / 1.5).rounded())))
        over(S, Float(s.alpha), (0, 0, 0))
    }
    if sp.strokeR > 0 {
        let st = dilateLocal(aL, rw, rh, sp.strokeR)
        if sp.strokeSameFill {
            over(st, 1.0, (Float(sp.fill.0) / 255, Float(sp.fill.1) / 255, Float(sp.fill.2) / 255))
        } else {
            over(st, Float(sp.strokeAlpha), (Float(sp.strokeC.0) / 255, Float(sp.strokeC.1) / 255, Float(sp.strokeC.2) / 255))
        }
    }
    if sp.fillDilate > 0 {
        let fA = dilateLocal(aL, rw, rh, sp.fillDilate)
        over(fA, 1.0, (Float(sp.fill.0) / 255, Float(sp.fill.1) / 255, Float(sp.fill.2) / 255))
    } else {
        // 字形填充色（layer 为白字，只取 alpha）——乘 alphaGain，0 时只留底板不画字
        for i in 0..<(rw * rh) {
            let a = Float(aL[i]) / 255.0 * gain
            if a <= 0.002 { continue }
            let o = i * 4
            let inv: Float = 1.0 - a
            ov[o] = Float(sp.fill.0) / 255.0 * a + ov[o] * inv
            ov[o + 1] = Float(sp.fill.1) / 255.0 * a + ov[o + 1] * inv
            ov[o + 2] = Float(sp.fill.2) / 255.0 * a + ov[o + 2] * inv
            ov[o + 3] = a + ov[o + 3] * inv
        }
    }
    var rgba = [UInt8](repeating: 0, count: rw * rh * 4)
    for i in 0..<(rw * rh * 4) { rgba[i] = UInt8(max(0, min(255, (ov[i] * 255).rounded()))) }
    return (Overlay(x0: rx0, y0: ry0, w: rw, h: rh, rgba: rgba), size)
}

// ---------- 擦除（掩码 + 调和/竖向插值） ----------
var sp0_forceErase: Bool = false
var sp0_relax: Bool = false
var gDbgOn = false
var gDbgTag = ""
var gDbgDir = cfgDir

func savePNG(_ path: String, _ rgba: [UInt8], _ w: Int, _ h: Int) {
    let cs = CGColorSpaceCreateDeviceRGB()
    let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
    guard let prov = CGDataProvider(data: Data(rgba) as CFData),
          let img = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                            space: cs, bitmapInfo: info, provider: prov, decode: nil,
                            shouldInterpolate: false, intent: .defaultIntent),
          let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, "public.png" as CFString, 1, nil)
    else { print("savePNG fail"); return }
    CGImageDestinationAddImage(dest, img, nil)
    CGImageDestinationFinalize(dest)
}

func eraseLine(_ buf: inout [UInt8], roi: [Int], whiteThr: Int, dilR: Int, iters: Int, guardFrac: Double, chroma: Int = 85,
               darkThr: Int = -1, darkChroma: Int = 45, maxComp: Int = 4000) {
    let x0 = max(2, roi[0]), y0 = max(2, roi[1]), x1 = min(W - 3, roi[2]), y1 = min(H - 3, roi[3])
    let w = x1 - x0 + 1, h = y1 - y0 + 1
    guard w > 8 && h > 8 else { return }
    // darkThr >= 0：双极性模式（黑字+白描边）。先用极暗像素（<=darkThr）建「墨核」栅格，
    // 亮候选只保留紧贴极暗像素（半径 4px）的白色描边，避免亮底上把整片背景当候选。
    var veryDark = [Bool](repeating: false, count: w * h)
    if darkThr >= 0 {
        for yy in 0..<h { for xx in 0..<w {
            let o = ((y0 + yy) * W + (x0 + xx)) * 4
            let r = Int(buf[o]), g = Int(buf[o + 1]), b = Int(buf[o + 2])
            let mx = max(r, max(g, b))
            if mx <= darkThr { veryDark[yy * w + xx] = true }
        } }
    }
    // 候选亮字像素
    var cand = [Bool](repeating: false, count: w * h)
    for yy in 0..<h { for xx in 0..<w {
        let o = ((y0 + yy) * W + (x0 + xx)) * 4
        let r = Int(buf[o]), g = Int(buf[o + 1]), b = Int(buf[o + 2])
        let mn = min(r, min(g, b)), mx = max(r, max(g, b))
        if mn >= whiteThr && mx - mn <= chroma {
            var ok = true
            if darkThr >= 0 {
                ok = false
                outerND: for dy in -4...4 {
                    let py = yy + dy; if py < 0 || py >= h { continue }
                    for dx in -4...4 {
                        let px = xx + dx; if px < 0 || px >= w { continue }
                        if veryDark[py * w + px] { ok = true; break outerND }
                    }
                }
            }
            if ok { cand[yy * w + xx] = true }
        }
    } }
    // 双极性模式只擦暗字（黑填充），白描边与抗锯齿晕靠 dilR 膨胀覆盖；亮像素不进掩码，避免把字外背景卷进来
    if darkThr >= 0 { cand = [Bool](repeating: false, count: w * h) }
    // 腐蚀出「粗笔画核心」：地毯/木纹的高频亮斑多为 1–2px，一腐蚀就掉，白字笔画能留下
    var core = [Bool](repeating: false, count: w * h)
    var coreCount = 0
    for yy in 1..<(h - 1) { for xx in 1..<(w - 1) where cand[yy * w + xx] {
        var ok = true
        for dy in -1...1 { for dx in -1...1 where !cand[(yy + dy) * w + xx + dx] { ok = false; break } }
        if ok { core[yy * w + xx] = true; coreCount += 1 }
    } }
    if coreCount == 0 { core = cand }
    // 双极性：暗候选（黑字填充）。不腐蚀（笔画细），靠「附近有亮描边」过滤孤立暗点。
    var candD = [Bool](repeating: false, count: w * h)
    if darkThr >= 0 {
        for yy in 0..<h { for xx in 0..<w {
            let o = ((y0 + yy) * W + (x0 + xx)) * 4
            let r = Int(buf[o]), g = Int(buf[o + 1]), b = Int(buf[o + 2])
            let mx = max(r, max(g, b)), mn = min(r, min(g, b))
            if mx <= darkThr && mx - mn <= darkChroma { candD[yy * w + xx] = true }
        } }
    }
    // 要求附近 5px 内有暗像素（描边）
    var q = [Bool](repeating: false, count: w * h)
    for yy in 0..<h { for xx in 0..<w where cand[yy * w + xx] || core[yy * w + xx] {
        var hit = false
        outer: for dy in -5...5 {
            let py = yy + dy; if py < 0 || py >= h { continue }
            for dx in -5...5 {
                let px = xx + dx; if px < 0 || px >= w { continue }
                if cand[py * w + px] || core[py * w + px] { continue }
                let o = ((y0 + py) * W + (x0 + px)) * 4
                let lum = 0.299 * Double(buf[o]) + 0.587 * Double(buf[o + 1]) + 0.114 * Double(buf[o + 2])
                if lum <= 105 { hit = true; break outer }
            }
        }
        q[yy * w + xx] = hit || sp0_relax
    } }
    if darkThr >= 0 {
        for yy in 0..<h { for xx in 0..<w where candD[yy * w + xx] {
            var hit = false
            outerD: for dy in -5...5 {
                let py = yy + dy; if py < 0 || py >= h { continue }
                for dx in -5...5 {
                    let px = xx + dx; if px < 0 || px >= w { continue }
                    let o = ((y0 + py) * W + (x0 + px)) * 4
                    let lum = 0.299 * Double(buf[o]) + 0.587 * Double(buf[o + 1]) + 0.114 * Double(buf[o + 2])
                    if lum >= 130 { hit = true; break outerD }
                }
            }
            q[yy * w + xx] = hit || sp0_relax
            if q[yy * w + xx] { core[yy * w + xx] = true }
        } }
    }
    // 连通域过滤 4..maxComp
    let compMax = maxComp
    var lab = [Bool](repeating: false, count: w * h)
    var mask = [Bool](repeating: false, count: w * h)
    var any = false
    for yy in 0..<h { for xx in 0..<w where core[yy * w + xx] && q[yy * w + xx] && !lab[yy * w + xx] {
        var stack = [(yy, xx)]; lab[yy * w + xx] = true
        var comp: [(Int, Int)] = []
        while let (cy, cx) = stack.popLast() {
            comp.append((cy, cx))
            if comp.count > compMax + 500 { break }
            for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                let ny = cy + dy, nx = cx + dx
                if ny < 0 || ny >= h || nx < 0 || nx >= w { continue }
                if q[ny * w + nx] && core[ny * w + nx] && !lab[ny * w + nx] { lab[ny * w + nx] = true; stack.append((ny, nx)) }
            }
        }
        if comp.count >= 4 && comp.count <= compMax { for (cy, cx) in comp { mask[cy * w + cx] = true }; any = true }
    } }
    if !any { return }
    // dilate
    var tmp = mask
    for yy in 0..<h { for xx in 0..<w where !mask[yy * w + xx] {
        var hit = false
        let xa = max(0, xx - dilR), xb = min(w - 1, xx + dilR)
        for k in xa...xb where mask[yy * w + k] { hit = true; break }
        tmp[yy * w + xx] = hit
    } }
    var mask2 = tmp
    for yy in 0..<h { for xx in 0..<w where !tmp[yy * w + xx] {
        var hit = false
        let ya = max(0, yy - dilR), yb = min(h - 1, yy + dilR)
        for k in ya...yb where tmp[k * w + xx] { hit = true; break }
        mask2[yy * w + xx] = hit
    } }
    mask = mask2
    // 守卫：白字压白底（白纱帘/屏幕/亮墙）掩码失控 → 跳过擦除，靠重绘字盖住原文
    var mCount = 0
    for i in 0..<(w * h) where mask[i] { mCount += 1 }
    let mFrac = Double(mCount) / Double(w * h)
    if mFrac > guardFrac && !sp0_forceErase {
        if gDbgOn { print(String(format: "SKIP erase maskFrac=%.2f > guard %.2f", mFrac, guardFrac)) }
        return
    }
    // flat：纯色/低纹理底（深色柜体、米色地毯）用周边中位色铺满
    if GFILL == "flat" {
        var hR = [Int](repeating: 0, count: 256)
        var hG = hR, hB = hR
        var cnt = 0
        for yy in 0..<h {
            for xx in 0..<w {
                if mask[yy * w + xx] { continue }
                var near = false
                var ky = max(0, yy - 10)
                while ky <= min(h - 1, yy + 10) && !near {
                    var kx = max(0, xx - 10)
                    while kx <= min(w - 1, xx + 10) {
                        if mask[ky * w + kx] { near = true; break }
                        kx += 2
                    }
                    ky += 2
                }
                if !near { continue }
                let o = ((y0 + yy) * W + (x0 + xx)) * 4
                hR[Int(buf[o])] += 1
                hG[Int(buf[o + 1])] += 1
                hB[Int(buf[o + 2])] += 1
                cnt += 1
            }
        }
        if cnt > 40 {
            var mR = 128, mG = 128, mB = 128
            var a1 = 0, a2 = 0, a3 = 0
            let half = cnt / 2
            var done1 = false, done2 = false, done3 = false
            for i in 0..<256 {
                a1 += hR[i]; a2 += hG[i]; a3 += hB[i]
                if !done1 && a1 >= half { mR = i; done1 = true }
                if !done2 && a2 >= half { mG = i; done2 = true }
                if !done3 && a3 >= half { mB = i; done3 = true }
            }
            var seed: UInt32 = UInt32(truncatingIfNeeded: (y0 &* 7919) &+ (x0 &* 104729))
            for yy in 0..<h {
                for xx in 0..<w {
                    if !mask[yy * w + xx] { continue }
                    seed = seed &* 1664525 &+ 1013904223
                    let n = Int((seed >> 24) & 7) - 3
                    let o = ((y0 + yy) * W + (x0 + xx)) * 4
                    buf[o] = UInt8(max(0, min(255, mR + n)))
                    buf[o + 1] = UInt8(max(0, min(255, mG + n)))
                    buf[o + 2] = UInt8(max(0, min(255, mB + n)))
                }
            }
            return
        }
    }
    // 竖向插值填充（默认）
    var R = [Float](repeating: 0, count: w * h), G = R, B = R
    for yy in 0..<h { for xx in 0..<w {
        let o = ((y0 + yy) * W + (x0 + xx)) * 4
        R[yy * w + xx] = Float(buf[o]); G[yy * w + xx] = Float(buf[o + 1]); B[yy * w + xx] = Float(buf[o + 2])
    } }
    if GFILL != "harm" {
        for xx in 0..<w {
            var yy = 0
            while yy < h {
                if !mask[yy * w + xx] { yy += 1; continue }
                let ys = yy
                while yy < h && mask[yy * w + xx] { yy += 1 }
                let ye = yy - 1
                let ai = ys - 1, bi = ye + 1
                let hasA: Bool = ai >= 0
                let hasB: Bool = bi < h
                if !hasA && !hasB { continue }
                let oa = ai * w + xx, ob = bi * w + xx
                let ar: Float = hasA ? R[oa] : 0, ag: Float = hasA ? G[oa] : 0, ab: Float = hasA ? B[oa] : 0
                let br: Float = hasB ? R[ob] : 0, bg: Float = hasB ? G[ob] : 0, bbb: Float = hasB ? B[ob] : 0
                let span: Float = Float(ye - ys + 2)
                for y2 in ys...ye {
                    let t: Float = Float(y2 - ys + 1) / span
                    let i = y2 * w + xx
                    if hasA && hasB {
                        R[i] = ar + (br - ar) * t
                        G[i] = ag + (bg - ag) * t
                        B[i] = ab + (bbb - ab) * t
                    } else if hasA {
                        R[i] = ar; G[i] = ag; B[i] = ab
                    } else {
                        R[i] = br; G[i] = bg; B[i] = bbb
                    }
                }
            }
        }
        // 纹理细节转移：从 ROI 上方借同尺度高频颗粒
        if DETAIL_SHIFT != 0 {
            let sh = h + 24
            let sy0 = max(0, y0 - sh)
            if y0 - sh >= 0 {
                let sw = w, shh = h
                var origA = [Float](repeating: 0, count: sw * shh * 3)
                for yy in 0..<shh { for xx in 0..<sw {
                    let o = ((sy0 + yy) * W + (x0 + xx)) * 4
                    let i3 = (yy * sw + xx) * 3
                    origA[i3] = Float(buf[o]); origA[i3 + 1] = Float(buf[o + 1]); origA[i3 + 2] = Float(buf[o + 2])
                } }
                let r = 4
                var blurA = [Float](repeating: 0, count: sw * shh * 3)
                for c in 0..<3 {
                    var t2 = [Float](repeating: 0, count: sw * shh)
                    for yy in 0..<shh { for xx in 0..<sw {
                        var sum: Float = 0, cnt: Float = 0
                        let xa = max(0, xx - r), xb = min(sw - 1, xx + r)
                        for k in xa...xb { sum += origA[(yy * sw + k) * 3 + c]; cnt += 1 }
                        t2[yy * sw + xx] = sum / cnt
                    } }
                    for xx in 0..<sw { for yy in 0..<shh {
                        var sum: Float = 0, cnt: Float = 0
                        let ya = max(0, yy - r), yb = min(shh - 1, yy + r)
                        for k in ya...yb { sum += t2[k * sw + xx]; cnt += 1 }
                        blurA[(yy * sw + xx) * 3 + c] = sum / cnt
                    } }
                }
                for yy in 0..<h { for xx in 0..<w where mask[yy * w + xx] {
                    let i = yy * w + xx
                    let i3 = i * 3
                    R[i] += origA[i3] - blurA[i3]
                    G[i] += origA[i3 + 1] - blurA[i3 + 1]
                    B[i] += origA[i3 + 2] - blurA[i3 + 2]
                } }
            }
        }
        if gDbgOn {
            var out2 = [UInt8](repeating: 0, count: w * h * 4)
            for yy in 0..<h { for xx in 0..<w {
                let i = yy * w + xx, o2 = i * 4
                if mask[i] {
                    out2[o2] = UInt8(max(0, min(255, R[i]))); out2[o2 + 1] = UInt8(max(0, min(255, G[i]))); out2[o2 + 2] = UInt8(max(0, min(255, B[i])))
                    out2[o2 + 3] = 255
                } else {
                    out2[o2] = buf[((y0 + yy) * W + x0 + xx) * 4]; out2[o2 + 1] = buf[((y0 + yy) * W + x0 + xx) * 4 + 1]; out2[o2 + 2] = buf[((y0 + yy) * W + x0 + xx) * 4 + 2]; out2[o2 + 3] = 255
                }
            } }
            savePNG(gDbgDir + "/dbg_\(gDbgTag).png", out2, w, h)
        }
        // 横向平滑 r=1
        var R3 = R, G3 = G, B3 = B
        for yy in 0..<h { for xx in 0..<w where mask[yy * w + xx] {
            var sr: Float = 0, sg: Float = 0, sb: Float = 0, n: Float = 0
            let xa = max(0, xx - 1), xb = min(w - 1, xx + 1)
            for k in xa...xb {
                let j = yy * w + k
                sr += R[j]; sg += G[j]; sb += B[j]; n += 1
            }
            let i = yy * w + xx
            R3[i] = sr / n; G3[i] = sg / n; B3[i] = sb / n
        } }
        for yy in 0..<h { for xx in 0..<w where mask[yy * w + xx] {
            let i = yy * w + xx
            let o = ((y0 + yy) * W + (x0 + xx)) * 4
            buf[o] = UInt8(max(0, min(255, R3[i].rounded())))
            buf[o + 1] = UInt8(max(0, min(255, G3[i].rounded())))
            buf[o + 2] = UInt8(max(0, min(255, B3[i].rounded())))
        } }
        return
    }
    // 调和（harm）分支
    var known = mask.map { !$0 }
    for _ in 0..<50 {
        var changed = false
        var nk = known
        for yy in 0..<h { for xx in 0..<w where !known[yy * w + xx] {
            var r = 0.0, g = 0.0, b = 0.0, n = 0.0
            for dy in -1...1 { for dx in -1...1 {
                if dx == 0 && dy == 0 { continue }
                let ny = yy + dy, nx = xx + dx
                if ny < 0 || ny >= h || nx < 0 || nx >= w { continue }
                let ni = ny * w + nx
                if known[ni] { r += Double(R[ni]); g += Double(G[ni]); b += Double(B[ni]); n += 1 }
            } }
            if n > 0 { let i = yy * w + xx; R[i] = Float(r / n); G[i] = Float(g / n); B[i] = Float(b / n); nk[i] = true; changed = true }
        } }
        known = nk
        if !changed { break }
    }
    var R2 = R, G2 = G, B2 = B
    for _ in 0..<iters {
        R2 = R; G2 = G; B2 = B
        for yy in 1..<(h - 1) { for xx in 1..<(w - 1) where mask[yy * w + xx] {
            let i = yy * w + xx
            let iu = i - w, id = i + w, il = i - 1, ir = i + 1
            R2[i] = (R[iu] + R[id] + R[il] + R[ir]) * 0.25
            G2[i] = (G[iu] + G[id] + G[il] + G[ir]) * 0.25
            B2[i] = (B[iu] + B[id] + B[il] + B[ir]) * 0.25
        } }
        swap(&R, &R2); swap(&G, &G2); swap(&B, &B2)
    }
    for yy in 0..<h { for xx in 0..<w where mask[yy * w + xx] {
        let i = yy * w + xx
        let o = ((y0 + yy) * W + (x0 + xx)) * 4
        buf[o] = UInt8(max(0, min(255, R[i].rounded())))
        buf[o + 1] = UInt8(max(0, min(255, G[i].rounded())))
        buf[o + 2] = UInt8(max(0, min(255, B[i].rounded())))
    } }
}

// ---------- 底板（圆角矩形）----------
func fillBgRect(_ buf: inout [UInt8], _ rect: [Int], radius: Double, color: (Int, Int, Int), alpha: Double) {
    if alpha <= 0.001 { return }
    let x0 = max(0, rect[0]), y0 = max(0, rect[1]), x1 = min(W - 1, rect[2]), y1 = min(H - 1, rect[3])
    if x1 < x0 || y1 < y0 { return }
    let r = max(0, min(radius, Double(min(x1 - x0 + 1, y1 - y0 + 1)) / 2))
    let cr = Float(color.0), cg = Float(color.1), cb = Float(color.2)
    for y in y0...y1 {
        for x in x0...x1 {
            var cov: Double = 1.0
            if r > 0.5 {
                let px = Double(x) + 0.5, py = Double(y) + 0.5
                let cx0 = Double(x0) + r, cx1 = Double(x1 + 1) - r
                let cy0 = Double(y0) + r, cy1 = Double(y1 + 1) - r
                let dx = max(max(cx0 - px, px - cx1), 0)
                let dy = max(max(cy0 - py, py - cy1), 0)
                if dx > 0 && dy > 0 {
                    let d = (dx * dx + dy * dy).squareRoot()
                    cov = max(0, min(1, r - d + 0.5))
                }
            }
            if cov <= 0 { continue }
            let a = Float(min(1.0, max(0.0, alpha * cov)))
            let inv = 1 - a
            let o = (y * W + x) * 4
            buf[o] = UInt8(max(0, min(255, cr * a + Float(buf[o]) * inv)))
            buf[o + 1] = UInt8(max(0, min(255, cg * a + Float(buf[o + 1]) * inv)))
            buf[o + 2] = UInt8(max(0, min(255, cb * a + Float(buf[o + 2]) * inv)))
        }
    }
}

func compositeOverlay(_ buf: inout [UInt8], _ ov: Overlay, opacity: Double, _ ox: Int = 0, _ oy: Int = 0) {
    if opacity <= 0.001 || ov.w == 0 { return }
    let op = Float(opacity)
    for yy in 0..<ov.h {
        let gy = ov.y0 + yy + oy
        if gy < 0 || gy >= H { continue }
        for xx in 0..<ov.w {
            let gx = ov.x0 + xx + ox
            if gx < 0 || gx >= W { continue }
            let o = (gy * W + gx) * 4, s = (yy * ov.w + xx) * 4
            let sa = Float(ov.rgba[s + 3]) / 255.0 * op
            if sa <= 0.002 { continue }
            let inv = 1 - sa
            buf[o] = UInt8(max(0, min(255, Float(ov.rgba[s]) * op + Float(buf[o]) * inv)))
            buf[o + 1] = UInt8(max(0, min(255, Float(ov.rgba[s + 1]) * op + Float(buf[o + 1]) * inv)))
            buf[o + 2] = UInt8(max(0, min(255, Float(ov.rgba[s + 2]) * op + Float(buf[o + 2]) * inv)))
        }
    }
}

// ---------- 蒙版模式辅助：自动取色 + 对比度守卫 ----------
// 自动取色：取蒙版框外上方、下方各几行的像素中位数（源帧 RGBA 顺序），避开被盖字幕本身。
func sampleMaskColor(_ frame: [UInt8], rect: [Int]) -> (Int, Int, Int) {
    let x0 = max(0, rect[0] + 4), x1 = min(W - 1, rect[2] - 4)
    if x1 < x0 { return (240, 240, 240) }
    let step = max(1, (x1 - x0) / 80)
    var rs: [Int] = [], gs: [Int] = [], bs: [Int] = []
    let bands = [(rect[1] - 8, rect[1] - 3), (rect[3] + 3, rect[3] + 8)]
    for (ya, yb) in bands {
        let lo = max(0, ya), hi = min(H - 1, yb)
        if hi < lo { continue }
        for y in lo...hi {
            var x = x0
            while x <= x1 {
                let i = (y * W + x) * 4
                rs.append(Int(frame[i])); gs.append(Int(frame[i + 1])); bs.append(Int(frame[i + 2]))
                x += step
            }
        }
    }
    if rs.isEmpty { return (240, 240, 240) }
    func med(_ a: [Int]) -> Int { let s = a.sorted(); return s[s.count / 2] }
    return (med(rs), med(gs), med(bs))
}

// 自动取到的底色若与字色太接近，就强行换成反差底色：亮字→深底，暗字→浅底。
func adaptMaskColor(_ c: (Int, Int, Int), fill: (Int, Int, Int), alpha: Double) -> (Int, Int, Int) {
    func lum(_ v: (Int, Int, Int)) -> Double { 0.299 * Double(v.0) + 0.587 * Double(v.1) + 0.114 * Double(v.2) }
    let fl = lum(fill), ml = lum(c)
    if fl > 128 {
        // 亮字：蒙版要够暗（半透明时按与黑底的混合粗算）
        let eff = ml * alpha + 18.0 * (1 - alpha)
        if eff > 95 { return (16, 16, 20) }
    } else {
        let eff = ml * alpha + 250.0 * (1 - alpha)
        if eff < 165 { return (240, 240, 240) }
    }
    return c
}

// ---------- 预计算叠层 ----------
struct Prepared {
    var sp: LineSpec
    var ov: Overlay
    var eraseROI: [Int]
    var bgRect: [Int]
    var maskRect: [Int]?
}
var prepared: [Prepared] = []
print("源 \(W)x\(H) @\(String(format: "%.2f", fps))fps 「\((SRC as NSString).lastPathComponent)」")
for sp in specs {
    let (ov, size) = buildOverlay(sp)
    let pad = sp.erasePad
    let roi = [max(0, sp.rawBox[0] - pad[0]), max(0, sp.rawBox[1] - pad[1]),
               min(W - 1, sp.rawBox[2] + pad[2]), min(H - 1, sp.rawBox[3] + pad[3])]
    print(String(format: "%@ %@ size=%.1f kern=%.2f 框[%d,%d,%d,%d] 叠层%d×%d 帧%d–%d 「%@」",
                 key.isEmpty ? "clip" : key, sp.segId, Double(size), 0.0,
                 sp.rawBox[0], sp.rawBox[1], sp.rawBox[2], sp.rawBox[3], ov.w, ov.h, sp.sf, sp.ef, sp.text))
    let bgP = sp.bgPad
    let bgRect = [sp.rawBox[0] - bgP[0], sp.rawBox[1] - bgP[1], sp.rawBox[2] + bgP[2], sp.rawBox[3] + bgP[3]]
    var mrect: [Int]? = nil
    if sp.mask {
        if let mb = sp.maskBox {
            mrect = [max(0, mb[0]), max(0, mb[1]), min(W - 1, mb[2]), min(H - 1, mb[3])]
        } else {
            let mp = sp.maskPad
            mrect = [max(0, sp.rawBox[0] - mp[0]), max(0, sp.rawBox[1] - mp[1]),
                     min(W - 1, sp.rawBox[2] + mp[2]), min(H - 1, sp.rawBox[3] + mp[3])]
        }
        print(String(format: "   [mask] %@ 矩形%@ 色%@ α%.2f r%.0f%@", sp.segId, String(describing: mrect!),
                     sp.hasMaskColor ? String(describing: sp.maskColor) : "自动", sp.maskAlpha, sp.maskRadius,
                     sp.hasMaskColor ? "" : "（按首帧采样）"))
    }
    prepared.append(Prepared(sp: sp, ov: ov, eraseROI: roi, bgRect: bgRect, maskRect: mrect))
}
// 自动取色的解析结果（首帧算一次，整段固定，避免逐帧闪烁）
var maskResolved = [(Int, Int, Int)?](repeating: nil, count: prepared.count)
if dryRun {
    print("dry-run 完成：\(specs.count) 行叠层已编译，未编码")
    exit(0)
}

// ---------- 象寄底片（remove-text 底帧对齐） ----------
var plateOut: AVAssetReaderTrackOutput? = nil
var plateReader: AVAssetReader? = nil
var plateCur: [UInt8]? = nil
var plateWait: (t: Double, buf: [UInt8])? = nil
if usePlate {
    guard let p = cfg["plate"] as? String, !p.isEmpty else { fail("usePlate=true 但 config 缺 plate 路径") }
    let platePath = resolvePath(p)
    guard FileManager.default.fileExists(atPath: platePath) else { fail("找不到底片: \(platePath)") }
    let pa = AVURLAsset(url: URL(fileURLWithPath: platePath))
    guard let pt = pa.tracks(withMediaType: .video).first else { fail("底片没有视频轨: \(platePath)") }
    let pr = try! AVAssetReader(asset: pa)
    let po = AVAssetReaderTrackOutput(track: pt, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
    po.alwaysCopiesSampleData = false
    pr.add(po)
    if pr.startReading() { plateOut = po; plateReader = pr; print("底片接入: \(platePath)") }
}

func loadBGRA(_ sb: CMSampleBuffer) -> [UInt8]? {
    guard let pb = CMSampleBufferGetImageBuffer(sb) else { return nil }
    CVPixelBufferLockBaseAddress(pb, .readOnly); defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
    let bw = CVPixelBufferGetWidth(pb), bh = CVPixelBufferGetHeight(pb)
    let stride = CVPixelBufferGetBytesPerRow(pb)
    guard bw == W, bh == H, let base = CVPixelBufferGetBaseAddress(pb) else { return nil }
    var out = [UInt8](repeating: 255, count: W * H * 4)
    for y in 0..<H {
        let row = base.advanced(by: y * stride).assumingMemoryBound(to: UInt8.self)
        out.withUnsafeMutableBytes { raw in
            let dst = raw.baseAddress!.advanced(by: y * W * 4).assumingMemoryBound(to: UInt8.self)
            for x in 0..<W { dst[x * 4] = row[x * 4 + 2]; dst[x * 4 + 1] = row[x * 4 + 1]; dst[x * 4 + 2] = row[x * 4]; dst[x * 4 + 3] = 255 }
        }
    }
    return out
}

func plateFrame(at t: Double) -> [UInt8]? {
    guard let po = plateOut else { return nil }
    while plateWait == nil {
        guard let sb = po.copyNextSampleBuffer() else { return plateCur }
        if let b = loadBGRA(sb) { plateWait = (CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sb)), b) }
    }
    while let w0 = plateWait, w0.t <= t + 0.0005 {
        plateCur = w0.buf
        plateWait = nil
        guard let sb = po.copyNextSampleBuffer() else { return plateCur }
        if let b = loadBGRA(sb) { plateWait = (CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sb)), b) }
        else { plateWait = nil }
    }
    return plateCur ?? plateWait?.buf
}

// ---------- 视频编码 ----------
let srcKbps = Int(vtrack.estimatedDataRate / 1000)
let outKbps = max(2_000_000, srcKbps * 1100)
print("源码率 \(srcKbps)kbps → 输出码率 \(outKbps/1000)kbps")
try? FileManager.default.createDirectory(atPath: OUTDIR, withIntermediateDirectories: true)
try? FileManager.default.removeItem(atPath: OUTTMP)
let writer = try AVAssetWriter(outputURL: URL(fileURLWithPath: OUTTMP), fileType: .mp4)
let vSettings: [String: Any] = [
    AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: W, AVVideoHeightKey: H,
    AVVideoCompressionPropertiesKey: [
        AVVideoAverageBitRateKey: outKbps,
        AVVideoMaxKeyFrameIntervalKey: Int(fps * 2),
        AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
    ],
]
let vIn = AVAssetWriterInput(mediaType: .video, outputSettings: vSettings)
vIn.expectsMediaDataInRealTime = false
let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: vIn, sourcePixelBufferAttributes: [
    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
    kCVPixelBufferWidthKey as String: W, kCVPixelBufferHeightKey as String: H,
])
writer.add(vIn)
guard writer.startWriting() else { fail("writer 启动失败 \(String(describing: writer.error))") }
writer.startSession(atSourceTime: .zero)

let reader = try! AVAssetReader(asset: asset)
let vOut = AVAssetReaderTrackOutput(track: vtrack, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
vOut.alwaysCopiesSampleData = false
reader.add(vOut); reader.startReading()

var fi = 0, procFrames = 0, procLines = 0
let t0 = Date()
while let sb = vOut.copyNextSampleBuffer() {
    guard let bgra = loadBGRA(sb) else { fi += 1; continue }
    var rgba = bgra
    var activeIdx: [Int] = []
    for (i, p) in prepared.enumerated() where fi >= p.sp.sf && fi <= p.sp.ef { activeIdx.append(i) }
    if !activeIdx.isEmpty {
        procFrames += 1
        if usePlate, let pf = plateFrame(at: CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sb))), pf.count == W * H * 4 {
            rgba = pf
        }
        func fadeOp(_ sp: LineSpec) -> Double {
            var op = 1.0
            if sp.fadeIn > 0 { op = min(op, Double(fi - sp.sf + 1) / Double(sp.fadeIn)) }
            if sp.fadeOut > 0 { op = min(op, Double(sp.ef - fi + 1) / Double(sp.fadeOut)) }
            return max(0, min(1, op))
        }
        // 1) 擦原字（蒙版行跳过：整块盖住，不抠字）
        var dbgN = 0
        for i in activeIdx {
            let p = prepared[i]
            gDbgTag = "\(p.sp.segId)_f\(fi)_\(dbgN)"
            dbgN += 1
            gDbgOn = !dbgSeg.isEmpty && p.sp.segId == dbgSeg && fi == dbgFrame
            if !dbgSeg.isEmpty && fi == dbgFrame { print("DBG fi=\(fi) seg=\(p.sp.segId) roi=\(p.eraseROI)") }
            if p.sp.skipErase || usePlate || p.sp.mask { continue }
            sp0_forceErase = p.sp.forceErase
            sp0_relax = p.sp.relaxMask
            eraseLine(&rgba, roi: p.eraseROI, whiteThr: p.sp.eraseWhiteThr, dilR: p.sp.eraseDilR, iters: 36,
                      guardFrac: p.sp.eraseGuardFrac, chroma: p.sp.eraseChroma,
                      darkThr: p.sp.eraseDarkThr, darkChroma: p.sp.eraseDarkChroma, maxComp: p.sp.eraseMaxComp)
        }
        // 2) 先铺底板 / 蒙版（全部铺完再写字：同一蒙版框被多行共用时，后铺的不会盖掉先写的字）
        for i in activeIdx {
            let p = prepared[i]
            let sp = p.sp
            let op = fadeOp(sp)
            if sp.hasBg { fillBgRect(&rgba, p.bgRect, radius: sp.bgRadius, color: sp.bgFill, alpha: sp.bgAlpha * op) }
            if let mr = p.maskRect {
                var col = maskResolved[i] ?? sp.maskColor
                if !sp.hasMaskColor {
                    if maskResolved[i] == nil {
                        let sm = sampleMaskColor(bgra, rect: mr)
                        col = adaptMaskColor(sm, fill: sp.fill, alpha: sp.maskAlpha)
                        maskResolved[i] = col
                    }
                }
                fillBgRect(&rgba, mr, radius: sp.maskRadius, color: col, alpha: sp.maskAlpha * op)
            }
        }
        // 3) 再贴字
        for i in activeIdx {
            let p = prepared[i]
            let sp = p.sp
            let op = fadeOp(sp)
            if sp.fakeBold > 0 {
                compositeOverlay(&rgba, p.ov, opacity: op, 0, 0)
                compositeOverlay(&rgba, p.ov, opacity: op * 0.7, sp.fakeBold, 0)
                compositeOverlay(&rgba, p.ov, opacity: op * 0.7, 0, sp.fakeBold)
                compositeOverlay(&rgba, p.ov, opacity: op * 0.5, sp.fakeBold, sp.fakeBold)
            } else {
                compositeOverlay(&rgba, p.ov, opacity: op)
            }
            procLines += 1
        }
    }
    guard let pool = adaptor.pixelBufferPool else { break }
    var dst: CVPixelBuffer?
    CVPixelBufferPoolCreatePixelBuffer(nil, pool, &dst)
    guard let outPB = dst else { break }
    CVPixelBufferLockBaseAddress(outPB, [])
    if let base = CVPixelBufferGetBaseAddress(outPB) {
        let stride = CVPixelBufferGetBytesPerRow(outPB)
        for y in 0..<H {
            let row = base.advanced(by: y * stride).assumingMemoryBound(to: UInt8.self)
            for x in 0..<W {
                let s = (y * W + x) * 4
                row[x * 4] = rgba[s + 2]; row[x * 4 + 1] = rgba[s + 1]; row[x * 4 + 2] = rgba[s]; row[x * 4 + 3] = 255
            }
        }
    }
    CVPixelBufferUnlockBaseAddress(outPB, [])
    var waitN = 0
    while !vIn.isReadyForMoreMediaData {
        if writer.status != .writing { break }
        usleep(1000); waitN += 1
        if waitN > 20000 { print("encode wait timeout"); break }
    }
    adaptor.append(outPB, withPresentationTime: CMSampleBufferGetPresentationTimeStamp(sb))
    fi += 1
}
vIn.markAsFinished()
reader.cancelReading()
writer.endSession(atSourceTime: CMTime(seconds: CMTimeGetSeconds(asset.duration), preferredTimescale: 600))
let sem = DispatchSemaphore(value: 0)
writer.finishWriting { sem.signal() }
while sem.wait(timeout: .now() + 0.2) != .success { RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.05)) }
print(String(format: "帧 %d，处理 %d 帧 / %d 行，耗时 %.1fs，writer=%d", fi, procFrames, procLines, Date().timeIntervalSince(t0), writer.status.rawValue))

func muxAudio(_ videoPath: String, _ audioFrom: URL, _ outPath: String) -> Bool {
    let comp = AVMutableComposition()
    let vA = AVURLAsset(url: URL(fileURLWithPath: videoPath))
    let aA = AVURLAsset(url: audioFrom)
    guard let vT = vA.tracks(withMediaType: .video).first,
          let aT = aA.tracks(withMediaType: .audio).first,
          let cv = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
          let ca = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { print("合成轨失败"); return false }
    let dur = vA.duration
    try? cv.insertTimeRange(CMTimeRange(start: .zero, duration: dur), of: vT, at: .zero)
    try? ca.insertTimeRange(CMTimeRange(start: .zero, duration: min(dur, aA.duration)), of: aT, at: .zero)
    cv.preferredTransform = vT.preferredTransform
    try? FileManager.default.removeItem(atPath: outPath)
    guard let ex = AVAssetExportSession(asset: comp, presetName: AVAssetExportPresetPassthrough) else { return false }
    ex.outputURL = URL(fileURLWithPath: outPath); ex.outputFileType = .mp4; ex.shouldOptimizeForNetworkUse = true
    let sem2 = DispatchSemaphore(value: 0)
    ex.exportAsynchronously { sem2.signal() }
    while sem2.wait(timeout: .now() + 0.2) != .success { RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.05)) }
    if ex.status != .completed { print("导出失败 \(String(describing: ex.error))") }
    return ex.status == .completed
}

if writer.status == .completed {
    let hasAudio = !asset.tracks(withMediaType: .audio).isEmpty
    var ok = false
    if hasAudio {
        ok = muxAudio(OUTTMP, URL(fileURLWithPath: SRC), OUTMP4)
    } else {
        try? FileManager.default.removeItem(atPath: OUTMP4)
        ok = (try? FileManager.default.moveItem(atPath: OUTTMP, toPath: OUTMP4)) != nil
    }
    print(ok ? "✓ 成片: \(OUTMP4)" : "✗ 合轨失败，保留无声版 \(OUTTMP)")
    if ok { try? FileManager.default.removeItem(atPath: OUTTMP) }
} else {
    print("✗ writer 失败 \(writer.status.rawValue) \(String(describing: writer.error))")
    exit(1)
}
