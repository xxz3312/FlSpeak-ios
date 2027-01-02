//! Native iOS control boundary. PCM and protocol ownership remain in session.
use serde::Deserialize;
use serde_json::{Value, json};
use session::{ConnectAuthOptions, PowerMode, SessionHandle, SessionState, SettingsManager};
use std::{
    ffi::{CStr, CString, c_char},
    path::PathBuf,
    sync::{Mutex, OnceLock},
};
use tokio::runtime::{Builder, Runtime};

struct Core {
    runtime: Runtime,
    handle: SessionHandle,
    stream_watch: tokio::sync::Mutex<Option<StreamWatch>>,
    publisher: tokio::sync::Mutex<Option<PublisherWatch>>,
    transfers: tokio::sync::Mutex<
        std::collections::HashMap<u64, tokio::sync::broadcast::Receiver<session::SessionEvent>>,
    >,
}
struct PublisherWatch {
    token: String,
    epoch: u64,
    channel_id: u64,
    events: tokio::sync::broadcast::Receiver<session::SessionEvent>,
}
struct StreamWatch {
    id: String,
    token: String,
    epoch: u64,
    source: i32,
    events: tokio::sync::broadcast::Receiver<session::SessionEvent>,
}
static CORE: Mutex<Option<std::sync::Arc<Core>>> = Mutex::new(None);
static INIT: OnceLock<Mutex<()>> = OnceLock::new();

#[derive(Deserialize)]
#[serde(tag = "op", rename_all = "snake_case")]
enum Command {
    Init {
        path: String,
        cache: String,
    },
    Snapshot,
    ChannelIcon {
        icon_id: u32,
        server_id: String,
        connection_epoch: u64,
    },
    Add {
        label: String,
        address: String,
        password: Option<String>,
        default_channel: Option<String>,
        channel_password: Option<String>,
        identity_id: Option<String>,
    },
    Edit {
        id: String,
        label: String,
        address: String,
        password: Option<String>,
        default_channel: Option<String>,
        channel_password: Option<String>,
        identity_id: Option<String>,
    },
    Remove {
        id: String,
    },
    Connect {
        id: String,
        nickname: String,
        password: Option<String>,
        channel_password: Option<String>,
        #[serde(default)]
        skip_default_channel: bool,
    },
    Disconnect,
    IdentityCreate {
        nickname: String,
    },
    IdentityRename {
        id: String,
        nickname: String,
    },
    IdentityActivate {
        id: String,
    },
    IdentityDelete {
        id: String,
    },
    IdentityExport {
        id: String,
        path: String,
    },
    IdentityPreview {
        path: String,
    },
    IdentityImport {
        path: String,
        nickname: Option<String>,
        set_active: bool,
    },
    MemberAccess {
        epoch: u64,
    },
    MemberGroups {
        uid: String,
        client_id: i32,
        epoch: u64,
    },
    MemberGroupSet {
        uid: String,
        client_id: i32,
        group_id: u64,
        channel_id: u64,
        server_group: bool,
        enabled: bool,
        epoch: u64,
    },
    MemberKick {
        uid: String,
        client_id: i32,
        channel_id: u64,
        server: bool,
        reason: String,
        epoch: u64,
    },
    FileAccess {
        channel_id: u64,
        epoch: u64,
    },
    FileList {
        channel_id: u64,
        epoch: u64,
        path: String,
        password: String,
    },
    FileMkdir {
        channel_id: u64,
        epoch: u64,
        path: String,
        password: Option<String>,
    },
    FileRename {
        channel_id: u64,
        epoch: u64,
        old_path: String,
        new_path: String,
        directory: bool,
        password: Option<String>,
    },
    FileDelete {
        channel_id: u64,
        epoch: u64,
        path: String,
        directory: bool,
        password: Option<String>,
    },
    FileStart {
        channel_id: u64,
        epoch: u64,
        remote_path: String,
        local_path: String,
        password: Option<String>,
        upload: bool,
    },
    FilePoll {
        id: u64,
    },
    FileCancel {
        id: u64,
    },
    ChannelManage {
        action: String,
        channel_id: u64,
        parent_id: u64,
        name: String,
        description: Option<String>,
        permanent: bool,
        epoch: u64,
    },
    ChatImageSend {
        channel_id: u64,
        epoch: u64,
        path: String,
    },
    ChatImageFetch {
        channel_id: u64,
        epoch: u64,
        path: String,
        destination: String,
    },
    ExternalImageFetch {
        url: String,
        destination: String,
    },
    ChannelDescription {
        channel_id: u64,
    },
    PrivilegeKey {
        token: String,
    },
    MicTest {
        enabled: bool,
    },
    MicTestStatus,
    PublishStart {
        token: String,
        epoch: u64,
        channel_id: u64,
        name: String,
        bitrate: u32,
        viewer_limit: u32,
    },
    PublishPoll {
        token: String,
    },
    PublishRespond {
        token: String,
        viewer: i32,
        accept: bool,
        sdp: String,
    },
    PublishIce {
        token: String,
        viewer: i32,
        sdp: String,
        mid: Option<String>,
        m_line: Option<i32>,
    },
    PublishStop {
        token: String,
    },
    StreamJoin {
        stream_id: String,
        source_client_id: i32,
        epoch: u64,
        token: String,
    },
    StreamPoll {
        token: String,
    },
    StreamAnswer {
        token: String,
        sdp: String,
    },
    StreamIce {
        token: String,
        sdp: String,
        mid: Option<String>,
        m_line: Option<i32>,
    },
    StreamLeave {
        token: String,
    },
    Move {
        client_id: i32,
        channel_id: u64,
        password: Option<String>,
    },
    Text {
        target_mode: i32,
        target_id: u64,
        message: String,
    },
    Mute {
        enabled: bool,
    },
    Deafen {
        enabled: bool,
    },
    Away {
        enabled: bool,
    },
    PttMode {
        enabled: bool,
    },
    PttActive {
        enabled: bool,
    },
    Permission {
        enabled: bool,
    },
    Reconnect {
        enabled: bool,
    },
    Noise {
        enabled: bool,
    },
    Gain {
        db: i32,
    },
    Power {
        background: bool,
    },
    Poke {
        client_id: i32,
        message: String,
    },
    MemberAudio {
        uid: String,
        volume: i32,
        muted: bool,
    },
}

