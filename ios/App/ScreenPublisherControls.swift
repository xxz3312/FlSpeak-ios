#if FLS_NATIVE_WEBRTC
import SwiftUI
import ReplayKit

struct ScreenPublisherControls: View {
    @ObservedObject var publisher: ScreenPublisher
    let epoch: UInt64
    let channel: UInt64
    var body: some View {
        if publisher.active {
            HStack {
                Label("正在共享屏幕", systemImage: "record.circle")
                    .foregroundStyle(.red)
                Spacer()
                Text("\(publisher.viewers) 位观众").font(.caption).foregroundStyle(.secondary)
            }
            Button("停止共享", systemImage: "stop.circle", role: .destructive) { publisher.stop() }
        } else if publisher.preparing {
            HStack {
                Text("开始系统广播")
                Spacer()
                BroadcastPicker().frame(width: 48, height: 48)
            }
            Button("取消", role: .cancel) { publisher.stop() }
        } else {
            Button("共享 iPhone 屏幕", systemImage: "rectangle.on.rectangle") {
                publisher.prepare(epoch: epoch, channel: channel)
            }
            .disabled(!publisher.canBroadcast || channel == 0)
            if !publisher.canBroadcast {
                Text("需安装并签名广播扩展，且 App 与扩展使用相同的 App Group。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        if let failure = publisher.failure { Text(failure).font(.caption).foregroundStyle(.red) }
    }
}

private struct BroadcastPicker: UIViewRepresentable {
    func makeUIView(context: Context) -> RPSystemBroadcastPickerView {
        let view = RPSystemBroadcastPickerView(frame: .zero)
        let extensionURL = Bundle.main.builtInPlugInsURL?.appendingPathComponent("FlSpeakBroadcast.appex")
        view.preferredExtension = extensionURL.flatMap { Bundle(url: $0)?.bundleIdentifier }
        view.showsMicrophoneButton = false
        return view
    }
    func updateUIView(_ uiView: RPSystemBroadcastPickerView, context: Context) {}
}
#endif
