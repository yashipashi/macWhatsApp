//! In-process AppKit adapter for the pinned animation module. This module
//! lives under animation so it can use exactly the same WebP disposal, GIF
//! compositing and .was rasterization as ZapFast. No textures, contexts,
//! subprocesses, network requests or account state are involved here.
use std::ffi::{CStr, c_char, c_void};
use std::io::Read;
use std::path::Path;

// A tall GIF can be much taller than MAX_WIDTH. Bound the aggregate RGBA
// footprint as well as the original frame count before decoding it.
const PLAYBACK_BYTES: usize = 64 * 1024 * 1024;
const _: () = assert!(std::mem::size_of::<egui::Color32>() == 4);

fn decode_sticker(path: &Path, play: bool) -> Option<(super::Decoded, bool)> {
    if !path.is_absolute() || !std::fs::symlink_metadata(path).ok()?.is_file() {
        return None;
    }
    let extension = path.extension()?.to_str()?.to_ascii_lowercase();
    let (limit, moving) = match extension.as_str() {
        "was" => (super::MAX_FRAMES, true),
        "gif" | "webp" => {
            let mut file = std::fs::File::open(path).ok()?;
            if file.metadata().ok()?.len() > super::MAX_IMAGE_BYTES {
                return None;
            }
            let mut head = [0; 64];
            let count = file.read(&mut head).ok()?;
            let moving = extension == "gif" || super::webp_moves(&head[..count]);
            if !moving || !play {
                (1, moving)
            } else {
                let bytes = super::image_source(path)?;
                let (w, h) = super::image_reader(&bytes)?.into_dimensions().ok()?;
                if w == 0 || h == 0 || w > super::MAX_IMAGE_SIDE || h > super::MAX_IMAGE_SIDE {
                    return None;
                }
                let stride = w.min(super::MAX_WIDTH) as usize * 4;
                let height = if w > super::MAX_WIDTH {
                    (h * super::MAX_WIDTH / w).max(1)
                } else {
                    h
                };
                (
                    (PLAYBACK_BYTES / (height as usize * stride)).min(super::MAX_FRAMES),
                    true,
                )
            }
        }
        // Important: super::decode's generic fallback is for movies.
        _ => return None,
    };
    let decoded = super::decode(path, if play { limit } else { 1 })?;
    let mut bytes = 0;
    for (image, _) in &decoded.frames {
        let [w, h] = image.resolution();
        if w == 0 || h == 0 || w > super::MAX_WIDTH as usize || h > super::MAX_IMAGE_SIDE as usize {
            return None;
        }
        bytes += w * h * 4;
        if bytes > PLAYBACK_BYTES {
            return None;
        }
    }
    (!decoded.frames.is_empty()).then_some((decoded, moving))
}

// Each callback takes ownership of one image. The attached CGDataProvider
// returns it when the last referencing image is released, even across threads.
type Receive = unsafe extern "C" fn(*mut c_void, *mut c_void, *const u8, usize, usize, u32);

/// # Safety
/// `raw` is a borrowed NUL-terminated UTF-8 path. The callback and context
/// are valid until the function returns. Returns 0 for failure, 1 for a
/// still, or 2 if the source could provide additional frames.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn mw_animated_read(
    raw: *const c_char,
    play: bool,
    receive: Option<Receive>,
    context: *mut c_void,
) -> u32 {
    let Some(receive) = receive else { return 0 };
    if raw.is_null() {
        return 0;
    }
    std::panic::catch_unwind(|| {
        let path = Path::new(unsafe { CStr::from_ptr(raw) }.to_str().ok()?);
        let (decoded, moving) = decode_sticker(path, play)?;
        for (image, delay) in decoded.frames {
            let [width, height] = image.resolution();
            let rgba = image.pixels().as_ptr().cast::<u8>();
            let millis = delay.as_millis().clamp(20, u32::MAX as u128) as u32;
            let owned = Box::into_raw(Box::new(image)).cast::<c_void>();
            unsafe { receive(context, owned, rgba, width, height, millis) };
        }
        Some(if moving { 2 } else { 1 })
    })
    .ok()
    .flatten()
    .unwrap_or(0)
}

/// # Safety
/// Pass a frame handle from the callback exactly once, after all readers
/// have stopped using its premultiplied RGBA bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn mw_animated_free(handle: *mut c_void) {
    if !handle.is_null() {
        drop(unsafe { Box::from_raw(handle.cast::<egui::ColorImage>()) });
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::ffi::CString;
    use std::io::Write;

    #[derive(Default)]
    struct Probe {
        frames: Vec<(usize, usize, u32, [u8; 4])>,
    }
    unsafe extern "C" fn record(
        ctx: *mut c_void,
        owned: *mut c_void,
        rgba: *const u8,
        w: usize,
        h: usize,
        ms: u32,
    ) {
        unsafe {
            let data = rgba.cast::<[u8; 4]>().read_unaligned();
            (*ctx.cast::<Probe>()).frames.push((w, h, ms, data));
            mw_animated_free(owned);
        }
    }
    fn read(path: &Path, play: bool) -> (u32, Probe) {
        let mut probe = Probe::default();
        let raw = CString::new(path.to_str().unwrap()).unwrap();
        let code =
            unsafe { mw_animated_read(raw.as_ptr(), play, Some(record), (&raw mut probe).cast()) };
        (code, probe)
    }
    #[test]
    fn webp_and_was_use_the_upstream_animation_decoder() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("moving.webp");
        let mut encoder = webp_animation::Encoder::new((8, 8)).unwrap();
        for i in 0..3 {
            let frame =
                image::RgbaImage::from_pixel(8, 8, image::Rgba([(i * 90) as u8, 32, 70, 255]));
            encoder.add_frame(&frame, i * 40).unwrap();
        }
        std::fs::write(&path, &*encoder.finalize(120).unwrap()).unwrap();
        assert_eq!(read(&path, false).1.frames.len(), 1);
        let (code, moving) = read(&path, true);
        assert_eq!(code, 2);
        assert_eq!(moving.frames.len(), 3);
        assert_eq!(moving.frames[0].2, 40);
        assert_ne!(moving.frames[0].3, moving.frames[1].3);

        let path = dir.path().join("moving.was");
        let mut zip = zip::ZipWriter::new(std::fs::File::create(&path).unwrap());
        zip.start_file("animation.json", zip::write::SimpleFileOptions::default())
            .unwrap();
        zip.write_all(br#"{"v":"5.7.6","fr":12,"ip":0,"op":12,"w":60,"h":64,"layers":[]}"#)
            .unwrap();
        zip.finish().unwrap();
        assert_eq!(read(&path, false).1.frames.len(), 1);
        let (code, lottie) = read(&path, true);
        assert_eq!(code, 2);
        assert_eq!(lottie.frames, vec![(60, 64, 83, [0; 4]); 12]);
    }
    #[test]
    fn bad_data_and_unknown_formats_cannot_start_an_external_decoder() {
        let dir = tempfile::tempdir().unwrap();
        for name in ["bad.was", "bad.webp", "bad.gif", "bad.mov", "bad"] {
            let path = dir.path().join(name);
            std::fs::write(&path, b"invalid").unwrap();
            assert_eq!(read(&path, true).0, 0);
        }
        assert_eq!(read(Path::new("relative.webp"), false).0, 0);
        unsafe {
            assert_eq!(
                mw_animated_read(std::ptr::null(), false, Some(record), std::ptr::null_mut()),
                0
            );
            mw_animated_free(std::ptr::null_mut());
        }
    }
}
