//! Local iPhone snapshot ingestion. These jobs run on the same owner of the
//! encrypted archive as wireless history. No network send or read callbacks.
use super::{Content, Delivery, Media, Message, Worker};
use serde_json::{Value, json};
use std::{collections::HashSet, fs, os::unix::fs::DirBuilderExt, path::Path};

fn field<'a>(row: &'a Value, key: &str) -> &'a str {
    row[key].as_str().unwrap_or_default()
}

fn valid_contact(id: &str, group: bool) -> bool {
    let Some((user, server)) = id.split_once('@') else {
        return false;
    };
    !user.is_empty()
        && user.len() < 64
        && match server {
            "s.whatsapp.net" | "lid" => user.bytes().all(|c| c.is_ascii_digit()),
            "g.us" if group => user
                .split('-')
                .all(|n| !n.is_empty() && n.bytes().all(|c| c.is_ascii_digit())),
            _ => false,
        }
}

fn matches_kind(c: &Content, kind: &str) -> bool {
    matches!(
        (c, kind),
        (Content::Image { .. }, "image")
            | (Content::Video { .. }, "video")
            | (Content::Audio { .. }, "audio")
            | (Content::Sticker { .. }, "sticker")
            | (Content::Document { .. }, "document")
    )
}

fn attachment(row: &Value, dir: &Path) -> Option<Media> {
    let file = field(row, "file");
    // Only generated UUID filenames inside this account's own cache.
    let (stem, ext) = file.split_once('.').unwrap_or((file, ""));
    if stem.len() != 36
        || !stem.bytes().enumerate().all(|(i, c)| {
            if matches!(i, 8 | 13 | 18 | 23) {
                c == b'-'
            } else {
                c.is_ascii_hexdigit()
            }
        })
        || ext.len() > 16
        || !ext.bytes().all(|c| c.is_ascii_alphanumeric())
    {
        return None;
    }
    let path = dir.join(file);
    let stat = fs::symlink_metadata(&path).ok()?;
    if !stat.is_file() || stat.len() == 0 {
        return None;
    }
    let mime = match ext.to_ascii_lowercase().as_str() {
        "jpg" | "jpeg" => "image/jpeg",
        "heic" => "image/heic",
        "png" => "image/png",
        "webp" => "image/webp",
        "gif" => "image/gif",
        "mov" => "video/quicktime",
        "mp4" | "m4v" => "video/mp4",
        "ogg" | "opus" => "audio/ogg",
        "aac" => "audio/aac",
        "mp3" => "audio/mpeg",
        "m4a" => "audio/mp4",
        "pdf" => "application/pdf",
        _ => "application/octet-stream",
    };
    Some(Media {
        mime: mime.to_string(),
        size: stat.len(),
        path: Some(path),
        width: None,
        height: None,
        album: None,
        state: Default::default(),
    })
}

fn body(row: &Value, media: Option<Media>) -> Content {
    let text = field(row, "text").to_string();
    let kind = field(row, "kind");
    if kind == "text" {
        return Content::Text {
            text,
            preview: None,
        };
    }
    let caption = (!text.is_empty()).then_some(text);
    let media = media.unwrap_or_else(|| Media {
        mime: "application/x-mw-backup".into(),
        size: 0,
        path: None,
        width: None,
        height: None,
        album: None,
        state: Default::default(),
    });
    match kind {
        "image" => Content::Image {
            caption,
            media,
            motion: None,
        },
        "video" => Content::Video {
            caption,
            media,
            seconds: None,
            gif: false,
            note: false,
        },
        "audio" => Content::Audio {
            media,
            seconds: None,
            voice_note: false,
            waveform: vec![],
        },
        "sticker" => Content::Sticker {
            media,
            animated: true,
            audio: None,
        },
        _ => Content::Document {
            media,
            caption,
            pages: None,
            file_name: Path::new(field(row, "name"))
                .file_name()
                .and_then(|n| n.to_str())
                .unwrap_or("Document")
                .to_owned(),
        },
    }
}

