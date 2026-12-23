import Foundation
import AVFoundation

// usage: probe <video.mp4>
// 打印视频基本信息（JSON）：分辨率、帧率、时长、码率、有无音轨
let a = CommandLine.arguments
guard a.count >= 2 else { print("usage: probe <video>"); exit(1) }
let path = a[1]
guard FileManager.default.fileExists(atPath: path) else { print("找不到文件: \(path)"); exit(1) }
let asset = AVURLAsset(url: URL(fileURLWithPath: path))
guard let vt = asset.tracks(withMediaType: .video).first else { print("没有视频轨: \(path)"); exit(1) }
let at = asset.tracks(withMediaType: .audio).first
var channels = 0
if let at = at {
    for case let fd as CMAudioFormatDescription in (at.formatDescriptions as [Any]) {
        if let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(fd) {
            channels = Int(asbd.pointee.mChannelsPerFrame)
            break
        }
    }
}
// 帧数粗估 = 时长 × 帧率
let dur = CMTimeGetSeconds(asset.duration)
let fps = Double(vt.nominalFrameRate)
let info: [String: Any] = [
    "file": path,
    "width": Int(vt.naturalSize.width.rounded()),
    "height": Int(vt.naturalSize.height.rounded()),
    "fps": (fps * 100).rounded() / 100,
    "durationSec": (dur * 100).rounded() / 100,
    "estFrames": Int((dur * fps).rounded()),
    "bitrateKbps": Int(vt.estimatedDataRate / 1000),
    "hasAudio": at != nil,
    "audioChannels": channels,
]
let data = try! JSONSerialization.data(withJSONObject: info, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
print(String(data: data, encoding: .utf8)!)
