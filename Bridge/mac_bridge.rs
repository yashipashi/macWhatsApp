//! Private AppKit-to-ZapFast adapter. The native window owns one Handle per account.
//! Calls on a handle must be serialized. Key material is excluded from all worker events and commands.

use crate::{
    backend::{Backend, Command as C, Event as E, LinkStatus, Waker},
    calls::{self, CallUpdate},
    group_admin::{MemberChange, Permission},
    model::{
        Chat, Gif, InviteTarget, Message, PinDuration, PollDraft, ReplyTarget, StickerCrop,
        StickerPack, UploadGate,
    },
    paths::AppDirs,
    privacy::PrivacyKind,
};
use serde::de::DeserializeOwned;
use serde_json::{Value, json};
use std::{
    collections::HashMap,
    ffi::{CStr, CString, c_char},
    fs::{self, File},
    io::Read,
    os::unix::fs::{MetadataExt, OpenOptionsExt},
    panic::{AssertUnwindSafe, catch_unwind},
    path::{Path, PathBuf},
    ptr,
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
    },
    time::{Duration, Instant},
};

// The root comes from MWEngine at startup, never from a message or a removal
// request. Bind deletion to the account UUID and the actual directories we
// opened. Refuse paths that resolve through a symlink, even to another account.
#[derive(PartialEq, Eq)]
struct AccountScope {
    root: PathBuf,
    directories: [(u64, u64); 3],
}

impl AccountScope {
    fn base() -> Option<PathBuf> {
        Some(
            std::env::home_dir()?
                .join("Library/Application Support/org.macWhatsApp.native/Accounts"),
        )
    }

    fn valid_root(root: &Path, accounts: &Path) -> bool {
        let Some(name) = root.file_name().and_then(|s| s.to_str()) else {
            return false;
        };
        if root.parent() != Some(accounts)
            || name.len() != 36
            || !name.bytes().enumerate().all(|(i, c)| match i {
                8 | 13 | 18 | 23 => c == b'-',
                _ => c.is_ascii_hexdigit(),
            })
        {
            return false;
        }
        root.canonicalize().is_ok_and(|p| p == root)
            && fs::symlink_metadata(root).is_ok_and(|m| m.is_dir())
    }

    fn capture(root: &Path, accounts: &Path) -> Option<Self> {
        if !Self::valid_root(root, accounts) {
            return None;
        }
        let directory = |path: &Path| {
            let m = fs::symlink_metadata(path).ok()?;
            m.is_dir().then_some((m.dev(), m.ino()))
        };
        let directories = [
            directory(root)?,
            directory(&root.join("state"))?,
            directory(&root.join("cache"))?,
        ];
        if !directories.iter().all(|(dev, _)| *dev == directories[0].0) {
            return None;
        }
        Some(Self {
            root: root.into(),
            directories,
        })
    }

    fn clear(
        &self,
        accounts: &Path,
        key_for: impl FnOnce(&Path) -> Option<String>,
        forget: impl FnOnce(&str) -> bool,
    ) -> bool {
        if Self::capture(&self.root, accounts).as_ref() != Some(self) {
            return false;
        }
        let state = self.root.join("state");
        let cache = self.root.join("cache");
        let lock = self.root.join(".lock");
        let archive = state.join("archive.db");
        // Compute the original identity before deleting the archive folder.
        let Some(identity) = key_for(&archive) else {
            return false;
        };
        if Self::capture(&self.root, accounts).as_ref() != Some(self) {
            return false;
        }
        // Never recursively remove the account root, its parent, any configured
        // downloads folder or a path supplied by JSON. Nested symlinks are unlinked.
        if fs::remove_dir_all(&cache).is_err()
            || fs::remove_dir_all(&state).is_err()
            || !matches!(archive.try_exists(), Ok(false))
        {
            return false;
        }
        let key_removed = forget(&identity);
        if let Err(error) = fs::remove_file(lock)
            && error.kind() != std::io::ErrorKind::NotFound
        {
            return false;
        }
        fs::remove_dir(&self.root).is_ok() && key_removed
    }
}

#[derive(PartialEq, Eq)]
enum Removal {
    Idle,
    Requested,
    Confirmed,
}

struct Handle {
    backend: Backend,
    _lock: Option<File>,
    scope: Option<AccountScope>,
    removal: Removal,
    pending: Vec<Value>,
    serial: u64,
    cancel: Option<Arc<AtomicBool>>,
    frames: [Option<Arc<egui::ColorImage>>; 2],
    peers: HashMap<String, Arc<egui::ColorImage>>,
    uploads: HashMap<u64, UploadGate>,
    gifs: HashMap<String, Gif>,
    receipts_disabled: bool,
}

impl Handle {
    fn new(backend: Backend, lock: Option<File>) -> Self {
        Self {
            backend,
            _lock: lock,
            scope: None,
            removal: Removal::Idle,
            pending: Vec::new(),
            serial: 0,
            cancel: None,
            frames: [None, None],
            peers: HashMap::new(),
            uploads: HashMap::new(),
            gifs: HashMap::new(),
            receipts_disabled: false,
        }
    }

    fn open(root: &Path, waker: Waker) -> Option<Self> {
        if !root.is_absolute() || !AccountScope::valid_root(root, &AccountScope::base()?) {
            return None;
        }
        for name in ["cache", "state"] {
            match fs::symlink_metadata(root.join(name)) {
                Ok(meta) if meta.is_dir() => {}
                Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
                _ => return None,
            }
        }
        let mut dirs = AppDirs::under(root).as_account();
        // ZapFast uses the numeric account slot in an external download folder
        // until the phone number is known. Give each macOS UUID its own slot.
        if let Some(name) = root.file_name().and_then(|s| s.to_str())
            && let Ok(number) = u128::from_str_radix(&name.replace('-', ""), 16)
            && number > 0
        {
            dirs.id = crate::model::AccountId(number.to_string());
        }
        dirs.ensure().ok()?;
        let scope = AccountScope::capture(root, &AccountScope::base()?)?;
        let lock = File::options()
            .create(true)
            .write(true)
            .truncate(false)
            .mode(0o600)
            .open(dirs.state.join("session.lock"))
            .ok()?;
        lock.try_lock().ok()?;
        crate::proxy::https_ready();
        let mut backend = Backend::spawn(dirs, crate::i18n::detect(), waker);
        let ready = backend.take_startup()?;
        backend.send(C::SetChatExportAllowed(true));
        ready.send(()).ok()?;
        let mut session = Self::new(backend, Some(lock));
        session.scope = Some(scope);
        Some(session)
    }
}

