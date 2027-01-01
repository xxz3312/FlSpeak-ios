#if FLS_NATIVE_WEBRTC
import SwiftUI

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
                ProgressView()
                Text("等待系统授权或服务器确认")
                Spacer()
            }
            Button("取消", role: .cancel) { publisher.stop() }
        } else {
            Button("共享 iPhone 屏幕", systemImage: "rectangle.on.rectangle") {
                publisher.prepare(epoch: epoch, channel: channel)
            }
            .disabled(channel == 0)
            if !publisher.canBroadcast {
                Text("主动共享需要 iOS 27 或更高版本；观看共享不受影响。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        if let failure = publisher.failure { Text(failure).font(.caption).foregroundStyle(.red) }
    }
}

#endif
