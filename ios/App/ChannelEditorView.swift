import SwiftUI

struct ChannelEditorRequest: Identifiable {
    enum Action: String { case create, edit, delete }
    let id = UUID()
    let action: Action
    let channel: VoiceChannel?
    let parent: UInt64
    let epoch: UInt64
}

struct ChannelEditorView: View {
    @EnvironmentObject private var store: SessionStore
    @Environment(\.dismiss) private var dismiss
    let request: ChannelEditorRequest
    @State private var name = ""
    @State private var description = ""
    @State private var editDescription = false
    @State private var permanent = true
    @State private var busy = false
    @State private var error: String?

    private var valid: Bool {
        store.snapshot.connected && store.snapshot.connectionEpoch == request.epoch &&
        (request.channel.map { c in store.snapshot.channels.contains { $0.id == c.id } } ?? true) &&
        (request.parent == 0 || store.snapshot.channels.contains { $0.id == request.parent })
    }
    private var title: String {
        switch request.action {
        case .create: return "创建频道"
        case .edit: return "编辑频道"
        case .delete: return "删除频道"
        }
    }
    var body: some View {
        NavigationStack {
            Form {
                if request.action == .delete {
                    Section {
                        LabeledContent("频道", value: request.channel?.name ?? "")
                        Button("确认删除", role: .destructive) { Task { await save() } }.disabled(busy || !valid)
                    } footer: {
                        Text("不会强制删除有成员或子频道的频道。删除后无法撤销。")
                    }
                } else {
                    Section("频道") {
                        TextField("名称", text: $name)
                        if request.action == .create {
                            Toggle("永久频道", isOn: $permanent)
                            LabeledContent("上级频道", value: store.snapshot.channels.first { $0.id == request.parent }?.name ?? "服务器根目录")
                        }
                        if request.action == .edit { Toggle("修改频道描述", isOn: $editDescription) }
                        if request.action == .create || editDescription {
                            TextField("描述", text: $description, axis: .vertical).lineLimit(3...8)
                        }
                    }
                }
                if busy { ProgressView() }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(busy) }
                if request.action != .delete {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存") { Task { await save() } }
                            .disabled(busy || !valid || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || name.count > 40)
                    }
                }
            }
        }
        .interactiveDismissDisabled(busy)
        .task {
            name = request.channel?.name ?? ""
            if request.action == .edit, let channel = request.channel, valid {
                if let value = try? await store.channelDescription(channel), !editDescription { description = value }
            }
        }
    }
    private func save() async {
        guard valid, !busy else { return }
        busy = true; error = nil
        defer { busy = false }
        var fields: [String: Any] = [
            "op":"channel_manage", "action":request.action.rawValue,
            "channel_id":request.channel?.id ?? 0, "parent_id":request.parent,
            "name":name, "permanent":permanent, "epoch":request.epoch
        ]
        if request.action == .create || editDescription { fields["description"] = description }
        do {
            _ = try await CoreBridge.call(fields)
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}
