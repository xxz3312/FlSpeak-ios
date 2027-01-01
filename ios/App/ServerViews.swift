import SwiftUI

struct ServerListView: View {
    @EnvironmentObject private var store: SessionStore
    @State private var adding = false
    @State private var editing: ServerProfile?
    @State private var removing: ServerProfile?
    @State private var login: ServerProfile?
    @State private var password = ""
    @State private var channelPassword = ""
    @State private var skipDefaultChannel = false

    var body: some View {
        NavigationStack {
            List {
                if store.snapshot.secretsLocked {
                    Label("服务器凭据无法解锁，请检查系统钥匙串。", systemImage: "lock.trianglebadge.exclamationmark")
                        .foregroundStyle(.orange)
                }
                if store.snapshot.active {
                    Section("当前连接") {
                        Button { store.tab = .channels } label: {
                            HStack {
                                Image(systemName: "waveform.circle.fill").font(.largeTitle).foregroundStyle(.green)
                                VStack(alignment: .leading) {
                                    Text(store.snapshot.activeServer?.label ?? "TeamSpeak").font(.headline)
                                    Text(store.snapshot.stateLabel).font(.subheadline).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                            }
                        }.buttonStyle(.plain)
                        Button("断开连接", role: .destructive) { Task { await store.disconnect() } }
                    }
                }
                Section("我的服务器") {
                    if store.snapshot.servers.isEmpty {
                        ContentUnavailableView("暂无服务器", systemImage: "server.rack", description: Text("添加服务器后即可加入语音频道。"))
                        Button("添加服务器") { adding = true }
                    }
                    ForEach(store.snapshot.servers) { server in
                        Button {
                            if server.id == store.snapshot.activeServerId { store.tab = .channels }
                            else { password = ""; channelPassword = ""; skipDefaultChannel = false; login = server }
                        } label: {
                            HStack(spacing: 14) {
                                Image(systemName: "server.rack")
                                    .font(.title2).foregroundStyle(.tint)
                                    .frame(width: 36)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(server.label).font(.headline)
                                    Text(server.address).font(.subheadline).foregroundStyle(.secondary)
                                    if let channel = server.defaultChannel { Label(channel, systemImage: "speaker.wave.2").font(.caption).foregroundStyle(.secondary) }
                                }
                                Spacer()
                                if server.hasPassword { Image(systemName: "lock.fill").font(.caption).foregroundStyle(.secondary) }
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                            }.padding(.vertical, 5)
                        }.buttonStyle(.plain)
                        .swipeActions(edge: .trailing) {
                            Button("删除", role: .destructive) { removing = server }.disabled(store.snapshot.active)
                            Button("编辑") { editing = server }.tint(.indigo).disabled(store.snapshot.active)
                        }
                        .contextMenu {
                            Button("编辑", systemImage: "pencil") { editing = server }.disabled(store.snapshot.active)
                            Button("删除", systemImage: "trash", role: .destructive) { removing = server }.disabled(store.snapshot.active)
                        }
                    }
                }
            }
            .navigationTitle("服务器")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("添加服务器", systemImage: "plus") { adding = true }.disabled(!store.ready || store.busy)
                }
            }
            .sheet(isPresented: $adding) { ServerEditor(server: nil) }
            .sheet(item: $editing) { ServerEditor(server: $0) }
            .sheet(item: $login) { server in
                NavigationStack {
                    Form {
                        Section(server.label) {
                            TextField("昵称", text: $store.nickname).textInputAutocapitalization(.never)
                            SecureField(server.hasPassword ? "服务器密码（留空使用已保存密码）" : "服务器密码（可选）", text: $password)
                        }
                        if let channel = server.defaultChannel {
                            Section("默认频道") {
                                Toggle("跳过默认频道", isOn: $skipDefaultChannel)
                                if !skipDefaultChannel {
                                    LabeledContent("频道", value: channel)
                                    SecureField(server.hasChannelPassword ? "留空使用已保存密码" : "频道密码（可选）", text: $channelPassword)
                                }
                            }
                        }
                        Button {
                            let pw = password.isEmpty ? nil : password
                            let cp = channelPassword.isEmpty ? nil : channelPassword
                            let skip = skipDefaultChannel
                            login = nil
                            Task { await store.connect(server, password: pw, channelPassword: cp, skipDefaultChannel: skip) }
                        } label: { Label("连接", systemImage: "arrow.right.circle.fill").frame(maxWidth: .infinity) }
                        .disabled(store.nickname.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || store.busy)
                    }
                    .navigationTitle("连接服务器").navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { login = nil } } }
                }.presentationDetents([.medium, .large])
            }
            .confirmationDialog("删除服务器？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
                Button("删除", role: .destructive) { if let server = removing { Task { await store.perform(["op":"remove","id":server.id]) } }; removing = nil }
            } message: { Text("将移除此服务器及其保存的连接信息。") }
        }
    }
}

