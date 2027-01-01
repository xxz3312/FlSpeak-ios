import SwiftUI
import UniformTypeIdentifiers

struct IdentityExportView: View {
    @Environment(\.dismiss) private var dismiss
    let identity: IdentityProfile
    @State private var busy = false
    @State private var exported: URL?
    @State private var folder: URL?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("身份", value: identity.nickname)
                    LabeledContent("安全等级", value: String(identity.securityLevel))
                } footer: {
                    Text("导出的 INI 文件可用于在其他设备恢复此身份及服务器权限。任何获得该文件的人都可能使用你的身份，请勿公开分享。")
                }
                Section {
                    if busy { ProgressView() }
                    else if let exported {
                        ShareLink(item: exported) { Label("保存或分享身份文件", systemImage: "square.and.arrow.up") }
                    } else {
                        Button("生成身份文件", systemImage: "doc.badge.plus") {
                            Task { await prepare() }
                        }
                    }
                    if let error { Text(error).foregroundStyle(.red) }
                }
            }
            .navigationTitle("导出身份")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() }.disabled(busy) } }
        }
        .interactiveDismissDisabled(busy)
        .onDisappear { if let folder { try? FileManager.default.removeItem(at: folder) } }
    }

    private func prepare() async {
        guard !busy else { return }
        busy = true; error = nil
        defer { busy = false }
        do {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete])
            folder = dir
            let destination = dir.appendingPathComponent("FlSpeak-Identity.ini")
            _ = try await CoreBridge.call(["op":"identity_export","id":identity.id,"path":destination.path])
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: destination.path)
            exported = destination
        } catch {
            if let folder { try? FileManager.default.removeItem(at: folder) }
            self.error = error.localizedDescription
        }
    }
}
