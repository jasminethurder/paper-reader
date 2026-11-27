// 用 ScreenCaptureKit 录制单个窗口为 MP4（不含光标）。
// 用法：recorder <windowID> <out.mp4>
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
guard args.count >= 3, let wid = UInt32(args[1]) else { print("usage: recorder <windowID> <out.mp4>"); exit(2) }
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
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 24_000_000,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            ],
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

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        print("stream stopped: \(error)")
    }
}

let sema = DispatchSemaphore(value: 0)
Task {
    do {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let win = content.windows.first(where: { $0.windowID == wid }) else { print("window not found"); exit(1) }
        let scale = 2.0
        let w = Int(win.frame.width * scale) / 2 * 2
        let h = Int(win.frame.height * scale) / 2 * 2
        let cfg = SCStreamConfiguration()
        cfg.width = w
        cfg.height = h
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        cfg.showsCursor = false
        cfg.pixelFormat = kCVPixelFormatType_32BGRA
        cfg.queueDepth = 8
        if #available(macOS 14.0, *) { cfg.ignoreShadowsSingleWindow = true }
        let filter = SCContentFilter(desktopIndependentWindow: win)
        let rec = try Recorder(url: outURL, width: w, height: h)
        let stream = SCStream(filter: filter, configuration: cfg, delegate: rec)
        try stream.addStreamOutput(rec, type: .screen, sampleHandlerQueue: rec.queue)
        try await stream.startCapture()
        print("recording \(w)x\(h) window \(wid) → \(outURL.path)")
        while !FileManager.default.fileExists(atPath: stopURL.path) {
            try await Task.sleep(nanoseconds: 200_000_000)
        }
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