fn initialize(path: String, cache: String) -> Result<Value, String> {
    let _guard = INIT
        .get_or_init(|| Mutex::new(()))
        .lock()
        .map_err(|_| "Initialization locked")?;
    if CORE.lock().map_err(|_| "Session locked")?.is_some() {
        return Ok(json!(null));
    }
    let path = PathBuf::from(path);
    let parent = path.parent().ok_or("Invalid data directory")?;
    std::fs::create_dir_all(parent).map_err(|e| e.to_string())?;
    let cache = PathBuf::from(cache);
    std::fs::create_dir_all(&cache).map_err(|e| e.to_string())?;
    SettingsManager::ensure_initialized(path.clone())?;
    session::configure_media_cache_dir(parent.to_path_buf(), cache);
    session::logging::init(&parent.join("Logs")).map_err(|e| e.to_string())?;
    let runtime = Builder::new_multi_thread()
        .enable_all()
        .worker_threads(2)
        .build()
        .map_err(|e| e.to_string())?;
    let handle = SessionHandle::spawn(path).map_err(|e| e.to_string())?;
    runtime
        .block_on(handle.set_mic_permitted(false))
        .map_err(|e| e.to_string())?;
    *CORE.lock().map_err(|_| "Session locked")? = Some(std::sync::Arc::new(Core {
        runtime,
        handle,
        stream_watch: tokio::sync::Mutex::new(None),
        publisher: tokio::sync::Mutex::new(None),
        transfers: tokio::sync::Mutex::new(std::collections::HashMap::new()),
    }));
    Ok(json!(null))
}

