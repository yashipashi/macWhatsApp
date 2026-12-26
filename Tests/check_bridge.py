#!/usr/bin/env python3
"""Type-check the native adapter against declarations from the vendored source.

This is a narrow, offline unit test. The generated crate includes only the
Command/Event variants used by mac_bridge.rs. Network, Opus, windowing and
keyring entry points are unavailable in the test process. A complete build
must also run cargo test --locked --lib mac_bridge::tests in build/zapfast-main.
"""

from pathlib import Path
import hashlib
import os
import re
import shutil
import subprocess
import sys

PROJECT = Path(__file__).resolve().parent.parent
UPSTREAM = PROJECT / "build/zapfast-main/src"
HARNESS = PROJECT / "build/adapter-tests"
SOURCE = HARNESS / "src"


def read(module):
    return (UPSTREAM / (module + ".rs")).read_text()


def declarations(module, names):
    """Extract whole pinned, top-level declarations including Serde attributes."""
    source = read(module)
    parts = []
    for name in names.split():
        if name.startswith("@"):
            regex = r"^impl " + name[1:] + r" \{.*?^\}"
        else:
            regex = (
                r"^(?:#\[[^\n]+\]\n)*pub (?:enum|struct) "
                + name
                + r"(?: \{.*?^\}|\([^\n]*\);)"
            )
        match = re.search(regex, source, flags=re.S | re.M)
        if not match:
            sys.exit(f"Missing declaration in {module}.rs for {name}")
        parts.append(match[0])
    return "\n".join(parts) + "\n"


def variants(adapter, name, alias, extra=()):
    used = set(re.findall(r"\b" + alias + r"::(\w+)", adapter)) | set(extra)
    source = re.sub(r"^\s*///[^\n]*\n", "\n", declarations("backend", name), flags=re.M)
    parts = ["#[derive(Debug)]", f"pub enum {name} {{"]
    for variant in re.finditer(r"^    (\w+)(?:,|\([^\n]*\),| \{.*?^    \},)", source, re.S | re.M):
        if variant[1] in used:
            used.remove(variant[1])
            parts.append(variant[0])
    if used:
        sys.exit(f"Missing {name} variants: {sorted(used)}")
    print(f"Checked {len(parts) - 2} {name} variants", flush=True)
    return "\n".join(parts + ["Unused,", "}", ""])


def extract(module, pattern):
    match = re.search(pattern, read(module), flags=re.S | re.M)
    if not match:
        sys.exit(f"Declaration changed in {module}.rs: {pattern}")
    return match[0] + "\n"


