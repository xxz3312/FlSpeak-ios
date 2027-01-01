import SwiftUI
import UIKit

struct RichMessageView: View {
    let message: ChatMessage

    private struct Attachment: Decodable {
        let msgType: String
        let fileName: String?
        let fileSize: UInt64?
    }

    private var attachment: Attachment? {
        guard message.message.hasPrefix("{"), let data = message.message.data(using: .utf8) else { return nil }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let info = try? decoder.decode(Attachment.self, from: data), info.msgType == "ts.file.myts" else { return nil }
        return info
    }

    var body: some View {
        if let attachment {
            HStack {
                Image(systemName: "doc")
                VStack(alignment: .leading) {
                    Text(attachment.fileName ?? "附件").fontWeight(.medium)
                    if let size = attachment.fileSize {
                        Text(ByteCountFormatter.string(fromByteCount: Int64(clamping: size), countStyle: .file)).font(.caption)
                    }
                    Text("官方附件暂不支持下载").font(.caption)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                    switch block {
                    case .code(let value):
                        ScrollView(.horizontal) {
                            Text(value).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                        }.padding(6).background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                    case .heading(let level, let value):
                        Text(MessageBubble.formatted(value)).font(level == 1 ? .title3.bold() : .headline)
                    case .quote(let value):
                        HStack(alignment: .top, spacing: 8) {
                            Rectangle().fill(.primary.opacity(0.45)).frame(width: 3)
                            Text(MessageBubble.formatted(value))
                        }.fixedSize(horizontal: false, vertical: true)
                    case .spoiler(let value):
                        DisclosureGroup("剧透") { Text(MessageBubble.formatted(value)) }
                    case .image(let url):
                        ChatImageCard(url: url, message: message)
                    case .text(let value):
                        Text(MessageBubble.formatted(value))
                    }
                }
            }
        }
    }

    private enum Block {
        case code(String), heading(Int, String), quote(String), spoiler(String), image(String), text(String)
    }
    private var blocks: [Block] {
        var output: [Block] = []
        var code: [String]? = nil
        for line in message.message.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if let content = code { output.append(.code(content.joined(separator: "\n"))); code = nil }
                else { code = [] }
                continue
            }
            if code != nil { code?.append(line); continue }
            if let url = Self.imageURL(trimmed) { output.append(.image(url)); continue }
            if trimmed.hasPrefix("> ") { output.append(.quote(String(trimmed.dropFirst(2)))); continue }
            let count = trimmed.prefix { $0 == "#" }.count
            if (1...6).contains(count), trimmed.dropFirst(count).hasPrefix(" ") {
                output.append(.heading(count, String(trimmed.dropFirst(count + 1)))); continue
            }
            if trimmed.hasPrefix("||"), trimmed.hasSuffix("||"), trimmed.count > 4 {
                output.append(.spoiler(String(trimmed.dropFirst(2).dropLast(2)))); continue
            }
            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                output.append(.text("• " + String(trimmed.dropFirst(2)))); continue
            }
            output.append(.text(line))
        }
        if let code { output.append(.code(code.joined(separator: "\n"))) }
        return output
    }

    private static func imageURL(_ value: String) -> String? {
        guard value.hasPrefix("!["), let delimiter = value.range(of: "]("), value.hasSuffix(")") else { return nil }
        var url = String(value[delimiter.upperBound..<value.index(before: value.endIndex)])
        if url.hasPrefix("<"), url.hasSuffix(">") { url = String(url.dropFirst().dropLast()) }
        guard let parts = URLComponents(string: url), let scheme = parts.scheme?.lowercased(),
              ["tsfile", "http", "https"].contains(scheme), parts.user == nil, parts.password == nil, parts.host != nil else { return nil }
        return url
    }
}

private struct ChatImageCard: View {
    @EnvironmentObject private var store: SessionStore
    let url: String
    let message: ChatMessage
    @State private var image: UIImage?
    @State private var loading = false
    @State private var error: String?
    @State private var confirm = false
    @State private var full = false

    private var isChannel: Bool { URLComponents(string: url)?.scheme?.lowercased() == "tsfile" }

    var body: some View {
        VStack(alignment: .leading) {
            if let image {
                Button { full = true } label: {
                    Image(uiImage: image).resizable().scaledToFit().frame(maxWidth: 240, maxHeight: 220)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }.buttonStyle(.plain).accessibilityLabel("查看图片")
            } else if loading {
                ProgressView()
            } else {
                Button(error == nil ? "加载图片" : "重试加载图片", systemImage: "photo") {
                    if isChannel { Task { await load() } } else { confirm = true }
                }
                if let error { Text(error).font(.caption) }
            }
        }
        .alert("加载外部图片？", isPresented: $confirm) {
            Button("取消", role: .cancel) {}
            Button("加载") { Task { await load() } }
        } message: { Text(url) }
        .sheet(isPresented: $full) {
            if let image { ZoomImageView(image: image) }
        }
    }

    private func load() async {
        guard !loading else { return }
        loading = true; error = nil
        defer { loading = false }
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        do {
            let epoch = store.snapshot.connectionEpoch
            if isChannel {
                guard let parts = URLComponents(string: url), let host = parts.host, let cid = UInt64(host),
                      message.targetMode == 2, message.targetId == cid, store.snapshot.connected,
                      store.snapshot.channelId == cid, parts.query == nil, parts.fragment == nil, parts.port == nil
                else { throw BridgeError.rejected("图片不属于当前频道") }
                _ = try await CoreBridge.call(["op":"chat_image_fetch","channel_id":cid,"epoch":epoch,"path":parts.percentEncodedPath,"destination":path.path])
            } else {
                _ = try await CoreBridge.call(["op":"external_image_fetch","url":url,"destination":path.path])
            }
            guard epoch == store.snapshot.connectionEpoch else { return }
            guard let result = UIImage(data: try Data(contentsOf: path)) else { throw BridgeError.rejected("无法显示图片") }
            image = result
        } catch { self.error = error.localizedDescription }
    }
}

private struct ZoomImageView: View {
    @Environment(\.dismiss) private var dismiss
    let image: UIImage
    @State private var scale = 1.0
    @GestureState private var magnification = 1.0
    var body: some View {
        NavigationStack {
            GeometryReader { proxy in
                ScrollView([.horizontal, .vertical]) {
                    Image(uiImage: image).resizable().scaledToFit()
                        .frame(width: proxy.size.width * scale * magnification, height: proxy.size.height * scale * magnification)
                        .gesture(MagnifyGesture().updating($magnification) { value, state, _ in state = value.magnification }
                            .onEnded { value in scale = min(5, max(1, scale * value.magnification)) })
                }
            }
            .background(Color.black)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
    }
}
