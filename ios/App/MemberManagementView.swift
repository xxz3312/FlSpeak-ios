import SwiftUI

struct MemberManagementView: View {
    @EnvironmentObject private var store: SessionStore
    @Environment(\.dismiss) private var dismiss
    let member: Member
    let epoch: UInt64
    @State private var access: Access?
    @State private var groups: [Group] = []
    @State private var busy = false
    @State private var failure: String?
    @State private var kickServer = false
    @State private var kickPrompt = false
    @State private var reason = ""
    private struct Access: Decodable {
        let manage: Bool
        let kickChannel: Bool
        let kickServer: Bool
    }
    private struct Group: Decodable, Identifiable {
        let id: UInt64
        let channelId: UInt64
        let name: String
        let serverGroup: Bool
        let member: Bool
        let canAdd: Bool
        let canRemove: Bool
        let inherited: Bool
        // Server and channel group IDs can overlap.
        var key: String { "\(serverGroup):\(channelId):\(id)" }
    }
    private var current: Member? {
        guard store.snapshot.connected, store.snapshot.connectionEpoch == epoch else { return nil }
        return store.snapshot.clients.first { $0.id == member.id && $0.uid == member.uid }
    }
    var body: some View {
        Form {
            if busy { ProgressView() }
            if let failure { Text(failure).foregroundStyle(.red) }
            if access?.manage == true {
                Section("服务器组") {
                    ForEach(groups.filter(\.serverGroup), id: \.key) { row($0) }
                }
                Section("频道组") {
                    ForEach(groups.filter { !$0.serverGroup }, id: \.key) { row($0) }
                }
            }
            if access?.kickChannel == true || access?.kickServer == true {
                Section("移出成员") {
                    if access?.kickChannel == true {
                        Button("移出频道", role: .destructive) { kickServer = false; reason = ""; kickPrompt = true }
                    }
                    if access?.kickServer == true {
                        Button("移出服务器", role: .destructive) { kickServer = true; reason = ""; kickPrompt = true }
                    }
                }.disabled(busy || current == nil)
            }
            if let access, !access.manage && !access.kickChannel && !access.kickServer {
                ContentUnavailableView("没有管理权限", systemImage: "lock")
            }
        }
        .navigationTitle("成员管理")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
        .onChange(of: current == nil) { _, gone in if gone { dismiss() } }
        .alert(kickServer ? "移出服务器？" : "移出频道？", isPresented: $kickPrompt) {
            TextField("原因（可选）", text: $reason)
            Button("取消", role: .cancel) {}
            Button("确认移出", role: .destructive) { Task { await kick() } }
        } message: { Text(member.nickname) }
    }
    private func row(_ group: Group) -> some View {
        Toggle(isOn: Binding(get: { group.member }, set: { value in
            Task { await change(group, value: value) }
        })) {
            VStack(alignment: .leading) {
                Text(group.name)
                if group.inherited { Text("继承").font(.caption).foregroundStyle(.secondary) }
            }
        }.disabled(busy || current == nil || group.inherited || (group.member ? !group.canRemove : !group.canAdd))
    }
    private func call(_ op: String, _ args: [String: Any] = [:]) async throws -> Data {
        guard current != nil else { throw BridgeError.rejected("成员已离线") }
        var fields = args
        fields["op"] = op
        fields["epoch"] = epoch
        fields["client_id"] = member.id
        fields["uid"] = member.uid
        return try await CoreBridge.call(fields)
    }
    private func refresh() async throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        access = try decoder.decode(Access.self, from: await call("member_access"))
        if access?.manage == true {
            groups = try decoder.decode([Group].self, from: await call("member_groups"))
        } else { groups = [] }
    }
    private func load() async {
        guard !busy else { return }
        busy = true; failure = nil
        defer { busy = false }
        do { try await refresh() } catch { failure = error.localizedDescription }
    }
    private func change(_ group: Group, value: Bool) async {
        guard !busy else { return }
        busy = true; failure = nil
        defer { busy = false }
        do {
            _ = try await call("member_group_set", ["group_id":group.id,"channel_id":group.channelId,"server_group":group.serverGroup,"enabled":value])
            try await refresh()
        } catch { failure = error.localizedDescription }
    }
    private func kick() async {
        guard !busy, let current else { return }
        busy = true; failure = nil
        defer { busy = false }
        do {
            _ = try await call("member_kick", ["channel_id":current.channelId,"server":kickServer,"reason":reason])
            dismiss()
        } catch { failure = error.localizedDescription }
    }
}