impl Worker {
    pub(super) fn mac_phone_request(&mut self, request: Value) -> Value {
        let op = field(&request, "op");
        // ZapFast can show cached conversations after a grace period while
        // it is still retrying lock recovery. Do not add any older content
        // until the linked phone has confirmed which chats are private.
        if !self.privacy_confirmed || !self.privacy_ready {
            return json!({"error":"privacy"});
        }
        if !self.chat_export.allowed
            || self.me_pn.as_deref() != Some(field(&request, "account"))
            || (op != "begin" && request["session"].as_u64() != Some(self.account_session))
        {
            return json!({"error":"account"});
        }
        if op == "begin" {
            return json!({"session":self.account_session});
        }
        if op == "finish" {
            self.emit_chats();
            return json!({"ok":true});
        }
        if op == "cache" {
            let dir = self.dirs.media_cache_dir();
            if fs::DirBuilder::new()
                .mode(0o700)
                .recursive(true)
                .create(&dir)
                .is_err()
                || !fs::symlink_metadata(&dir).is_ok_and(|m| m.is_dir())
            {
                return json!({"error":"cache"});
            }
            return json!({"cache":dir});
        }
        let Some(rows) = request["rows"].as_array() else {
            return json!({"error":"format"});
        };
        if !matches!(op, "preview" | "apply") || rows.len() > 256 {
            return json!({"error":"format"});
        }
        self.mac_phone_page(rows, op == "apply")
            .unwrap_or_else(|_| json!({"error":"archive"}))
    }

    fn mac_phone_page(&self, rows: &[Value], write: bool) -> crate::archive::Result<Value> {
        let batch = if write {
            Some(self.archive.mac_phone_batch()?)
        } else {
            None
        };
        let dir = self.dirs.media_cache_dir();
        let media_ok = write && fs::symlink_metadata(&dir).is_ok_and(|m| m.is_dir());
        let mut added = Vec::new();
        let mut files = Vec::new();
        let mut kept = Vec::new();
        let mut seen = HashSet::new();
        for (i, row) in rows.iter().enumerate() {
            let raw_chat = field(row, "chat");
            let id = field(row, "id");
            let kind = field(row, "kind");
            let Some(ts) = row["ts"].as_i64() else {
                continue;
            };
            let Some(own) = row["fromMe"].as_bool() else {
                continue;
            };
            // A row without a stable WhatsApp ID cannot be reconciled with
            // later wireless history or checked against message tombstones.
            if !valid_contact(raw_chat, true)
                || ts <= 0
                || id.is_empty()
                || id.len() > 256
                || id.starts_with("zapfast-")
                || id.chars().any(char::is_control)
                || !matches!(
                    kind,
                    "text" | "image" | "audio" | "video" | "document" | "sticker"
                )
            {
                continue;
            }
            let chat = self.canonical_str(raw_chat);
            if !seen.insert((chat.clone(), id))
                || self.archive.mac_phone_protected(&chat)?
                || self
                    .archive
                    .removal_point(&chat)?
                    .is_some_and(|end| ts <= end)
                || self.archive.message_removed(&chat, id)?
            {
                continue;
            }
            let sender = if own {
                self.me()
            } else if chat.ends_with("@g.us") {
                let who = field(row, "sender");
                if valid_contact(who, false) {
                    self.canonical_str(who)
                } else {
                    chat.clone()
                }
            } else {
                chat.clone()
            };
            let existing = self.archive.message(&chat, id)?;
            if let Some(message) = existing.as_ref() {
                // Never replace new edits, reactions, revocations, delivery
                // receipts or protocol metadata with a backup snapshot.
                if message.from_me != own
                    || !matches_kind(&message.content, kind)
                    || message
                        .content
                        .media()
                        .is_none_or(|m| m.path.as_ref().is_some_and(|p| p.is_file()))
                {
                    continue;
                }
            } else {
                added.push(i);
            }
            let media = if kind != "text" && !field(row, "media").is_empty() {
                files.push(i);
                if media_ok {
                    attachment(row, &dir)
                } else {
                    None
                }
            } else {
                None
            };
            if !write {
                continue;
            }
            if media.is_some() {
                kept.push(i);
            }
            if existing.is_some() {
                if let Some(path) = media.and_then(|m| m.path) {
                    self.archive.set_media_path(&chat, id, &path)?;
                }
                continue;
            }
            let title = field(row, "title");
            self.archive
                .ensure_chat(&chat, if title.is_empty() { &chat } else { title })?;
            let hint = field(row, "senderName");
            let message = Message {
                chat,
                id: id.to_owned(),
                sender,
                from_me: own,
                timestamp: ts,
                sender_name: (!own && !hint.is_empty()).then(|| hint.to_owned()),
                history_order: row["sourceRow"].as_i64(),
                status: if own { Delivery::Sent } else { Delivery::None },
                content: body(row, media),
                quoted: None,
                reactions: Vec::new(),
                edited: false,
                mentions: Vec::new(),
                forwarded: false,
                thumbnail: None,
                delivered_at: None,
                read_at: None,
            };
            self.archive.insert_message(&message, None)?;
        }
        if let Some(batch) = batch {
            batch.commit()?;
        }
        Ok(json!({"new":added,"files":files,"kept":kept}))
    }
}

