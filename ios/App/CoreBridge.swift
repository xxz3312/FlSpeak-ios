import Foundation
import FlSpeakCore

enum BridgeError: LocalizedError {
    case invalidResponse, rejected(String)
    var errorDescription: String? {
        switch self {
        case .invalidResponse: return "无法读取会话状态"
        case .rejected(let reason): return reason
        }
    }
}

enum CoreBridge {
    // Only UTF-8 control messages cross FFI. Native audio never enters Swift.
    static func call(_ command: [String: Any]) async throws -> Data {
        let input = try JSONSerialization.data(withJSONObject: command)
        guard let request = String(data: input, encoding: .utf8) else { throw BridgeError.invalidResponse }
        return try await Task.detached(priority: .userInitiated) {
            try request.withCString { pointer in
                guard let response = fls_ios_call(pointer) else { throw BridgeError.invalidResponse }
                defer { fls_ios_free(response) }
                let bytes = Data(String(cString: response).utf8)
                guard let envelope = try JSONSerialization.jsonObject(with: bytes) as? [String: Any],
                      let ok = envelope["ok"] as? Bool else { throw BridgeError.invalidResponse }
                guard ok else { throw BridgeError.rejected(envelope["error"] as? String ?? "操作失败") }
                return try JSONSerialization.data(withJSONObject: envelope["data"] ?? NSNull(), options: [.fragmentsAllowed])
            }
        }.value
    }

    static func channelIcon(_ id: UInt32, server: String, epoch: UInt64) async throws -> Data {
        let bytes = try await call(["op": "channel_icon", "icon_id": id,
                                    "server_id": server, "connection_epoch": epoch])
        return Data(try JSONDecoder().decode([UInt8].self, from: bytes))
    }

    static func snapshot() async throws -> Snapshot {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(Snapshot.self, from: await call(["op": "snapshot"]))
    }
}

