import SwiftUI

struct ChannelsView: View {
    @EnvironmentObject private var store: SessionStore
    @State private var search = ""
    @State private var collapsed = Set<UInt64>()
    @State private var passwordChannel: VoiceChannel?
    @State private var channelPassword = ""
    @State private var selectedMember: Member?
    @State private var selectedStream: ScreenStream?
    @State private var detailsChannel: VoiceChannel?
    @State private var filesChannel: VoiceChannel?
    @State private var channelEditor: ChannelEditorRequest?
    @State private var showNetwork = false
    @State private var showPrivilege = false

    var body: some View {
        NavigationStack {
            Group {
                if !store.snapshot.active {
                    ContentUnavailableView {
                        Label("未连接服务器", systemImage: "waveform.slash")
                    } description: { Text("连接服务器后查看频道与成员。") }
                    actions: { Button("选择服务器") { store.tab = .servers }.buttonStyle(.borderedProminent) }
                } else if !store.snapshot.connected {
                    VStack(spacing: 20) {
                        ProgressView().controlSize(.large)
                        Text(store.snapshot.stateLabel).font(.headline)
                        Button("取消连接", role: .destructive) { Task { await store.disconnect() } }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        Section {
                            HStack(alignment: .center, spacing: 12) {
                                if let id = store.snapshot.currentChannel?.iconId,
                                   let icon = store.channelIcons[id] {
                                    Image(uiImage: icon).resizable().interpolation(.high).scaledToFit()
                                        .frame(width: 38, height: 38).accessibilityHidden(true)
                                } else {
                                    Image(systemName: "waveform.circle.fill").font(.system(size: 38)).foregroundStyle(.green)
                                }
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(store.snapshot.currentChannel?.name ?? "当前频道").font(.headline)
                                    HStack(spacing: 6) {
                                        Text("已连接")
                                        if let ping = store.snapshot.ping { Text("· \(Int(ping.rounded())) ms") }
                                    }.font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text("\(store.snapshot.clients.filter { $0.channelId == store.snapshot.channelId }.count) 人").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                            }.padding(.vertical, 8)
                                .contentShape(Rectangle())
                                .onTapGesture { showNetwork = true }
                                .accessibilityAddTraits(.isButton)
                                .accessibilityHint("查看网络质量")
                        }
                        #if FLS_NATIVE_WEBRTC
                        Section("屏幕共享") {
                            if store.snapshot.screenShareSupported {
                                ScreenPublisherControls(publisher: store.publisher, epoch: store.snapshot.connectionEpoch, channel: store.snapshot.channelId)
                            } else {
                                Button("共享 iPhone 屏幕", systemImage: "rectangle.on.rectangle") {
                                    store.error = "当前服务器不支持 FlSpeak 屏幕共享协议。"
                                }
                            }
                        }
                        #endif
                        if !store.snapshot.streams.isEmpty {
                            Section("正在共享") {
                                ForEach(store.snapshot.streams) { stream in
                                    Button {
                                        selectedStream = stream
                                    } label: {
                                        HStack(spacing: 12) {
                                            Image(systemName: "rectangle.on.rectangle")
                                                .font(.title2).foregroundStyle(.tint)
                                            VStack(alignment: .leading, spacing: 3) {
                                                Text(stream.name.isEmpty ? "屏幕共享" : stream.name).font(.headline)
                                                Text(store.snapshot.clients.first { $0.id == stream.clientId }?.nickname ?? "频道成员")
                                                    .font(.caption).foregroundStyle(.secondary)
                                            }
                                            Spacer()
                                            Image(systemName: "play.circle.fill").font(.title2).foregroundStyle(.tint)
                                        }
                                    }.buttonStyle(.plain)
                                }
                            }
                        }
                        Section("频道") {
                            ForEach(visibleRows) { row in
                                channelRow(row)
                                if !collapsed.contains(row.id) || !search.isEmpty {
                                    let members = filteredMembers(row.id)
                                    ForEach(members) { member in
                                        HStack(spacing: 10) {
                                            MemberBranch(last: member.id == members.last?.id)
                                                .frame(width: 18, height: 36)
                                                .accessibilityHidden(true)
                                            Button { selectedMember = member } label: {
                                                MemberRow(member: member, speaking: store.snapshot.speaking.contains(member.id), selfMember: member.id == store.snapshot.clientId)
                                            }.buttonStyle(.plain)
                                        }
                                        .padding(.leading, CGFloat(row.depth) * 20 + 54)
                                        .listRowSeparator(.hidden, edges: .top)
                                    }
                                }
                            }
                        }
                    }
                    .searchable(text: $search, prompt: "搜索频道或成员")
                    .safeAreaInset(edge: .bottom, spacing: 0) { VoiceControls() }
                }
            }
            .navigationTitle(store.snapshot.activeServer?.label ?? "频道")
            .toolbar {
                if store.snapshot.connected {
                    ToolbarItem(placement: .secondaryAction) {
                        Menu {
                            Button("创建频道", systemImage: "plus.circle") { channelEditor = .init(action: .create, channel: nil, parent: 0, epoch: store.snapshot.connectionEpoch) }
                            Button("网络质量", systemImage: "antenna.radiowaves.left.and.right") { showNetwork = true }
                            Button("使用权限密钥", systemImage: "key") { showPrivilege = true }
                            if let channel = store.snapshot.currentChannel {
                                Button("频道详情", systemImage: "info.circle") { detailsChannel = channel }
                                Button("频道文件", systemImage: "folder") { filesChannel = channel }
                            }
                        } label: { Image(systemName: "ellipsis.circle") }
                    }
                }
                if store.snapshot.active {
                    ToolbarItem(placement: .primaryAction) {
                        Button("断开连接", systemImage: "phone.down.fill", role: .destructive) { Task { await store.disconnect() } }.tint(.red)
                    }
                }
            }
            .sheet(item: $passwordChannel) { channel in
                NavigationStack {
                    Form { SecureField("频道密码", text: $channelPassword) }
                        .navigationTitle(channel.name).navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) { Button("取消") { passwordChannel = nil } }
                            ToolbarItem(placement: .confirmationAction) {
                                Button("加入") { let password = channelPassword; passwordChannel = nil; Task { await store.move(channel, password: password) } }
                            }
                        }
                }.presentationDetents([.medium])
            }
            .sheet(item: $selectedMember) { MemberDetails(member: $0) }
            .fullScreenCover(item: $selectedStream) { stream in
                ScreenStreamView(stream: stream, epoch: store.snapshot.connectionEpoch)
            }
            .sheet(item: $detailsChannel) { ChannelDetailsView(channel: $0) }
            .sheet(item: $filesChannel) { ChannelFilesView(channel: $0, epoch: store.snapshot.connectionEpoch) }
            .sheet(item: $channelEditor) { ChannelEditorView(request: $0) }
            .sheet(isPresented: $showNetwork) { NetworkDetailsView() }
            .sheet(isPresented: $showPrivilege) { PrivilegeKeyView() }
            .onChange(of: expandableChannelIDs) { _, ids in
                // A channel that becomes empty must not retain a stale collapsed state.
                collapsed.formIntersection(ids)
            }
            .onChange(of: store.snapshot.connectionEpoch) { _, _ in
                collapsed.removeAll()
            }
            .onChange(of: currentChannelPath, initial: true) { _, path in
                // Expand the joined channel and its ancestors once when the path
                // changes, without overriding later manual collapses on each poll.
                collapsed.subtract(path)
            }
        }
    }

    private var currentChannelPath: Set<UInt64> {
        guard store.snapshot.connected, store.snapshot.channelId != 0 else { return [] }
        var path = Set<UInt64>()
        var id = store.snapshot.channelId
        while id != 0, path.insert(id).inserted {
            guard let channel = store.snapshot.channels.first(where: { $0.id == id }) else { break }
            id = channel.parentId
        }
        return path
    }

    // Only channels with members or child channels have anything to disclose.
    private var expandableChannelIDs: Set<UInt64> {
        Set(store.snapshot.clients.map(\.channelId))
            .union(store.snapshot.channels.map(\.parentId).filter { $0 != 0 })
    }

    private var visibleRows: [Snapshot.ChannelRow] {
        if !search.isEmpty {
            return store.snapshot.orderedChannels.filter { $0.channel.name.localizedCaseInsensitiveContains(search) || !filteredMembers($0.id).isEmpty }
        }
        var hiddenDepth: Int?
        let effectiveCollapsed = collapsed.intersection(expandableChannelIDs)
        return store.snapshot.orderedChannels.filter { row in
            if let depth = hiddenDepth, row.depth > depth { return false }
            hiddenDepth = effectiveCollapsed.contains(row.id) ? row.depth : nil
            return true
        }
    }

    private func filteredMembers(_ channel: UInt64) -> [Member] {
        store.snapshot.clients.filter { $0.channelId == channel && (search.isEmpty || $0.nickname.localizedCaseInsensitiveContains(search) || store.snapshot.channels.first(where: { $0.id == channel })?.name.localizedCaseInsensitiveContains(search) == true) }
            .sorted { $0.nickname.localizedStandardCompare($1.nickname) == .orderedAscending }
    }

    private func channelRow(_ row: Snapshot.ChannelRow) -> some View {
        let selected = row.id == store.snapshot.channelId
        let expandable = search.isEmpty && expandableChannelIDs.contains(row.id)
        return HStack(spacing: 8) {
            if expandable {
                Button {
                    if collapsed.contains(row.id) { collapsed.remove(row.id) } else { collapsed.insert(row.id) }
                } label: {
                    Image(systemName: collapsed.contains(row.id) ? "chevron.right" : "chevron.down")
                        .font(.caption.weight(.semibold)).frame(width: 26, height: 32)
                }.buttonStyle(.borderless)
                    .accessibilityLabel(collapsed.contains(row.id) ? "展开频道" : "折叠频道")
            } else {
                // Keep channel icons and names aligned without an invisible button.
                Color.clear.frame(width: 26, height: 32)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
            Button {
                guard !selected else { return }
                if row.channel.passwordProtected { channelPassword = ""; passwordChannel = row.channel }
                else { Task { await store.move(row.channel) } }
            } label: {
                HStack(spacing: 9) {
                    Image(systemName: row.channel.passwordProtected ? "lock.fill" : "speaker.wave.2")
                        .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                    Text(row.channel.name).fontWeight(selected ? .semibold : .regular)
                    Spacer()
                    if let id = row.channel.iconId, let icon = store.channelIcons[id] {
                        Image(uiImage: icon).resizable().interpolation(.high).scaledToFit()
                            .frame(width: 24, height: 24).accessibilityLabel("自定义频道图标")
                    }
                    if selected { Image(systemName: "checkmark.circle.fill").foregroundStyle(.tint) }
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(store.busy)
                .accessibilityAddTraits(selected ? .isSelected : [])
            Menu {
                    Button("频道详情", systemImage: "info.circle") { detailsChannel = row.channel }
                    Button("频道文件", systemImage: "folder") { filesChannel = row.channel }
                    Button("创建子频道", systemImage: "plus.rectangle.on.folder") { channelEditor = .init(action: .create, channel: nil, parent: row.id, epoch: store.snapshot.connectionEpoch) }
                    Button("编辑频道", systemImage: "pencil") { channelEditor = .init(action: .edit, channel: row.channel, parent: row.channel.parentId, epoch: store.snapshot.connectionEpoch) }
                    Button("删除频道", systemImage: "trash", role: .destructive) { channelEditor = .init(action: .delete, channel: row.channel, parent: row.channel.parentId, epoch: store.snapshot.connectionEpoch) }
            } label: {
                Image(systemName: "ellipsis.circle").font(.body)
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                    .accessibilityLabel("频道操作：\(row.channel.name)")
            }.buttonStyle(.borderless)
        }.padding(.leading, CGFloat(row.depth) * 20)
    }
}

private struct MemberBranch: View {
    let last: Bool
    var body: some View {
        Path { path in
            path.move(to: CGPoint(x: 2, y: 0))
            path.addLine(to: CGPoint(x: 2, y: last ? 18 : 36))
            path.move(to: CGPoint(x: 2, y: 18))
            path.addLine(to: CGPoint(x: 18, y: 18))
        }
        .stroke(Color.secondary.opacity(0.35), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
    }
}

struct MemberRow: View {
    let member: Member
    let speaking: Bool
    let selfMember: Bool
    var body: some View {
        HStack(spacing: 10) {
            ZStack(alignment: .bottomTrailing) {
                Circle().fill(speaking ? Color.green.opacity(0.18) : Color.secondary.opacity(0.13))
                    .frame(width: 34, height: 34)
                Text(String(member.nickname.prefix(1)).uppercased())
                    .font(.subheadline.weight(.semibold)).frame(width: 34, height: 34)
                if speaking { Circle().fill(.green).frame(width: 9, height: 9) }
            }.accessibilityHidden(true)
            Text(member.nickname).lineLimit(1)
            if selfMember { Text("你").font(.caption).foregroundStyle(.secondary) }
            Spacer()
            if member.away { Image(systemName: "moon.fill").foregroundStyle(.secondary).accessibilityLabel("离开") }
            if member.inputMuted { Image(systemName: "mic.slash").foregroundStyle(.secondary).accessibilityLabel("静音") }
            if member.outputMuted { Image(systemName: "speaker.slash").foregroundStyle(.secondary).accessibilityLabel("禁听") }
            if member.isRecording { Image(systemName: "record.circle").foregroundStyle(.red).accessibilityLabel("正在录制") }
            if member.isPrioritySpeaker { Image(systemName: "exclamationmark.bubble").foregroundStyle(.secondary).accessibilityLabel("优先发言") }
            if member.isStreaming { Image(systemName: "rectangle.on.rectangle").foregroundStyle(.secondary).accessibilityLabel("正在共享屏幕") }
            if speaking { Image(systemName: "waveform").foregroundStyle(.green).accessibilityLabel("正在发言") }
        }.font(.subheadline)
    }
}

struct VoiceControls: View {
    @EnvironmentObject private var store: SessionStore
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var pressing = false

    var body: some View {
        VStack(spacing: 10) {
            if store.snapshot.pttMode {
                HStack(spacing: 8) {
                    Image(systemName: pressing ? "waveform" : "mic.fill")
                    Text(pressing ? "正在发言" : "按住说话").fontWeight(.semibold)
                }
                .frame(maxWidth: .infinity, minHeight: 48)
                .padding(.horizontal, 16)
                .foregroundStyle(pressing ? Color.white : Color.accentColor)
                .glassEffect(.regular.tint(pressing ? Color.accentColor : Color.clear).interactive(), in: .capsule)
                .onLongPressGesture(minimumDuration: 60, maximumDistance: 80, pressing: { value in
                    pressing = value
                    store.setPtt(value)
                }, perform: {})
                .accessibilityLabel("按住说话")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction(named: Text("切换发言")) { pressing.toggle(); store.setPtt(pressing) }
                .onDisappear { pressing = false; store.setPtt(false) }
            }

            GlassEffectContainer(spacing: 12) {
                let layout = dynamicTypeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(spacing: 10))
                    : AnyLayout(HStackLayout(spacing: 12))
                layout {
                    voiceButton(
                        title: store.snapshot.muted ? "已静音" : "麦克风",
                        action: store.snapshot.muted ? "取消静音" : "静音麦克风",
                        icon: store.snapshot.muted ? "mic.slash.fill" : "mic.fill",
                        inactive: store.snapshot.muted,
                        op: "mute"
                    )
                    voiceButton(
                        title: store.snapshot.deafened ? "已禁听" : "收听",
                        action: store.snapshot.deafened ? "取消禁听" : "禁听",
                        icon: store.snapshot.deafened ? "speaker.slash.fill" : "headphones",
                        inactive: store.snapshot.deafened,
                        op: "deafen"
                    )
                }
            }
        }
        .frame(maxWidth: 360)
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity)
    }

    private func voiceButton(title: String, action: String, icon: String, inactive: Bool, op: String) -> some View {
        Button {
            Task { await store.perform(["op": op, "enabled": !inactive]) }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.body.weight(.semibold))
                    .imageScale(.large)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.subheadline.weight(.semibold))
            }
            .frame(maxWidth: .infinity, minHeight: 48)
            .padding(.horizontal, 12)
            .foregroundStyle(inactive ? Color.red : Color.primary)
            .glassEffect(.regular.tint(inactive ? Color.red.opacity(0.2) : Color.clear).interactive(), in: .capsule)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(action)
        .accessibilityValue(inactive ? "关闭" : "开启")
        .disabled(store.busy)
    }
}

