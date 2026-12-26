//! The macOS shell drives the same verifier, rate limiter and verified release
//! installer as ZapFast. Neither the upstream app nor its signing key is valid
//! for replacing this fork. A publisher must supply both at build time.
use fastframe_update::{MacConfig, MacTarget, ReqwestTransport, UpdateConfig, Updater};
use std::ffi::{CStr, CString, c_char};
use std::panic::catch_unwind;
use std::ptr;
use std::sync::Mutex;

fn string_out(f: impl FnOnce() -> Option<String> + std::panic::UnwindSafe) -> *mut c_char {
    catch_unwind(f)
        .ok()
        .flatten()
        .and_then(|s| CString::new(s).ok())
        .map_or(ptr::null_mut(), CString::into_raw)
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn mw_lock_create(raw: *const c_char) -> *mut c_char {
    string_out(|| {
        if raw.is_null() {
            return None;
        }
        let pass = unsafe { CStr::from_ptr(raw) }.to_str().ok()?;
        (pass.chars().count() >= crate::app_lock::MIN_PASSWORD_CHARS)
            .then(|| crate::app_lock::verifier(pass))
    })
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn mw_lock_verify(stored: *const c_char, raw: *const c_char) -> bool {
    if stored.is_null() || raw.is_null() {
        return false;
    }
    catch_unwind(|| {
        let Ok(s) = unsafe { CStr::from_ptr(stored) }.to_str() else {
            return false;
        };
        let Ok(p) = unsafe { CStr::from_ptr(raw) }.to_str() else {
            return false;
        };
        crate::app_lock::verifies(s, p)
    })
    .unwrap_or(false)
}
#[unsafe(no_mangle)]
pub extern "C" fn mw_lock_wait(failures: u32) -> u64 {
    crate::app_lock::wait_after(failures).as_secs()
}

const REPOSITORY: Option<&str> = option_env!("MW_UPDATE_REPOSITORY");
const CONFIG: UpdateConfig = UpdateConfig {
    macos: MacConfig {
        bundle_ids: &["org.macWhatsApp.native"],
        executable_names: &["macWhatsApp"],
        legacy_bundle_names: &[],
    },
    mac_target: MacTarget::Arm64Only,
    publisher_key: option_env!("MW_UPDATE_PUBLIC_KEY"),
    ..UpdateConfig::new(
        match REPOSITORY {
            Some(r) => r,
            None => "",
        },
        "macWhatsApp",
        "macwhatsapp",
        include!("mac_version.rs"),
    )
};
static RECEIPT: Mutex<Option<fastframe_update::Launch>> = Mutex::new(None);
static PREPARED: Mutex<Option<fastframe_update::Prepared>> = Mutex::new(None);

#[unsafe(no_mangle)]
pub extern "C" fn mw_update_enabled() -> bool {
    REPOSITORY.is_some_and(|r| !r.eq_ignore_ascii_case("crmne/zapfast"))
        && CONFIG.publisher_key.is_some()
        && CONFIG.validate().is_ok()
}

#[unsafe(no_mangle)]
pub extern "C" fn mw_update_start() {
    if mw_update_enabled() {
        let launch = fastframe_update::intercept(&CONFIG);
        if let Ok(mut state) = RECEIPT.lock() {
            *state = Some(launch);
        }
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn mw_update_ready() -> bool {
    let Ok(mut state) = RECEIPT.lock() else {
        return false;
    };
    let Some(launch) = state.take() else {
        return true;
    };
    launch.error.is_none() && launch.receipt.is_none_or(|r| r.acknowledge().is_ok())
}

fn updater() -> anyhow::Result<Updater> {
    anyhow::ensure!(mw_update_enabled(), "No native release channel");
    crate::proxy::https_ready();
    let mut builder = reqwest::blocking::Client::builder();
    if let Some(proxy) = crate::proxy::reqwest_proxy().map_err(anyhow::Error::msg)? {
        builder = builder.proxy(proxy);
    }
    Ok(Updater::new(CONFIG, ReqwestTransport::new(builder)?))
}

// Called serially on a background thread. Return only the verified version
// or the empty string if current. Never pass server diagnostics to a user.
#[unsafe(no_mangle)]
pub extern "C" fn mw_update_fetch(download: bool) -> *mut c_char {
    string_out(|| {
        let client = updater().ok()?;
        let mut staged = PREPARED.lock().ok()?;
        if let Some(ready) = staged.as_ref() {
            return Some(ready.version().to_owned());
        }
        if let Some(ready) = client.kept().ok().flatten() {
            let version = ready.version().to_owned();
            *staged = Some(ready);
            return Some(version);
        }
        let Some(release) = client.check().ok()? else {
            return Some(String::new());
        };
        let verified = client.verify(&release).ok()?;
        client.installable(&verified).ok()?;
        if download {
            *staged = Some(client.download(&release, |_, _| {}).ok()?);
        }
        Some(release.version)
    })
}
#[unsafe(no_mangle)]
pub extern "C" fn mw_update_install() -> bool {
    catch_unwind(|| {
        let Ok(client) = updater() else {
            return false;
        };
        let Some(prepared) = PREPARED.lock().ok().and_then(|mut v| v.take()) else {
            return false;
        };
        client.handoff(prepared, vec![]).is_ok()
    })
    .unwrap_or(false)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn native_identity_is_distinct_and_channel_must_be_signed() {
        assert_eq!(CONFIG.macos.bundle_ids, &["org.macWhatsApp.native"]);
        assert_ne!(CONFIG.repository, crate::updates::CONFIG.repository);
        if CONFIG.publisher_key.is_none() || REPOSITORY.is_none() {
            assert!(!mw_update_enabled());
            assert!(mw_update_fetch(true).is_null());
            assert!(!mw_update_install());
        }
        UpdateConfig {
            repository: "example/native",
            publisher_key: Some("0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"),
            ..CONFIG
        }
        .validate()
        .unwrap();
    }
    #[test]
    fn desktop_lock_roundtrip() {
        unsafe {
            assert!(mw_lock_create(c"short".as_ptr()).is_null());
            let v = mw_lock_create(c"abcdefg".as_ptr());
            assert!(!v.is_null());
            assert!(mw_lock_verify(v, c"abcdefg".as_ptr()));
            assert!(!mw_lock_verify(v, c"abcdef!".as_ptr()));
            crate::mac_bridge::mw_free(v);
        }
        assert_eq!(mw_lock_wait(3), 1);
        assert_eq!(mw_lock_wait(300), 30);
    }
}