fn run(command: Command) -> Result<Value, String> {
    let command = match command {
        Command::Init { path, cache } => return initialize(path, cache),
        other => other,
    };
    let core = CORE
        .lock()
        .map_err(|_| "Session locked")?
        .clone()
        .ok_or("Session not initialized")?;
    core.runtime.block_on(async {
        let h = &core.handle;
        macro_rules! call { ($e:expr) => { $e.await.map_err(|e| e.to_string())? }; }
        macro_rules! check_epoch { ($epoch:expr) => {{
            let snapshot = call!(h.hydrate());
            if snapshot.connection_epoch != $epoch || !matches!(snapshot.state, SessionState::Connected { .. }) {
                return Err("Connection has changed".into());
            }
        }}; }
        match command {
            Command::Snapshot => {
                let s = call!(h.hydrate());
                let (state, client_id, channel_id, screen_share_supported) = match s.state {
                    SessionState::Disconnected => ("disconnected", 0, 0, false),
                    SessionState::Connecting => ("connecting", 0, 0, false),
                    SessionState::Connected { client_id, channel_id, screen_share_supported, .. } => ("connected", client_id, channel_id, screen_share_supported),
                    SessionState::Reconnecting { .. } => ("reconnecting", 0, 0, false),
                };
                let servers: Vec<_> = s.servers.iter().map(|x| json!({
                    "id": x.id, "label": x.label, "host": x.host, "port": x.port,
                    "explicit_port": x.explicit_port, "has_password": x.has_server_password(),
                    "default_channel": x.default_channel, "has_channel_password": x.has_default_channel_password(),
                    "identity_id": x.identity_id
                })).collect();
                let channels: Vec<_> = s.channels.iter().map(|x| json!({
                    "id": x.id, "parent_id": x.parent_id, "name": x.name, "order": x.order,
                    "password_protected": x.password_protected.unwrap_or(false), "icon_id": x.icon_id,
                    "max_clients": x.max_clients, "max_clients_limited": x.max_clients_limited
                })).collect();
                let clients: Vec<_> = s.clients.iter().map(|x| json!({
                    "id": x.id, "nickname": x.nickname, "uid": x.uid, "channel_id": x.channel_id,
                    "input_muted": x.input_muted.unwrap_or(false), "output_muted": x.output_muted.unwrap_or(false),
                    "away": x.away.unwrap_or(false), "away_message": x.away_message,
                    "country": x.country, "is_recording": x.is_recording.unwrap_or(false),
                    "is_priority_speaker": x.is_priority_speaker.unwrap_or(false), "is_streaming": x.is_streaming,
                    "client_type": x.client_type, "app_name": x.app_name, "app_version": x.app_version,
                    "talk_power": x.talk_power, "server_groups": x.server_groups, "channel_group_id": x.channel_group_id
                })).collect();
                let messages: Vec<_> = s.messages.iter().enumerate().map(|(i,x)| json!({
                    "id": format!("{}:{}:{}:{}", s.connection_epoch, x.at, x.seq, i),
                    "from": x.from, "from_id": x.from_id, "message": x.message, "target_mode": x.target_mode,
                    "target_id": x.target_id, "peer_uid": x.peer_uid, "from_self": x.from_self, "at": x.at
                })).collect();
                let audio = SettingsManager::with(|x| x.audio.clone())?;
                let identities: Vec<_> = s.identities.identities.iter().map(|x| json!({
                    "id": x.id, "nickname": x.nickname, "security_level": x.security_level, "corrupted": x.corrupted
                })).collect();
                let member_audio: Vec<_> = s.member_audio.iter().map(|x| json!({
                    "uid": x.uid, "volume_offset_percent": x.volume_offset_percent, "muted": x.muted
                })).collect();
                let network = s.network.as_ref().map(|n| json!({
                    "ping": n.round_trip_ms, "jitter": n.jitter_ms, "loss_in": n.loss_in_percent,
                    "loss_out": n.loss_out_percent, "connected_seconds": n.connected_seconds
                }));
                return Ok(json!({
                    "state": state, "client_id": client_id, "channel_id": channel_id,
                    "active_server_id": s.active_server_id, "connection_epoch": s.connection_epoch, "servers": servers, "channels": channels,
                    "clients": clients, "messages": messages, "speaking": s.speaking,
                    "muted": s.voice.muted, "deafened": s.voice.deafened, "away": s.voice.away,
                    "ptt_mode": s.voice.ptt_mode, "ptt_active": s.voice.ptt_active,
                    "input_ready": s.voice.input_ready, "output_ready": s.voice.output_ready,
                    "noise": audio.noise_suppression, "gain": s.voice.mic_gain_db,
                    "ping": s.network.as_ref().and_then(|n| n.round_trip_ms), "network": network, "secrets_locked": s.secrets_locked,
                    "identities": identities, "active_identity_id": s.identities.active_identity_id,
                    "identities_locked": s.identities.locked, "member_audio": member_audio,
                    "testing_mic": s.voice.testing_mic, "screen_share_supported": screen_share_supported,
                    "streams": s.streams.iter().map(|x| json!({"id": x.id, "client_id": x.client_id, "name": x.name, "has_audio": x.has_audio})).collect::<Vec<_>>(),
                    "watching_stream_id": s.watching_stream_id
                }));
            }
            Command::ChannelIcon { icon_id, server_id, connection_epoch } => {
                // Keep icon IDs scoped to the active connection: identical IDs on another
                // server must never display that server's image.
                let before = call!(h.hydrate());
                if icon_id == 0 || before.connection_epoch != connection_epoch
                    || before.active_server_id.as_deref() != Some(server_id.as_str())
                    || !matches!(before.state, SessionState::Connected { .. })
                    || !before.channels.iter().any(|x| x.icon_id == Some(icon_id)) {
                    return Err("Channel icon is no longer available".into());
                }
                let bytes = call!(h.fetch_icon(icon_id));
                let after = call!(h.hydrate());
                if after.connection_epoch != connection_epoch
                    || after.active_server_id.as_deref() != Some(server_id.as_str())
                    || !matches!(after.state, SessionState::Connected { .. })
                    || bytes.is_empty() || bytes.len() > 1024 * 1024 {
                    return Err("Channel icon unavailable or invalid".into());
                }
                return Ok(json!(bytes));
            }
            Command::Add { label, address, password, default_channel, channel_password, identity_id } => {
                let mut options = session::ServerProfileOptions { default_channel, identity_id, ..Default::default() };
                if let Some(p) = channel_password.filter(|p| !p.is_empty()) { options.default_channel_password = session::SecretUpdate::Set(p); }
                if let Some(p) = password.filter(|p| !p.is_empty()) { options.server_password = session::SecretUpdate::Set(p); }
                call!(h.register_server_with_options(label, address, options));
            }
            Command::Edit { id, label, address, password, default_channel, channel_password, identity_id } => {
                let mut options = session::ServerProfileOptions { default_channel, identity_id, ..Default::default() };
                if let Some(p) = channel_password { options.default_channel_password = if p.is_empty() { session::SecretUpdate::Clear } else { session::SecretUpdate::Set(p) }; }
                if let Some(p) = password { options.server_password = if p.is_empty() { session::SecretUpdate::Clear } else { session::SecretUpdate::Set(p) }; }
                call!(h.update_server_with_options(id, label, address, options));
            }
            Command::Remove { id } => { call!(h.remove_server(id)); }
            Command::Connect { id, nickname, password, channel_password, skip_default_channel } => {
                call!(h.connect_with_options(id, nickname, ConnectAuthOptions { server_password: password, default_channel_password: channel_password, skip_default_channel, ..Default::default() }));
            }
            Command::Disconnect => { call!(h.disconnect()); }
            Command::IdentityCreate { nickname } => { call!(h.create_identity(nickname, false)); }
            Command::IdentityRename { id, nickname } => { call!(h.rename_identity(id, nickname)); }
            Command::IdentityActivate { id } => { call!(h.set_active_identity(id)); }
            Command::IdentityDelete { id } => { call!(h.delete_identity(id)); }
            Command::ChannelDescription { channel_id } => { return Ok(json!(call!(h.channel_description(channel_id)))); }
            Command::PrivilegeKey { token } => { call!(h.use_privilege_key(token)); }
            Command::MicTest { enabled } => { call!(h.set_mic_test(enabled, None)); }
            Command::MicTestStatus => {
                let s = call!(h.hydrate());
                let epoch = if matches!(s.state, SessionState::Connected { .. }) {
                    s.connection_epoch
                } else { u64::MAX };
                return Ok(json!({
                    "testing": s.voice.testing_mic,
                    "input_ready": s.voice.input_ready,
                    "output_ready": s.voice.output_ready,
                    "message": s.voice.message,
                    "level": if s.voice.testing_mic { h.microphone_level(epoch) } else { 0.0 }
                }));
            }
            Command::ChannelManage { action, channel_id, parent_id, name, description, permanent, epoch } => {
                call!(h.manage_channel(session::ChannelManagementRequest { action, channel_id, parent_id, name, description, permanent, epoch }));
            }
            Command::ChatImageSend { channel_id, epoch, path } => {
                use std::io::Read;
                check_epoch!(epoch);
                let file = std::fs::File::open(path).map_err(|_| "Cannot open image")?;
                let mut bytes = Vec::new();
                file.take(20 * 1024 * 1024 + 1).read_to_end(&mut bytes).map_err(|_| "Cannot read image")?;
                if bytes.len() > 20 * 1024 * 1024 { return Err("Image exceeds size limit".into()); }
                call!(h.send_channel_image(channel_id, epoch, bytes));
            }
            Command::ChatImageFetch { channel_id, epoch, path, destination } => {
                check_epoch!(epoch);
                let bytes = call!(h.fetch_channel_image(channel_id,path));
                std::fs::write(destination, bytes).map_err(|_| "Cannot save image")?;
            }
            Command::ExternalImageFetch { url, destination } => {
                let bytes = call!(session::fetch_image_with_options(&url, session::FetchImageOptions {
                    allow_untrusted_network: true, bypass_negative_cache: true
                }, None));
                std::fs::write(destination, bytes).map_err(|_| "Cannot save image")?;
            }
            Command::IdentityExport { id, path } => { call!(h.export_ts3_identity(id,path)); }
            Command::IdentityPreview { path } => {
                let p = call!(h.preview_ts3_identity_import(path));
                return Ok(json!({"nickname":p.suggested_nickname,"security_level":p.security_level,"duplicate_id":p.duplicate_identity_id}));
            }
            Command::IdentityImport { path, nickname, set_active } => {
                call!(h.import_ts3_identity(path, nickname, set_active));
            }
            Command::MemberAccess { epoch } => {
                check_epoch!(epoch);
                let a = call!(h.access());
                return Ok(json!({"manage":a.can_manage_members,"kick_channel":a.can_kick_channel,"kick_server":a.can_kick_server}));
            }
            Command::MemberGroups { uid, client_id, epoch } => {
                check_epoch!(epoch);
                let groups = call!(h.member_groups(uid,client_id));
                return Ok(json!(groups.iter().map(|g| json!({"id":g.id,"channel_id":g.channel_id,"name":g.name,
                    "server_group":g.kind == session::GroupKind::Server,"member":g.member,"can_add":g.can_add,
                    "can_remove":g.can_remove,"inherited":g.inherited})).collect::<Vec<_>>()));
            }
            Command::MemberGroupSet { uid, client_id, group_id, channel_id, server_group, enabled, epoch } => {
                check_epoch!(epoch);
                let kind = if server_group { session::GroupKind::Server } else { session::GroupKind::Channel };
                call!(h.set_member_group(uid,client_id,group_id,channel_id,kind,enabled));
            }
            Command::MemberKick { uid, client_id, channel_id, server, reason, epoch } => {
                check_epoch!(epoch);
                let target = if server { session::KickTarget::Server } else { session::KickTarget::Channel };
                call!(h.kick(uid,client_id,channel_id,target,reason,epoch));
            }
            Command::FileAccess { channel_id, epoch } => {
                check_epoch!(epoch);
                let a = call!(h.channel_file_access(channel_id));
                return Ok(json!({"browse":a.can_browse,"upload":a.can_upload,"download":a.can_download,
                    "mkdir":a.supports_create_directory && a.can_create_directory,"rename":a.can_rename,"delete":a.can_delete}));
            }
            Command::FileList { channel_id, epoch, path, password } => {
                check_epoch!(epoch);
                let files = call!(h.list_files(channel_id, path, password));
                return Ok(json!(files.iter().map(|f| json!({"name":f.name,"path":f.path,"directory":f.directory,"size":f.size})).collect::<Vec<_>>()));
            }
            Command::FileMkdir { channel_id, epoch, path, password } => {
                check_epoch!(epoch);
                call!(h.create_directory(channel_id,path,password));
            }
            Command::FileRename { channel_id, epoch, old_path, new_path, directory, password } => {
                check_epoch!(epoch);
                let x = call!(h.rename_file(channel_id,old_path,new_path,directory,password));
                if x.failed != 0 || x.cancelled { return Err("Some files could not be renamed".into()); }
            }
            Command::FileDelete { channel_id, epoch, path, directory, password } => {
                check_epoch!(epoch);
                let x = call!(h.delete_file(channel_id,path,directory,password));
                if x.failed != 0 || x.cancelled { return Err("Some files could not be deleted".into()); }
            }
            Command::FileStart { channel_id, epoch, remote_path, local_path, password, upload } => {
                check_epoch!(epoch);
                let events = h.subscribe_events();
                let id = if upload {
                    call!(h.upload_file(local_path,remote_path,channel_id,password,false))
                } else {
                    call!(h.download_file(remote_path,local_path,channel_id,password))
                };
                core.transfers.lock().await.insert(id,events);
                return Ok(json!(id));
            }
            Command::FilePoll { id } => {
                use session::SessionEvent;
                use tokio::sync::broadcast::error::TryRecvError;
                let mut slots = core.transfers.lock().await;
                let events = slots.get_mut(&id).ok_or("Transfer not found")?;
                let mut result = json!({"state":"running"});
                let mut done = false;
                for _ in 0..256 {
                    match events.try_recv() {
                        Ok(SessionEvent::TransferStarted { id: found, total, .. }) if found == id =>
                            result = json!({"state":"running","transferred":0,"total":total}),
                        Ok(SessionEvent::TransferProgress { id: found, transferred, total }) if found == id =>
                            result = json!({"state":"running","transferred":transferred,"total":total}),
                        Ok(SessionEvent::TransferFinished { id: found, error, cancelled }) if found == id => {
                            result = json!({"state":if cancelled {"cancelled"} else if error.is_some() {"failed"} else {"finished"},"error":error});
                            done = true;
                            break;
                        },
                        Ok(_) => {},
                        Err(TryRecvError::Empty) => break,
                        Err(TryRecvError::Lagged(_)) | Err(TryRecvError::Closed) => {
                            result = json!({"state":"failed","error":"Transfer status unavailable"});
                            done = true;
                            break;
                        }
                    }
                }
                if done { slots.remove(&id); }
                drop(slots);
                if done && result["error"] == "Transfer status unavailable" { let _ = h.cancel_transfer(id).await; }
                return Ok(result);
            }
            Command::FileCancel { id } => {
                call!(h.cancel_transfer(id));
            }
            Command::PublishStart { token, epoch, channel_id, name, bitrate, viewer_limit } => {
                let mut slot = core.publisher.lock().await;
                let s = call!(h.hydrate());
                if s.connection_epoch != epoch || !matches!(s.state, SessionState::Connected { channel_id: cid, screen_share_supported: true, .. } if cid == channel_id) {
                    return Err("Screen sharing is not available".into());
                }
                if let Some(previous) = slot.take() {
                    if previous.epoch == epoch { let _ = h.stop_screen_share().await; }
                }
                let events = h.subscribe_events();
                call!(h.start_screen_share(name, false, bitrate, viewer_limit));
                *slot = Some(PublisherWatch { token, epoch, channel_id, events });
            }
            Command::PublishPoll { token } => {
                use session::{SessionEvent, PublisherSignal};
                use tokio::sync::broadcast::error::TryRecvError;
                let mut slot = core.publisher.lock().await;
                let p = slot.as_mut().filter(|p| p.token == token).ok_or("Publisher closed")?;
                let s = call!(h.hydrate());
                if s.connection_epoch != p.epoch || !matches!(s.state, SessionState::Connected { channel_id, .. } if channel_id == p.channel_id) {
                    return Ok(json!([{"type":"stopped"}]));
                }
                let mut result = Vec::new();
                for _ in 0..256 {
                    match p.events.try_recv() {
                        Ok(SessionEvent::ScreenSharePublished { stream_id }) => result.push(json!({"type":"published","stream_id":stream_id})),
                        Ok(SessionEvent::ScreenShareStopped) => result.push(json!({"type":"stopped"})),
                        Ok(SessionEvent::StreamViewerJoinRequested { viewer_clid, .. }) => result.push(json!({"type":"join","viewer":viewer_clid})),
                        Ok(SessionEvent::StreamViewerLeft { viewer_clid, .. }) => result.push(json!({"type":"left","viewer":viewer_clid})),
                        Ok(SessionEvent::PublisherSignalReceived { viewer_clid, signal, .. }) => match signal {
                            PublisherSignal::Answer { sdp } => result.push(json!({"type":"answer","viewer":viewer_clid,"sdp":sdp})),
                            PublisherSignal::IceCandidate { sdp, mid, m_line } => result.push(json!({"type":"ice","viewer":viewer_clid,"sdp":sdp,"mid":mid,"m_line":m_line})),
                        },
                        Ok(_) => {},
                        Err(TryRecvError::Empty) => break,
                        Err(TryRecvError::Lagged(_)) | Err(TryRecvError::Closed) => return Err("Publisher signaling interrupted".into()),
                    }
                }
                return Ok(json!(result));
            }
            Command::PublishRespond { token, viewer, accept, sdp } => {
                let slot = core.publisher.lock().await;
                let p = slot.as_ref().filter(|p| p.token == token).ok_or("Publisher closed")?;
                check_epoch!(p.epoch);
                call!(h.respond_stream_join_request(viewer, accept, sdp));
            }
            Command::PublishIce { token, viewer, sdp, mid, m_line } => {
                let slot = core.publisher.lock().await;
                let p = slot.as_ref().filter(|p| p.token == token).ok_or("Publisher closed")?;
                check_epoch!(p.epoch);
                call!(h.send_publisher_ice_candidate(viewer, sdp, mid, m_line));
            }
            Command::PublishStop { token } => {
                let mut slot = core.publisher.lock().await;
                if slot.as_ref().is_some_and(|p| p.token == token) {
                    if let Some(p) = slot.take() {
                        let s = call!(h.hydrate());
                        if s.connection_epoch == p.epoch && matches!(s.state, SessionState::Connected { channel_id, .. } if channel_id == p.channel_id) {
                            let _ = h.stop_screen_share().await;
                        }
                    }
                }
            }
            Command::StreamJoin { stream_id, source_client_id, epoch, token } => {
                let mut watch = core.stream_watch.lock().await;
                let snapshot = call!(h.hydrate());
                if snapshot.connection_epoch != epoch
                    || !matches!(snapshot.state, SessionState::Connected { screen_share_supported: true, .. })
                    || !snapshot.streams.iter().any(|s| s.id == stream_id && s.client_id == source_client_id) {
                    return Err("Screen share is no longer available".into());
                }
                if let Some(previous) = watch.take() {
                    if previous.epoch == epoch {
                        let _ = h.leave_stream(previous.id).await;
                    }
                }
                let events = h.subscribe_events();
                call!(h.join_stream(stream_id.clone(), source_client_id));
                *watch = Some(StreamWatch { id: stream_id, token, epoch, source: source_client_id, events });
            }
            Command::StreamPoll { token } => {
                let mut slot = core.stream_watch.lock().await;
                let watch = slot.as_mut().filter(|w| w.token == token).ok_or("Screen share closed")?;
                let mut result = Vec::new();
                // Drain only viewer signaling, and bound work per call.
                for _ in 0..256 {
                    use session::SessionEvent;
                    use tokio::sync::broadcast::error::TryRecvError;
                    match watch.events.try_recv() {
                        Ok(SessionEvent::StreamOffer { stream_id, source_client_id, sdp })
                            if stream_id == watch.id && source_client_id == watch.source =>
                            result.push(json!({"type":"offer","sdp":sdp})),
                        Ok(SessionEvent::StreamIceCandidate { stream_id, source_client_id, sdp, mid, m_line })
                            if stream_id == watch.id && source_client_id == watch.source =>
                            result.push(json!({"type":"ice","sdp":sdp,"mid":mid,"m_line":m_line})),
                        Ok(SessionEvent::StreamEnded { stream_id, reason }) if stream_id == watch.id =>
                            result.push(json!({"type":"ended","reason":format!("{reason:?}")})),
                        Ok(_) => {},
                        Err(TryRecvError::Empty) => break,
                        Err(TryRecvError::Lagged(_)) => return Err("Screen share signaling was interrupted".into()),
                        Err(TryRecvError::Closed) => return Err("Screen share session closed".into()),
                    }
                }
                return Ok(json!(result));
            }
            Command::StreamAnswer { token, sdp } => {
                let slot = core.stream_watch.lock().await;
                let watch = slot.as_ref().filter(|w| w.token == token).ok_or("Screen share closed")?;
                call!(h.send_stream_answer(watch.id.clone(), watch.source, sdp));
            }
            Command::StreamIce { token, sdp, mid, m_line } => {
                let slot = core.stream_watch.lock().await;
                let watch = slot.as_ref().filter(|w| w.token == token).ok_or("Screen share closed")?;
                call!(h.send_stream_ice_candidate(watch.id.clone(), watch.source, sdp, mid, m_line));
            }
            Command::StreamLeave { token } => {
                let mut slot = core.stream_watch.lock().await;
                if slot.as_ref().is_some_and(|w| w.token == token) {
                    if let Some(watch) = slot.take() {
                        let _ = h.leave_stream(watch.id).await;
                    }
                }
            }
            Command::Move { client_id, channel_id, password } => { call!(h.move_to_channel(client_id, channel_id, password)); }
            Command::Text { target_mode, target_id, message } => { call!(h.send_text(target_mode, target_id, message)); }
            Command::Mute { enabled } => { call!(h.set_muted(enabled)); }
            Command::Deafen { enabled } => { call!(h.set_deafened(enabled)); }
            Command::Away { enabled } => { call!(h.set_away(enabled)); }
            Command::PttMode { enabled } => { call!(h.set_ptt_mode(enabled)); }
            Command::PttActive { enabled } => { call!(h.set_ptt_active(enabled)); }
            Command::Permission { enabled } => { call!(h.set_mic_permitted(enabled)); }
            Command::Reconnect { enabled } => { call!(h.set_auto_reconnect(enabled)); }
            Command::Noise { enabled } => { SettingsManager::update_audio(|x| x.noise_suppression = enabled)?; }
            Command::Gain { db } => { call!(h.set_mic_gain(db.clamp(-20,20), true)); }
            Command::Power { background } => { call!(h.set_power_mode(if background { PowerMode::ShallowSleep } else { PowerMode::Foreground })); }
            Command::Poke { client_id, message } => { call!(h.poke(client_id, message)); }
            Command::MemberAudio { uid, volume, muted } => { call!(h.set_member_audio(uid, volume, muted, true)); }
            Command::Init { .. } => return Err("Already initialized".into()),
        }
        Ok(json!(null))
    })
}

