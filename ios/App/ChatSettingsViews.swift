import SwiftUI
import AVKit
import UIKit
import UniformTypeIdentifiers

struct ChatView: View {
    @EnvironmentObject private var store: SessionStore
    @State private var draft = ""
    @State private var search = ""
    @State private var pickingImage = false
    @State private var imageSending = false
    @State private var imageTarget: (epoch: UInt64, channel: UInt64)?
    @State private var imageError: String?
    private var filteredMessages: [ChatMessage] {
        guard !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return store.visibleMessages }
        return store.visibleMessages.filter { $0.message.localizedCaseInsensitiveContains(search) || $0.from.localizedCaseInsensitiveContains(search) }
    }
    private var offlinePeers: [String] {
        let online = Set(store.snapshot.clients.map(\.uid))
        return Set(store.snapshot.messages.filter { $0.targetMode == 1 && !$0.peerUid.isEmpty }.map(\.peerUid)).subtracting(online).sorted()
    }
    private func peerName(_ uid: String) -> String {
        store.snapshot.clients.first { $0.uid == uid }?.nickname ?? store.snapshot.messages.last { $0.peerUid == uid && !$0.fromSelf }?.from ?? "离线成员"
    }
    private var title: String {
        switch store.chatScope {
        case .channel: return store.snapshot.currentChannel?.name ?? "频道聊天"
        case .server: return "服务器聊天"
        case .direct(let uid): return peerName(uid)
        }
    }
    var body: some View {
        NavigationStack {
            if store.snapshot.connected {
                VStack(spacing: 0) {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing: 14) {
                                if filteredMessages.isEmpty {
                                    ContentUnavailableView(search.isEmpty ? "暂无消息" : "未找到匹配消息", systemImage: "bubble.left")
                                        .padding(.top, 36)
                                }
                                ForEach(filteredMessages) { message in MessageBubble(message: message).id(message.id) }
                                Color.clear.frame(height: 1).id("bottom")
                            }.padding(16)
                        }
                        .defaultScrollAnchor(.bottom)
                        .scrollDismissesKeyboard(.interactively)
                        .onChange(of: store.visibleMessages.last?.id) { _, _ in
                            if search.isEmpty { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("bottom", anchor: .bottom) } }
                        }
                        .onChange(of: store.chatScope) { _, _ in search = ""; proxy.scrollTo("bottom", anchor: .bottom) }
                    }
                    Divider()
                    if imageSending { ProgressView("正在发送图片").font(.caption).padding(4) }
                    if let imageError { Text(imageError).font(.caption).foregroundStyle(.red).padding(4) }
                    HStack(alignment: .bottom, spacing: 10) {
                        if store.chatScope == .channel {
                            Button { imageTarget = (store.snapshot.connectionEpoch, store.snapshot.channelId); pickingImage = true } label: {
                                Image(systemName: "photo").font(.title2)
                            }.accessibilityLabel("发送图片").disabled(imageSending || store.busy)
                        }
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
                .fileImporter(isPresented: $pickingImage, allowedContentTypes: [.png, .jpeg, .gif, .webP]) { result in
                    switch result {
                    case .success(let source): Task { await sendImage(source) }
                    case .failure(let error): imageError = error.localizedDescription
                    }
                }
                .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
                .searchable(text: $search, prompt: "搜索当前会话消息")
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
                            if !offlinePeers.isEmpty {
                                Section("离线私聊记录") {
                                    ForEach(offlinePeers, id: \.self) { uid in
                                        Button(peerName(uid)) { store.chatScope = .direct(uid) }
                                    }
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

    private func sendImage(_ source: URL) async {
        guard !imageSending, let target = imageTarget, store.snapshot.connected,
              store.snapshot.connectionEpoch == target.epoch, store.snapshot.channelId == target.channel,
              store.chatScope == .channel else { return }
        imageSending = true; imageError = nil
        defer { imageSending = false }
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let local = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: local) }
        do {
            let size = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size > 0, size <= 20 * 1024 * 1024 else { throw BridgeError.rejected("图片最大支持 20 MiB") }
            try await Task.detached { try FileManager.default.copyItem(at: source, to: local) }.value
            guard store.snapshot.connectionEpoch == target.epoch, store.snapshot.channelId == target.channel, store.chatScope == .channel else {
                throw BridgeError.rejected("聊天目标已变更")
            }
            _ = try await CoreBridge.call(["op":"chat_image_send","channel_id":target.channel,"epoch":target.epoch,"path":local.path])
        } catch { imageError = error.localizedDescription }
    }
}

