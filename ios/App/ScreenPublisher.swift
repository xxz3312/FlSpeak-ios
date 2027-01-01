#if FLS_NATIVE_WEBRTC
import SwiftUI
@preconcurrency import ScreenCaptureKit
import WebRTC
import CoreMedia
import CoreVideo

@MainActor
final class ScreenPublisher: ObservableObject {
    @Published private(set) var active = false
    @Published private(set) var preparing = false
    @Published private(set) var viewers = 0
    @Published private(set) var failure: String?
    private static let factory: RTCPeerConnectionFactory = {
        RTCInitializeSSL()
        return RTCPeerConnectionFactory(encoderFactory: RTCDefaultVideoEncoderFactory(), decoderFactory: RTCDefaultVideoDecoderFactory())
    }()
    private let source = ScreenPublisher.factory.videoSource()
    private lazy var capturer = RTCVideoCapturer(delegate: source)
    private lazy var track = Self.factory.videoTrack(with: source, trackId: "screen")
    private var peers: [Int32: PublisherPeer] = [:]
    private var runner: Task<Void, Never>?
    private var scope: (UInt64, UInt64)?

    var canBroadcast: Bool {
        if #available(iOS 27.0, *) { return true }
        return false
    }

    private struct Signal: Decodable {
        let type: String
        let viewer: Int32?
        let sdp: String?
        let mid: String?
        let mLine: Int32?
    }

    func prepare(epoch: UInt64, channel: UInt64) {
        guard !active, !preparing else { return }
        failure = nil
        guard #available(iOS 27.0, *) else {
            failure = "主动屏幕共享需要 iOS 27 或更高版本；仍可观看其他人的共享。"
            return
        }
        let id = UUID().uuidString
        let capture = ScreenCaptureSource()
        scope = (epoch, channel)
        preparing = true
        capture.present()
        runner = Task { [weak self] in
            if let self { await self.run(id: id, epoch: epoch, channel: channel, capture: capture) }
            else { await capture.stop() }
        }
    }

    func validate(epoch: UInt64, channel: UInt64, connected: Bool) {
        guard let scope, !connected || scope.0 != epoch || scope.1 != channel else { return }
        stop()
    }

    func stop() {
        runner?.cancel()
    }

    private func call(_ op: String, _ id: String, _ args: [String: Any] = [:]) async throws -> Data {
        var cmd = args
        cmd["op"] = op; cmd["token"] = id
        return try await CoreBridge.call(cmd)
    }

    private func run(id: String, epoch: UInt64, channel: UInt64, capture: ScreenCaptureSession) async {
        let deadline = Date().addingTimeInterval(60)
        let decoder = JSONDecoder(); decoder.keyDecodingStrategy = .convertFromSnakeCase
        var started = false
        var lastPoll = Date.distantPast
        var startedAt: Date?
        defer {
            peers.values.forEach { $0.close() }; peers.removeAll()
            active = false; preparing = false; viewers = 0; scope = nil
            runner = nil
        }
        do {
            while !Task.isCancelled {
                if let error = capture.failure { throw BridgeError.rejected(error) }
                if capture.ended { break }
                if let buffer = capture.takeFrame() {
                    let rtcBuffer = RTCCVPixelBuffer(pixelBuffer: buffer)
                    let frame = RTCVideoFrame(buffer: rtcBuffer, rotation: ._0, timeStampNs: Int64(DispatchTime.now().uptimeNanoseconds))
                    source.capturer(capturer, didCapture: frame)
                    if !started {
                        try Task.checkCancellation()
                        _ = try await call("publish_start", id, ["epoch":epoch,"channel_id":channel,"name":"iPhone 屏幕","bitrate":2000,"viewer_limit":4])
                        started = true; startedAt = Date()
                    }
                }
                if !started && Date() > deadline { throw BridgeError.rejected("未开始系统屏幕共享") }
                if started && !active && Date().timeIntervalSince(startedAt ?? Date()) > 25 { throw BridgeError.rejected("服务器未确认共享") }
                if started && Date().timeIntervalSince(lastPoll) >= 0.2 {
                    lastPoll = Date()
                    let data = try await call("publish_poll", id)
                    for signal in try decoder.decode([Signal].self, from: data) {
                        try Task.checkCancellation()
                        switch signal.type {
                        case "published": active = true; preparing = false
                        case "stopped": throw BridgeError.rejected("服务器已停止共享")
                        case "join":
                            guard let viewer = signal.viewer else { continue }
                            do { try await join(viewer, id: id) }
                            catch {
                                peers.removeValue(forKey: viewer)?.close()
                                _ = try? await call("publish_respond", id, ["viewer":viewer,"accept":false,"sdp":""])
                            }
                        case "left":
                            if let viewer = signal.viewer { peers.removeValue(forKey: viewer)?.close() }
                        case "answer":
                            if let viewer = signal.viewer, let sdp = signal.sdp, let peer = peers[viewer] {
                                do { try await peer.answer(sdp) }
                                catch { peer.close(); peers.removeValue(forKey: viewer) }
                            }
                        case "ice":
                            if let viewer = signal.viewer, let sdp = signal.sdp, let peer = peers[viewer] {
                                let candidate = RTCIceCandidate(sdp: sdp, sdpMLineIndex: signal.mLine ?? Int32(signal.mid ?? "") ?? 0, sdpMid: signal.mid)
                                await peer.receive(candidate)
                            }
                        default: break
                        }
                    }
                    for (viewer, peer) in Array(peers) {
                        if peer.failed { peer.close(); peers.removeValue(forKey: viewer); continue }
                        for candidate in peer.takeLocalCandidates() {
                            var args: [String: Any] = ["viewer":viewer,"sdp":candidate.sdp,"m_line":candidate.sdpMLineIndex]
                            if let mid = candidate.sdpMid { args["mid"] = mid }
                            _ = try await call("publish_ice", id, args)
                        }
                    }
                    viewers = peers.count
                }
                try await Task.sleep(for: .milliseconds(100))
            }
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
        // Closing native peers first prevents any further media from being sent.
        peers.values.forEach { $0.close() }
        await capture.stop()
        if started { _ = try? await call("publish_stop", id) }
    }

    private func join(_ viewer: Int32, id: String) async throws {
        peers.removeValue(forKey: viewer)?.close()
        guard peers.count < 4 else { throw BridgeError.rejected("观看人数已满") }
        let peer = try PublisherPeer(factory: Self.factory, track: track)
        peers[viewer] = peer
        let offer = try await peer.offer()
        guard !Task.isCancelled, offer.utf8.count < 8000 else { throw BridgeError.rejected("共享协商信息过长") }
        _ = try await call("publish_respond", id, ["viewer":viewer,"accept":true,"sdp":offer])
    }
}

