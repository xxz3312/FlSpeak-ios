import Foundation

struct ServerProfile: Decodable, Identifiable, Equatable {
    let id: String
    let label: String
    let host: String
    let port: UInt16
    let explicitPort: Bool
    let hasPassword: Bool
    let defaultChannel: String?
    let hasChannelPassword: Bool
    let identityId: String?
    var address: String {
        guard explicitPort else { return host }
        return host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)"
    }
}

struct VoiceChannel: Decodable, Identifiable, Equatable {
    let id: UInt64
    let parentId: UInt64
    let name: String
    let order: UInt64?
    let passwordProtected: Bool
    let iconId: UInt32?
    let maxClients: UInt16?
    let maxClientsLimited: Bool?
}
struct Member: Decodable, Identifiable, Equatable {
    let id: Int32
    let nickname: String
    let uid: String
    let channelId: UInt64
    let inputMuted: Bool
    let outputMuted: Bool
    let away: Bool
    let awayMessage: String?
    let country: String?
    let isRecording: Bool
    let isPrioritySpeaker: Bool
    let isStreaming: Bool
    let clientType: String
    let appName: String?
    let appVersion: String?
    let talkPower: Int32
    let serverGroups: [UInt64]
    let channelGroupId: UInt64?
}
struct IdentityProfile: Decodable, Identifiable, Equatable {
    let id: String
    let nickname: String
    let securityLevel: Int
    let corrupted: Bool
}
struct MemberAudioSetting: Decodable, Equatable {
    let uid: String
    let volumeOffsetPercent: Int
    let muted: Bool
}
struct NetworkInfo: Decodable, Equatable {
    let ping: Double?
    let jitter: Double?
    let lossIn: Double?
    let lossOut: Double?
    let connectedSeconds: UInt64
}
struct ChatMessage: Decodable, Identifiable, Equatable {
    let id: String
    let from: String
    let fromId: Int32
    let message: String
    let targetMode: Int32
    let targetId: UInt64
    let peerUid: String
    let fromSelf: Bool
    let at: UInt64
}
struct ScreenStream: Decodable, Identifiable, Equatable {
    let id: String
    let clientId: Int32
    let name: String
    let hasAudio: Bool
}
struct MicTestReading: Decodable, Equatable {
    var testing = false
    var inputReady = false
    var outputReady = false
    var message: String?
    var level = 0.0
}

struct Snapshot: Decodable, Equatable {
    var state = "disconnected"
    var clientId: Int32 = 0
    var channelId: UInt64 = 0
    var activeServerId: String?
    var connectionEpoch: UInt64 = 0
    var servers: [ServerProfile] = []
    var channels: [VoiceChannel] = []
    var clients: [Member] = []
    var messages: [ChatMessage] = []
    var speaking: [Int32] = []
    var muted = false
    var deafened = false
    var away = false
    var pttMode = false
    var pttActive = false
    var inputReady = false
    var outputReady = false
    var noise = true
    var gain = 0
    var ping: Double?
    var secretsLocked = false
    var network: NetworkInfo?
    var identities: [IdentityProfile] = []
    var activeIdentityId = ""
    var identitiesLocked = false
    var memberAudio: [MemberAudioSetting] = []
    var testingMic = false
    var screenShareSupported = false
    var streams: [ScreenStream] = []
    var watchingStreamId: String?

    var connected: Bool { state == "connected" }
    var active: Bool { state != "disconnected" }
    var activeServer: ServerProfile? { servers.first { $0.id == activeServerId } }
    var currentChannel: VoiceChannel? { channels.first { $0.id == channelId } }
    var stateLabel: String {
        switch state {
        case "connected": return "已连接"
        case "connecting": return "正在连接"
        case "reconnecting": return "正在重连"
        default: return "未连接"
        }
    }
    struct ChannelRow: Identifiable {
        let channel: VoiceChannel
        let depth: Int
        var id: UInt64 { channel.id }
    }
    var orderedChannels: [ChannelRow] {
        var visited = Set<UInt64>()
        var output: [ChannelRow] = []
        let byParent = Dictionary(grouping: channels, by: \.parentId)
        func visit(_ channel: VoiceChannel, depth: Int) {
            guard visited.insert(channel.id).inserted else { return }
            output.append(.init(channel: channel, depth: min(depth, 5)))
            for child in sorted(byParent[channel.id] ?? []) { visit(child, depth: depth + 1) }
        }
        func sorted(_ items: [VoiceChannel]) -> [VoiceChannel] {
            // TeamSpeak channel order is a previous-sibling ID, not a numeric rank.
            let byPrevious = Dictionary(grouping: items, by: { $0.order ?? UInt64.max })
            var result: [VoiceChannel] = []
            var seen = Set<UInt64>()
            func follow(_ predecessor: UInt64) {
                for item in (byPrevious[predecessor] ?? []).sorted(by: { $0.id < $1.id }) {
                    guard seen.insert(item.id).inserted else { continue }
                    result.append(item)
                    follow(item.id)
                }
            }
            follow(0)
            for item in items.sorted(by: { $0.id < $1.id }) where seen.insert(item.id).inserted {
                result.append(item)
                follow(item.id)
            }
            return result
        }
        for root in sorted(byParent[0] ?? []) { visit(root, depth: 0) }
        for orphan in channels where !visited.contains(orphan.id) { visit(orphan, depth: 0) }
        return output
    }
}

enum ChatScope: Hashable {
    case channel, server, direct(String)
}

