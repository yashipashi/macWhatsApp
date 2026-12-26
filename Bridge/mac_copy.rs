//! The live build uses ZapFast's own transcript, not a separately specified
//! clipboard format. Read one UI snapshot without touching any session.
use crate::model::{Content, Message};
use serde_json::Value;
use std::ffi::{CStr, CString, c_char};
use std::ptr;

fn format(v: &Value) -> Option<String> {
    let message: Message = serde_json::from_value(v["message"].clone()).ok()?;
    let name = |id: &str, hint: Option<&str>| -> String {
        v["names"][id].as_str().or(hint).unwrap_or("Unknown").to_string()
    };
    let mention = |id: &str| -> String {
        v["mentions"][id].as_str().unwrap_or("Unknown").to_string()
    };
    // Match the body selection in ui::conversation::selected_text. AppKit
    // supplies only the intersected text at the two ends of a drag.
    let text = match &message.content {
        Content::Text { text, .. } | Content::Interactive { text, .. } => text.as_str(),
        Content::Image { caption, .. } | Content::Video { caption, .. }
        | Content::Document { caption, .. } | Content::StickerPack { caption, .. } =>
            caption.as_deref().unwrap_or_default(),
        _ => "",
    };
    let body = if let Some(part) = v["portion"].as_str() {
        part.to_owned()
    } else {
        let refs: Vec<crate::markup::Mention> = message.mentions.iter().map(|m| crate::markup::Mention {
            user: m.user.clone(), name: mention(&m.id),
        }).collect();
        crate::markup::plain(text, &refs)
    };
    let mut row = crate::ui::conversation::message_copy_row(&message, body, Vec::new(), &name, &mention);
    if row.body.is_empty() && row.marker.is_none() {
        row.body = message.content.full_summary();
    }
    Some(row.line(&row.body))
}

/// SAFETY: raw is a borrowed, NUL-terminated UTF8 JSON request. Release
/// the returned string once with mw_free. Does not retain names or messages.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn mw_copy_line(raw: *const c_char) -> *mut c_char {
    if raw.is_null() {return ptr::null_mut();}
    std::panic::catch_unwind(|| {
        let bytes=unsafe {CStr::from_ptr(raw)}.to_bytes();
        let v: Value=serde_json::from_slice(bytes).ok()?;
        let line=format(&v)?;
        CString::new(line).ok().map(CString::into_raw)
    }).ok().flatten().unwrap_or(ptr::null_mut())
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;
    #[test]
    fn selected_body_uses_zapfast_rows() {
        let mut v=json!({"message":{"id":"test","chat":"g@g.us","sender":"me","from_me":true,
            "timestamp":1710068000,"status":"read","content":{"kind":"text","text":"*Hello* @12345\nשלום"},
            "reactions":[{"sender":"friend","emoji":"🧡","from_me":false}],
            "mentions":[{"user":"12345","id":"friend"}],"edited":false},
            "names":{"friend":"Ada"},"mentions":{"me":"Jamie","friend":"Ada"}});
        let prefix = format!("[{}] Jamie: ", crate::util::copy_stamp(1710068000));
        assert_eq!(format(&v).unwrap(), format!("{prefix}Hello @Ada\nשלום (🧡 Ada)"));
        v["portion"]=json!("שלום");
        assert_eq!(format(&v).unwrap(), format!("{prefix}שלום (🧡 Ada)"));
    }
}