struct MessageBubble: View {
    let message: ChatMessage
    static func formatted(_ value: String) -> AttributedString {
        // The Rust session already normalizes incoming BBCode to Markdown.
        // Inline parsing avoids fetching or embedding external images.
        func parse(_ text: String) -> AttributedString {
            (try? AttributedString(markdown: text,
                options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
        }
        // TS6 adds underline and highlight delimiters beyond CommonMark.
        guard let regex = try? NSRegularExpression(pattern: #"\+\+([^+\n]+)\+\+|==([^=\n]+)=="#) else { return parse(value) }
        var result = AttributedString()
        var cursor = value.startIndex
        for match in regex.matches(in: value, range: NSRange(value.startIndex..., in: value)) {
            guard let range = Range(match.range, in: value) else { continue }
            result += parse(String(value[cursor..<range.lowerBound]))
            let underline = Range(match.range(at: 1), in: value)
            if let content = underline ?? Range(match.range(at: 2), in: value) {
                var part = parse(String(value[content]))
                if underline != nil { part.underlineStyle = .single }
                else { part.backgroundColor = Color.yellow.opacity(0.45) }
                result += part
            }
            cursor = range.upperBound
        }
        result += parse(String(value[cursor...]))
        return result
    }
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            if message.fromSelf { Spacer(minLength: 44) }
            VStack(alignment: message.fromSelf ? .trailing : .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(message.from).font(.caption.weight(.semibold))
                    Text(Date(timeIntervalSince1970: Double(message.at) / 1000), style: .time).font(.caption2)
                }.foregroundStyle(.secondary)
                RichMessageView(message: message)
                    .environment(\.openURL, OpenURLAction { url in
                        guard let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme) else { return .discarded }
                        return .systemAction
                    })
                    .tint(message.fromSelf ? Color.white : Color.accentColor)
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
                    NavigationLink { IdentitySettingsView() } label: {
                        LabeledContent("身份管理", value: store.snapshot.identities.first { $0.id == store.snapshot.activeIdentityId }?.nickname ?? "")
                    }
                }
                Section("语音") {
                    Toggle("按键发言", isOn: Binding(get: { store.snapshot.pttMode }, set: { value in
                        Task { await store.perform(["op":"ptt_mode", "enabled":value]) }
                    })).disabled(!store.ready || store.busy)
                    Toggle("AI 降噪", isOn: Binding(get: { store.snapshot.noise }, set: { value in
                        Task { await store.perform(["op":"noise","enabled":value]) }
                    })).disabled(!store.ready || store.busy)
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Label("麦克风测试", systemImage: "mic.badge.plus")
                            Spacer()
                            if store.micTestChanging {
                                ProgressView().controlSize(.small)
                            } else {
                                Button(store.micTestRunning ? "停止" : "开始测试") {
                                    Task { await store.setMicTest(!store.micTestRunning) }
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.regular)
                                .accessibilityIdentifier("microphone-test-toggle")
                            }
                        }
                        if store.micTestRunning {
                            ProgressView(value: store.micTestReading.level, total: 1)
                                .tint(.green)
                                .accessibilityLabel("麦克风实时电平")
                                .accessibilityValue("\(Int(store.micTestReading.level * 100))%")
                            HStack {
                                Label(store.micTestReading.inputReady ? "麦克风就绪" : "等待麦克风", systemImage: store.micTestReading.inputReady ? "checkmark.circle.fill" : "clock")
                                Spacer()
                                Label(store.micTestReading.outputReady ? "回放就绪" : "等待回放", systemImage: store.micTestReading.outputReady ? "checkmark.circle.fill" : "clock")
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            if let message = store.micTestReading.message {
                                Text("音频设备：\(message)").font(.caption).foregroundStyle(.orange)
                            }
                        }
                        if let message = store.micTestError {
                            Text(message).font(.caption).foregroundStyle(.red)
                        }
                        Text("本地回环试听，不会向服务器发送语音。建议使用耳机。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                    .task(id: store.micTestRunning && store.isForeground) {
                        if store.micTestRunning && store.isForeground { await store.pollMicTest() }
                    }
                    VStack(alignment: .leading) {
                        HStack {
                            Text("麦克风增益")
                            Spacer()
                            Text("\(Int(gain)) dB").monospacedDigit().foregroundStyle(.secondary)
                        }
                        Slider(value: $gain, in: -20...20, step: 1, onEditingChanged: { editing in
                            if !editing { Task { await store.perform(["op":"gain","db":Int(gain)]) } }
                        })
                    }.disabled(!store.ready || store.micTestChanging)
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
                        Text(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—").foregroundStyle(.secondary)
                    }
                    LabeledContent("构建编号", value: Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "—")
                    LabeledContent("构建类型", value: "完整版")
                    #if FLS_NATIVE_WEBRTC
                    LabeledContent("广播扩展", value: ScreenPublisher.hasBroadcastExtension ? "已安装" : "未安装")
                    LabeledContent("屏幕共享权限", value: store.publisher.canBroadcast ? "可用" : "需签名与 App Group")
                    #endif
                    HStack {
                        Text("语音引擎")
                        Spacer()
                        Text(store.ready ? "已就绪" : "未就绪").foregroundStyle(.secondary)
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

struct IdentitySettingsView: View {
    @EnvironmentObject private var store: SessionStore
    @State private var editor: IdentityProfile?
    @State private var creating = false
    @State private var removing: IdentityProfile?
    @State private var importing = false
    @State private var exporting: IdentityProfile?
    var body: some View {
        List {
            if store.snapshot.identitiesLocked {
                Label("身份存储已锁定，请检查钥匙串。", systemImage: "lock.fill").foregroundStyle(.orange)
            }
            Section {
                ForEach(store.snapshot.identities) { identity in
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(identity.nickname).font(.headline)
                            Text(identity.corrupted ? "身份损坏" : "安全等级 \(identity.securityLevel)").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if identity.id == store.snapshot.activeIdentityId {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.tint).accessibilityLabel("当前身份")
                        }
                        Menu {
                            Button("设为当前身份", systemImage: "checkmark.circle") {
                            Task { await store.perform(["op":"identity_activate", "id":identity.id]) }
                        }.disabled(identity.corrupted || identity.id == store.snapshot.activeIdentityId || store.snapshot.active || store.snapshot.identitiesLocked)
                        Button("导出身份", systemImage: "square.and.arrow.up") { exporting = identity }
                            .disabled(identity.corrupted || store.snapshot.identitiesLocked || store.busy)
                        Button("重命名", systemImage: "pencil") { editor = identity }
                            .disabled(store.snapshot.active || store.snapshot.identitiesLocked)
                        Button("删除", systemImage: "trash", role: .destructive) { removing = identity }
                            .disabled(store.snapshot.active || store.snapshot.identities.count <= 1 || store.snapshot.identitiesLocked)
                        } label: {
                            Image(systemName: "ellipsis.circle").font(.title3)
                                .frame(minWidth: 44, minHeight: 44)
                                .accessibilityLabel("身份操作")
                        }.buttonStyle(.borderless)
                    }
                }
            } footer: {
                Text("点击身份右侧菜单可切换、导出、重命名或删除。连接服务器时也可指定身份。")
            }
            Button("导入 TeamSpeak 3 身份", systemImage: "square.and.arrow.down") { importing = true }
                .disabled(store.snapshot.active || store.snapshot.identitiesLocked || store.busy || !store.ready)
            Button("创建身份", systemImage: "plus") { creating = true }
                .disabled(store.snapshot.active || store.snapshot.identitiesLocked || store.busy || !store.ready)
        }
        .navigationTitle("身份管理")
        .sheet(isPresented: $creating) { IdentityEditor(identity: nil) }
        .sheet(isPresented: $importing) { IdentityImportView() }
        .sheet(item: $exporting) { IdentityExportView(identity: $0) }
        .sheet(item: $editor) { IdentityEditor(identity: $0) }
        .confirmationDialog("删除身份？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                guard let id = removing?.id else { return }
                removing = nil
                Task { await store.perform(["op":"identity_delete", "id":id]) }
            }
        } message: { Text("删除后可能失去该身份在服务器上的权限，无法恢复。") }
    }
}

struct IdentityEditor: View {
    @EnvironmentObject private var store: SessionStore
    @Environment(\.dismiss) private var dismiss
    let identity: IdentityProfile?
    @State private var name = ""
    var body: some View {
        NavigationStack {
            Form { TextField("身份昵称", text: $name) }
                .navigationTitle(identity == nil ? "创建身份" : "重命名身份")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存") {
                            var command: [String: Any] = ["op":identity == nil ? "identity_create" : "identity_rename", "nickname":name.trimmingCharacters(in: .whitespacesAndNewlines)]
                            if let identity { command["id"] = identity.id }
                            Task { if await store.perform(command) { dismiss() } }
                        }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || store.busy || store.snapshot.active)
                    }
                }.onAppear { name = identity?.nickname ?? store.nickname }
        }.presentationDetents([.medium])
    }
}