/// Executes a JSON command on a caller-owned worker thread. Returned UTF-8 must be freed here.
/// # Safety
/// request must be a valid NUL-terminated string for the duration of the call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn fls_ios_call(request: *const c_char) -> *mut c_char {
    let response = std::panic::catch_unwind(|| {
        if request.is_null() {
            return Err("Missing command".into());
        }
        let input = unsafe { CStr::from_ptr(request) }
            .to_str()
            .map_err(|_| "Invalid UTF-8")?;
        let command = serde_json::from_str(input).map_err(|_| "Invalid command")?;
        run(command)
    })
    .unwrap_or_else(|_| Err("Session failure".into()));
    let output = match response {
        Ok(data) => json!({"ok": true, "data": data}),
        Err(error) => json!({"ok": false, "error": error}),
    };
    CString::new(output.to_string())
        .map(CString::into_raw)
        .unwrap_or(std::ptr::null_mut())
}

/// # Safety
/// response must be NULL or an unfreed pointer returned by fls_ios_call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn fls_ios_free(response: *mut c_char) {
    if !response.is_null() {
        drop(unsafe { CString::from_raw(response) });
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn malformed_command_returns_error() {
        let input = CString::new("{invalid").expect("test input");
        let result = unsafe { fls_ios_call(input.as_ptr()) };
        assert!(!result.is_null());
        let response: Value = serde_json::from_slice(unsafe { CStr::from_ptr(result) }.to_bytes())
            .expect("valid response");
        unsafe { fls_ios_free(result) };
        assert_eq!(response["ok"], false);
    }
}
