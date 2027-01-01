import SwiftUI
import AVFAudio
import UIKit
import ImageIO

@MainActor
final class SessionStore: ObservableObject {
    #if FLS_NATIVE_WEBRTC
    let publisher = ScreenPublisher()
    #endif
    @Published private(set) var snapshot = Snapshot()
    @Published private(set) var channelIcons: [UInt32: UIImage] = [:]
    @Published private(set) var ready = false
    @Published private(set) var busy = false
    @Published var error: String?
    @Published var tab: Tab = .servers
    @Published var chatScope: ChatScope = .channel
    @Published var nickname = UserDefaults.standard.string(forKey: "nickname") ?? "FlSpeakUser"
    @Published var permission = false
    @Published var routeName = ""
    @Published var isForeground = true
    @Published private(set) var micTestChanging = false
    @Published private(set) var micTestReading = MicTestReading()
    @Published private(set) var micTestError: String?
    @Published private(set) var micTestRunning = false
    private var micTestWanted = false
    private var micTestGeneration = 0
    private var initializing = false
    private var revision = 0
    private var pttTask: Task<Void, Never>?
    private var channelIconLoads = Set<UInt32>()
    private var channelIconRetryAfter: [UInt32: Date] = [:]
    private var iconScopeGeneration = 0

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
            if snapshot.activeServerId != next.activeServerId
                || snapshot.connectionEpoch != next.connectionEpoch
                || (snapshot.connected && !next.connected) {
                iconScopeGeneration += 1
                channelIcons.removeAll()
                channelIconLoads.removeAll()
                channelIconRetryAfter.removeAll()
            }
            #if FLS_NATIVE_WEBRTC
            publisher.validate(epoch: next.connectionEpoch, channel: next.channelId, connected: next.connected)
            #endif
            if snapshot != next {
                if snapshot.active && !next.active {
                    deactivateAudio()
                    chatScope = .channel
                }
                snapshot = next
                if !micTestChanging { micTestRunning = next.testingMic }
            }
            loadChannelIcons()
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    // File-transfer caching/retries are owned by the existing Rust session. Limit
    // concurrent requests and never send icon data with the 350 ms snapshot.
    private func loadChannelIcons() {
        guard snapshot.connected, let server = snapshot.activeServerId else { return }
        let epoch = snapshot.connectionEpoch
        let generation = iconScopeGeneration
        let now = Date()
        var ids = [UInt32]()
        if let id = snapshot.currentChannel?.iconId, id != 0 { ids.append(id) }
        ids.append(contentsOf: snapshot.channels.compactMap(\.iconId).filter { $0 != 0 })
        for id in ids {
            guard channelIconLoads.count < 3 else { break }
            guard channelIcons[id] == nil, !channelIconLoads.contains(id),
                  channelIconRetryAfter[id].map({ $0 <= now }) ?? true else { continue }
            channelIconLoads.insert(id)
            Task { [weak self] in
                let bytes = try? await CoreBridge.channelIcon(id, server: server, epoch: epoch)
                guard let self, self.iconScopeGeneration == generation else { return }
                self.channelIconLoads.remove(id)
                if let bytes, let source = CGImageSourceCreateWithData(bytes as CFData, nil),
                   let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 128
                   ] as CFDictionary) {
                    self.channelIcons[id] = UIImage(cgImage: thumb)
                    self.channelIconRetryAfter.removeValue(forKey: id)
                } else {
                    self.channelIconRetryAfter[id] = Date().addingTimeInterval(60)
                }
            }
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

    func connect(_ server: ServerProfile, password: String? = nil, channelPassword: String? = nil, skipDefaultChannel: Bool = false) async {
        guard ready, !busy, !micTestChanging else { return }
        if micTestRunning || snapshot.testingMic { await setMicTest(false) }
        guard !micTestRunning, !snapshot.testingMic else { return }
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
        if let channelPassword { command["channel_password"] = channelPassword }
        command["skip_default_channel"] = skipDefaultChannel
        if !(await perform(command)), !snapshot.active { deactivateAudio() }
    }

    func disconnect() async {
        #if FLS_NATIVE_WEBRTC
        publisher.stop()
        #endif
        setPtt(false)
        await setMicTest(false)
        if await perform(["op": "disconnect"], exclusive: false) {
            deactivateAudio()
            tab = .servers
        }
    }