// All the returned pointers are owned by the caller until the matching mw_free* function.
// No callbacks into Cocoa, retained C strings, automatic outgoing messages, or IPC endpoints.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn mw_start(root: *const c_char) -> *mut std::ffi::c_void {
    unsafe { mw_start_waking(root, ptr::null_mut()) }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn mw_start_waking(
    root: *const c_char,
    source: *mut std::ffi::c_void,
) -> *mut std::ffi::c_void {
    if root.is_null() {
        return ptr::null_mut();
    }
    catch_unwind(|| {
        let path = unsafe { CStr::from_ptr(root) }.to_str().ok()?;
        let waker = unsafe { Waker::native(source) };
        Handle::open(Path::new(path), waker).map(|h| Box::into_raw(Box::new(h)).cast())
    })
    .ok()
    .flatten()
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn mw_send(handle: *mut std::ffi::c_void, raw: *const c_char) {
    let Some(h) = (unsafe { handle.cast::<Handle>().as_mut() }) else {
        return;
    };
    if raw.is_null() {
        return;
    }
    let result = catch_unwind(AssertUnwindSafe(|| {
        let bytes = unsafe { CStr::from_ptr(raw) }.to_bytes();
        let data: Value =
            serde_json::from_slice(bytes).map_err(|_| "Invalid command".to_string())?;
        h.send(&data)
    }))
    .unwrap_or_else(|_| Err("Command could not be processed".into()));
    if let Err(reason) = result {
        h.pending.push(json!({"type":"Error","item":reason}));
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn mw_poll(handle: *mut std::ffi::c_void) -> *mut c_char {
    let Some(h) = (unsafe { handle.cast::<Handle>().as_mut() }) else {
        return ptr::null_mut();
    };
    catch_unwind(AssertUnwindSafe(|| {
        let mut events = std::mem::take(&mut h.pending);
        let mut remote_sender = None;
        let mut senders = Vec::new();
        let mut new_local = false;
        let mut new_remote = false;
        for event in h.backend.poll() {
            if let E::CallVideo {
                local,
                remote,
                from,
            } = event
            {
                // Keep only the newest frame of each stream, without copying it into JSON.
                if let Some(frame) = local {
                    h.frames[1] = Some(frame);
                    new_local = true;
                }
                if let Some(frame) = remote {
                    if let Some(peer) = from.as_ref()
                        && (h.peers.contains_key(peer) || h.peers.len() < 32)
                    {
                        // One pending snapshot per participant. Multiple frames in
                        // a poll collapse only within the same stream.
                        h.peers.insert(peer.clone(), Arc::clone(&frame));
                        if !senders.contains(peer) {
                            senders.push(peer.clone());
                        }
                    }
                    h.frames[0] = Some(frame);
                    new_remote = true;
                    remote_sender = from;
                }
            } else if let Some(dto) = h.event(event) {
                events.push(dto);
            }
        }
        if new_local || new_remote {
            senders.retain(|p| h.peers.contains_key(p));
            events.push(
                json!({"type":"CallVideo","from":remote_sender,"peers":senders,
                                "local":new_local && h.frames[1].is_some(),
                                "remote":new_remote && h.frames[0].is_some()}),
            );
        }
        if events.is_empty() {
            return None;
        }
        for dto in &mut events {
            omit_nulls(dto);
        }
        CString::new(serde_json::to_vec(&events).ok()?)
            .ok()
            .map(CString::into_raw)
    }))
    .ok()
    .flatten()
    .unwrap_or(ptr::null_mut())
}

fn omit_nulls(v: &mut Value) {
    match v {
        Value::Object(o) => {
            o.retain(|_, v| !v.is_null());
            o.values_mut().for_each(omit_nulls);
        }
        Value::Array(a) => a.iter_mut().for_each(omit_nulls),
        _ => {}
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn mw_free(raw: *mut c_char) {
    if !raw.is_null() {
        drop(unsafe { CString::from_raw(raw) });
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn mw_stop(handle: *mut std::ffi::c_void) {
    if handle.is_null() {
        return;
    }
    let _ = catch_unwind(|| {
        let mut h = unsafe { Box::from_raw(handle.cast::<Handle>()) };
        if let Some(cancel) = &h.cancel {
            cancel.store(true, Ordering::Release);
        }
        h.backend.request_shutdown();
        if !h
            .backend
            .wait_for_shutdown(Instant::now() + Duration::from_secs(3))
        {
            // A detached worker may still have its databases open. Do not let a second
            // worker take this session during the remaining lifetime of this process.
            if let Some(lock) = h._lock.take() {
                std::mem::forget(lock);
            }
        }
    });
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn mw_remove_account(handle: *mut std::ffi::c_void) -> bool {
    if handle.is_null() {
        return false;
    }
    catch_unwind(|| {
        let mut h = unsafe { Box::from_raw(handle.cast::<Handle>()) };
        let Some(base) = AccountScope::base() else {
            h.backend.shutdown();
            return false;
        };
        h.finish_removal(
            &base,
            |path| crate::archive::archive_key_identity(path).ok(),
            |identity| crate::archive::forget_archive_key(identity).is_ok(),
        )
    })
    .unwrap_or(false)
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn mw_frame(
    handle: *mut std::ffi::c_void,
    local: bool,
    width: *mut usize,
    height: *mut usize,
) -> *mut u8 {
    if handle.is_null() || width.is_null() || height.is_null() {
        return ptr::null_mut();
    }
    unsafe {
        *width = 0;
        *height = 0;
    }
    catch_unwind(|| {
        let h = unsafe { &mut *handle.cast::<Handle>() };
        rgba(h.frames[usize::from(local)].take()?, width, height)
    })
    .ok()
    .flatten()
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn mw_peer_frame(
    handle: *mut std::ffi::c_void,
    sender: *const c_char,
    width: *mut usize,
    height: *mut usize,
) -> *mut u8 {
    if handle.is_null() || sender.is_null() || width.is_null() || height.is_null() {
        return ptr::null_mut();
    }
    unsafe {
        *width = 0;
        *height = 0;
    }
    catch_unwind(|| {
        let h = unsafe { &mut *handle.cast::<Handle>() };
        let peer = unsafe { CStr::from_ptr(sender) }.to_str().ok()?;
        rgba(h.peers.remove(peer)?, width, height)
    })
    .ok()
    .flatten()
    .unwrap_or(ptr::null_mut())
}

fn rgba(image: Arc<egui::ColorImage>, width: *mut usize, height: *mut usize) -> Option<*mut u8> {
    let [w, h] = image.resolution();
    let pixels = image.pixels();
    if w == 0 || h == 0 || w.checked_mul(h)? != pixels.len() {
        return None;
    }
    let mut bytes = Vec::with_capacity(pixels.len().checked_mul(4)?);
    for pixel in pixels {
        bytes.extend_from_slice(&pixel.to_array());
    }
    unsafe {
        *width = w;
        *height = h;
    }
    Some(Box::into_raw(bytes.into_boxed_slice()).cast::<u8>())
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn mw_free_frame(bytes: *mut u8, width: usize, height: usize) {
    if !bytes.is_null()
        && let Some(n) = width.checked_mul(height).and_then(|n| n.checked_mul(4))
    {
        drop(unsafe { Box::from_raw(ptr::slice_from_raw_parts_mut(bytes, n)) });
    }
}

fn read_bounded(path: &Path, limit: u64) -> Option<Vec<u8>> {
    if !path.is_absolute() {
        return None;
    }
    let file = File::open(path).ok()?;
    let metadata = file.metadata().ok()?;
    if !metadata.is_file() || metadata.len() > limit {
        return None;
    }
    let mut bytes = Vec::with_capacity(metadata.len() as usize);
    file.take(limit + 1).read_to_end(&mut bytes).ok()?;
    (!bytes.is_empty() && bytes.len() as u64 <= limit).then_some(bytes)
}

const MAX_VOICE_BYTES: usize = 64 * 1024 * 1024;

#[unsafe(no_mangle)]
pub unsafe extern "C" fn mw_decode_voice(path: *const c_char, count: *mut usize) -> *mut f32 {
    if count.is_null() {
        return ptr::null_mut();
    }
    unsafe {
        *count = 0;
    }
    if path.is_null() {
        return ptr::null_mut();
    }
    catch_unwind(|| {
        let name = unsafe { CStr::from_ptr(path) }.to_str().ok()?;
        let bytes = read_bounded(Path::new(name), MAX_VOICE_BYTES as u64)?;
        Some(unsafe { mw_decode_voice_bytes(bytes.as_ptr(), bytes.len(), count) })
    })
    .ok()
    .flatten()
    .unwrap_or(ptr::null_mut())
}

// Transcription already has a checked snapshot of the note. Never reopen its
// cache path, which may have been replaced or removed since the read.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn mw_decode_voice_bytes(
    bytes: *const u8,
    length: usize,
    count: *mut usize,
) -> *mut f32 {
    if count.is_null() {
        return ptr::null_mut();
    }
    unsafe {
        *count = 0;
    }
    if bytes.is_null() || length == 0 || length > MAX_VOICE_BYTES {
        return ptr::null_mut();
    }
    catch_unwind(|| {
        let input = unsafe { std::slice::from_raw_parts(bytes, length) };
        let samples = crate::voice::decode(input).ok()?;
        if samples.is_empty() {
            return None;
        }
        let samples = samples.into_boxed_slice();
        unsafe {
            *count = samples.len();
        }
        Some(Box::into_raw(samples).cast::<f32>())
    })
    .ok()
    .flatten()
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn mw_free_voice(samples: *mut f32, count: usize) {
    if !samples.is_null() {
        drop(unsafe { Box::from_raw(ptr::slice_from_raw_parts_mut(samples, count)) });
    }
}

fn field<T: DeserializeOwned>(v: &Value, key: &str) -> Result<T, String> {
    serde_json::from_value(v[key].clone()).map_err(|_| format!("Missing or invalid {key}"))
}

fn nonempty(v: &Value, key: &str) -> Result<String, String> {
    let text: String = field(v, key)?;
    if text.trim().is_empty() {
        Err(format!("Missing {key}"))
    } else {
        Ok(text)
    }
}

fn optional(v: &Value, key: &str) -> Option<String> {
    v[key].as_str().filter(|s| !s.is_empty()).map(str::to_owned)
}

fn file_path(v: &Value, key: &str) -> Result<PathBuf, String> {
    let path: PathBuf = field(v, key)?;
    if path.is_absolute() {
        Ok(path)
    } else {
        Err(format!("Invalid {key}"))
    }
}

fn read_voice(path: &Path) -> Result<Vec<f32>, String> {
    let bytes = read_bounded(
        path,
        crate::voice::LONGEST_CLIP_SECONDS * u64::from(crate::voice::RATE) * 4,
    )
    .ok_or("Could not read recorded audio")?;
    let (frames, tail) = bytes.as_chunks::<4>();
    if !tail.is_empty() {
        return Err("Incomplete audio recording".into());
    }
    frames
        .iter()
        .map(|b| {
            let f = f32::from_le_bytes(*b);
            if f.is_finite() {
                Ok(f.clamp(-1., 1.))
            } else {
                Err("Invalid audio recording".into())
            }
        })
        .collect()
}

fn invite(v: &Value) -> Result<InviteTarget, String> {
    if let Some(code) = optional(v, "code") {
        if !code.chars().all(|c| c.is_ascii_alphanumeric()) {
            return Err("Invalid invitation code".into());
        }
        Ok(InviteTarget::Link(code))
    } else {
        Ok(InviteTarget::Message {
            chat: nonempty(v, "chat")?,
            id: nonempty(v, "id")?,
        })
    }
}

// Only user actions have translations. In particular, worker-only result commands,
// server data, direct export targets, and updater controls cannot be injected here.
impl Handle {
    fn finish_removal(
        &mut self,
        accounts: &Path,
        key_for: impl FnOnce(&Path) -> Option<String>,
        forget: impl FnOnce(&str) -> bool,
    ) -> bool {
        // Unlike application quit, removal must actually join the worker.
        if let Some(cancel) = self.cancel.take() {
            cancel.store(true, Ordering::Release);
        }
        self.backend.shutdown();
        self.removal == Removal::Confirmed
            && self
                .scope
                .as_ref()
                .is_some_and(|scope| scope.clear(accounts, key_for, forget))
    }

    fn send(&mut self, v: &Value) -> Result<(), String> {
        let kind = v["type"].as_str().ok_or("No command type")?;
        if self.removal != Removal::Idle {
            return Ok(());
        }
        self.serial = self.serial.wrapping_add(1);
        let request = v["request"].as_u64().unwrap_or(self.serial);
        let attempt = v["attempt"].as_u64().unwrap_or(request);
        let token = v["token"].as_u64().unwrap_or(request);
        let chat = || nonempty(v, "chat");
        let id = || nonempty(v, "id");
        let message = || nonempty(v, "message");
        let text = || nonempty(v, "text");
        let item = || nonempty(v, "item");
        let path = || file_path(v, "path");
        let value = || field::<bool>(v, "value");
        let flag = |key: &str| v[key].as_bool().unwrap_or(false);
        let quoting = || {
            optional(v, "quoting").map(|id| ReplyTarget {
                id,
                chat: optional(v, "quote_chat"),
            })
        };
        let mentions =
            || field::<Option<Vec<String>>>(v, "mentions").map(Option::unwrap_or_default);
        let receipts = !self.receipts_disabled && v["receipts"].as_bool().unwrap_or(true);
        let caption = || optional(v, "caption");
        let cmd = match kind {
            "PairWithPhone" => C::PairWithPhone(item()?),
            "Reconnect" => C::Reconnect,
            "Relink" => C::Relink,
            "Unlink" => C::Unlink,
            "RemoveAccount" => {
                if self.scope.is_none() || v.as_object().is_none_or(|o| o.len() != 1) {
                    return Err("Invalid account removal request".into());
                }
                self.removal = Removal::Requested;
                C::RemoveAccount
            }
            "Resumed" => C::Resumed,
            "SetOnline" => C::SetOnline(value()?),
            "SetProxy" => {
                let proxy: String = field(v, "item")?;
                if !proxy.is_empty() {
                    crate::proxy::Proxy::parse(&proxy)?;
                }
                C::SetProxy(proxy)
            }
            "SetLocale" => C::SetLocale(field(v, "item")?),
            "SetDownloadFolder" => C::SetDownloadFolder(field(v, "item")?),
            "SetKeepChatsArchived" => C::SetKeepChatsArchived(value()?),
            "SetPreferredDevices" => C::SetPreferredDevices(field(v, "item")?),
            "LoadStorageStats" => C::LoadStorageStats { token },
            "ClearMediaCache" => C::ClearMediaCache { token },
            "SetChatExportAllowed" => C::SetChatExportAllowed(value()?),
            "ExportChat" => C::ExportChat {
                request,
                chat: chat()?,
                include_media: flag("include_media"),
            },
            "CancelChatExport" => C::CancelChatExport,
            "EnsureChat" => C::EnsureChat {
                chat: chat()?,
                name: optional(v, "name").unwrap_or_default(),
            },
            "LoadChat" => C::LoadChat {
                chat: chat()?,
                before: field(v, "before")?,
            },
            "LoadPins" => C::LoadPins(chat()?),
            "LoadUntil" => C::LoadUntil {
                chat: chat()?,
                id: id()?,
                before: field(v, "before")?,
            },
            "LoadChatMedia" => C::LoadChatMedia {
                chat: chat()?,
                around: optional(v, "around"),
            },
            "ListChatShared" => C::ListChatShared {
                chat: chat()?,
                request,
            },
            "SearchMessages" => C::SearchMessages {
                query: field(v, "query")?,
            },
            "SearchChatMessages" => C::SearchChatMessages {
                chat: chat()?,
                query: field(v, "query")?,
                from: field(v, "from")?,
                until: field(v, "until")?,
            },
            "SaveDraft" => C::SaveDraft {
                chat: chat()?,
                text: field(v, "text")?,
            },
            "Composing" => C::Composing {
                chat: chat()?,
                composing: field(v, "composing")?,
            },
            "MarkRead" => C::MarkRead {
                chat: chat()?,
                receipts,
            },
            "MarkUnread" => C::MarkUnread(chat()?),
            "WatchReceipts" => C::WatchReceipts(if v["chat"].is_null() {
                None
            } else {
                Some((chat()?, message()?))
            }),
            "MarkPlayed" => C::MarkPlayed {
                chat: chat()?,
                message: message()?,
                sender: nonempty(v, "sender")?,
                receipts,
            },
            "SetPinned" => C::SetPinned(chat()?, value()?),
            "SetMuted" => C::SetMuted(
                chat()?,
                value()?.then_some(v["until"].as_i64().unwrap_or(0)),
            ),
            "SetFavorite" => C::SetFavorite(chat()?, value()?),
            "SetArchived" => C::SetArchived(chat()?, value()?),
            "SetLocked" => C::SetLocked(chat()?, value()?),
            "DeleteChat" => C::DeleteChat(chat()?),
            "ClearChat" => C::ClearChat(chat()?),
            "SetStar" => C::SetStar {
                chat: chat()?,
                message: message()?,
                starred: field(v, "starred")?,
            },
            "LoadStarred" => C::LoadStarred,
            "SetMessagePinned" => C::SetMessagePinned {
                chat: chat()?,
                message: message()?,
                duration: match v["duration"].as_str() {
                    None if v["duration"].is_null() => None,
                    Some("Hours24") => Some(PinDuration::Hours24),
                    Some("Days7") => Some(PinDuration::Days7),
                    Some("Days30") => Some(PinDuration::Days30),
                    _ => return Err("Invalid pin duration".into()),
                },
            },
            "SetDisappearingTimer" => C::SetDisappearingTimer {
                chat: chat()?,
                seconds: field(v, "seconds")?,
            },
            "SetChatVoiceSpeed" => C::SetChatVoiceSpeed {
                chat: chat()?,
                speed: field(v, "speed")?,
            },
            "SetChatSound" => C::SetChatSound {
                chat: chat()?,
                sound: field(v, "sound")?,
            },
            "CreateLabel" => C::CreateLabel {
                name: nonempty(v, "name")?,
                color_hex: nonempty(v, "color_hex")?,
            },
            "UpdateLabel" => C::UpdateLabel {
                id: id()?,
                name: nonempty(v, "name")?,
                color_hex: nonempty(v, "color_hex")?,
            },
            "DeleteLabel" => C::DeleteLabel(item()?),
            "SetChatLabels" => C::SetChatLabels {
                chat: chat()?,
                labels: field(v, "labels")?,
            },
            "FetchLinkPreview" => C::FetchLinkPreview {
                url: nonempty(v, "url")?,
            },
            "SendText" => C::SendText {
                chat: chat()?,
                text: text()?,
                quoting: quoting(),
                mentions: mentions()?,
                preview: field(v, "preview")?,
            },
            "EditText" => C::EditText {
                chat: chat()?,
                id: id()?,
                text: text()?,
                mentions: mentions()?,
            },
            "React" => C::React {
                chat: chat()?,
                message: message()?,
                emoji: field(v, "emoji")?,
            },
            "ReplyInteractive" => C::ReplyInteractive {
                chat: chat()?,
                message: message()?,
                button: field(v, "button")?,
                choice: field(v, "choice")?,
            },
            "DeleteLocal" => C::DeleteLocal {
                chat: chat()?,
                id: id()?,
            },
            "Revoke" => C::Revoke {
                chat: chat()?,
                id: id()?,
            },
            "Forward" => C::Forward {
                from_chat: nonempty(v, "from_chat")?,
                messages: field(v, "messages")?,
                to_chats: field(v, "to_chats")?,
            },
            "ForwardLimit" => C::ForwardLimit {
                from_chat: nonempty(v, "from_chat")?,
                messages: field(v, "messages")?,
            },
            "SendLocation" => {
                let latitude = field(v, "latitude")?;
                let longitude = field(v, "longitude")?;
                if !(-90.0..=90.0).contains(&latitude) || !(-180.0..=180.0).contains(&longitude) {
                    return Err("Invalid location".into());
                }
                C::SendLocation {
                    chat: chat()?,
                    latitude,
                    longitude,
                    quoting: quoting(),
                }
            }
            "SendContact" => C::SendContact {
                chat: chat()?,
                contact: nonempty(v, "contact")?,
                name: nonempty(v, "name")?,
            },
            "SendFiles" => {
                let paths: Vec<PathBuf> = field(v, "paths")?;
                if paths.is_empty() || paths.iter().any(|p| !p.is_absolute()) {
                    return Err("Invalid attachments".into());
                }
                C::SendFiles {
                    chat: chat()?,
                    paths,
                    documents: flag("documents"),
                    view_once: flag("view_once"),
                    caption: caption(),
                    mentions: mentions()?,
                    quoting: quoting(),
                }
            }
            "SendVoice" => C::SendVoice {
                chat: chat()?,
                samples: read_voice(&path()?)?,
                quoting: quoting(),
            },
            "Download" => C::Download {
                chat: chat()?,
                message: message()?,
                manual: v["manual"].as_bool().unwrap_or(true),
                card: field(v, "card")?,
            },
            "DownloadMotion" => C::DownloadMotion {
                chat: chat()?,
                message: message()?,
            },
            "CancelUpload" => {
                let uid = field::<u64>(v, "id")?;
                if self.uploads.get(&uid).is_some_and(UploadGate::cancel) {
                    return Ok(());
                }
                return Err("This upload can no longer be cancelled".into());
            }
            "SaveAttachmentAs" => C::SaveAttachmentAs {
                source: file_path(v, "source")?,
                name: nonempty(v, "name")?,
            },
            "AttachmentMissing" => C::AttachmentMissing {
                chat: chat()?,
                message: message()?,
                path: path()?,
                card: field(v, "card")?,
            },
            "FetchAvatar" => C::FetchAvatar {
                id: id()?,
                full: flag("full"),
                force: flag("force"),
            },
            "CreatePoll" => {
                let draft = v.get("draft").unwrap_or(v);
                let draft = PollDraft {
                    question: nonempty(draft, "question")?,
                    options: field(draft, "options")?,
                    multiple: draft["multiple"].as_bool().unwrap_or(true),
                };
                C::CreatePoll {
                    chat: chat()?,
                    draft: draft.validated().map_err(|e| e.to_string())?,
                }
            }
            "VotePoll" => C::VotePoll {
                chat: chat()?,
                message: message()?,
                choices: field(v, "choices")?,
            },
            "RecentStickers" => C::RecentStickers,
            "SendSticker" => C::SendSticker {
                chat: chat()?,
                path: path()?,
                quoting: quoting(),
            },
            "SaveSticker" => C::SaveSticker { path: path()? },
            "ForgetSticker" => C::ForgetSticker { path: path()? },
            "RemoveRecentSticker" => C::RemoveRecentSticker { path: path()? },
            "ImportStickerUrl" => C::ImportStickerUrl {
                url: nonempty(v, "url")?,
            },
            "PickStickerArchive" => C::PickStickerArchive,
            "ViewStickerPack" => C::ViewStickerPack {
                chat: chat()?,
                message: message()?,
            },
            "AddStickerPack" => C::AddStickerPack {
                dir: file_path(v, "dir")?,
                name: nonempty(v, "name")?,
            },
            "CreateStickerPack" => C::CreateStickerPack {
                name: nonempty(v, "name")?,
            },
            "SetStickerPack" => C::SetStickerPack {
                pack: file_path(v, "pack")?,
                sticker: file_path(v, "sticker")?,
                member: field(v, "member")?,
            },
            "SendStickerPack" => C::SendStickerPack {
                chat: chat()?,
                dir: file_path(v, "dir")?,
            },
            "DeleteStickerPack" => C::DeleteStickerPack {
                dir: file_path(v, "dir")?,
            },
            "MakeSticker" => {
                let crop = &v["crop"];
                C::MakeSticker {
                    source: file_path(v, "source")?,
                    crop: StickerCrop {
                        x: field(crop, "x")?,
                        y: field(crop, "y")?,
                        side: field(crop, "side")?,
                    },
                    transparent: flag("transparent"),
                    emojis: field::<Option<_>>(v, "emojis")?.unwrap_or_default(),
                    chat: optional(v, "chat"),
                    quoting: quoting(),
                }
            }
            "SearchGifs" => C::SearchGifs {
                query: field(v, "query")?,
                key: field(v, "key")?,
                offset: v["offset"].as_u64().unwrap_or(0) as usize,
                request,
            },
            "SendGif" => C::SendGif {
                chat: chat()?,
                gif: self
                    .gifs
                    .get(&id()?)
                    .ok_or("Select a GIF from the search results")?
                    .clone(),
                quoting: quoting(),
            },
            "FetchGifAnimation" => {
                let id = id()?;
                let (url, extension) = self
                    .gifs
                    .get(&id)
                    .and_then(|g| g.animated_source.clone())
                    .ok_or("No GIF preview available")?;
                C::FetchGifAnimation { id, url, extension }
            }
            "FetchBlocklist" => C::FetchBlocklist,
            "SetBlocked" => C::SetBlocked {
                chat: chat()?,
                blocked: field(v, "blocked")?,
            },
            "FetchAccountPrivacy" => C::FetchAccountPrivacy,
            "SetAccountPrivacy" => {
                let kind = PrivacyKind::ALL
                    .into_iter()
                    .find(|k| v["kind"] == format!("{k:?}"))
                    .ok_or("Unknown privacy category")?;
                let choice = kind
                    .choices()
                    .iter()
                    .find(|c| v["choice"] == format!("{c:?}"))
                    .copied()
                    .ok_or("Unsupported privacy choice")?;
                C::SetAccountPrivacy { kind, choice }
            }
            "SetProfile" => C::SetProfile {
                name: field(v, "name")?,
                about: field(v, "about")?,
            },
            "SetProfilePicture" => C::SetProfilePicture(
                read_bounded(&path()?, 8 * 1024 * 1024).ok_or("Could not read JPEG")?,
            ),
            "SaveContact" => C::SaveContact {
                id: id()?,
                full_name: nonempty(v, "full_name")?,
                first_name: optional(v, "first_name"),
                to_phone: flag("to_phone"),
            },
            "NewContact" => C::NewContact {
                request,
                phone: nonempty(v, "phone")?,
                full_name: optional(v, "full_name"),
                first_name: optional(v, "first_name"),
                to_phone: flag("to_phone"),
            },
            "SetGroupName" => C::SetGroupName {
                chat: chat()?,
                name: nonempty(v, "name")?,
            },
            "SetGroupDescription" => C::SetGroupDescription {
                chat: chat()?,
                description: field(v, "description")?,
            },
            "SetGroupPicture" => C::SetGroupPicture {
                chat: chat()?,
                jpeg: if flag("remove") {
                    None
                } else {
                    Some(read_bounded(&path()?, 8 * 1024 * 1024).ok_or("Could not read JPEG")?)
                },
            },
            "CreateGroup" => C::CreateGroup {
                request,
                subject: nonempty(v, "subject")?,
                members: field(v, "members")?,
                picture: field(v, "picture")?,
            },
            "LeaveGroup" => C::LeaveGroup {
                chat: chat()?,
                archive: flag("archive"),
            },
            "PreviewInvite" => C::PreviewInvite(invite(v)?),
            "JoinInvite" => C::JoinInvite(invite(v)?),
            "GroupInviteLink" => C::GroupInviteLink {
                chat: chat()?,
                reset: flag("reset"),
            },
            "AddGroupMembers" => C::AddGroupMembers {
                chat: chat()?,
                members: field(v, "members")?,
            },
            "SetGroupPermission" => C::SetGroupPermission {
                chat: chat()?,
                members: field(v, "members")?,
                permission: Permission::ALL
                    .into_iter()
                    .find(|p| v["permission"] == format!("{p:?}"))
                    .ok_or("Unknown group permission")?,
            },
            "ChangeGroupMember" => C::ChangeGroupMember {
                chat: chat()?,
                member: nonempty(v, "member")?,
                change: match v["change"].as_str() {
                    Some("Promote") => MemberChange::Promote,
                    Some("Demote") => MemberChange::Demote,
                    Some("Remove") => MemberChange::Remove,
                    _ => return Err("Unknown membership change".into()),
                },
            },
            "RefreshCommunities" => C::RefreshCommunities,
            "JoinCommunitySubgroup" => C::JoinCommunitySubgroup {
                community: nonempty(v, "community")?,
                subgroup: nonempty(v, "subgroup")?,
            },
            "LoadStatuses" => C::LoadStatuses,
            "SendStatusText" => C::SendStatusText {
                attempt,
                text: text()?,
                background: v["background"].as_u64().unwrap_or(0xff096557) as u32,
            },
            "SendStatusImage" => C::SendStatusImage {
                attempt,
                path: path()?,
                caption: caption(),
            },
            "MarkStatusViewed" => C::MarkStatusViewed {
                id: id()?,
                sender: nonempty(v, "sender")?,
                receipts,
            },
            "FetchStatusMedia" => C::FetchStatusMedia { id: id()? },
            "StartCall" | "JoinCallLink" => {
                let generation = calls::next_generation();
                let cancel = Arc::new(AtomicBool::new(false));
                let video = flag("video");
                let command = if kind == "StartCall" {
                    C::StartCall {
                        chat: chat()?,
                        generation,
                        cancel: Arc::clone(&cancel),
                        video,
                    }
                } else {
                    C::JoinCallLink {
                        token: nonempty(v, "token")?,
                        generation,
                        cancel: Arc::clone(&cancel),
                        video,
                    }
                };
                self.cancel = Some(cancel);
                self.frames = [None, None];
                self.peers.clear();
                command
            }
            "AnswerCall" => C::AnswerCall,
            "DeclineCall" => C::DeclineCall,
            "HangupCall" => {
                if let Some(cancel) = self.cancel.take() {
                    cancel.store(true, Ordering::Release);
                }
                C::HangupCall
            }
            "SetCallMuted" => C::SetCallMuted(value()?),
            "SetCallSpeakerMuted" => C::SetCallSpeakerMuted(value()?),
            "SetCallCamera" => C::SetCallCamera(value()?),
            "SetCallMicrophone" => C::SetCallMicrophone(optional(v, "item")),
            "SetCallSpeaker" => C::SetCallSpeaker(optional(v, "item")),
            "SetCallCameraDevice" => C::SetCallCameraDevice(optional(v, "item")),
            "RefreshCallDevices" => C::RefreshCallDevices,
            "LoadCallLog" => C::LoadCallLog,
            "ClearCallLog" => C::ClearCallLog {
                through: field(v, "through")?,
                session: field(v, "session")?,
            },
            _ => return Err("Unsupported action".into()),
        };
        self.backend.send(cmd);
        Ok(())
    }
}

fn chat_value(chat: &Chat) -> Value {
    let last = chat.last.as_ref().map(|m| {
        json!({
            "from_me":m.from_me,"sender":m.sender,"sender_name":m.sender_name,
            "summary":m.summary,"labelled":m.labelled,"missed_call":m.missed_call,"status":m.status
        })
    });
    json!({
        "id":chat.id,"name":chat.name,"kind":chat.kind,"last":last,"last_activity":chat.last_activity,
        "unread":chat.unread,"marked_unread":chat.marked_unread,"archived":chat.archived,
        "pinned":chat.pinned,"pinned_at":chat.pinned_at,"muted_until":chat.muted_until,
        "favorite":chat.favorite,"favorite_position":chat.favorite_position,"participants":chat.participants,
        "group_description":chat.group_description,"group_subject_known":chat.group_subject_known,
        "read_only":chat.read_only,"left":chat.left,"info_locked":chat.info_locked,"admin":chat.admin,
        "group_settings":chat.group_settings,"locked":chat.locked,"ephemeral_expiration":chat.ephemeral_expiration,
        "labels":chat.labels,"notification_sound":chat.notification_sound,"unread_mention":chat.unread_mention,
        "voice_speed":chat.voice_speed,"parent_group_jid":chat.parent_group_jid,
        "is_parent_group":chat.is_parent_group,"is_default_sub_group":chat.is_default_sub_group
    })
}

// Don't inflate JPEG thumbnails to arrays of JSON numbers. All protocol keys stay in the archive.
fn message_value(message: Message) -> Value {
    serialize_message(message, false)
}

pub(crate) fn serialize_message(mut message: Message, search: bool) -> Value {
    use base64::{Engine as _, engine::general_purpose::STANDARD};
    let poster = message
        .thumbnail
        .take()
        .filter(|b| !search && b.len() <= 32 * 1024 && b.starts_with(&[0xff, 0xd8, 0xff]));
    if let crate::model::Content::Interactive {
        card: Some(card), ..
    } = &mut message.content
    {
        card.thumbnail = None;
        for child in &mut card.carousel {
            child.thumbnail = None;
        }
    }
    let mut dto = json!(message);
    // Preserve the original media type in SQLCipher for a later USB retry.
    // Without a file or WhatsApp download keys, display an honest placeholder.
    let media = &dto["content"]["media"];
    if !search && media["mime"] == "application/x-mw-backup" && media["path"].is_null() {
        let label = dto["content"]["file_name"]
            .as_str()
            .or_else(|| dto["content"]["kind"].as_str())
            .unwrap_or("attachment");
        let caption = dto["content"]["caption"].as_str().unwrap_or("");
        dto["content"] = json!({"kind":"text","text":format!("[{label} unavailable in backup] {caption}").trim_end()});
        dto["backupMissing"] = json!(true);
    }
    if let Some(jpeg) = poster {
        dto["poster"] = Value::String(STANDARD.encode(jpeg));
    }
    dto
}

pub(crate) fn messages(rows: Vec<Message>) -> Vec<Value> {
    rows.into_iter().map(message_value).collect()
}

// Match ZapFast's encoder. AppKit adds the four-module quiet zone and rounds
// module sizes to whole backing pixels for the selected display.
fn pairing_modules(payload: &str) -> Option<Vec<String>> {
    let code = qrcode::QrCode::new(payload.as_bytes()).ok()?;
    Some(
        code.to_colors()
            .chunks_exact(code.width())
            .map(|row| {
                row.iter()
                    .map(|pixel| {
                        if *pixel == qrcode::Color::Dark {
                            '1'
                        } else {
                            '0'
                        }
                    })
                    .collect()
            })
            .collect(),
    )
}

fn link(status: LinkStatus) -> Value {
    match status {
        LinkStatus::Starting => json!({"type":"Link","state":"Starting"}),
        LinkStatus::Connecting => json!({"type":"Link","state":"Connecting"}),
        LinkStatus::Connected => json!({"type":"Link","state":"Connected"}),
        LinkStatus::LoggedOut => json!({"type":"Link","state":"LoggedOut"}),
        LinkStatus::Disconnected { reason } => {
            json!({"type":"Link","state":"Disconnected","reason":reason})
        }
        LinkStatus::KeyLost(reason) => json!({"type":"Link","state":"KeyLost","reason":reason}),
        LinkStatus::Failed(reason) => json!({"type":"Link","state":"Failed","reason":reason}),
        LinkStatus::Unlinked {
            qr,
            pair_code,
            pairing_phone,
        } => {
            let modules = qr.as_deref().and_then(pairing_modules);
            json!({"type":"Link","state":"Unlinked","modules":modules,"pair_code":pair_code,"pairing_phone":pairing_phone})
        }
    }
}

fn call(c: &CallUpdate) -> Value {
    let group = c.group.as_ref().map(|g| {
        let people: Vec<_> = g
            .participants
            .iter()
            .map(|p| json!({"id":p.id,"joined":p.joined,"video":p.video}))
            .collect();
        json!({"caller":g.caller,"link":g.link,"participants":people})
    });
    json!({
        "generation":c.generation,"chat":c.chat,"direction":format!("{:?}",c.direction),
        "video":c.video,"phase":format!("{:?}",c.phase),"elapsed":c.started.map(|t| t.elapsed().as_secs()),
        "muted":c.muted,"camera_on":c.camera_on,"speaker_muted":c.speaker_muted,"remote_video":c.remote_video,
        "video_requested":c.video_requested,"outcome":c.outcome,"microphone":c.microphone,
        "speaker":c.speaker,"camera":c.camera,"group":group
    })
}

fn pack(p: &StickerPack) -> Value {
    json!({"name":p.name,"dir":p.dir,"stickers":p.stickers,"local":p.local})
}

fn counts(c: crate::archive::chat_export::Counts) -> Value {
    json!({"messages":c.messages,"files":c.files,"missing":c.missing})
}

fn target(t: InviteTarget) -> Value {
    match t {
        InviteTarget::Link(code) => json!({"code":code}),
        InviteTarget::Message { chat, id } => json!({"chat":chat,"id":id}),
    }
}

impl Handle {
    fn event(&mut self, event: E) -> Option<Value> {
        Some(match event {
            E::Link(s) => {
                if matches!(s, LinkStatus::LoggedOut) {
                    self.gifs.clear();
                    self.uploads.clear();
                    self.frames = [None, None];
                    self.peers.clear();
                    self.receipts_disabled = false;
                }
                link(s)
            }
            E::Me {
                id,
                lid,
                name,
                about,
            } => json!({"type":"Me","id":id,"lid":lid,"name":name,"about":about}),
            E::Chats(chats) => {
                json!({"type":"Chats","items":chats.iter().map(chat_value).collect::<Vec<_>>()})
            }
            E::ChatUpdated(chat) => json!({"type":"ChatUpdated","item":chat_value(&chat)}),
            E::Messages {
                chat,
                messages: rows,
                older,
                complete,
            } => {
                json!({"type":"Messages","chat":chat,"messages":messages(rows),"older":older,"complete":complete})
            }
            E::MessageUpdated(m) => json!({"type":"MessageUpdated","item":message_value(*m)}),
            E::Incoming {
                chat,
                message,
                notify,
            } => {
                json!({"type":"Incoming","chat":chat,"message":message_value(*message),"notify":notify})
            }
            E::ReadElsewhere {
                chat,
                ids,
                read_through,
            } => json!({"type":"ReadElsewhere","chat":chat,"ids":ids,"read_through":read_through}),
            E::ChatRemoved { chat } => json!({"type":"ChatRemoved","chat":chat}),
            E::ChatCleared { chat, through } => {
                json!({"type":"ChatCleared","chat":chat,"through":through})
            }
            E::MessageDeleted { chat, id } => json!({"type":"MessageDeleted","chat":chat,"id":id}),
            E::SearchHits {
                query,
                messages: rows,
            } => json!({"type":"SearchHits","query":query,"messages":messages(rows)}),
            E::ChatHits {
                chat,
                query,
                from,
                until,
                messages: rows,
                truncated,
            } => {
                json!({"type":"ChatHits","chat":chat,"query":query,"from":from,"until":until,"messages":messages(rows),"truncated":truncated})
            }
            E::Contacts(contacts) => {
                let items:Vec<_>=contacts.iter().map(|c|json!({"id":c.id,"full_name":c.full_name,"first_name":c.first_name,"push_name":c.push_name,"saved":c.saved})).collect();
                json!({"type":"Contacts","items":items})
            }
            E::ContactFailed { request, error } => {
                json!({"type":"ContactFailed","request":request,"error":error})
            }
            E::ContactReady { request, id, name } => {
                json!({"type":"ContactReady","request":request,"id":id,"name":name})
            }
            E::Typing {
                chat,
                sender,
                activity,
            } => {
                json!({"type":"Typing","chat":chat,"sender":sender,"activity":activity.map(|x|format!("{x:?}"))})
            }
            E::Presence {
                id,
                online,
                last_seen,
            } => json!({"type":"Presence","id":id,"online":online,"last_seen":last_seen}),
            E::Avatar {
                id,
                full,
                path,
                changed,
            } => json!({"type":"Avatar","id":id,"full":full,"path":path,"changed":changed}),
            E::Drafts(items) => json!({"type":"Drafts","items":items}),
            E::Labels(items) => json!({"type":"Labels","items":items}),
            E::Stars { chat, ids } => json!({"type":"Stars","chat":chat,"ids":ids}),
            E::StarChanged {
                chat,
                message,
                starred,
                local,
            } => {
                json!({"type":"StarChanged","chat":chat,"message":message,"starred":starred,"local":local})
            }
            E::StarredList(list) => {
                let items: Vec<_> = list
                    .into_iter()
                    .map(|s| json!({"message":message_value(s.message),"starred_at":s.starred_at}))
                    .collect();
                json!({"type":"StarredList","items":items})
            }
            E::Pins { chat, items } => {
                let rows:Vec<_>=items.iter().map(|p|json!({"id":p.id,"pinned_at":p.pinned_at,"expires_at":p.expires_at,"text":p.text,"from_me":p.from_me,"sent_at":p.sent_at})).collect();
                json!({"type":"Pins","chat":chat,"items":rows})
            }
            E::PinChanged {
                chat,
                message,
                duration,
            } => {
                json!({"type":"PinChanged","chat":chat,"message":message,"duration":duration.map(|d|format!("{d:?}"))})
            }
            E::PinLimit(item) => json!({"type":"PinLimit","item":item}),
            E::Receipts(r) => {
                let recipients:Vec<_>=r.recipients.iter().map(|p|json!({"id":p.id,"expected":p.expected,"delivered_at":p.delivered_at,"read_at":p.read_at,"played_at":p.played_at})).collect();
                json!({"type":"Receipts","item":{"chat":r.chat,"message":r.message,"recipients":recipients}})
            }
            E::ReceiptsPrivacy { disabled } => {
                self.receipts_disabled = disabled;
                json!({"type":"ReceiptsPrivacy","disabled":disabled})
            }
            E::AccountPrivacy { values, failed } => {
                let choices: Vec<_> = values
                    .iter()
                    .map(|(k, c)| [format!("{k:?}"), format!("{c:?}")])
                    .collect();
                json!({"type":"AccountPrivacy","values":choices,"failed":failed})
            }
            E::AccountPrivacySaved { kind } => {
                json!({"type":"AccountPrivacySaved","kind":format!("{kind:?}")})
            }
            E::AccountPrivacyFailed { kind } => {
                json!({"type":"AccountPrivacyFailed","kind":format!("{kind:?}")})
            }
            E::Blocklist { state, error } => {
                json!({"type":"Blocklist","state":{"ids":state.ids,"loading":state.loading,"failed":state.failed,"pending":state.pending},"error":error.map(|e|format!("{e:?}"))})
            }
            E::BlocklistMapped {
                from,
                to,
                chats,
                state,
            } => {
                json!({"type":"BlocklistMapped","from":from,"to":to,"chats":chats.iter().map(chat_value).collect::<Vec<_>>(),"state":{"ids":state.ids,"loading":state.loading,"failed":state.failed,"pending":state.pending}})
            }
            E::LinkPreviewsDisabled(value) => json!({"type":"LinkPreviewsDisabled","value":value}),
            E::LinkPreview { url, preview } => {
                json!({"type":"LinkPreview","url":url,"preview":preview})
            }
            E::InteractiveReplyState {
                chat,
                message,
                pending,
            } => {
                json!({"type":"InteractiveReplyState","chat":chat,"message":message,"pending":pending})
            }
            E::PollCreated { chat, error } => {
                json!({"type":"PollCreated","chat":chat,"error":error})
            }
            E::PollVoted {
                chat,
                message,
                error,
            } => json!({"type":"PollVoted","chat":chat,"message":message,"error":error}),
            E::ForwardLimit {
                from_chat,
                messages,
                limit,
            } => {
                json!({"type":"ForwardLimit","from_chat":from_chat,"messages":messages,"limit":limit})
            }
            E::HistoryUnavailable { chat, error } => {
                json!({"type":"HistoryUnavailable","chat":chat,"error":error})
            }
            E::OlderFetched { chat, more, silent } => {
                json!({"type":"OlderFetched","chat":chat,"more":more,"silent":silent})
            }
            E::Syncing(value) => json!({"type":"Syncing","value":value}),
            E::SyncProgress(item) => json!({"type":"SyncProgress","item":item,"percent":item}),
            E::ChatSharedChanged(chat) => json!({"type":"ChatSharedChanged","chat":chat}),
            E::ChatShared { request, result } => match result {
                Err(error) => json!({"type":"ChatShared","request":request,"error":error}),
                Ok(data) => {
                    let links:Vec<_>=data.links.iter().map(|l|json!({"message":l.message,"timestamp":l.timestamp,"url":l.url,"title":l.title})).collect();
                    json!({"type":"ChatShared","request":request,"chat":data.chat,"media":messages(data.media),"docs":messages(data.docs),"links":links,
                        "media_truncated":data.media_truncated,"docs_truncated":data.docs_truncated,"links_truncated":data.links_truncated})
                }
            },
            E::ChatMedia {
                chat,
                around,
                items,
            } => {
                let rows:Vec<_>=items.iter().map(|m|json!({"id":m.id,"card":m.card,"timestamp":m.timestamp,"video":m.video,"path":m.path,"sender":m.sender,"sender_name":m.sender_name})).collect();
                json!({"type":"ChatMedia","chat":chat,"around":around,"items":rows})
            }
            E::Media {
                card,
                chat,
                message,
                result,
            } => {
                json!({"type":"Media","card":card,"chat":chat,"message":message,"path":result.as_ref().ok(),"error":result.as_ref().err()})
            }
            E::Motion {
                chat,
                message,
                result,
            } => {
                json!({"type":"Motion","chat":chat,"message":message,"path":result.as_ref().ok(),"error":result.as_ref().err()})
            }
            E::DownloadProgress {
                chat,
                message,
                percent,
            } => json!({"type":"DownloadProgress","chat":chat,"message":message,"percent":percent}),
            E::UploadProgress {
                id,
                gate,
                chat,
                name,
                percent,
                seconds_left,
            } => {
                self.uploads.insert(id, gate);
                json!({"type":"UploadProgress","id":id,"chat":chat,"name":name,"percent":percent,"seconds_left":seconds_left})
            }
            E::UploadEnded { id } => {
                self.uploads.remove(&id);
                json!({"type":"UploadEnded","id":id})
            }
            E::Gifs {
                query,
                offset,
                request,
                results,
            } => match results {
                Err(e) => {
                    json!({"type":"Gifs","query":query,"offset":offset,"request":request,"error":e.message,"bad_key":e.bad_key})
                }
                Ok(page) => {
                    if offset == 0 || self.gifs.len() > 1024 {
                        self.gifs.clear();
                    }
                    let mut items = Vec::new();
                    for g in page.gifs {
                        items.push(json!({"id":g.id,"still":g.still,"animated":g.animated,"width":g.width,"height":g.height}));
                        self.gifs.insert(g.id.clone(), g);
                    }
                    json!({"type":"Gifs","query":query,"offset":offset,"request":request,"items":items,"next_offset":page.next_offset})
                }
            },
            E::GifAnimated { id, path } => json!({"type":"GifAnimated","id":id,"path":path}),
            E::Stickers {
                favorites,
                packs,
                recent,
                received,
                emojis,
            } => {
                json!({"type":"Stickers","favorites":favorites,"packs":packs.iter().map(pack).collect::<Vec<_>>(),"recent":recent,"received":received,"emojis":emojis})
            }
            E::StickerPackPreview(result) => match result {
                Ok((p, publisher)) => {
                    json!({"type":"StickerPackPreview","item":pack(&p),"publisher":publisher})
                }
                Err(error) => json!({"type":"StickerPackPreview","error":error}),
            },
            E::ChatExportProgress { request, counts: c } => {
                json!({"type":"ChatExportProgress","request":request,"counts":counts(c)})
            }
            E::ChatExportFinished { request, result } => match result {
                Ok(Some((path, c))) => {
                    json!({"type":"ChatExportFinished","request":request,"path":path,"counts":counts(c)})
                }
                Ok(None) => json!({"type":"ChatExportFinished","request":request,"cancelled":true}),
                Err(error) => json!({"type":"ChatExportFinished","request":request,"error":error}),
            },
            E::StorageStats {
                stats,
                token,
                cleared,
            } => {
                let stats=stats.map(|s|json!({"images":s.images,"image_bytes":s.image_bytes,"videos":s.videos,"video_bytes":s.video_bytes,
                    "stickers":s.stickers,"sticker_bytes":s.sticker_bytes,"other":s.other,"other_bytes":s.other_bytes}));
                json!({"type":"StorageStats","stats":stats,"token":token,"cleared":cleared})
            }
            E::Communities(items) => json!({"type":"Communities","items":items}),
            E::CommunitiesRefreshFailed(item) => {
                json!({"type":"CommunitiesRefreshFailed","item":item})
            }
            E::SubgroupJoined {
                community,
                subgroup,
                error,
            } => {
                json!({"type":"SubgroupJoined","community":community,"subgroup":subgroup,"error":error})
            }
            E::GroupCreated { request, result } => match result {
                Ok(c) => {
                    json!({"type":"GroupCreated","request":request,"chat":c.chat,"unadded":c.unadded})
                }
                Err(e) => {
                    json!({"type":"GroupCreated","request":request,"error":e.message(crate::i18n::detect())})
                }
            },
            E::GroupSaving { chat, saving } => {
                json!({"type":"GroupSaving","chat":chat,"saving":saving})
            }
            E::TimerSaving { chat, saving } => {
                json!({"type":"TimerSaving","chat":chat,"saving":saving})
            }
            E::GroupInviteLink {
                chat,
                reset,
                result,
            } => {
                json!({"type":"GroupInviteLink","chat":chat,"reset":reset,"link":result.as_ref().ok().map(|l|l.as_str()),"error":result.as_ref().err().map(|e|format!("{e:?}"))})
            }
            E::GroupMembersAdded { chat, result } => match result {
                Ok(a) => {
                    let refused: Vec<_> = a
                        .refused
                        .iter()
                        .map(|(id, r)| json!([id, format!("{r:?}")]))
                        .collect();
                    json!({"type":"GroupMembersAdded","chat":chat,"added":a.added,"refused":refused})
                }
                Err(e) => json!({"type":"GroupMembersAdded","chat":chat,"error":format!("{e:?}")}),
            },
            E::GroupPermissionSaved {
                chat,
                permission,
                result,
            } => {
                json!({"type":"GroupPermissionSaved","chat":chat,"permission":format!("{permission:?}"),"error":result.err().map(|e|format!("{e:?}"))})
            }
            E::GroupMemberChanged {
                chat,
                member,
                change,
                result,
            } => {
                json!({"type":"GroupMemberChanged","chat":chat,"member":member,"change":format!("{change:?}"),"error":result.err().map(|e|format!("{e:?}"))})
            }
            E::InvitePreview { target: t, result } => match result {
                Ok(i) => {
                    json!({"type":"InvitePreview","target":target(t),"id":i.id,"subject":i.subject,"description":i.description,"members":i.members,"approval":i.approval})
                }
                Err(error) => json!({"type":"InvitePreview","target":target(t),"error":error}),
            },
            E::InviteJoined { target: t, result } => match result {
                Ok((chat, pending)) => {
                    json!({"type":"InviteJoined","target":target(t),"chat":chat,"pending":pending})
                }
                Err(error) => json!({"type":"InviteJoined","target":target(t),"error":error}),
            },
            E::Statuses(items) => json!({"type":"Statuses","items":items}),
            E::StatusPosted { attempt } => json!({"type":"StatusPosted","attempt":attempt}),
            E::StatusFailed { attempt, error } => {
                json!({"type":"StatusFailed","attempt":attempt,"error":error})
            }
            E::Call(c) => {
                if !c.phase.is_live() {
                    self.cancel = None;
                    self.frames = [None, None];
                    self.peers.clear();
                }
                json!({"type":"Call","item":call(&c)})
            }
            E::PhoneOnlyCall(c) => json!({"type":"PhoneOnlyCall","item":call(&c)}),
            E::CallLog { entries, session } => {
                json!({"type":"CallLog","entries":messages(entries),"session":session})
            }
            E::CallLogClearFailed => json!({"type":"CallLogClearFailed"}),
            E::CallDevices(d) => {
                let microphones: Vec<_> = d
                    .microphones
                    .iter()
                    .map(|a| json!({"id":a.id,"label":a.label}))
                    .collect();
                let speakers: Vec<_> = d
                    .speakers
                    .iter()
                    .map(|a| json!({"id":a.id,"label":a.label}))
                    .collect();
                let cameras: Vec<_> = d
                    .cameras
                    .iter()
                    .map(|a| json!({"id":a.id,"label":a.label}))
                    .collect();
                json!({"type":"CallDevices","item":{"microphones":microphones,"speakers":speakers,"cameras":cameras}})
            }
            E::AccountRemoved => {
                if self.removal != Removal::Requested {
                    return None;
                }
                self.removal = Removal::Confirmed;
                json!({"type":"AccountRemoved"})
            }
            E::ArchiveFailed { archived, failure } => {
                json!({"type":"ArchiveFailed","archived":archived,"failure":format!("{failure:?}")})
            }
            E::SendRefused {
                chat,
                quoting,
                reason,
                unsent,
            } => {
                use crate::backend::Unsent;
                let mut dto = json!({"type":"SendRefused","chat":chat,"quoting":quoting.map(|r|r.id),"reason":format!("{reason:?}")});
                match unsent {
                    Unsent::Text(s) => dto["text"] = json!(s),
                    Unsent::Files {
                        paths,
                        documents,
                        view_once,
                        caption,
                    } => {
                        dto["paths"] = json!(paths);
                        dto["documents"] = json!(documents);
                        dto["view_once"] = json!(view_once);
                        dto["text"] = json!(caption);
                    }
                    _ => {}
                }
                dto
            }
            E::Info(item) => json!({"type":"Info","item":item}),
            E::Error(item) => json!({"type":"Error","item":item}),
            E::ConnectionError(item) => json!({"type":"ConnectionError","item":item}),
            E::PhoneSilent(item) => json!({"type":"PhoneSilent","item":item}),
            E::PhoneAnswered => json!({"type":"PhoneAnswered"}),
            // File pickers and update prompts owned by the egui shell are not used.
            _ => return None,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn recording() -> (
        Handle,
        tokio::sync::mpsc::UnboundedReceiver<C>,
        std::sync::mpsc::Sender<E>,
    ) {
        let (backend, commands, events) = Backend::recording_with_events();
        (Handle::new(backend, None), commands, events)
    }

    // These commands trigger on-demand history transfers, including a
    // separate retry queue for missing poll votes. Older messages come from
    // the local archive or the user's iPhone backup instead.
    #[test]
    fn history_recovery_never_enqueues_network_requests() {
        let (mut h, mut commands, _) = recording();
        for input in [
            json!({"type":"SetHistoryPrefetch","on":true,"focused":"test"}),
            json!({"type":"FetchOlder","chat":"test","explicit":true}),
            json!({"type":"FetchOlder","chat":"test","explicit":false}),
            json!({"type":"ReloadHistory","chat":"test","message":"anchor"}),
            json!({"type":"RefreshPoll","chat":"test","message":"poll"}),
        ] {
            assert!(h.send(&input).is_err());
        }
        assert!(commands.try_recv().is_err());
    }

    #[test]
    fn bridge_only_submits_valid_ui_commands() {
        let (mut h, mut commands, _) = recording();
        for input in [
            json!({"type":"SendText","chat":"test","text":"  "}),
            json!({"type":"CreatePoll","chat":"test","question":"Test","options":["a","a"]}),
            json!({"type":"SendFiles","chat":"test","paths":["relative"]}),
            json!({"type":"SetBlocked","chat":"test"}),
            json!({"type":"SetAccountPrivacy","kind":"ReadReceipts","choice":"Known"}),
            json!({"type":"ChatExportTarget","target":"/tmp/private"}),
            json!({"type":"Sent","chat":"test","id":"1"}),
        ] {
            assert!(h.send(&input).is_err());
        }
        assert!(commands.try_recv().is_err());
        h.send(&json!({"type":"SendText","chat":"test","text":"Hey 👋","quoting":"message"}))
            .unwrap();
        assert!(
            matches!(commands.try_recv(),Ok(C::SendText {chat,text,quoting:Some(q),..})
            if chat=="test" && text=="Hey 👋" && q.id=="message")
        );
        h.send(&json!({"type":"LoadChat","chat":"test","before":[10,"edge"]}))
            .unwrap();
        assert!(
            matches!(commands.try_recv(),Ok(C::LoadChat{before:Some((10,id)),..}) if id=="edge")
        );
        h.send(&json!({"type":"SetMuted","chat":"test","value":true}))
            .unwrap();
        assert!(matches!(commands.try_recv(), Ok(C::SetMuted(_, Some(0)))));
        h.send(&json!({"type":"CreatePoll","chat":"test","question":"Test?","options":["a","b"]}))
            .unwrap();
        assert!(matches!(commands.try_recv(),Ok(C::CreatePoll{draft,..}) if draft.multiple));
    }

    #[test]
    fn ffi_batches_are_owned_and_consumed_once() {
        let (h, mut commands, events) = recording();
        let p = Box::into_raw(Box::new(h)).cast();
        events
            .send(E::Link(LinkStatus::Unlinked {
                qr: Some("test payload".into()),
                pair_code: None,
                pairing_phone: None,
            }))
            .unwrap();
        events.send(E::ReceiptsPrivacy { disabled: true }).unwrap();
        events.send(E::Info("three\0🚀".into())).unwrap();
        unsafe {
            let json = mw_poll(p);
            assert!(!json.is_null());
            let batch: Value = serde_json::from_slice(CStr::from_ptr(json).to_bytes()).unwrap();
            mw_free(json);
            let unlinked = &batch[0];
            assert_eq!(unlinked["type"], "Link");
            assert_eq!(unlinked["state"], "Unlinked");
            assert!(unlinked.get("qr").is_none());
            let rows = unlinked["modules"].as_array().unwrap();
            assert_eq!(rows.len(), 21);
            for row in rows {
                let bits = row.as_str().unwrap();
                assert_eq!(bits.len(), rows.len());
                assert!(bits.bytes().all(|b| matches!(b, b'0' | b'1')));
            }
            let row = |i: usize| rows[i].as_str().unwrap();
            assert!(row(0).starts_with("11111110") && row(0).ends_with("01111111"));
            assert!(row(1).starts_with("10000010") && row(2).starts_with("10111010"));
            assert!(row(20).starts_with("11111110"));
            assert_eq!(batch[2]["item"], "three\0🚀");
            assert!(mw_poll(p).is_null());
            mw_send(
                p,
                c"{\"type\":\"MarkRead\",\"chat\":\"test\",\"receipts\":true}".as_ptr(),
            );
            assert!(matches!(
                commands.try_recv(),
                Ok(C::MarkRead {
                    receipts: false,
                    ..
                })
            ));
            mw_send(p, c"invalid".as_ptr());
            let error = mw_poll(p);
            assert!(!error.is_null());
            let batch: Value = serde_json::from_slice(CStr::from_ptr(error).to_bytes()).unwrap();
            mw_free(error);
            assert_eq!(batch[0]["type"], "Error");
            mw_stop(p);
        }
    }

    #[test]
    fn media_and_message_dtos_preserve_ids_and_bound_posters() {
        let (mut h, _, _) = recording();
        let row: Message = serde_json::from_value(json!({
            "chat":"group", "id":"one", "timestamp":123, "status":"read",
            "from_me":true,"sender":"you","content":{"kind":"image",
            "caption":"Sunrise","media":{"mime":"image/jpeg","size":4096}},
            "reactions":[], "edited":false, "thumbnail":[1,2,3]
        }))
        .unwrap();
        let mut sample = row.clone();
        sample.thumbnail = Some(vec![255, 216, 255]);
        assert_eq!(message_value(sample.clone())["poster"], "/9j/");
        assert!(serialize_message(sample.clone(), true).get("poster").is_none());
        sample.thumbnail = Some(vec![255; 33 * 1024]);
        assert!(message_value(sample).get("poster").is_none());
        let mut event = h
            .event(E::Messages {
                chat: "group".into(),
                messages: vec![row],
                older: true,
                complete: false,
            })
            .unwrap();
        omit_nulls(&mut event);
        let media = &event["messages"][0];
        assert_eq!(media["content"]["kind"], "image");
        assert_eq!(media["id"], "one");
        assert!(media.get("thumbnail").is_none());
        let result = h
            .event(E::Media {
                card: None,
                chat: "group".into(),
                message: "one".into(),
                result: Ok("/tmp/example.jpg".into()),
            })
            .unwrap();
        assert_eq!(result["path"], "/tmp/example.jpg");
        assert_eq!(result["message"], media["id"]);
    }

    #[test]
    fn refused_batch_restores_caption_and_flags() {
        let (mut h, _, _) = recording();
        let event = h
            .event(E::SendRefused {
                chat: "c".into(),
                quoting: None,
                reason: crate::backend::Refusal::Offline,
                unsent: crate::backend::Unsent::Files {
                    paths: vec![PathBuf::from("/synthetic/file.png")],
                    documents: false,
                    view_once: true,
                    caption: Some("caption".into()),
                },
            })
            .unwrap();
        assert_eq!(event["text"], "caption");
        assert_eq!(event["paths"][0], "/synthetic/file.png");
        assert_eq!(event["view_once"], true);
        assert_eq!(event["documents"], false);
    }
    #[test]
    fn grouped_video_keeps_sender_and_owns_each_snapshot() {
        let (h, _, events) = recording();
        let p = Box::into_raw(Box::new(h)).cast();
        let frame = |r| {
            Some(Arc::new(egui::ColorImage::from_rgba_unmultiplied(
                [1, 1],
                &[r, 5, 8, 255],
            )))
        };
        events
            .send(E::CallVideo {
                remote: frame(2),
                from: Some("first".into()),
                local: None,
            })
            .unwrap();
        events
            .send(E::CallVideo {
                remote: frame(3),
                from: Some("last".into()),
                local: None,
            })
            .unwrap();
        events
            .send(E::CallVideo {
                remote: None,
                from: None,
                local: frame(4),
            })
            .unwrap();
        unsafe {
            let bytes = mw_poll(p);
            assert!(!bytes.is_null());
            let events: Value = serde_json::from_slice(CStr::from_ptr(bytes).to_bytes()).unwrap();
            mw_free(bytes);
            assert_eq!(
                events,
                json!([{"type":"CallVideo","from":"last","local":true,"remote":true,"peers":["first","last"]}])
            );
            for (sender, value) in [(c"first", 2), (c"last", 3)] {
                let (mut w, mut h) = (0, 0);
                let data = mw_peer_frame(p, sender.as_ptr(), &mut w, &mut h);
                assert!(!data.is_null());
                assert_eq!(*data, value);
                mw_free_frame(data, w, h);
                assert!(mw_peer_frame(p, sender.as_ptr(), &mut w, &mut h).is_null());
            }
            for local in [false, true] {
                let (mut w, mut h) = (0, 0);
                let data = mw_frame(p, local, &mut w, &mut h);
                assert!(!data.is_null());
                assert_eq!((w, h), (1, 1));
                assert_eq!(*data, if local { 4 } else { 3 });
                mw_free_frame(data, w, h);
                assert!(mw_frame(p, local, &mut w, &mut h).is_null());
            }
            mw_stop(p);
        }
    }

    #[test]
    fn removal_needs_explicit_confirmation_and_leaves_siblings_untouched() {
        use std::os::unix::fs::symlink;
        struct Temp(PathBuf);
        impl Drop for Temp {
            fn drop(&mut self) {
                let _ = fs::remove_dir_all(&self.0);
            }
        }
        let unique = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir = std::env::temp_dir().join(format!("mw-removal-{}-{unique}", std::process::id()));
        fs::create_dir(&dir).unwrap();
        let tmp = Temp(dir.canonicalize().unwrap());
        let accounts = &tmp.0;
        let root = accounts.join("00000000-0000-0000-0000-000000000001");
        let other = accounts.join("00000000-0000-0000-0000-000000000002");
        let link = accounts.join("00000000-0000-0000-0000-000000000003");
        for account in [&root, &other] {
            fs::create_dir(account).unwrap();
            fs::create_dir(account.join("state")).unwrap();
            fs::create_dir(account.join("cache")).unwrap();
            fs::write(account.join("state/archive.db"), b"fixture").unwrap();
            fs::write(account.join(".lock"), b"").unwrap();
        }
        symlink(&root, &link).unwrap();
        assert!(AccountScope::capture(&link, accounts).is_none());
        assert!(AccountScope::capture(accounts, accounts).is_none());
        assert!(AccountScope::capture(&other, &root).is_none());
        assert!(!AccountScope::valid_root(
            &root,
            &AccountScope::base().unwrap()
        ));
        assert!(
            unsafe { mw_start(CString::new(root.to_str().unwrap()).unwrap().as_ptr()) }.is_null()
        );
        let archive = root.join("state/archive.db");
        let (mut h, mut commands, _) = recording();
        h.scope = AccountScope::capture(&root, accounts);
        assert!(h.scope.is_some());
        assert!(h.event(E::AccountRemoved).is_none());
        assert!(
            h.send(&json!({"type":"RemoveAccount","root":other}))
                .is_err()
        );
        h.send(&json!({"type":"Unlink"})).unwrap();
        assert!(matches!(commands.try_recv(), Ok(C::Unlink)));
        h.event(E::Link(LinkStatus::LoggedOut));
        assert!(!h.finish_removal(
            accounts,
            |_| panic!("accessed key"),
            |_| panic!("deleted key")
        ));
        assert!(archive.exists());
        let (mut h, mut commands, _) = recording();
        h.scope = AccountScope::capture(&root, accounts);
        h.send(&json!({"type":"RemoveAccount"})).unwrap();
        assert!(matches!(commands.try_recv(), Ok(C::RemoveAccount)));
        assert!(!h.finish_removal(
            accounts,
            |_| panic!("accessed key"),
            |_| panic!("deleted key")
        ));
        assert!(archive.exists());
        let scope = AccountScope::capture(&root, accounts).unwrap();
        fs::rename(root.join("cache"), root.join("hold")).unwrap();
        symlink(&other, root.join("cache")).unwrap();
        assert!(!scope.clear(
            accounts,
            |_| panic!("accessed key"),
            |_| panic!("deleted key")
        ));
        fs::remove_file(root.join("cache")).unwrap();
        fs::rename(root.join("hold"), root.join("cache")).unwrap();
        symlink(&other, root.join("cache/sibling")).unwrap();
        let (mut h, mut commands, _) = recording();
        h.scope = Some(scope);
        h.send(&json!({"type":"RemoveAccount"})).unwrap();
        assert!(matches!(commands.try_recv(), Ok(C::RemoveAccount)));
        assert!(h.event(E::AccountRemoved).is_some());
        assert!(h.finish_removal(
            accounts,
            |path| {
                assert!(matches!(commands.try_recv(), Ok(C::Shutdown)));
                assert_eq!(path, archive);
                assert!(path.exists());
                Some("fixture key".into())
            },
            |key| {
                assert!(!archive.exists());
                key == "fixture key"
            }
        ));
        assert!(!root.exists());
        assert_eq!(
            fs::read(other.join("state/archive.db")).unwrap(),
            b"fixture"
        );
    }

    #[test]
    fn invalid_arguments_do_not_start_an_account() {
        unsafe {
            assert!(mw_start(ptr::null()).is_null());
            assert!(mw_start(c"relative".as_ptr()).is_null());
            assert!(mw_poll(ptr::null_mut()).is_null());
            mw_send(ptr::null_mut(), ptr::null());
            mw_free(ptr::null_mut());
            mw_stop(ptr::null_mut());
        }
    }
}

// A single bounded page at a time. Waiting on the import thread leaves the
// handle queue available for live events, calls, lock and shutdown.
type PhoneTicket = std::sync::mpsc::Receiver<Value>;

#[unsafe(no_mangle)]
pub unsafe extern "C" fn mw_phone_submit(
    handle: *mut std::ffi::c_void,
    raw: *const c_char,
) -> *mut std::ffi::c_void {
    catch_unwind(AssertUnwindSafe(|| {
        let h = unsafe { handle.cast::<Handle>().as_mut() }?;
        if raw.is_null() || h.scope.is_none() || h.removal != Removal::Idle {
            return None;
        }
        let bytes = unsafe { CStr::from_ptr(raw) }.to_bytes();
        if bytes.len() > 16 * 1024 * 1024 {
            return None;
        }
        let request = serde_json::from_slice(bytes).ok()?;
        let (reply, ticket) = std::sync::mpsc::channel();
        h.backend.send(C::MacPhone { request, reply });
        Some(Box::into_raw(Box::new(ticket)).cast())
    }))
    .ok()
    .flatten()
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn mw_phone_wait(ticket: *mut std::ffi::c_void) -> *mut c_char {
    if ticket.is_null() {
        return ptr::null_mut();
    }
    catch_unwind(|| {
        let rx = unsafe { Box::from_raw(ticket.cast::<PhoneTicket>()) };
        let mut value = rx.recv().ok()?;
        // History pages use the same wire format as the live message stream.
        omit_nulls(&mut value);
        CString::new(serde_json::to_vec(&value).ok()?)
            .ok()
            .map(CString::into_raw)
    })
    .ok()
    .flatten()
    .unwrap_or(ptr::null_mut())
}
