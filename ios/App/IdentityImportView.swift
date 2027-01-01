import SwiftUI
import UniformTypeIdentifiers

struct IdentityImportView: View {
    @EnvironmentObject private var store: SessionStore
    @Environment(\.dismiss) private var dismiss
    @State private var importer = false
    @State private var preview: Preview?
    @State private var local: URL?
    @State private var nickname = ""
    @State private var activate = false
    @State private var busy = false
    @State private var failure: String?

    private struct Preview: Decodable {
        let nickname: String?
        let securityLevel: Int
        let duplicateId: String?
    }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button("选择身份 INI 文件", systemImage: "doc") { importer = true }.disabled(busy)
                    if let preview {
                        LabeledContent("安全等级", value: String(preview.securityLevel))
                        if preview.duplicateId != nil {
                            Label("该身份已存在", systemImage: "exclamationmark.circle").foregroundStyle(.orange)
                        } else {
                            TextField("身份昵称", text: $nickname)
                            Toggle("设为当前身份", isOn: $activate)
                        }
                    }
                } footer: {
                    Text("请选择 TeamSpeak 3 导出的身份文件。文件包含敏感身份信息，请妥善保管。")
                }
                if busy { ProgressView() }
                if let failure { Text(failure).foregroundStyle(.red) }
            }
            .navigationTitle("导入身份")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(busy) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("导入") { Task { await commit() } }
                        .disabled(busy || local == nil || preview == nil || preview?.duplicateId != nil || store.snapshot.active || store.snapshot.identitiesLocked)
                }
            }
        }
        .interactiveDismissDisabled(busy)
        .fileImporter(isPresented: $importer, allowedContentTypes: [.data]) { result in
            switch result {
            case .success(let url): Task { await inspect(url) }
            case .failure(let error): failure = error.localizedDescription
            }
        }
        .onDisappear { cleanup() }
    }
    private func cleanup() {
        if let local {
            try? FileManager.default.removeItem(at: local.deletingLastPathComponent())
        }
        local = nil
    }
    private func inspect(_ source: URL) async {
        guard !busy else { return }
        cleanup()
        preview = nil; failure = nil; busy = true
        defer { busy = false }
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        do {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent("identity.ini")
            local = url
            // Bound the temporary copy before passing it to the upstream parser.
            let size = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size > 0, size <= 1024 * 1024 else { throw BridgeError.rejected("身份文件大小无效") }
            try FileManager.default.copyItem(at: source, to: url)
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: url.path)
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            let p = try decoder.decode(Preview.self, from: await CoreBridge.call(["op":"identity_preview","path":url.path]))
            preview = p
            nickname = p.nickname ?? ""
        } catch {
            cleanup()
            failure = error.localizedDescription
        }
    }
    private func commit() async {
        guard let local, let preview, preview.duplicateId == nil, !busy,
              !store.snapshot.active, !store.snapshot.identitiesLocked else { return }
        busy = true; failure = nil
        defer { busy = false }
        var command: [String: Any] = ["op":"identity_import","path":local.path,"set_active":activate]
        let trimmed = nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { command["nickname"] = trimmed }
        if await store.perform(command) {
            cleanup()
            dismiss()
        }
    }
}
