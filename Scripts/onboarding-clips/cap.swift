// cap shot <pid> <windowID> <out.png> [pad]
// cap rec <pid> <windowID> <seconds> <out.mov> [pad]
// Captures every window of one app (others left out, even if they're on top), cropped to one
// window's frame plus `pad` points.
import ScreenCaptureKit
import AVFoundation
import CoreImage
import UniformTypeIdentifiers

let a = CommandLine.arguments
let mode = a[1], pid = pid_t(a[2])!, wid = CGWindowID(a[3])!
@MainActor final class Box { static var rec: SCRecordingOutput?; static var stream: SCStream? }
final class Del: NSObject, SCRecordingOutputDelegate, SCStreamOutput {
    func recordingOutputDidFinishRecording(_ o: SCRecordingOutput) { print("finished"); exit(0) }
    func recordingOutput(_ o: SCRecordingOutput, didFailWithError e: Error) { print("rec fail", e); exit(1) }
    func stream(_ s: SCStream, didOutputSampleBuffer b: CMSampleBuffer, of t: SCStreamOutputType) {}
}
let del = Del()
Task { @MainActor in
    do {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let app = content.applications.first(where: { $0.processID == pid }),
              let win = content.windows.first(where: { $0.windowID == wid }) else { print("no app/window"); exit(1) }
        let display = content.displays.first(where: { $0.frame.intersects(win.frame) }) ?? content.displays[0]
        let padArg = mode == "shot" ? (a.count > 5 ? a[5] : "0") : (a.count > 6 ? a[6] : "0")
        let pad = CGFloat(Double(padArg) ?? 0)
        var r = win.frame.insetBy(dx: -pad, dy: -pad)
        r.origin.x -= display.frame.minX; r.origin.y -= display.frame.minY
        let filter = SCContentFilter(display: display, including: [app], exceptingWindows: [])
        FileHandle.standardError.write("rect \(r) display \(display.frame) win \(win.frame) scale \(filter.pointPixelScale)\n".data(using: .utf8)!)
        let cfg = SCStreamConfiguration()
        cfg.sourceRect = r
        let scale = CGFloat(filter.pointPixelScale)
        cfg.width = Int(r.width * scale); cfg.height = Int(r.height * scale)
        cfg.showsCursor = false


        if mode == "shot" {
            let img = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
            let url = URL(fileURLWithPath: a[4])
            let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
            CGImageDestinationAddImage(dest, img, nil); CGImageDestinationFinalize(dest)
            print("ok \(img.width)x\(img.height)"); exit(0)
        } else {
            cfg.minimumFrameInterval = CMTime(value: 1, timescale: 60)
            cfg.queueDepth = 6
            let secs = Double(a[4])!
            let out = URL(fileURLWithPath: a[5])
            try? FileManager.default.removeItem(at: out)
            let rc = SCRecordingOutputConfiguration()
            rc.outputURL = out
            rc.outputFileType = .mov
            rc.videoCodecType = .hevc
            let rec = SCRecordingOutput(configuration: rc, delegate: del)
            let stream = SCStream(filter: filter, configuration: cfg, delegate: nil)
            try stream.addStreamOutput(del, type: .screen, sampleHandlerQueue: .global())
            try stream.addRecordingOutput(rec)
            Box.rec = rec; Box.stream = stream
            try await stream.startCapture()
            print("recording"); fflush(stdout)
            try await Task.sleep(for: .seconds(secs))
            try await stream.stopCapture()
            try? await Task.sleep(for: .seconds(1.5))
            print("stopped"); exit(0)
        }
    } catch { print("err", error); exit(1) }
}
RunLoop.main.run()
