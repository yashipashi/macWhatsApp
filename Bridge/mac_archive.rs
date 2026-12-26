//! Use the authenticated native archive reader only for existing encrypted archives.
//! Creation, plaintext migration and explicit account removal retain the upstream paths.
use anyhow::Result;
use std::{ffi::{CString, c_char}, sync::OnceLock};
use zeroize::Zeroizing;

type Reader = extern "C" fn(*const c_char, *mut u8) -> i32;
static READER: OnceLock<Reader> = OnceLock::new();

#[unsafe(no_mangle)]
pub extern "C" fn mw_set_archive_reader(reader: Reader) -> bool {
    READER.set(reader).is_ok()
}

pub(crate) fn reader() -> Option<Reader> {
    READER.get().copied()
}

pub(crate) fn existing_key(reader: Reader, identity: &str) -> Result<Zeroizing<[u8; 32]>> {
    let identity = CString::new(identity)?;
    let mut bytes = Zeroizing::new([0u8; 32]);
    match reader(identity.as_ptr(), bytes.as_mut_ptr()) {
        0 => Ok(bytes),
        1 => anyhow::bail!("The archive is encrypted but its OS keyring key is missing. Restore the original keyring; the archive has not been changed"),
        // Keep these codes in sync with MWArchiveReadResult. Only code 1
        // means missing. Never turn denied access into a lost-key event.
        3 => anyhow::bail!("The archive reader is outside this Mac login session. Reopen the signed app from Finder."),
        4 => anyhow::bail!("Keychain access was declined or cancelled. Select Retry when you’re ready to approve the archive reader."),
        5 => anyhow::bail!("The archive reader couldn’t use the login Keychain. Unlock your Mac and login Keychain, then select Retry."),
        6 => anyhow::bail!("The saved archive key has an unexpected size. No changes were made to the archive."),
        7 => anyhow::bail!("The login Keychain couldn’t return the archive key. Select Retry to try again."),
        _ => anyhow::bail!("Couldn’t verify or reach the signed archive reader. Reopen the verified copy of macWhatsApp from Finder."),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    extern "C" fn denied(_: *const c_char, _: *mut u8) -> i32 { 2 }
    extern "C" fn absent(_: *const c_char, _: *mut u8) -> i32 { 1 }
    extern "C" fn sample(_: *const c_char, out: *mut u8) -> i32 {
        unsafe { out.write_bytes(42, 32); }
        0
    }
    #[test]
    fn reader_errors_cannot_be_mistaken_for_a_missing_key() {
        assert_eq!(*existing_key(sample, "sample").unwrap(), [42; 32]);
        assert!(existing_key(absent, "sample").unwrap_err().to_string().contains("missing"));
        assert!(!existing_key(denied, "sample").unwrap_err().to_string().contains("missing"));
        extern "C" fn session(_: *const c_char, _: *mut u8) -> i32 { 3 }
        extern "C" fn cancelled(_: *const c_char, _: *mut u8) -> i32 { 4 }
        extern "C" fn unavailable(_: *const c_char, _: *mut u8) -> i32 { 5 }
        for (reader, reason) in [(session as Reader, "session"), (cancelled, "declined"), (unavailable, "Unlock")] {
            let error = existing_key(reader, "sample").unwrap_err().to_string();
            assert!(error.contains(reason) && !error.contains("missing"));
        }
    }
}