def support(adapter):
    # These shims exist only here. They never enter the production library.
    parts = [
        """#![allow(dead_code, unused_imports)]
use serde::{Serialize,Deserialize};
use std::{path::PathBuf,time::Instant,sync::Arc};
mod proxy {
    pub fn https_ready(){unreachable!()}
    pub struct Proxy;
    impl Proxy {pub fn parse(_: &str)->Result<Self,String>{unreachable!()}}
}
mod voice {
    pub const LONGEST_CLIP_SECONDS:u64=3600;
    pub const RATE:u32=48000;
    pub fn decode(_: &[u8])->Result<Vec<f32>,String>{unreachable!()}
}
mod egui {
    #[derive(Debug)]pub struct Color32([u8;4]);
    impl Color32 {pub fn to_array(&self)->[u8;4]{self.0}}
    #[derive(Debug)]pub struct ColorImage {pub pixels:Vec<Color32>,pub size:[usize;2]}
    impl ColorImage {
        pub fn resolution(&self)->[usize;2] {self.size}
        pub fn pixels(&self)->&[Color32] {&self.pixels}
        pub fn from_rgba_unmultiplied(size:[usize;2], bytes:&[u8])->Self {
            let pixels=bytes.chunks_exact(4).map(|rgba|Color32(rgba.try_into().unwrap())).collect();
            Self {pixels,size}
        }
    }
}
mod paths {use super::*; use crate::model::AccountId;""",
        declarations("paths", "AccountDirs AppDirs"),
        "impl AppDirs {",
        extract("paths", r"^    pub fn under\(.*?^    \}"),
        extract("paths", r"^    pub fn as_account\(.*?^    \}"),
        """
}
impl AccountDirs { pub fn ensure(&self)->std::io::Result<()>{unreachable!()} }
}
mod i18n {use super::*;""",
        declarations("i18n", "Locale"),
        "pub fn detect()->Locale {Locale::default()} }",
        "mod settings {use super::*;",
        declarations("settings", "NotificationSound DevicePreferences"),
        "}",
        "mod model {use super::*; pub type ChatId=String;",
        declarations("model", """
            AccountId @AccountId ChatActivity ReplyTarget ChatKind Label CommunitySubgroup
            CommunityInfo Chat GroupSettings LastMessage Delivery Message MentionRef LinkPreview
            ComposedPreview ChatLink ChatMedia Quoted Reaction Content CallStatus OnceMedia
            InteractiveCard InteractiveDocument InteractiveButton InteractiveAction InteractiveOption
            PollState PollVoter PollDraft PollRefusal @PollDraft MediaItem Media Motion StorageStats
            MediaState UploadGate @UploadGate Contact StatusUpdate CallDirection StickerCrop
            StickerPack GifError GifPage Gif Recipient MessageReceipts InviteTarget InviteInfo PinDuration
        """),
        extract("model", r"^impl std::fmt::Display for PollRefusal \{.*?^\}"),
        extract("model", r"^impl std::fmt::Display for AccountId \{.*?^\}"),
        "}",
        "mod group_admin {use super::model::*; use std::fmt;",
        declarations("group_admin", "Permission MemberChange InviteLink @InviteLink Refusal Added Failure"),
        extract("group_admin", r"^impl fmt::Debug for InviteLink \{.*?^\}"),
        "impl Permission {",
        extract("group_admin", r"pub const ALL: .*?\];"),
        "}}",
        "mod calls {use super::*;use super::model::*;pub use super::model::CallStatus as CallOutcome;",
        declarations("calls", """
            CallPhase @CallPhase SilenceReason PeerAudio CallUpdate GroupCall Participant AudioDevice
            CameraDevice DeviceList DeviceKind LostDevice
        """),
        "pub fn next_generation()->u64{1} }",
        "mod blocking {use super::model::ChatId;use std::collections::HashSet;",
        declarations("blocking", "Failure Blocklist"),
        "}",
        "mod privacy {",
        declarations("privacy", "PrivacyChoice PrivacyKind"),
        "impl PrivacyKind {",
        extract("privacy", r"pub const ALL: .*?\];"),
        extract("privacy", r"pub fn choices\(.*?^    \}"),
        "}}",
        "mod new_group {use super::model::ChatId;",
        declarations("new_group", "Created CreateFailure"),
        "impl CreateFailure{pub fn message(self,_:crate::i18n::Locale)->String{unreachable!()}} }",
        """mod archive {
        pub fn archive_key_identity(_: &std::path::Path)->Result<String,()> {unreachable!()}
        pub fn forget_archive_key(_: &str)->Result<(),()> {unreachable!()}""",
        declarations("archive/stars", "Starred"),
        declarations("archive/pins", "Pinner Pinned"),
        "pub mod chat_export {",
        declarations("archive/chat_export", "Counts"),
        "}}",
        """mod fastframe_shell {
             #[derive(Clone, Debug, Default)] pub struct Waker;
             impl Waker { pub fn wake(&self) { unreachable!() } }
        }
        mod mac_waker;
        mod backend {use super::*;use super::model::*;use tokio::sync::mpsc;""",
        extract("backend", r"pub type PageKey = .*?;"),
        declarations("backend", "LinkStatus ArchiveFailure Unsent Refusal Backend"),
        variants(adapter, "Command", "C", ["Shutdown"]),
        variants(adapter, "Event", "E"),
        """pub use crate::mac_waker::Waker;
impl Backend {
    pub fn spawn(_:crate::paths::AccountDirs,_:crate::i18n::Locale,_:Waker)->Self{unreachable!()}
    pub fn send(&self,command:Command){let _=self.commands.send(command);}""",
    ]
    for name in ("detached", "recording_with_events", "poll", "take_startup", "shutdown",
                 "request_shutdown", "wait_for_shutdown"):
        function = extract("backend", r"^    pub(?:\(crate\))? fn " + name + r"\(.*?^    \}")
        parts.append(function.replace("log::warn!", "eprintln!").replace("Duration::", "std::time::Duration::"))
    parts.append("}}\nmod mac_bridge;")
    return "\n".join(parts)