// The app remains launchable on iOS 26; only this concrete source uses iOS 27 APIs.
@MainActor
private protocol ScreenCaptureSession: AnyObject {
    var failure: String? { get }
    var ended: Bool { get }
    func takeFrame() -> CVPixelBuffer?
    func stop() async
}

// Retain at most one frame, not a queue of frames. The publisher consumes at 10 FPS.
private final class CaptureFrameMailbox: @unchecked Sendable {
    private let lock = NSLock()
    private var latest: CVPixelBuffer?
    private var closed = false

    func offer(_ buffer: CVPixelBuffer) {
        lock.lock(); defer { lock.unlock() }
        if !closed { latest = buffer }
    }

    func take() -> CVPixelBuffer? {
        lock.lock(); defer { lock.unlock() }
        let buffer = latest
        latest = nil
        return buffer
    }

    func close() {
        lock.lock(); defer { lock.unlock() }
        closed = true; latest = nil
    }
}

@available(iOS 27.0, *)
@MainActor
private final class ScreenCaptureSource: NSObject, ScreenCaptureSession, SCContentSharingPickerObserver, SCStreamDelegate, SCStreamOutput {
    private let picker = SCContentSharingPicker.shared
    private let sampleQueue = DispatchQueue(label: "flspeak.capture.frames", qos: .userInitiated)
    private nonisolated let mailbox = CaptureFrameMailbox()
    private var stream: SCStream?
    private var startup: Task<Void, Never>?
    private var observing = false
    private(set) var failure: String?
    private(set) var ended = false

    func present() {
        guard picker.isAvailable else {
            failure = "当前设备或系统限制不允许屏幕共享。"
            ended = true
            return
        }
        var configuration = SCContentSharingPickerConfiguration()
        configuration.showsMicrophoneControl = false
        configuration.showsCameraControl = false
        picker.defaultConfiguration = configuration
        picker.add(self)
        observing = true
        picker.isActive = true
        picker.present()
    }

    func takeFrame() -> CVPixelBuffer? { mailbox.take() }

