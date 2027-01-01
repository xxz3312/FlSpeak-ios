import SwiftUI
import WebKit

/// A receive-only TS6 WebRTC viewer. Signaling remains in the Rust session;
/// WebKit owns the platform peer connection, decoding and video rendering.
@MainActor
struct ScreenStreamView: View {
    @EnvironmentObject private var store: SessionStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var viewer: ScreenViewerController
    let stream: ScreenStream
    let epoch: UInt64

    init(stream: ScreenStream, epoch: UInt64) {
        self.stream = stream
        self.epoch = epoch
        _viewer = StateObject(wrappedValue: ScreenViewerController())
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                ScreenVideoSurface(webView: viewer.webView)
                if !viewer.hasVideo {
                    VStack(spacing: 12) {
                        if viewer.failure == nil { ProgressView().tint(.white) }
                        Image(systemName: viewer.failure == nil ? "rectangle.on.rectangle" : "exclamationmark.triangle")
                            .font(.largeTitle)
                        Text(viewer.failure ?? viewer.status)
                            .font(.subheadline).multilineTextAlignment(.center)
                    }.foregroundStyle(.white).padding(24)
                }
            }
            .navigationTitle(stream.name.isEmpty ? "屏幕共享" : stream.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭", systemImage: "xmark") { dismiss() }
                }
                if stream.hasAudio {
                    ToolbarItem(placement: .primaryAction) {
                        Button(viewer.muted ? "恢复共享声音" : "静音共享声音",
                               systemImage: viewer.muted ? "speaker.slash.fill" : "speaker.wave.2.fill") {
                            Task { await viewer.toggleMute() }
                        }.disabled(!viewer.hasVideo)
                    }
                }
            }
        }
        .task { await viewer.watch(stream, epoch: epoch) }
        .onChange(of: store.snapshot.connectionEpoch) { _, value in
            if value != epoch { dismiss() }
        }
        .onChange(of: store.snapshot.channelId) { _, _ in dismiss() }
        .onChange(of: store.snapshot.connected) { _, connected in
            if !connected { dismiss() }
        }
        .onChange(of: store.isForeground) { _, foreground in
            if !foreground { dismiss() }
        }
    }
}

private struct ScreenVideoSurface: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

@MainActor
private final class ScreenViewerController: ObservableObject {
    @Published var status = "正在连接屏幕共享…"
    @Published var failure: String?
    @Published var hasVideo = false
    @Published var muted = false
    let webView: WKWebView
    private let token = UUID().uuidString

    private struct Signal: Decodable {
        let type: String
        let sdp: String?
        let mid: String?
        let mLine: Int?
        let reason: String?
    }
    private struct Candidate: Decodable {
        let sdp: String
        let mid: String?
        let mLine: Int?
    }
    private struct PeerState: Decodable {
        let candidates: [Candidate]
        let video: Bool
        let state: String
    }

