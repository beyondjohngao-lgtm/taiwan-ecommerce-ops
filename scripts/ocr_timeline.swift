import Foundation
import AVFoundation
import Vision

// usage: ocr_timeline <video> <out.json> [--min-conf 0.25] [--min-height 0.006] [--langs zh-Hans,en-US]
// 逐帧 OCR（Apple Vision，macOS 本地、零依赖），输出每帧命中的文字与像素框（左上角原点）。
// 帧号 f 从 0 开始；t = 该帧 PTS 秒。box = [x0, y0, x1, y1]（像素，已裁剪到画面内）。
let a = CommandLine.arguments
guard a.count >= 3 else {
    print("usage: ocr_timeline <video> <out.json> [--min-conf 0.25] [--min-height 0.006] [--langs zh-Hans,en-US]")
    exit(1)
}
let src = a[1], outPath = a[2]
var minConf = 0.25
var minHeight = 0.006
var langs = ["zh-Hans", "en-US"]
var i = 3
while i < a.count {
    switch a[i] {
    case "--min-conf": if i + 1 < a.count { minConf = Double(a[i + 1]) ?? minConf; i += 1 }
    case "--min-height": if i + 1 < a.count { minHeight = Double(a[i + 1]) ?? minHeight; i += 1 }
    case "--langs": if i + 1 < a.count { langs = a[i + 1].split(separator: ",").map { String($0) }; i += 1 }
    default: break
    }
    i += 1
}

let asset = AVURLAsset(url: URL(fileURLWithPath: src))
guard let track = asset.tracks(withMediaType: .video).first,
      let reader = try? AVAssetReader(asset: asset) else {
    print("打不开视频: \(src)"); exit(1)
}
let iw = Int(track.naturalSize.width.rounded()), ih = Int(track.naturalSize.height.rounded())
let fps = Double(track.nominalFrameRate) > 0 ? Double(track.nominalFrameRate) : 30.0
let out = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
out.alwaysCopiesSampleData = false
reader.add(out)
reader.startReading()

var hits: [[String: Any]] = []
var fi = 0
let t0 = Date()
while let sb = out.copyNextSampleBuffer() {
    let t = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sb))
    guard let pb = CMSampleBufferGetImageBuffer(sb) else { fi += 1; continue }
    let req = VNRecognizeTextRequest()
    req.recognitionLevel = .accurate
    req.recognitionLanguages = langs
    req.usesLanguageCorrection = true
    req.minimumTextHeight = Float(minHeight)
    let handler = VNImageRequestHandler(cvPixelBuffer: pb, options: [:])
    if (try? handler.perform([req])) != nil {
        for obs in (req.results ?? []) {
            guard let cand = obs.topCandidates(1).first else { continue }
            let txt = cand.string.trimmingCharacters(in: .whitespacesAndNewlines)
            if txt.isEmpty || Double(cand.confidence) < minConf { continue }
            let bb = obs.boundingBox  // 归一化，原点左下
            let x0 = max(0, min(iw - 1, Int((Double(bb.minX) * Double(iw)).rounded())))
            let x1 = max(0, min(iw - 1, Int((Double(bb.maxX) * Double(iw)).rounded())))
            let y0 = max(0, min(ih - 1, Int(((1.0 - Double(bb.maxY)) * Double(ih)).rounded())))
            let y1 = max(0, min(ih - 1, Int(((1.0 - Double(bb.minY)) * Double(ih)).rounded())))
            hits.append([
                "f": fi,
                "t": (t * 1000).rounded() / 1000,
                "text": txt,
                "conf": (Double(cand.confidence) * 1000).rounded() / 1000,
                "x": (Double(bb.minX) * 10000).rounded() / 10000,
                "y": (Double(bb.minY) * 10000).rounded() / 10000,
                "w": (Double(bb.width) * 10000).rounded() / 10000,
                "h": (Double(bb.height) * 10000).rounded() / 10000,
                "box": [x0, y0, x1, y1],
            ])
        }
    }
    fi += 1
    if fi % 100 == 0 {
        FileHandle.standardError.write("  ... \(fi) 帧 已 OCR，命中 \(hits.count) 条，已用 \(Int(Date().timeIntervalSince(t0)))s\n".data(using: .utf8)!)
    }
}
let info: [String: Any] = [
    "file": src, "width": iw, "height": ih, "fps": (fps * 100).rounded() / 100,
    "frames": fi, "hits": hits,
]
let data = try! JSONSerialization.data(withJSONObject: info, options: [.sortedKeys, .withoutEscapingSlashes])
try! data.write(to: URL(fileURLWithPath: outPath))
print("OCR 完成: \(fi) 帧, \(hits.count) 条命中, \(String(format: "%.1f", Date().timeIntervalSince(t0)))s → \(outPath)")
