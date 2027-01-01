#if FLS_NATIVE_WEBRTC
import SwiftUI
import ReplayKit
import WebRTC
import CoreImage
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
    private let context = CIContext(options: [.cacheIntermediates: false])
    private var peers: [Int32: PublisherPeer] = [:]
    private var runner: Task<Void, Never>?
    private var lastFrame: Date?
    private var scope: (UInt64, UInt64)?

    static let group = "group.top.zzyzen.flspeak.screen"
    static var hasBroadcastExtension: Bool {
        let extensionURL = Bundle.main.builtInPlugInsURL?.appendingPathComponent("FlSpeakBroadcast.appex")
        return extensionURL.map { FileManager.default.fileExists(atPath: $0.path) } == true
    }
    var canBroadcast: Bool {
        Self.hasBroadcastExtension && FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Self.group) != nil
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
        guard let root = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Self.group),
              Self.hasBroadcastExtension else {
            failure = "屏幕共享扩展或 App Group 未正确签名"
            return
        }
        let id = UUID().uuidString
        do {
            let dir = root.appendingPathComponent("FlSpeakBroadcast", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data(id.utf8).write(to: dir.appendingPathComponent("request"), options: .atomic)
            scope = (epoch, channel)
            preparing = true
            runner = Task { [weak self] in await self?.run(id: id, epoch: epoch, channel: channel, dir: dir) }
        } catch { failure = error.localizedDescription }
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

    private func run(id: String, epoch: UInt64, channel: UInt64, dir: URL) async {
        let heartbeat = dir.appendingPathComponent(id + ".heartbeat")
        let frame = dir.appendingPathComponent(id + ".jpg")
        let done = dir.appendingPathComponent(id + ".done")
        let request = dir.appendingPathComponent("request")
        let deadline = Date().addingTimeInterval(60)
        let decoder = JSONDecoder(); decoder.keyDecodingStrategy = .convertFromSnakeCase
        var started = false
        var lastPoll = Date.distantPast
        var lastHeartbeat = Date.distantPast
        var lastVideo = Date()
        var startedAt: Date?
        defer {
            peers.values.forEach { $0.close() }; peers.removeAll()
            active = false; preparing = false; viewers = 0; scope = nil
            lastFrame = nil; runner = nil
            for url in [heartbeat, frame, done] { try? FileManager.default.removeItem(at: url) }
            if (try? String(contentsOf: request, encoding: .utf8)) == id { try? FileManager.default.removeItem(at: request) }
        }
        do {
            while !Task.isCancelled {
                if Date().timeIntervalSince(lastHeartbeat) >= 1 {
                    try Data(id.utf8).write(to: heartbeat, options: .atomic)
                    lastHeartbeat = Date()
                }
                if FileManager.default.fileExists(atPath: done.path) { break }
                if let modified = try? frame.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                   modified != lastFrame, let bytes = try? Data(contentsOf: frame), bytes.count <= 1024 * 1024 {
                    lastFrame = modified
                    let rendered = render(bytes)
                    if rendered { lastVideo = Date() }
                    if !started && rendered {
                        try Task.checkCancellation()
                        _ = try await call("publish_start", id, ["epoch":epoch,"channel_id":channel,"name":"iPhone 屏幕","bitrate":2000,"viewer_limit":4])
                        started = true; startedAt = Date()
                    }
                }
                if !started && Date() > deadline { throw BridgeError.rejected("未开始系统屏幕共享") }
                if started && !active && Date().timeIntervalSince(startedAt ?? Date()) > 25 { throw BridgeError.rejected("服务器未确认共享") }
                if started && Date().timeIntervalSince(lastVideo) > 15 { throw BridgeError.rejected("屏幕采集已停止") }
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
        if started { _ = try? await call("publish_stop", id) }
    }

    private func render(_ bytes: Data) -> Bool {
        guard let image = CIImage(data: bytes), image.extent.width >= 2, image.extent.height >= 2,
              image.extent.width <= 1280, image.extent.height <= 1280 else { return false }
        let w = Int(image.extent.width) & ~1, h = Int(image.extent.height) & ~1
        var buffer: CVPixelBuffer?
        let attrs = [kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]] as CFDictionary
        guard CVPixelBufferCreate(kCFAllocatorDefault, w, h, kCVPixelFormatType_32BGRA, attrs, &buffer) == kCVReturnSuccess,
              let buffer else { return false }
        context.render(image, to: buffer, bounds: CGRect(x: 0, y: 0, width: w, height: h), colorSpace: CGColorSpaceCreateDeviceRGB())
        let rtcBuffer = RTCCVPixelBuffer(pixelBuffer: buffer)
        let frame = RTCVideoFrame(buffer: rtcBuffer, rotation: ._0, timeStampNs: Int64(DispatchTime.now().uptimeNanoseconds))
        source.capturer(capturer, didCapture: frame)
        return true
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