    init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        webView = WKWebView(frame: .zero, configuration: config)
        webView.isOpaque = false
        webView.backgroundColor = .black
        webView.scrollView.isScrollEnabled = false
    }

    private func call(_ op: String, _ fields: [String: Any] = [:]) async throws -> Data {
        var command = fields
        command["op"] = op
        command["token"] = token
        return try await CoreBridge.call(command)
    }

    private func js(_ source: String, _ arguments: [String: Any] = [:]) async throws -> Any? {
        try await webView.callAsyncJavaScript(source, arguments: arguments, in: nil, contentWorld: .page)
    }

    func toggleMute() async {
        let next = !muted
        do {
            _ = try await js("window.setMuted(value);", ["value": next])
            muted = next
        } catch { failure = error.localizedDescription }
    }

    func watch(_ stream: ScreenStream, epoch: UInt64) async {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        webView.loadHTMLString(Self.playerHTML, baseURL: URL(string: "https://localhost/"))
        do {
            var loaded = false
            for _ in 0..<80 {
                try Task.checkCancellation()
                if (try? await webView.evaluateJavaScript("typeof window.takeState === 'function'")) as? Bool == true {
                    loaded = true
                    break
                }
                try await Task.sleep(for: .milliseconds(100))
            }
            guard loaded else { throw BridgeError.rejected("无法启动屏幕共享播放器") }
            try Task.checkCancellation()
            _ = try await call("stream_join", ["stream_id": stream.id, "source_client_id": stream.clientId, "epoch": epoch])
            let deadline = Date().addingTimeInterval(30)
            while !Task.isCancelled {
                let data = try await call("stream_poll")
                for event in try decoder.decode([Signal].self, from: data) {
                    try Task.checkCancellation()
                    switch event.type {
                    case "offer":
                        guard let sdp = event.sdp,
                              let answer = try await js("return await window.acceptOffer(sdp);", ["sdp": sdp]) as? String
                        else { throw BridgeError.rejected("无法生成 WebRTC 应答") }
                        _ = try await call("stream_answer", ["sdp": answer])
                        status = "正在协商视频连接…"
                    case "ice":
                        guard let sdp = event.sdp else { continue }
                        var args: [String: Any] = ["sdp": sdp, "mid": NSNull(), "line": NSNull()]
                        if let mid = event.mid { args["mid"] = mid }
                        if let line = event.mLine { args["line"] = line }
                        _ = try await js("await window.receiveIce(sdp, mid, line);", args)
                    case "ended":
                        let message = event.reason == "Rejected" ? "共享者拒绝了观看请求" : "屏幕共享已结束"
                        throw BridgeError.rejected(message)
                    default: break
                    }
                }
                guard let raw = try await js("return JSON.stringify(window.takeState());") as? String else {
                    throw BridgeError.invalidResponse
                }
                let state = try decoder.decode(PeerState.self, from: Data(raw.utf8))
                for candidate in state.candidates {
                    var fields: [String: Any] = ["sdp": candidate.sdp]
                    if let mid = candidate.mid { fields["mid"] = mid }
                    if let line = candidate.mLine { fields["m_line"] = line }
                    _ = try await call("stream_ice", fields)
                }
                if state.video { hasVideo = true }
                if state.state == "failed" || state.state == "closed" {
                    throw BridgeError.rejected("WebRTC 连接失败")
                }
                if !hasVideo && Date() > deadline { throw BridgeError.rejected("等待屏幕共享超时") }
                try await Task.sleep(for: .milliseconds(150))
            }
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription; hasVideo = false }
        }
        // Detached bridge requests finish even if the view's task was cancelled.
        // Token-scoping prevents a late leave from affecting a newer viewer.
        _ = try? await js("window.closePeer();")
        webView.stopLoading()
        _ = try? await call("stream_leave")
    }

    private static let playerHTML = """
    <!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1">
    <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; media-src blob:">
    <style>html,body{margin:0;width:100%;height:100%;background:#000;overflow:hidden}video{width:100%;height:100%;object-fit:contain}</style></head>
    <body><video id="video" autoplay playsinline></video><script>
    const video = document.getElementById('video');
    let peer = null, pendingRemote = [], outgoing = [], remote = new MediaStream();
    window.acceptOffer = async (sdp) => {
      if (!peer) {
        peer = new RTCPeerConnection({iceServers:[{urls:['stun:turn.teamspeak.com:3478','stun:turn2.teamspeak.com:3478']}]});
        peer.onicecandidate = ({candidate:c}) => {
          if (c && c.candidate) outgoing.push({sdp:c.candidate,mid:c.sdpMid,m_line:c.sdpMLineIndex});
        };
        peer.ontrack = ({track}) => {
          if (!remote.getTracks().some(t => t.id === track.id)) remote.addTrack(track);
          video.srcObject = remote;
          video.play().catch(() => {});
        };
      }
      await peer.setRemoteDescription({type:'offer',sdp});
      for (const candidate of pendingRemote.splice(0)) {
        try { await peer.addIceCandidate(candidate); } catch (_) {}
      }
      const answer = await peer.createAnswer();
      await peer.setLocalDescription(answer);
      return peer.localDescription.sdp;
    };
    window.receiveIce = async (sdp,mid,line) => {
      const candidate = {candidate:sdp,sdpMid:mid,sdpMLineIndex:line};
      if (!peer || !peer.remoteDescription) pendingRemote.push(candidate);
      else { try { await peer.addIceCandidate(candidate); } catch (_) {} }
    };
    window.takeState = () => ({candidates:outgoing.splice(0),video:video.videoWidth>0 && video.readyState>=2,state:peer ? peer.connectionState : 'new'});
    window.setMuted = (value) => { video.muted = value; video.play().catch(() => {}); };
    window.closePeer = () => { if(peer) peer.close(); peer=null; remote.getTracks().forEach(t=>t.stop()); video.srcObject=null; };
    </script></body></html>
    """
}