    private func start(_ filter: SCContentFilter) {
        guard !ended, stream == nil else { return }
        let configuration = SCStreamConfiguration()
        let size = filter.contentRect.size
        if size.width > 0, size.height > 0 {
            let scale = min(CGFloat(filter.pointPixelScale), 1280 / max(size.width, size.height))
            if scale > 0 {
                configuration.width = max(2, Int(size.width * scale) & ~1)
                configuration.height = max(2, Int(size.height * scale) & ~1)
            }
        }
        configuration.capturesAudio = false
        // iOS does not expose macOS queueDepth, pixelFormat or minimumFrameInterval.
        // Throttle on the consumer side; WebRTC accepts the system CVPixelBuffer.
        let newStream = SCStream(filter: filter, configuration: configuration, delegate: self)
        stream = newStream
        do {
            try newStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampleQueue)
        } catch {
            failure = error.localizedDescription
            ended = true
            return
        }
        startup = Task { [weak self] in
            do { try await newStream.startCapture() }
            catch {
                guard let self, !self.ended else { return }
                self.failure = error.localizedDescription
                self.ended = true
            }
        }
    }

    func stop() async {
        ended = true
        mailbox.close()
        if observing {
            picker.remove(self)
            picker.isActive = false
            observing = false
        }
        // If the user stops while the system starts capture, wait for the start request
        // to resolve before stopping the same stream.
        if let startup { await startup.value }
        startup = nil
        if let stream { try? await stream.stopCapture() }
        stream = nil
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        Task { @MainActor [weak self] in
            guard let self, self.stream == nil else { return }
            self.ended = true
        }
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        Task { @MainActor [weak self] in self?.start(filter) }
    }

    nonisolated func contentSharingPickerStartDidFailWithError(_ error: Error) {
        Task { @MainActor [weak self] in
            guard let self, !self.ended else { return }
            self.failure = error.localizedDescription
            self.ended = true
        }
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor [weak self] in
            guard let self, !self.ended else { return }
            self.failure = error.localizedDescription
            self.ended = true
        }
    }

    nonisolated func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, CMSampleBufferIsValid(sampleBuffer),
              let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        mailbox.offer(buffer)
    }
}

private final class PublisherPeer: NSObject, RTCPeerConnectionDelegate {
    private var connection: RTCPeerConnection!
    private let lock = NSLock()
    private var outgoing: [RTCIceCandidate] = []
    private var incoming: [RTCIceCandidate] = []
    private var remoteReady = false
    private var broken = false
    var failed: Bool { lock.lock(); defer { lock.unlock() }; return broken }

    init(factory: RTCPeerConnectionFactory, track: RTCVideoTrack) throws {
        super.init()
        let config = RTCConfiguration()
        config.sdpSemantics = .unifiedPlan
        config.iceServers = [RTCIceServer(urlStrings: ["stun:turn.teamspeak.com:3478", "stun:turn2.teamspeak.com:3478"])]
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        guard let peer = factory.peerConnection(with: config, constraints: constraints, delegate: self) else {
            throw BridgeError.rejected("无法创建 WebRTC 连接")
        }
        connection = peer
        let video = RTCRtpTransceiverInit()
        video.direction = .sendOnly; video.streamIds = ["screen"]
        let audio = RTCRtpTransceiverInit(); audio.direction = .sendOnly
        guard let transceiver = peer.addTransceiver(with: track, init: video),
              peer.addTransceiver(of: .audio, init: audio) != nil else {
            peer.close(); throw BridgeError.rejected("无法配置共享轨道")
        }
        let params = transceiver.sender.parameters
        for encoding in params.encodings {
            encoding.maxBitrateBps = NSNumber(value: 2_000_000)
            encoding.maxFramerate = NSNumber(value: 10)
        }
        transceiver.sender.parameters = params
    }

    func offer() async throws -> String {
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        let offer: RTCSessionDescription = try await withCheckedThrowingContinuation { continuation in
            connection.offer(for: constraints) { sdp, error in
                if let error { continuation.resume(throwing: error) }
                else if let sdp { continuation.resume(returning: sdp) }
                else { continuation.resume(throwing: BridgeError.invalidResponse) }
            }
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.setLocalDescription(offer) { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
        return offer.sdp
    }

    func answer(_ sdp: String) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.setRemoteDescription(RTCSessionDescription(type: .answer, sdp: sdp)) { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
        remoteReady = true
        let pending = incoming; incoming.removeAll()
        for candidate in pending { await receive(candidate) }
    }

    func receive(_ candidate: RTCIceCandidate) async {
        guard remoteReady else { if incoming.count < 128 { incoming.append(candidate) }; return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            connection.add(candidate) { _ in continuation.resume() }
        }
    }

    func takeLocalCandidates() -> [RTCIceCandidate] {
        guard remoteReady else { return [] }
        lock.lock(); defer { lock.unlock() }
        let values = outgoing; outgoing.removeAll(); return values
    }

    func close() { connection?.close() }
    func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {
        lock.lock(); defer { lock.unlock() }
        if outgoing.count < 128 { outgoing.append(candidate) }
    }
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {
        if newState == .failed || newState == .closed { lock.lock(); broken = true; lock.unlock() }
    }
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {}
}
#endif
