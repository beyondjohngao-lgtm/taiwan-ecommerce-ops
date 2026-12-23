import Foundation
import AVFoundation
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers

// usage: grab <video> <outdir> t1 t2 ...
// 精确抽帧（t 为秒），输出 f_<秒>.png。用于看原片定样式、看成片验收。
let a = CommandLine.arguments
guard a.count >= 4 else { print("usage: grab video outdir t..."); exit(1) }
let src = a[1], outDir = a[2]
try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
let asset = AVURLAsset(url: URL(fileURLWithPath: src))
let gen = AVAssetImageGenerator(asset: asset)
gen.appliesPreferredTrackTransform = true
gen.requestedTimeToleranceBefore = .zero
gen.requestedTimeToleranceAfter = .zero
for ts in a.dropFirst(3) {
    guard let t = Double(ts) else { continue }
    let tm = CMTime(seconds: t, preferredTimescale: 600)
    var actual = CMTime.zero
    if let cg = try? gen.copyCGImage(at: tm, actualTime: &actual) {
        let p = outDir + "/" + String(format: "f_%06.2f.png", t)
        if let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: p) as CFURL, UTType.png.identifier as CFString, 1, nil) {
            CGImageDestinationAddImage(d, cg, nil); CGImageDestinationFinalize(d)
            print(String(format: "ok t=%.2f actual=%.3f %dx%d", t, CMTimeGetSeconds(actual), cg.width, cg.height))
        }
    } else { print("fail t=\(t)") }
}
