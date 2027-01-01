import SwiftUI
import AVFAudio

@main
struct FlSpeakApp: App {
    @StateObject private var store = SessionStore()
    @AppStorage("appearance") private var appearance = "system"
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .preferredColorScheme(appearance == "light" ? .light : appearance == "dark" ? .dark : nil)
                .tint(Color(red: 0.39, green: 0.36, blue: 0.89))
                .task(id: store.isForeground) { if store.isForeground { await store.poll() } }
                .onChange(of: phase, initial: true) { _, next in store.updateScene(next) }
                .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)) { _ in store.updateRoute() }
                .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { store.interruption($0) }
                .alert("FlSpeak", isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) {
                    Button("好", role: .cancel) { store.error = nil }
                } message: { Text(store.error ?? "") }
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var store: SessionStore
    var body: some View {
        TabView(selection: $store.tab) {
            Tab("服务器", systemImage: "server.rack", value: SessionStore.Tab.servers) { ServerListView() }
            Tab("频道", systemImage: "waveform", value: SessionStore.Tab.channels) { ChannelsView() }
            Tab("聊天", systemImage: "bubble.left.and.bubble.right", value: SessionStore.Tab.chat) { ChatView() }
            Tab("设置", systemImage: "gearshape", value: SessionStore.Tab.settings) { SettingsView() }
        }
        .tabViewStyle(.sidebarAdaptable)
        .onChange(of: store.tab) { old, next in
            if old == .settings && next != .settings { Task { await store.setMicTest(false) } }
        }
        .overlay {
            if !store.ready {
                ZStack {
                    Rectangle().fill(.regularMaterial).ignoresSafeArea()
                    VStack(spacing: 14) {
                        Image(systemName: "waveform.circle.fill").font(.system(size: 64)).foregroundStyle(.tint)
                        Text("FlSpeak").font(.title.bold())
                        if store.error == nil { ProgressView() }
                        Button("重新载入") { Task { await store.start() } }.buttonStyle(.bordered)
                    }
                }
            }
        }
    }
}
