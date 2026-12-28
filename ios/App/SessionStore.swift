import SwiftUI
import AVFAudio
import UIKit

@MainActor
final class SessionStore: ObservableObject {
    @Published private(set) var snapshot = Snapshot()
    @Published private(set) var ready = false
    @Published private(set) var busy = false
    @Published var error: String?
    @Published var tab: Tab = .servers
    @Published var chatScope: ChatScope = .channel
    @Published var nickname = UserDefaults.standard.string(forKey: "nickname") ?? "FlSpeakUser"
    @Published var permission = false
    @Published var routeName = ""
    @Published var isForeground = true
    private var initializing = false
    private var revision = 0
    private var pttTask: Task<Void, Never>?

    enum Tab: Hashable { case servers, channels, chat, settings }

    func start() async {
        guard !ready, !initializing else { return }
        initializing = true
        defer { initializing = false }
        do {
            let fm = FileManager.default
            let directory = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                .appendingPathComponent("FlSpeak", isDirectory: true)
            let cache = try fm.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                .appendingPathComponent("FlSpeak", isDirectory: true)
            try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: nil)
            _ = try await CoreBridge.call(["op": "init", "path": directory.appendingPathComponent("preferences.json").path, "cache": cache.path])
            permission = AVAudioApplication.shared.recordPermission == .granted
            _ = try await CoreBridge.call(["op": "permission", "enabled": permission])
            ready = true
            if UserDefaults.standard.object(forKey: "autoReconnect") != nil {
                _ = try await CoreBridge.call(["op": "reconnect", "enabled": UserDefaults.standard.bool(forKey: "autoReconnect")])
            }
            await refresh()
        } catch { self.error = error.localizedDescription }
    }

    func refresh() async {
        guard ready else { return }
        let version = revision
        do {
            let next = try await CoreBridge.snapshot()
            guard version == revision, !Task.isCancelled else { return }
            if snapshot != next {
                if snapshot.active && !next.active {
                    deactivateAudio()
                    chatScope = .channel
                }
                snapshot = next
            }
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    func poll() async {
        await start()
        while !Task.isCancelled && isForeground {
            await refresh()
            do { try await Task.sleep(for: .milliseconds(snapshot.active ? 350 : 1500)) }
            catch { return }
        }
    }

    @discardableResult
    func perform(_ command: [String: Any], exclusive: Bool = true) async -> Bool {
        guard ready, !exclusive || !busy else { return false }
        if exclusive { busy = true }
        revision += 1
        defer { if exclusive { busy = false } }
        do {
            _ = try await CoreBridge.call(command)
            revision += 1
            await refresh()
            return true
        } catch {
            self.error = error.localizedDescription
            revision += 1
            await refresh()
            return false
        }
    }

    func connect(_ server: ServerProfile, password: String? = nil) async {
        guard ready, !busy else { return }
        let name = nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { error = "请输入昵称"; return }
        UserDefaults.standard.set(name, forKey: "nickname")
        do {
            try activateAudio()
        } catch { self.error = error.localizedDescription; return }
        permission = AVAudioApplication.shared.recordPermission == .granted
        if AVAudioApplication.shared.recordPermission == .undetermined {
            permission = await AVAudioApplication.requestRecordPermission()
        }
        guard await perform(["op": "permission", "enabled": permission]) else { deactivateAudio(); return }
        tab = .channels
        var command: [String: Any] = ["op": "connect", "id": server.id, "nickname": name]
        if let password { command["password"] = password }
        if !(await perform(command)), !snapshot.active { deactivateAudio() }
    }

    func disconnect() async {
        setPtt(false)
        if await perform(["op": "disconnect"], exclusive: false) {
            deactivateAudio()
            tab = .servers
        }
    }

    func move(_ channel: VoiceChannel, password: String? = nil) async {
        var command: [String: Any] = ["op":"move", "client_id":snapshot.clientId, "channel_id":channel.id]
        if let password { command["password"] = password }
        await perform(command)
    }

    func send(_ body: String) async -> Bool {
        guard snapshot.connected, !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        var mode: Int32 = 2
        var target: UInt64 = snapshot.channelId
        switch chatScope {
        case .channel: break
        case .server: mode = 3; target = 0
        case .direct(let uid):
            guard let member = snapshot.clients.first(where: { $0.uid == uid }), member.id > 0 else {
                error = "对方当前不在线"; return false
            }
            mode = 1; target = UInt64(member.id)
        }
        return await perform(["op":"text", "target_mode":mode, "target_id":target, "message":body])
    }

    var visibleMessages: [ChatMessage] {
        snapshot.messages.filter { message in
            switch chatScope {
            case .channel: return message.targetMode == 2 && (message.targetId == snapshot.channelId || message.targetId == 0)
            case .server: return message.targetMode == 3
            case .direct(let uid): return message.targetMode == 1 && message.peerUid == uid
            }
        }
    }

    func setPtt(_ pressed: Bool) {
        guard ready else { return }
        let previous = pttTask
        pttTask = Task {
            await previous?.value
            await perform(["op":"ptt_active", "enabled":pressed], exclusive: false)
        }
    }

    func updateScene(_ phase: ScenePhase) {
        isForeground = phase == .active
        if !isForeground { setPtt(false) }
        guard ready else { return }
        Task {
            await perform(["op":"power", "background":phase != .active], exclusive: false)
            if phase == .active { await refresh() }
        }
    }

    func requestMic() async {
        permission = await AVAudioApplication.requestRecordPermission()
        await perform(["op":"permission", "enabled":permission], exclusive: false)
    }

    private func activateAudio() throws {
        let audio = AVAudioSession.sharedInstance()
        try audio.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetoothHFP])
        try audio.setActive(true)
        updateRoute()
    }
    private func deactivateAudio() {
        do { try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
        catch { self.error = error.localizedDescription }
        updateRoute()
    }
    func updateRoute() { routeName = AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portName).joined(separator: "、") }

    func interruption(_ notification: Notification) {
        guard let info = notification.userInfo,
              let raw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        if type == .began {
            setPtt(false)
            Task { await perform(["op":"permission", "enabled":false], exclusive: false) }
        } else if snapshot.active {
            do {
                try activateAudio()
                permission = AVAudioApplication.shared.recordPermission == .granted
                Task { await perform(["op":"permission", "enabled":permission], exclusive: false) }
            } catch { self.error = error.localizedDescription }
        }
    }
}
