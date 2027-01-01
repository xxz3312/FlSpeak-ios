import SwiftUI
import UniformTypeIdentifiers

struct ChannelFilesView: View {
    @EnvironmentObject private var store: SessionStore
    @Environment(\.dismiss) private var dismiss
    let channel: VoiceChannel
    let epoch: UInt64
    @State private var path = "/"
    @State private var password = ""
    @State private var files: [ChannelFile] = []
    @State private var access: FileAccess?
    @State private var busy = false
    @State private var failure: String?
    @State private var importer = false
    @State private var editing: ChannelFile?
    @State private var namePrompt = false
    @State private var name = ""
    @State private var deleting: ChannelFile?
    @State private var transferId: UInt64?
    @State private var cancelled = false
    @State private var progress: Double?
    @State private var transferred: UInt64 = 0
    @State private var savedURL: URL?

    private struct ChannelFile: Decodable, Identifiable {
        let name: String
        let path: String
        let directory: Bool
        let size: UInt64
        var id: String { path }
    }
    private struct FileAccess: Decodable {
        let browse: Bool
        let upload: Bool
        let download: Bool
        let mkdir: Bool
        let rename: Bool
        let delete: Bool
    }
    private struct TransferStatus: Decodable {
        let state: String
        let transferred: UInt64?
        let total: UInt64?
        let error: String?
    }
    private var online: Bool {
        store.snapshot.connected && store.snapshot.connectionEpoch == epoch &&
        store.snapshot.channels.contains { $0.id == channel.id }
    }
    var body: some View {
        NavigationStack {
            List {
                if channel.passwordProtected {
                    Section {
                        SecureField("频道密码", text: $password)
                        Button("刷新文件") { Task { await reload() } }.disabled(busy || !online)
                    }
                }
                Section {
                    if path != "/" {
                        Button("上一级", systemImage: "arrow.up") {
                            path = parent(path)
                            Task { await reload() }
                        }.disabled(busy || !online)
                    }
                    if files.isEmpty && !busy {
                        ContentUnavailableView("暂无文件", systemImage: "folder")
                    }
                    ForEach(files) { file in
                        Button {
                            if file.directory {
                                path = file.path
                                Task { await reload() }
                            } else {
                                Task { await download(file) }
                            }
                        } label: {
                            HStack {
                                Image(systemName: file.directory ? "folder.fill" : "doc")
                                    .foregroundStyle(.tint)
                                VStack(alignment: .leading) {
                                    Text(file.name).foregroundStyle(.primary)
                                    if !file.directory {
                                        Text(ByteCountFormatter.string(fromByteCount: Int64(clamping: file.size), countStyle: .file))
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                Image(systemName: file.directory ? "chevron.right" : "arrow.down.circle")
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .disabled(busy || !online || (!file.directory && access?.download != true))
                        .contextMenu {
                            if access?.rename == true {
                                Button("重命名", systemImage: "pencil") {
                                    editing = file; name = file.name; namePrompt = true
                                }.disabled(busy || !online)
                            }
                            if access?.delete == true {
                                Button("删除", systemImage: "trash", role: .destructive) {
                                    deleting = file
                                }.disabled(busy || !online)
                            }
                        }
                    }
                } header: { Text(path).textCase(nil) }
                if busy {
                    Section {
                        if let progress { ProgressView(value: progress) }
                        else { ProgressView() }
                        if transferId != nil {
                            Text(ByteCountFormatter.string(fromByteCount: Int64(clamping: transferred), countStyle: .file))
                                .font(.caption).foregroundStyle(.secondary)
                            Button("取消传输", role: .destructive) { Task { await cancel() } }
                        }
                    }
                }
                if let savedURL {
                    Section("下载完成") {
                        ShareLink(item: savedURL) { Label(savedURL.lastPathComponent, systemImage: "square.and.arrow.up") }
                    }
                }
                if let failure {
                    Section { Text(failure).foregroundStyle(.red).textSelection(.enabled) }
                }
            }
            .navigationTitle("频道文件")
            .navigationBarTitleDisplayMode(.inline)
            .refreshable { await reload() }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }.disabled(busy)
                }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button("上传文件", systemImage: "square.and.arrow.up") { importer = true }
                            .disabled(access?.upload != true)
                        Button("新建文件夹", systemImage: "folder.badge.plus") {
                            editing = nil; name = ""; namePrompt = true
                        }.disabled(access?.mkdir != true)
                        Button("刷新", systemImage: "arrow.clockwise") { Task { await reload() } }
                    } label: { Label("文件操作", systemImage: "ellipsis.circle") }
                        .disabled(busy || !online)
                }
            }
        }
        .interactiveDismissDisabled(busy)
        .task { await reload() }
        .onChange(of: online) { _, value in
            if !value { Task { await cancel() }; failure = "连接已变更，请重新打开频道文件" }
        }
        .fileImporter(isPresented: $importer, allowedContentTypes: [.data]) { result in
            switch result {
            case .success(let url): Task { await upload(url) }
            case .failure(let error): failure = error.localizedDescription
            }
        }
        .alert(editing == nil ? "新建文件夹" : "重命名", isPresented: $namePrompt) {
            TextField("名称", text: $name)
            Button("取消", role: .cancel) {}
            Button("保存") { Task { await saveName() } }
        }
        .confirmationDialog("确认删除？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                if let file = deleting { Task { await remove(file) } }
                deleting = nil
            }
        } message: { Text("删除文件夹可能同时删除其中的文件，此操作无法撤销。") }
    }
    private func command(_ op: String, _ args: [String: Any] = [:]) async throws -> Data {
        guard online else { throw BridgeError.rejected("连接已变更") }
        var fields = args
        fields["op"] = op
        fields["channel_id"] = channel.id
        fields["epoch"] = epoch
        fields["password"] = password
        return try await CoreBridge.call(fields)
    }
    private func parent(_ path: String) -> String {
        let parts = path.split(separator: "/").dropLast()
        return "/" + parts.joined(separator: "/")
    }
    private func remoteName(_ name: String) throws -> String {
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value != ".", value != "..", !value.contains("/"), !value.contains("\\"), !value.contains("\0") else {
            throw BridgeError.rejected("文件名称无效")
        }
        return path == "/" ? "/" + value : path + "/" + value
    }
    private func refresh() async throws {
        access = try JSONDecoder().decode(FileAccess.self, from: await command("file_access"))
        guard access?.browse == true else { throw BridgeError.rejected("没有浏览频道文件的权限") }
        files = try JSONDecoder().decode([ChannelFile].self, from: await command("file_list", ["path":path]))
            .sorted { $0.directory != $1.directory ? $0.directory : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    private func reload() async {
        guard !busy, online else { return }
        busy = true; failure = nil; files = []
        defer { busy = false }
        do { try await refresh() }
        catch { failure = error.localizedDescription }
    }
    private func saveName() async {
        guard !busy, online else { return }
        busy = true; failure = nil
        defer { busy = false }
        do {
            let destination = try remoteName(name)
            if let editing {
                _ = try await command("file_rename", ["old_path":editing.path,"new_path":destination,"directory":editing.directory])
            } else { _ = try await command("file_mkdir", ["path":destination]) }
            try await refresh()
        } catch { failure = error.localizedDescription }
    }
    private func remove(_ file: ChannelFile) async {
        guard !busy, online else { return }
        busy = true; failure = nil
        defer { busy = false }
        do {
            _ = try await command("file_delete", ["path":file.path,"directory":file.directory])
            try await refresh()
        } catch { failure = error.localizedDescription }
    }
    private func cancel() async {
        cancelled = true
        if let id = transferId {
            do { _ = try await CoreBridge.call(["op":"file_cancel","id":id]) }
            catch { failure = error.localizedDescription }
        }
    }
    private func transfer(local: URL, remote: String, upload: Bool) async throws {
        guard !cancelled else { throw BridgeError.rejected("传输已取消") }
        let data = try await command("file_start", ["local_path":local.path,"remote_path":remote,"upload":upload])
        let id = try JSONDecoder().decode(UInt64.self, from: data)
        transferId = id
        defer { transferId = nil }
        if cancelled || !online { await cancel() }
        while true {
            let data = try await CoreBridge.call(["op":"file_poll","id":id])
            let state = try JSONDecoder().decode(TransferStatus.self, from: data)
            if let count = state.transferred { transferred = count }
            if let total = state.total, total > 0 { progress = min(1, Double(transferred) / Double(total)) }
            switch state.state {
            case "finished": return
            case "failed": throw BridgeError.rejected(state.error ?? "传输失败")
            case "cancelled": throw BridgeError.rejected("传输已取消")
            default:
                try await Task.sleep(for: .milliseconds(200))
            }
        }
    }
    private func temporaryFile(_ name: String) throws -> URL {
        // Never trust a server-supplied filename as a filesystem path.
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\\"), !name.contains("\0") else {
            throw BridgeError.rejected("文件名称无效")
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(name)
    }
    private func begin() {
        busy = true; cancelled = false; progress = nil; transferred = 0; failure = nil
    }
    private func download(_ file: ChannelFile) async {
        guard !busy, online, !file.directory else { return }
        begin()
        defer { busy = false }
        var local: URL?
        do {
            let url = try temporaryFile(file.name)
            local = url
            try await transfer(local: url, remote: file.path, upload: false)
            // iOS share sheet enables saving to Files or opening another app.
            if let old = savedURL { try? FileManager.default.removeItem(at: old.deletingLastPathComponent()) }
            savedURL = url
        } catch {
            if let local { try? FileManager.default.removeItem(at: local.deletingLastPathComponent()) }
            failure = error.localizedDescription
        }
    }
    private func upload(_ source: URL) async {
        guard !busy, online else { return }
        begin()
        defer { busy = false }
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        var local: URL?
        defer { if let local { try? FileManager.default.removeItem(at: local.deletingLastPathComponent()) } }
        do {
            let remote = try remoteName(source.lastPathComponent)
            let url = try temporaryFile(source.lastPathComponent)
            local = url
            try await Task.detached { try FileManager.default.copyItem(at: source, to: url) }.value
            try await transfer(local: url, remote: remote, upload: true)
            if online { try await refresh() }
        } catch { failure = error.localizedDescription }
    }
}
