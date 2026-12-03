// 用 ScreenCaptureKit 录制一个 app 的主窗口所在区域（只录这个 app 的窗口，包括弹窗；不含光标和别的窗口）。
// 用法：recorder <pid> <out.mp4>
// 出现 <out.mp4>.stop 文件时停止；同时写 <out.mp4>.json，记录第一帧对应的系统时间（用于对齐操作日志）。
import AppKit
import AVFoundation
import CoreMedia
import Foundation
import ScreenCaptureKit

// 命令行程序用 ScreenCaptureKit 前要先建立与窗口服务器的连接
_ = NSApplication.shared
_ = CGMainDisplayID()
let args = CommandLine.arguments
guard args.count >= 3, let pid = pid_t(args[1]) else { print("usage: recorder <pid> <out.mp4>"); exit(2) }
let outURL = URL(fileURLWithPath: args[2])
let stopURL = URL(fileURLWithPath: args[2] + ".stop")
try? FileManager.default.removeItem(at: outURL)
try? FileManager.default.removeItem(at: stopURL)

final class Recorder: NSObject, SCStreamOutput, SCStreamDelegate {
    let writer: AVAssetWriter
    let input: AVAssetWriterInput
    var started = false
    var lastPTS = CMTime.invalid
    var frames = 0
    var firstWall: Double = 0
    let queue = DispatchQueue(label: "rec")

    init(url: URL, width: Int, height: Int) throws {
        writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 60_000_000, AVVideoMaxKeyFrameIntervalKey: 60],
        ])
        input.expectsMediaDataInRealTime = true
        writer.add(input)
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sb.isValid,
              let att = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = att.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sb)
        if !started {
            writer.startWriting()
            writer.startSession(atSourceTime: pts)
            started = true
            // PTS 基于主机时钟：换算成墙上时间
            let hostNow = CMClockGetTime(CMClockGetHostTimeClock())
            firstWall = Date().timeIntervalSince1970 - (hostNow - pts).seconds
        }
        if input.isReadyForMoreMediaData {
            input.append(sb)
            lastPTS = pts
            frames += 1
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) { print("stream stopped: \(error)") }
}

setvbuf(stdout, nil, _IONBF, 0)
let sema = DispatchSemaphore(value: 0)
Task {
    do {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let win = content.windows.filter({ $0.owningApplication?.processID == pid && $0.windowLayer == 0 }).max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }),
              let display = content.displays.first(where: { $0.frame.contains(CGPoint(x: win.frame.midX, y: win.frame.midY)) }) else { print("window not found"); exit(1) }
        let scale = 2.0
        let w = Int(win.frame.width * scale) / 2 * 2, h = Int(win.frame.height * scale) / 2 * 2
        let cfg = SCStreamConfiguration()
        cfg.width = w
        cfg.height = h
        cfg.sourceRect = CGRect(x: win.frame.minX - display.frame.minX, y: win.frame.minY - display.frame.minY, width: win.frame.width, height: win.frame.height)
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        cfg.showsCursor = false
        cfg.pixelFormat = kCVPixelFormatType_32BGRA
        cfg.colorSpaceName = CGColorSpace.sRGB
        cfg.queueDepth = 8
        // 只留这个 app 的窗口：别的 app 就算盖在上面也不会录进去，它后来弹出的小窗会自动加入。
        // 按“整个屏幕减去其他 app”来录，窗口左上角不会出现“正在共享”的标记，也不会失去焦点
        let everyone = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        let filter = SCContentFilter(display: display, excludingApplications: everyone.applications.filter { $0.processID != pid }, exceptingWindows: [])
        let rec = try Recorder(url: outURL, width: w, height: h)
        let stream = SCStream(filter: filter, configuration: cfg, delegate: rec)
        try stream.addStreamOutput(rec, type: .screen, sampleHandlerQueue: rec.queue)
        try await stream.startCapture()
        print("recording \(w)x\(h) pid \(pid) → \(outURL.path)")
        while !FileManager.default.fileExists(atPath: stopURL.path) { try await Task.sleep(nanoseconds: 100_000_000) }
        try await stream.stopCapture()
        rec.queue.sync {}
        guard rec.started else { print("no frames"); exit(1) }
        rec.input.markAsFinished()
        // 让最后一帧至少停留 0.5 秒
        rec.writer.endSession(atSourceTime: rec.lastPTS + CMTime(value: 1, timescale: 2))
        await rec.writer.finishWriting()
        let meta: [String: Any] = ["firstFrameWallTime": rec.firstWall, "frames": rec.frames, "width": w, "height": h, "scale": scale]
        try JSONSerialization.data(withJSONObject: meta).write(to: URL(fileURLWithPath: args[2] + ".json"))
        print("done: \(rec.frames) frames, status \(rec.writer.status.rawValue) \(rec.writer.error.map { "\($0)" } ?? "")")
    } catch {
        print("error: \(error)")
        exit(1)
    }
    sema.signal()
}
sema.wait()
