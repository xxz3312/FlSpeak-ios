import Foundation
import ReplayKit
import CoreImage
import CoreMedia
import CoreGraphics
import ImageIO

/// Video-only screen capture. The extension never opens a network connection:
/// it replaces one bounded JPEG in the signed shared App Group.
final class SampleHandler: RPBroadcastSampleHandler {
    private let group = "group.top.zzyzen.flspeak.screen"
    private let context = CIContext(options: [.cacheIntermediates: false])
    private var directory: URL?
    private var token: String?
    private var lastFrame = Date.distantPast
    private var timer: DispatchSourceTimer?
    private let queue = DispatchQueue(label: "top.zzyzen.flspeak.broadcast")
    private var finished = false

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        queue.async {
            guard let root = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: self.group) else {
                self.end("App Group 不可用"); return
            }
            let dir = root.appendingPathComponent("FlSpeakBroadcast", isDirectory: true)
            guard let value = try? String(contentsOf: dir.appendingPathComponent("request"), encoding: .utf8),
                  UUID(uuidString: value) != nil else {
                self.end("请先在 FlSpeak 内启动屏幕共享"); return
            }
            self.directory = dir; self.token = value
            guard self.heartbeatIsValid() else { self.end("FlSpeak 未准备好"); return }
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            timer.schedule(deadline: .now() + 2, repeating: 2)
            timer.setEventHandler { [weak self] in
                guard let self, !self.finished else { return }
                if !self.heartbeatIsValid() { self.end("FlSpeak 共享已结束") }
            }
            self.timer = timer
            timer.resume()
        }
    }
    override func broadcastFinished() { queue.async { self.markFinished() } }
    override func broadcastPaused() {}
    override func broadcastResumed() {}

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        guard sampleBufferType == .video else { return } // No microphone or system audio.
        // ReplayKit calls sample processing serially. Synchronous handoff bounds
        // memory; if encoding is slow, no additional frames are accumulated.
        queue.sync {
            guard !finished, let dir = directory, let token,
                  Date().timeIntervalSince(lastFrame) >= 0.1,
                  let pixel = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
            lastFrame = Date()
            autoreleasepool {
                var image = CIImage(cvPixelBuffer: pixel)
                if let orientation = CMGetAttachment(sampleBuffer, key: RPVideoSampleOrientationKey as CFString, attachmentModeOut: nil) as? NSNumber {
                    image = image.oriented(forExifOrientation: orientation.int32Value)
                }
                let extent = image.extent
                guard extent.width > 0, extent.height > 0 else { return }
                let scale = min(1, 1280 / max(extent.width, extent.height))
                image = image.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
                    .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                guard let data = context.jpegRepresentation(of: image, colorSpace: CGColorSpaceCreateDeviceRGB(), options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.65]),
                      data.count <= 1024 * 1024 else { return }
                try? data.write(to: dir.appendingPathComponent(token + ".jpg"), options: .atomic)
            }
        }
    }

    private func heartbeatIsValid() -> Bool {
        guard let directory, let token,
              (try? String(contentsOf: directory.appendingPathComponent("request"), encoding: .utf8)) == token,
              let date = try? directory.appendingPathComponent(token + ".heartbeat")
                .resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else { return false }
        return abs(Date().timeIntervalSince(date)) < 12
    }

    private func markFinished() {
        guard !finished else { return }
        finished = true
        timer?.cancel(); timer = nil
        if let directory, let token {
            try? Data().write(to: directory.appendingPathComponent(token + ".done"), options: .atomic)
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(token + ".jpg"))
        }
    }

    private func end(_ reason: String) {
        guard !finished else { return }
        markFinished()
        finishBroadcastWithError(NSError(domain: "FlSpeak.Broadcast", code: 1, userInfo: [NSLocalizedDescriptionKey: reason]))
    }
}