    func move(_ channel: VoiceChannel, password: String? = nil) async {
        #if FLS_NATIVE_WEBRTC
        if channel.id != snapshot.channelId { publisher.stop() }
        #endif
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

    func channelDescription(_ channel: VoiceChannel) async throws -> String {
        let epoch = snapshot.connectionEpoch
        let data = try await CoreBridge.call(["op":"channel_description", "channel_id":channel.id])
        guard snapshot.connected, snapshot.connectionEpoch == epoch else { throw BridgeError.rejected("连接已变化") }
        return try JSONDecoder().decode(String.self, from: data)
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
            if phase == .background { await setMicTest(false) }
            #if FLS_NATIVE_WEBRTC
            let background = phase != .active && !publisher.active && !publisher.preparing
            #else
            let background = phase != .active
            #endif
            await perform(["op":"power", "background":background], exclusive: false)
            if phase == .active { await refresh() }
        }
    }

    private func readMicTest() async throws -> MicTestReading {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(MicTestReading.self, from: await CoreBridge.call(["op":"mic_test_status"]))
    }

    func pollMicTest() async {
        let generation = micTestGeneration
        while micTestRunning && !Task.isCancelled && isForeground {
            do {
                let reading = try await readMicTest()
                guard generation == micTestGeneration, !Task.isCancelled else { return }
                if micTestChanging {
                    try await Task.sleep(for: .milliseconds(120))
                    continue
                }
                micTestReading = reading
                micTestRunning = reading.testing
                if !reading.testing { return }
                try await Task.sleep(for: .milliseconds(120))
            } catch {
                if !Task.isCancelled && generation == micTestGeneration {
                    micTestError = error.localizedDescription
                }
                return
            }
        }
    }

    func setMicTest(_ enabled: Bool) async {
        // A stop request during permission/engine startup is honored before returning.
        micTestWanted = enabled
        guard ready else { micTestError = "语音引擎尚未就绪，请稍后重试"; return }
        guard !micTestChanging else { return }
        if enabled && snapshot.active && !snapshot.connected {
            micTestError = "正在连接服务器，请在连接完成或取消后测试"
            return
        }
        if !enabled && !micTestRunning && !snapshot.testingMic { return }
        micTestChanging = true
        micTestGeneration += 1
        micTestError = nil
        defer {
            micTestChanging = false
            if enabled && !micTestWanted && micTestRunning {
                Task { await setMicTest(false) }
            }
        }
        var activatedOffline = false
        do {
            if enabled {
                permission = AVAudioApplication.shared.recordPermission == .granted
                if AVAudioApplication.shared.recordPermission == .undetermined {
                    permission = await AVAudioApplication.requestRecordPermission()
                }
                guard micTestWanted else { return }
                guard permission else {
                    micTestError = "麦克风权限未授权，请在系统设置中允许 FlSpeak 使用麦克风。"
                    return
                }
                if !snapshot.active {
                    try activateAudio()
                    activatedOffline = true
                }
                // The permission dialog can temporarily move the scene out of active.
                _ = try await CoreBridge.call(["op":"power", "background":false])
                _ = try await CoreBridge.call(["op":"permission", "enabled":true])
                guard micTestWanted else {
                    if activatedOffline { deactivateAudio() }
                    return
                }
            }
            revision += 1
            _ = try await CoreBridge.call(["op":"mic_test", "enabled":enabled])
            if enabled && !micTestWanted {
                _ = try await CoreBridge.call(["op":"mic_test", "enabled":false])
            }
            let reading = try await readMicTest()
            micTestReading = reading
            micTestRunning = reading.testing
            if enabled && micTestWanted && !reading.testing {
                micTestError = "音频引擎未进入测试状态，请重试。"
            }
            if !micTestRunning && !snapshot.active { deactivateAudio() }
            revision += 1
            await refresh()
        } catch {
            micTestError = error.localizedDescription
            // A failed start must not leave the local loopback or audio session running.
            if enabled {
                _ = try? await CoreBridge.call(["op":"mic_test", "enabled":false])
            }
            if let reading = try? await readMicTest() {
                micTestReading = reading
                micTestRunning = reading.testing
            }
            if !micTestRunning && !snapshot.active { deactivateAudio() }
            revision += 1
            await refresh()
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
            Task {
                await setMicTest(false)
                await perform(["op":"permission", "enabled":false], exclusive: false)
            }
        } else if snapshot.active {
            do {
                try activateAudio()
                permission = AVAudioApplication.shared.recordPermission == .granted
                Task { await perform(["op":"permission", "enabled":permission], exclusive: false) }
            } catch { self.error = error.localizedDescription }
        }
    }
}