def main():
    subprocess.run(["bash", "Bridge/prepare.sh"], cwd=PROJECT, check=True)
    adapter = read("mac_bridge")
    SOURCE.mkdir(parents=True, exist_ok=True)
    crate = PROJECT / "Tests/Adapter/qrcode-0.14.1.crate"
    expected = "d68782463e408eb1e668cf6152704bd856c78c5b6417adaee3203d8f4c1fc9ec"
    if hashlib.sha256(crate.read_bytes()).hexdigest() != expected:
        sys.exit("qrcode 0.14.1 failed SHA-256 verification")
    subprocess.run(["tar", "-xzf", str(crate)], cwd=HARNESS, check=True)
    for name in ("Cargo.toml", "Cargo.lock"):
        shutil.copyfile(PROJECT / "Tests/Adapter" / name, HARNESS / name)
    (SOURCE / "lib.rs").write_text(support(adapter))
    (SOURCE / "mac_waker.rs").write_text(read("mac_waker").replace("fastframe_shell::", "crate::fastframe_shell::"))
    shutil.copyfile(PROJECT / "Tests/QR.json", SOURCE / "QR.json")
    adapter = adapter.replace("use crate::{", "use crate::egui;\nuse crate::{", 1)
    (SOURCE / "mac_bridge.rs").write_text(adapter + """
// This test-only handle has no access to files, accounts, or transport.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn mw_fixture_wake(source: *mut std::ffi::c_void) {
    let signal = unsafe { Waker::native(source) };
    let worker = signal.clone();
    drop(signal);
    std::thread::spawn(move || {
        for _ in 0..16 { worker.wake(); }
    }).join().unwrap();
}
#[unsafe(no_mangle)]
pub extern "C" fn mw_fixture() -> *mut std::ffi::c_void {
    let (backend, _commands, events) = Backend::recording_with_events();
    events.send(E::Link(LinkStatus::Unlinked {
        qr: Some("synthetic-local-test-data".into()),
        pair_code: None,
        pairing_phone: None,
    })).unwrap();
    events.send(E::Info("Native 👋".into())).unwrap();
    Box::into_raw(Box::new(Handle::new(backend, None))).cast()
}
// A synthetic command receiver acknowledges the exact JSON page. The
// sentinel account scope never names a user directory or opens a database.
#[unsafe(no_mangle)]
pub extern "C" fn mw_phone_fixture() -> *mut std::ffi::c_void {
    let (backend, mut commands, _events) = Backend::recording_with_events();
    std::thread::spawn(move || {
        if let Some(C::MacPhone { request, reply }) = commands.blocking_recv() {
            let _ = reply.send(request);
        }
    });
    let mut h = Handle::new(backend, None);
    h.scope = Some(AccountScope { root: PathBuf::new(), directories: [(0,0);3] });
    Box::into_raw(Box::new(h)).cast()
}
#[test]
fn pairing_matrix_matches_the_appkit_test_fixture() {
    let expected: Vec<String> = serde_json::from_str(include_str!("QR.json")).unwrap();
    assert_eq!(pairing_modules("synthetic-local-test-data").unwrap(), expected);
}
""")
    env = dict(os.environ)
    cache = PROJECT.parent / "work" / "cargo"
    if cache.is_dir():
        env.setdefault("CARGO_HOME", str(cache))
    if not shutil.which("cargo") and shutil.which("rustup"):
        root = subprocess.check_output(["rustup", "run", "stable", "rustc", "--print", "sysroot"], text=True).strip()
        env["PATH"] = str(Path(root) / "bin") + os.pathsep + env.get("PATH", "")
    env["CARGO_TARGET_DIR"] = str(HARNESS / "target")
    command = ["cargo", "test", "--locked", "--lib"]
    if "--fetch" not in sys.argv:
        command.append("--offline")
    subprocess.run(command, cwd=HARNESS, env=env, check=True)
    subprocess.run(["cargo","rustc","--locked","--offline","--lib","--crate-type=cdylib"],
                   cwd=HARNESS, env=env, check=True)


if __name__ == "__main__":
    main()