#[cfg(test)]
mod tests {
    use super::super::receipt_tests::{PEER, worker};
    use super::*;
    use crate::archive::Archive;
    fn row(id: &str) -> Value {
        json!({"id":id,"kind":"text","title":"Sample","chat":PEER,"text":"שלום","fromMe":false,"ts":1700000000})
    }
    #[test]
    fn preview_merge_wireless_replay_tombstones_and_account_isolation() {
        let (mut w, events, _, _) = worker();
        w.chat_export.allowed = true;
        let me = w.me();
        w.privacy_confirmed = false;
        let begin = json!({"op":"begin","account":me});
        assert_eq!(w.mac_phone_request(begin.clone())["error"], "privacy");
        w.privacy_confirmed = true;
        assert_eq!(w.mac_phone_request(begin)["session"], 0);
        let mut r =
            json!({"op":"preview","session":0,"account":me,"rows":[row("ABC"),row("ABC"),row("")]});
        assert_eq!(w.mac_phone_request(r.clone())["new"], json!([0]));
        assert!(w.archive.chat(PEER).unwrap().is_none());
        r["op"] = json!("apply");
        let mut bad = r.clone();
        bad["account"] = json!("another");
        assert!(w.mac_phone_request(bad)["error"].is_string());
        assert_eq!(w.mac_phone_request(r.clone())["new"], json!([0]));
        let mut m = w.archive.message(PEER, "ABC").unwrap().unwrap();
        assert_eq!(m.sender, PEER);
        assert_eq!(w.archive.chat(PEER).unwrap().unwrap().unread, 0);
        m.content = Content::Text {
            text: "live edit".into(),
            preview: None,
        };
        m.edited = true;
        w.archive.insert_message(&m, Some(b"phone")).unwrap();
        assert_eq!(w.mac_phone_request(r.clone())["new"], json!([]));
        assert_eq!(w.archive.message(PEER, "ABC").unwrap(), Some(m));
        assert!(events.try_recv().is_err());
        w.archive.delete_message(PEER, "ABC").unwrap();
        assert_eq!(w.mac_phone_request(r.clone())["new"], json!([]));
        w.archive
            .remove_chat_through(PEER, 1700000000, true)
            .unwrap();
        r["rows"] = json!([row("def")]);
        assert_eq!(w.mac_phone_request(r.clone())["new"], json!([]));
        w.account_session += 1;
        assert!(w.mac_phone_request(r)["error"].is_string());
    }

    #[test]
    fn media_restore_and_batch_rollback() {
        let (mut w, _, _, _) = worker();
        let tmp = tempfile::tempdir().unwrap();
        w.dirs.cache = tmp.path().to_owned();
        w.archive =
            Archive::open_encrypted_for_test(&tmp.path().join("archive.db"), &[13; 32]).unwrap();
        let mut m = row("image");
        m["kind"] = json!("image");
        m["media"] = json!("Media/x.jpg");
        m["file"] = json!("../bad.jpg");
        w.mac_phone_page(&[m.clone()], true).unwrap();
        let media = w.dirs.media_cache_dir();
        fs::create_dir(&media).unwrap();
        let name = "38DB3816-A365-41E8-BE99-C82EF11B3E80.jpg";
        fs::write(media.join(name), b"synthetic").unwrap();
        m["file"] = json!(name);
        assert_eq!(
            w.mac_phone_page(&[m.clone()], true).unwrap()["kept"],
            json!([0])
        );
        assert_eq!(w.mac_phone_page(&[m], true).unwrap()["kept"], json!([]));
        let found = w.archive.message(PEER, "image").unwrap().unwrap();
        assert_eq!(found.content.media().unwrap().path, Some(media.join(name)));
        w.archive.execute_for_tests("CREATE TRIGGER fail BEFORE INSERT ON messages WHEN NEW.id='stop' BEGIN SELECT RAISE(ABORT,'test'); END;");
        assert!(w.mac_phone_page(&[row("x"), row("stop")], true).is_err());
        assert!(w.archive.message(PEER, "x").unwrap().is_none());
    }
}