struct MemberDetails: View {
    @EnvironmentObject private var store: SessionStore
    @Environment(\.dismiss) private var dismiss
    let member: Member
    @State private var poke = ""
    @State private var volume = 0.0
    @State private var muted = false
    @State private var epoch: UInt64?
    private var online: Bool { store.snapshot.connected && epoch == store.snapshot.connectionEpoch && store.snapshot.clients.contains { $0.id == member.id && $0.uid == member.uid } }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    MemberRow(member: member, speaking: store.snapshot.speaking.contains(member.id), selfMember: member.id == store.snapshot.clientId)
                }
                Section("成员信息") {
                    if let country = member.country, !country.isEmpty { LabeledContent("国家或地区", value: country) }
                    if let application = member.appName { LabeledContent("客户端", value: application + (member.appVersion.map { " " + $0 } ?? "")) }
                    LabeledContent("发言权限值", value: String(member.talkPower))
                    if let away = member.awayMessage, !away.isEmpty { LabeledContent("离开说明", value: away) }
                    if !member.uid.isEmpty { Text(member.uid).font(.caption).textSelection(.enabled) }
                }
                if member.id != store.snapshot.clientId && !member.uid.isEmpty {
                    Section {
                        Button("发送私聊", systemImage: "message") { store.chatScope = .direct(member.uid); store.tab = .chat; dismiss() }.disabled(!online)
                        TextField("戳一戳消息", text: $poke)
                        Button("发送戳一戳") { Task { if await store.perform(["op":"poke","client_id":member.id,"message":poke]) { dismiss() } } }
                            .disabled(poke.isEmpty || store.busy || !online)
                    }
                    Section {
                        if let epoch {
                            NavigationLink { MemberManagementView(member: member, epoch: epoch) } label: {
                                Label("成员管理", systemImage: "person.badge.key")
                            }.disabled(!online)
                        }
                    }
                    Section("本地音量") {
                        Toggle("静音此成员", isOn: $muted)
                        Slider(value: $volume, in: -100...100, step: 5) { Text("音量调整") }
                        HStack {
                            Text("\(Int(volume) + 100)%").monospacedDigit().foregroundStyle(.secondary)
                            Spacer()
                            Button("恢复默认") { volume = 0; muted = false }
                        }
                        Button("应用") { Task { if await store.perform(["op":"member_audio", "uid":member.uid, "volume":Int(volume),"muted":muted]) { dismiss() } } }.disabled(store.busy || !online)
                    }
                }
            }.navigationTitle(member.nickname).navigationBarTitleDisplayMode(.inline)
                .onAppear {
                    epoch = store.snapshot.connectionEpoch
                    if let setting = store.snapshot.memberAudio.first(where: { $0.uid == member.uid }) {
                        volume = Double(setting.volumeOffsetPercent); muted = setting.muted
                    }
                }
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }.presentationDetents([.medium, .large])
    }
}


