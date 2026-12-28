import SwiftUI
import AVKit
import UIKit

struct ChatView: View {
    @EnvironmentObject private var store: SessionStore
    @State private var draft = ""
    private var title: String {
        switch store.chatScope {
        case .channel: return store.snapshot.currentChannel?.name ?? "频道聊天"
        case .server: return "服务器聊天"
        case .direct(let uid): return store.snapshot.clients.first { $0.uid == uid }?.nickname ?? "私聊"
        }
    }
    var body: some View {
        NavigationStack {
            if store.snapshot.connected {
                VStack(spacing: 0) {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing: 14) {
                                if store.visibleMessages.isEmpty {
                                    ContentUnavailableView("暂无消息", systemImage: "bubble.left")
                                        .padding(.top, 36)
                                }
                                ForEach(store.visibleMessages) { message in MessageBubble(message: message).id(message.id) }
                                Color.clear.frame(height: 1).id("bottom")
                            }.padding(16)
                        }
                        .defaultScrollAnchor(.bottom)
                        .scrollDismissesKeyboard(.interactively)
                        .onChange(of: store.visibleMessages.last?.id) { _, _ in
                            withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("bottom", anchor: .bottom) }
                        }
                        .onChange(of: store.chatScope) { _, _ in proxy.scrollTo("bottom", anchor: .bottom) }
                    }
                    Divider()
                    HStack(alignment: .bottom, spacing: 10) {
                        TextField("发送消息", text: $draft, axis: .vertical).lineLimit(1...4)
                            .padding(12).background(.thinMaterial, in: RoundedRectangle(cornerRadius: 20))
                        Button {
                            let text = draft
                            Task { if await store.send(text), draft == text { draft = "" } }
                        } label: {
                            Image(systemName: "arrow.up.circle.fill").font(.system(size: 36))
                        }.disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || store.busy)
                            .accessibilityLabel("发送消息")
                    }.padding(12)
                }
                .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Menu {
                            Button("频道聊天", systemImage: "speaker.wave.2") { store.chatScope = .channel }
                            Button("服务器聊天", systemImage: "server.rack") { store.chatScope = .server }
                            Section("私聊") {
                                ForEach(store.snapshot.clients.filter { $0.id != store.snapshot.clientId && !$0.uid.isEmpty }) { member in
                                    Button(member.nickname) { store.chatScope = .direct(member.uid) }
                                }
                            }
                        } label: { Label("选择会话", systemImage: "ellipsis.circle") }
                    }
                }
            } else {
                ContentUnavailableView {
                    Label("尚未连接", systemImage: "bubble.left.and.bubble.right")
                } description: { Text("加入服务器即可聊天。") }
                actions: { Button("选择服务器") { store.tab = .servers }.buttonStyle(.borderedProminent) }
                .navigationTitle("聊天")
            }
        }
    }
}

struct MessageBubble: View {
    let message: ChatMessage
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            if message.fromSelf { Spacer(minLength: 44) }
            VStack(alignment: message.fromSelf ? .trailing : .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(message.from).font(.caption.weight(.semibold))
                    Text(Date(timeIntervalSince1970: Double(message.at) / 1000), style: .time).font(.caption2)
                }.foregroundStyle(.secondary)
                Text(message.message)
                    .textSelection(.enabled)
                    .padding(.horizontal, 12).padding(.vertical, 10)
                    .foregroundStyle(message.fromSelf ? Color.white : Color.primary)
                    .background(message.fromSelf ? Color.accentColor : Color.secondary.opacity(0.11), in: RoundedRectangle(cornerRadius: 16))
            }
            if !message.fromSelf { Spacer(minLength: 44) }
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject private var store: SessionStore
    @AppStorage("autoReconnect") private var autoReconnect = true
    @AppStorage("appearance") private var appearance = "system"
    @State private var gain = 0.0
    var body: some View {
        NavigationStack {
            Form {
                Section("个人资料") {
                    TextField("昵称", text: $store.nickname)
                        .onChange(of: store.nickname) { _, name in UserDefaults.standard.set(name, forKey: "nickname") }
                }
                Section("语音") {
                    Toggle("按键发言", isOn: Binding(get: { store.snapshot.pttMode }, set: { value in
                        Task { await store.perform(["op":"ptt_mode", "enabled":value]) }
                    })).disabled(!store.ready || store.busy)
                    Toggle("AI 降噪", isOn: Binding(get: { store.snapshot.noise }, set: { value in
                        Task { await store.perform(["op":"noise","enabled":value]) }
                    })).disabled(!store.ready || store.busy)
                    VStack(alignment: .leading) {
                        HStack {
                            Text("麦克风增益")
                            Spacer()
                            Text("\(Int(gain)) dB").monospacedDigit().foregroundStyle(.secondary)
                        }
                        Slider(value: $gain, in: -20...20, step: 1, onEditingChanged: { editing in
                            if !editing { Task { await store.perform(["op":"gain","db":Int(gain)]) } }
                        })
                    }.disabled(!store.snapshot.connected)
                    HStack {
                        Text("输出设备")
                        Spacer()
                        Text(store.routeName.isEmpty ? "系统默认" : store.routeName).foregroundStyle(.secondary)
                        RoutePicker().frame(width: 36, height: 36).accessibilityLabel("选择音频输出")
                    }
                    if !store.permission {
                        Button("授权麦克风") { Task { await store.requestMic() } }
                        if let url = URL(string: UIApplication.openSettingsURLString) { Link("打开系统权限设置", destination: url) }
                    }
                }
                Section("连接") {
                    Toggle("自动重连", isOn: Binding(get: { autoReconnect }, set: { value in
                        Task { if await store.perform(["op":"reconnect","enabled":value]) { autoReconnect = value } }
                    }))
                    Toggle("离开状态", isOn: Binding(get: { store.snapshot.away }, set: { value in
                        Task { await store.perform(["op":"away","enabled":value]) }
                    })).disabled(!store.snapshot.connected || store.busy)
                }
                Section("外观") {
                    Picker("主题", selection: $appearance) {
                        Text("跟随系统").tag("system")
                        Text("浅色").tag("light")
                        Text("深色").tag("dark")
                    }
                }
                Section("关于") {
                    HStack {
                        Text("版本")
                        Spacer()
                        Text(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.2.7").foregroundStyle(.secondary)
                    }
                    if let url = URL(string: "https://github.com/xxz3312/FlSpeak-ios") { Link("FlSpeak iOS 源代码", destination: url) }
                    if let url = URL(string: "https://github.com/Dr1mH4X/FlSpeak") { Link("上游项目 · AGPL-3.0", destination: url) }
                    Text("非官方 TeamSpeak 社区客户端").font(.footnote).foregroundStyle(.secondary)
                }
            }.navigationTitle("设置")
                .onAppear { gain = Double(store.snapshot.gain) }
                .onChange(of: store.snapshot.gain) { _, value in gain = Double(value) }
        }
    }
}

struct RoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.tintColor = .secondaryLabel
        picker.activeTintColor = .systemIndigo
        return picker
    }
    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}