struct ServerEditor: View {
    @EnvironmentObject private var store: SessionStore
    @Environment(\.dismiss) private var dismiss
    let server: ServerProfile?
    @State private var label = ""
    @State private var address = ""
    @State private var password = ""
    @State private var replacePassword = false
    @State private var defaultChannel = ""
    @State private var channelPassword = ""
    @State private var replaceChannelPassword = false
    @State private var identityId = ""
    var body: some View {
        NavigationStack {
            Form {
                Section("服务器") {
                    TextField("名称", text: $label)
                    TextField("地址，例如 ts.example.com", text: $address)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                }
                Section("连接选项") {
                    TextField("默认频道名称、路径或 ID", text: $defaultChannel).autocorrectionDisabled()
                    if store.snapshot.active, let channel = store.snapshot.currentChannel {
                        Button("使用当前频道") { defaultChannel = String(channel.id) }
                    }
                    Picker("身份", selection: $identityId) {
                        Text("跟随当前身份").tag("")
                        ForEach(store.snapshot.identities.filter { !$0.corrupted || $0.id == identityId }) { identity in
                            Text(identity.nickname).tag(identity.id)
                        }
                        if !identityId.isEmpty && !store.snapshot.identities.contains(where: { $0.id == identityId }) {
                            Text("身份不可用").tag(identityId)
                        }
                    }.disabled(store.snapshot.identitiesLocked)
                }
                Section("凭据") {
                    if server != nil { Toggle("修改已保存的密码", isOn: $replacePassword) }
                    if server == nil || replacePassword {
                        SecureField("服务器密码（可选）", text: $password)
                    }
                    if server?.hasChannelPassword == true { Toggle("修改已保存的频道密码", isOn: $replaceChannelPassword) }
                    if server?.hasChannelPassword != true || replaceChannelPassword {
                        SecureField("默认频道密码（可选）", text: $channelPassword)
                    }
                }
            }
            .navigationTitle(server == nil ? "添加服务器" : "编辑服务器")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        var command: [String:Any] = ["op":server == nil ? "add" : "edit", "label":label.trimmingCharacters(in: .whitespacesAndNewlines), "address":address.trimmingCharacters(in: .whitespacesAndNewlines)]
                        command["default_channel"] = defaultChannel.trimmingCharacters(in: .whitespacesAndNewlines)
                        command["identity_id"] = identityId
                        if server?.hasChannelPassword != true || replaceChannelPassword { command["channel_password"] = channelPassword }
                        if let server { command["id"] = server.id }
                        if server == nil || replacePassword { command["password"] = password }
                        Task { if await store.perform(command) { dismiss() } }
                    }.disabled(label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || store.busy)
                }
            }
            .onAppear {
                label = server?.label ?? ""; address = server?.address ?? ""
                defaultChannel = server?.defaultChannel ?? ""; identityId = server?.identityId ?? ""
            }
        }
    }
}