struct ChannelDetailsView: View {
    @EnvironmentObject private var store: SessionStore
    @Environment(\.dismiss) private var dismiss
    let channel: VoiceChannel
    @State private var description: String?
    @State private var failure: String?
    @State private var loading = false
    private var current: VoiceChannel { store.snapshot.channels.first { $0.id == channel.id } ?? channel }

    var body: some View {
        NavigationStack {
            Form {
                Section("频道信息") {
                    LabeledContent("名称", value: current.name)
                    LabeledContent("成员", value: String(store.snapshot.clients.filter { $0.channelId == current.id }.count))
                    if current.maxClientsLimited == true, let max = current.maxClients {
                        LabeledContent("人数上限", value: String(max))
                    } else if current.maxClientsLimited == false {
                        LabeledContent("人数上限", value: "无限制")
                    }
                    LabeledContent("密码保护", value: current.passwordProtected ? "开启" : "关闭")
                    LabeledContent("频道 ID", value: String(current.id))
                }
                Section("频道描述") {
                    if loading { ProgressView() }
                    else if let failure {
                        Text(failure).foregroundStyle(.secondary)
                        Button("重试") { Task { await reload() } }
                    } else if let description {
                        Text(MessageBubble.formatted(description.isEmpty ? "暂无频道描述" : description))
                            .environment(\.openURL, OpenURLAction { url in
                                guard let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme) else { return .discarded }
                                return .systemAction
                            }).textSelection(.enabled)
                    }
                }
            }
            .navigationTitle("频道详情").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .task { await reload() }
            .onChange(of: store.snapshot.connectionEpoch) { _, _ in dismiss() }
        }
    }
    private func reload() async {
        loading = true; failure = nil
        defer { loading = false }
        do { description = try await store.channelDescription(channel) }
        catch { failure = error.localizedDescription }
    }
}

struct NetworkDetailsView: View {
    @EnvironmentObject private var store: SessionStore
    @Environment(\.dismiss) private var dismiss
    private func metric(_ value: Double?, suffix: String) -> String {
        guard let value, value.isFinite else { return "—" }
        return String(format: "%.1f %@", value, suffix)
    }
    var body: some View {
        NavigationStack {
            Form {
                Section("实时网络质量") {
                    LabeledContent("延迟", value: metric(store.snapshot.network?.ping, suffix: "ms"))
                    LabeledContent("抖动", value: metric(store.snapshot.network?.jitter, suffix: "ms"))
                    LabeledContent("接收丢包", value: metric(store.snapshot.network?.lossIn, suffix: "%"))
                    LabeledContent("发送丢包", value: metric(store.snapshot.network?.lossOut, suffix: "%"))
                    if let seconds = store.snapshot.network?.connectedSeconds {
                        LabeledContent("已连接", value: String(format: "%02d:%02d:%02d", Int(seconds / 3600), Int(seconds / 60 % 60), Int(seconds % 60)))
                    }
                }
            }.navigationTitle("网络质量").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }.presentationDetents([.medium, .large])
    }
}

struct PrivilegeKeyView: View {
    @EnvironmentObject private var store: SessionStore
    @Environment(\.dismiss) private var dismiss
    @State private var key = ""
    var body: some View {
        NavigationStack {
            Form {
                Section("服务器权限密钥") {
                    SecureField("输入权限密钥", text: $key).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("使用密钥") {
                        let token = key.trimmingCharacters(in: .whitespacesAndNewlines)
                        Task {
                            if await store.perform(["op":"privilege_key", "token":token]) { key = ""; dismiss() }
                        }
                    }.disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || store.busy || !store.snapshot.connected)
                }
            }.navigationTitle("使用权限密钥").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }.presentationDetents([.medium])
    }
}
