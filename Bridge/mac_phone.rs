//! Local history queries and iPhone snapshot ingestion on the owner of the
//! encrypted archive as wireless history. No network send or read callbacks.
use super::{BaseMessage, Content, Delivery, Media, Message, Worker, wa};
use serde_json::{Value, json};
use std::{collections::HashSet, fs, os::unix::fs::DirBuilderExt, path::Path};
use whatsapp_rust::prelude::MessageExt;
use whatsapp_rust::wacore::download::Downloadable;
use whatsapp_rust::waproto::protobuf::Message as _;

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

// A later wireless copy can contribute a protocol payload to a backup row.
// Only accept ordinary media of that exact kind. Never unwrap a view-once,
// disappearing or edited payload to find something that looks downloadable.
fn backup_retry(content: &Content, raw: &[u8]) -> bool {
    let Ok(message) = wa::Message::decode_from_slice(raw) else {
        return false;
    };
    if !std::ptr::eq(&message, message.base_message())
        || message.is_view_once()
        || message.get_ephemeral_expiration().unwrap_or_default() > 0
        || super::context_of(&message).and_then(|info| info.expiration).unwrap_or_default() > 0
        || message.protocol_message.is_set()
        || message.interactive_message.is_set()
        || message.template_message.is_set()
    {
        return false;
    }
    let media: &dyn Downloadable = if let Some(image) = message.image_message.as_option() {
        if !matches_kind(content, "image") || image.view_once == Some(true) {
            return false;
        }
        image
    } else if let Some(video) = message.video_message.as_option().or(message.ptv_message.as_option()) {
        if !matches_kind(content, "video") || video.view_once == Some(true) {
            return false;
        }
        video
    } else if let Some(audio) = message.audio_message.as_option() {
        if !matches_kind(content, "audio") || audio.view_once == Some(true) {
            return false;
        }
        audio
    } else if let Some(document) = message.document_message.as_option() {
        if !matches_kind(content, "document") {
            return false;
        }
        document
    } else if let Some(sticker) = message.sticker_message.as_option() {
        if !matches_kind(content, "sticker") {
            return false;
        }
        sticker
    } else {
        return false;
    };
    media.direct_path().is_some_and(|path| {
        path.starts_with('/') && !path.starts_with("//") && path.len() > 1
            && !path.chars().any(char::is_control)
    }) && media.media_key().is_some_and(|key| key.len() == 32)
        && media.file_sha256().is_some_and(|hash| hash.len() == 32)
        && media.file_enc_sha256().is_some_and(|hash| hash.len() == 32)
        && media.file_length().is_some_and(|size| size > 0)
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
        if matches!(op, "historyBounds" | "historyPage" | "sharedPage" | "backupMediaCheck") {
            return self
                .mac_history_request(&request)
                .unwrap_or_else(|_| json!({"error":"archive"}));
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

    fn mac_history_request(&self, request: &Value) -> crate::archive::Result<Value> {
        let chat = field(request, "chat");
        if chat.is_empty() {
            return Ok(json!({"error":"format"}));
        }
        if self.archive.mac_phone_protected(chat)? {
            return Ok(json!({"error":"privacy"}));
        }
        if field(request, "op") == "backupMediaCheck" {
            return self.mac_backup_media_check(chat, field(request, "message"));
        }
        if field(request, "op") == "historyBounds" {
            let (first, last) = self.archive.mac_history_bounds(chat)?;
            return Ok(json!({"first":first,"last":last}));
        }
        let Some(limit @ 1..=256) = request.get("limit").map_or(Some(100), Value::as_u64) else {
            return Ok(json!({"error":"format"}));
        };
        if field(request, "op") == "sharedPage" {
            return self.mac_shared_request(request, chat, limit as usize);
        }
        let (Some(at), Some(older)) = (request["at"].as_i64(), request["older"].as_bool()) else {
            return Ok(json!({"error":"format"}));
        };
        let cursor = request["cursor"].as_str();
        if at < 0 || (!request["cursor"].is_null() && cursor.is_none_or(str::is_empty)) {
            return Ok(json!({"error":"format"}));
        }
        let (mut messages, more) =
            self.archive
                .mac_history_page(chat, at, older, cursor, limit as usize)?;
        for message in &mut messages {
            self.polish(message);
        }
        let search = request["search"].as_bool() == Some(true);
        let rows: Vec<Value> = messages
            .into_iter()
            .map(|m| crate::mac_bridge::serialize_message(m, search))
            .collect();
        Ok(json!({"messages":rows,"more":more}))
    }

    fn mac_backup_media_check(&self, chat: &str, id: &str) -> crate::archive::Result<Value> {
        if !valid_contact(chat, true) || self.canonical_str(chat) != chat
            || id.is_empty() || id.len() > 256 || id.starts_with("zapfast-")
            || id.chars().any(char::is_control)
        {
            return Ok(json!({"error":"format"}));
        }
        if self.archive.ephemeral_expiration(chat)?.unwrap_or_default() > 0
            || self.archive.message_removed(chat, id)?
        {
            return Ok(json!({"error":"privacy"}));
        }
        let Some(mut row) = self.archive.message(chat, id)? else {
            return Ok(json!({"error":"missing"}));
        };
        if self.archive.removal_point(chat)?.is_some_and(|end| row.timestamp <= end) {
            return Ok(json!({"error":"privacy"}));
        }
        let Some(media) = row.content.media() else {
            return Ok(json!({"error":"ineligible"}));
        };
        if media.mime != "application/x-mw-backup" {
            return Ok(json!({"error":"ineligible"}));
        }
        if media.path.as_ref().is_some_and(|path| {
            path.is_absolute() && fs::symlink_metadata(path).is_ok_and(|m| m.is_file() && m.len() > 0)
        }) {
            self.polish(&mut row);
            return Ok(json!({"available":true,"item":crate::mac_bridge::serialize_message(row, false)}));
        }
        let retry = self.archive.raw(chat, id)?.is_some_and(|raw| backup_retry(&row.content, &raw));
        Ok(json!({"retry":retry}))
    }

    fn mac_shared_request(
        &self,
        request: &Value,
        chat: &str,
        limit: usize,
    ) -> crate::archive::Result<Value> {
        let section = field(request, "section");
        if !matches!(section, "media" | "docs" | "links") {
            return Ok(json!({"error":"format"}));
        }
        let Some(older) = request.get("older").map_or(Some(true), Value::as_bool) else {
            return Ok(json!({"error":"format"}));
        };
        let at = match request.get("at") {
            None => None,
            Some(value) => match value.as_i64() {
                Some(t @ 0..) => Some(t),
                _ => return Ok(json!({"error":"format"})),
            },
        };
        // Use an inclusive next position, never a result offset. New arrivals
        // above the cursor cannot shift subsequent pages or repeat older rows.
        // At a date jump the entire boundary second belongs to the newer side.
        let start = if request["cursor"].is_null() {
            if older {
                (at.map_or(i64::MAX, |t| t - 1), i64::MAX, 0)
            } else {
                (at.unwrap_or(i64::MIN), i64::MIN, 0)
            }
        } else {
            let cursor = field(request, "cursor");
            match serde_json::from_str::<(&str, &str, bool, (i64, i64, usize))>(cursor) {
                Ok((jid, category, backward, key))
                    if jid == chat && category == section && backward == older =>
                {
                    key
                }
                _ => return Ok(json!({"error":"format"})),
            }
        };
        let posters = request["posters"].as_bool().unwrap_or(false);
        let page = self
            .archive
            .mac_shared_page(chat, section, start, older, limit, posters)?;
        let items = if section == "links" {
            page.links.into_iter().map(|link| json!({
                "message":link.message,"timestamp":link.timestamp,"url":link.url,"title":link.title
            })).collect()
        } else {
            crate::mac_bridge::messages(page.messages)
        };
        let mut result = json!({"more":page.next.is_some()});
        result["items"] = Value::Array(items);
        if let Some(next) = page.next {
            result["cursor"] = Value::String(json!([chat, section, older, next]).to_string());
        }
        Ok(result)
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
    fn backup_media_check_is_local_and_scoped_to_one_authorized_message() {
        use whatsapp_rust::prelude::MessageField;
        let (mut w, events, _, _) = worker();
        w.chat_export.allowed = true;
        let mut photo = row("photo");
        photo["kind"] = json!("image");
        w.mac_phone_page(&[photo, row("text")], true).unwrap();
        let request = json!({"op":"backupMediaCheck","account":w.me(),"session":0,
            "chat":PEER,"message":"photo"});
        assert_eq!(w.mac_phone_request(request.clone()), json!({"retry":false}));
        let stored = w.archive.message(PEER, "photo").unwrap().unwrap();
        let dto = crate::mac_bridge::serialize_message(stored.clone(), false);
        assert_eq!(dto["backupMissing"], true);
        assert_eq!(dto["content"]["kind"], "text");
        let mut wrong = request.clone();
        wrong["message"] = json!("text");
        assert_eq!(w.mac_phone_request(wrong)["error"], "ineligible");

        // Simulate a later duplicate contributing a complete wireless payload.
        let mut image = wa::message::ImageMessage::default();
        image.direct_path = Some("/synthetic/photo".into());
        image.file_length = Some(4096);
        image.media_key = Some(vec![7; 32]);
        image.file_sha256 = Some(vec![8; 32]);
        image.file_enc_sha256 = Some(vec![9; 32]);
        let mut envelope = wa::Message::default();
        envelope.image_message = MessageField::some(image.clone());
        w.archive.insert_message(&stored, Some(&envelope.encode_to_vec())).unwrap();
        assert_eq!(w.mac_phone_request(request.clone()), json!({"retry":true}));
        let other = body(&json!({"kind":"audio"}), None);
        assert!(!backup_retry(&other, &envelope.encode_to_vec()));
        image.view_once = Some(true);
        envelope.image_message = MessageField::some(image.clone());
        assert!(!backup_retry(&stored.content, &envelope.encode_to_vec()));
        image.view_once = None;
        let mut context = wa::ContextInfo::default();
        context.expiration = Some(3600);
        image.context_info = MessageField::some(context);
        envelope.image_message = MessageField::some(image);
        assert!(!backup_retry(&stored.content, &envelope.encode_to_vec()));

        w.archive.set_locked(PEER, true).unwrap();
        assert_eq!(w.mac_phone_request(request.clone())["error"], "privacy");
        w.archive.set_locked(PEER, false).unwrap();
        w.archive.set_ephemeral(PEER, 60, 10).unwrap();
        assert_eq!(w.mac_phone_request(request.clone())["error"], "privacy");
        w.archive.set_ephemeral(PEER, 0, 20).unwrap();
        let tmp = tempfile::NamedTempFile::new().unwrap();
        fs::write(tmp.path(), b"restored").unwrap();
        w.archive.set_media_path(PEER, "photo", tmp.path()).unwrap();
        let result = w.mac_phone_request(request.clone());
        assert_eq!(result["available"], true);
        assert_eq!(result["item"]["id"], "photo");
        assert_eq!(result["item"]["content"]["kind"], "image");
        assert!(result["item"].get("backupMissing").is_none());
        w.archive.delete_message(PEER, "photo").unwrap();
        assert!(w.mac_phone_request(request.clone())["error"].is_string());
        w.account_session += 1;
        assert_eq!(w.mac_phone_request(request)["error"], "account");
        assert!(events.try_recv().is_err());
    }

    #[test]
    fn shared_sections_continue_beyond_500_and_inside_one_link_message() {
        let (mut w, events, _, _) = worker();
        w.chat_export.allowed = true;
        w.archive.ensure_chat("sample", "Sample").unwrap();
        w.archive.execute_for_tests(
            "WITH RECURSIVE series(n) AS
                 (SELECT 1 UNION ALL SELECT n+1 FROM series WHERE n<603)
             INSERT INTO messages(chat,id,sender,from_me,timestamp,content,thumbnail)
             SELECT 'sample','m'||n,'sender',0,100,
                    json_object('kind',CASE WHEN n%2=1 THEN 'image' ELSE 'video' END,
                                'gif',json('false'),'caption','clip '||n,
                                'media',json_object('size',50,'mime','image/jpeg',
                                    'path',CASE WHEN n<>603 THEN 'fixture.jpg' END)),X'FFD8FF'
             FROM series;
             INSERT INTO messages(chat,id,sender,from_me,timestamp,content)
             SELECT chat,'d'||substr(id,2),sender,from_me,timestamp,
                    json_object('kind','document','file_name','sample.pdf',
                                'media',json_object('size',11,'mime','application/pdf'))
             FROM messages WHERE id LIKE 'm%' ORDER BY rowid;
             INSERT INTO messages(chat,id,sender,from_me,timestamp,content)
             SELECT chat,'l'||substr(id,2),sender,from_me,timestamp,
                    json_object('kind','text','text','https://example.org/one https://example.org/two')
             FROM messages WHERE id LIKE 'm%' ORDER BY rowid;"
        );
        for section in ["media", "docs", "links"] {
            let mut request = json!({"op":"sharedPage","session":0,"account":w.me(),"chat":"sample",
                "section":section,"limit":99,"posters":true});
            let mut seen = 0;
            loop {
                let result = w.mac_phone_request(request.clone());
                let items = result["items"].as_array().unwrap();
                assert!(items.len() <= 99);
                for item in items {
                    match section {
                        "links" => {
                            assert_eq!(item["message"], format!("l{}", 603 - seen / 2));
                            assert_eq!(
                                item["url"],
                                if seen % 2 == 0 {
                                    "https://example.org/one"
                                } else {
                                    "https://example.org/two"
                                }
                            );
                        }
                        "docs" => {
                            assert_eq!(item["id"], format!("d{}", 603 - seen));
                            assert_eq!(item["content"]["file_name"], "sample.pdf");
                        }
                        _ => {
                            assert_eq!(item["id"], format!("m{}", 603 - seen));
                            if seen == 0 {
                                assert_eq!(item["poster"], "/9j/");
                            } else {
                                assert_eq!(item["content"]["media"]["path"], "fixture.jpg");
                                assert!(item.get("poster").is_none());
                            }
                        }
                    }
                    seen += 1;
                }
                if result["more"] == false {
                    assert!(result.get("cursor").is_none());
                    break;
                }
                assert_ne!(request["cursor"], result["cursor"]);
                request["cursor"] = result["cursor"].clone();
                if seen == 99 {
                    // A new arrival in the same second cannot shift page two.
                    w.archive.execute_for_tests("INSERT INTO messages(chat,id,sender,from_me,timestamp,content)
                        SELECT chat,'new-'||id,sender,from_me,timestamp,content FROM messages WHERE id='m1'
                        ON CONFLICT DO NOTHING;");
                }
            }
            assert_eq!(seen, if section == "links" { 1206 } else { 603 });
        }
        assert!(events.try_recv().is_err());
    }

    #[test]
    fn shared_date_jump_partitions_all_sections_including_row_and_link_ties() {
        let (mut w, events, _, _) = worker();
        w.chat_export.allowed = true;
        w.archive.ensure_chat("sample", "Sample").unwrap();
        w.archive.execute_for_tests(
            "WITH series(n,t) AS (VALUES(1,100),(2,200),(3,200),(4,300))
             INSERT INTO messages(chat,id,sender,from_me,timestamp,content)
             SELECT 'sample','m'||n,'sender',0,t,
                    json_object('kind','image','caption','photo',
                                'media',json_object('size',50,'mime','image/jpeg'))
             FROM series;
             INSERT INTO messages(chat,id,sender,from_me,timestamp,content)
             SELECT chat,'d'||substr(id,2),sender,from_me,timestamp,
                    json_object('kind','document','file_name','sample.pdf',
                                'media',json_object('size',11,'mime','application/pdf'))
             FROM messages WHERE id LIKE 'm%' ORDER BY rowid;
             INSERT INTO messages(chat,id,sender,from_me,timestamp,content)
             SELECT chat,'l'||substr(id,2),sender,from_me,timestamp,
                    json_object('kind','text','text','https://example.org/one https://example.org/two')
             FROM messages WHERE id LIKE 'm%' ORDER BY rowid;"
        );
        for section in ["media", "docs", "links"] {
            let mut collect = |older: bool, at: Option<i64>| {
                let mut query = json!({"op":"sharedPage","session":0,"account":w.me(),"chat":"sample",
                    "section":section,"older":older,"limit":1});
                if let Some(t) = at {
                    query["at"] = json!(t);
                }
                let mut out = Vec::new();
                loop {
                    let result = w.mac_phone_request(query.clone());
                    let items = result["items"].as_array().unwrap();
                    out.extend(items.iter().cloned());
                    assert!(items.len() <= 1 && out.len() <= 8);
                    if result["more"] == false {
                        return out;
                    }
                    assert_ne!(result["cursor"], query["cursor"]);
                    query["cursor"] = result["cursor"].clone();
                }
            };
            let all = collect(true, None);
            let per_message = if section == "links" { 2 } else { 1 };
            assert_eq!(all.len(), 4 * per_message);
            let mut forward = collect(false, None);
            forward.reverse();
            assert_eq!(forward, all);
            let mut newer = collect(false, Some(200));
            let older = collect(true, Some(200));
            assert_eq!(newer.len(), 3 * per_message);
            assert_eq!(older.len(), per_message);
            newer.reverse();
            newer.extend(older);
            assert_eq!(newer, all);
            assert!(collect(true, Some(0)).is_empty());
            assert!(collect(false, Some(301)).is_empty());
        }
        assert!(events.try_recv().is_err());
    }

    #[test]
    fn shared_sparse_pages_advance_and_never_reuse_a_private_cursor() {
        let (mut w, _, _, _) = worker();
        w.chat_export.allowed = true;
        w.archive.ensure_chat("sample", "Sample").unwrap();
        w.archive.execute_for_tests(
            "WITH RECURSIVE series(n) AS
                 (SELECT 1 UNION ALL SELECT n+1 FROM series WHERE n<4100)
             INSERT INTO messages(chat,id,sender,from_me,timestamp,content)
             SELECT 'sample',CAST(n AS TEXT),'sender',0,n,
                    json_object('kind','text','text',CASE WHEN n=1 THEN 'https://example.org/end' ELSE 'plain' END)
             FROM series;"
        );
        let mut query = json!({"op":"sharedPage","session":0,"account":w.me(),"chat":"sample","section":"links"});
        for _ in 0..2 {
            let result = w.mac_phone_request(query.clone());
            assert_eq!(result["items"], json!([]));
            assert_eq!(result["more"], true);
            assert_ne!(result["cursor"], query["cursor"]);
            query["cursor"] = result["cursor"].clone();
        }
        let result = w.mac_phone_request(query.clone());
        assert_eq!(result["items"][0]["message"], "1");
        assert_eq!(result["more"], false);
        let mut wrong = query.clone();
        wrong["section"] = json!("docs");
        assert_eq!(w.mac_phone_request(wrong)["error"], "format");
        for (key, value) in [
            ("older", json!(false)),
            ("older", json!("false")),
            ("at", json!(-1)),
        ] {
            let mut wrong = query.clone();
            wrong[key] = value;
            assert_eq!(w.mac_phone_request(wrong)["error"], "format");
        }
        let mut forward = json!({"op":"sharedPage","session":0,"account":w.me(),"chat":"sample",
            "section":"links","older":false,"at":2,"limit":1});
        for more in [true, true, false] {
            let result = w.mac_phone_request(forward.clone());
            assert_eq!(result["items"], json!([]));
            assert_eq!(result["more"], more);
            assert_ne!(result["cursor"], forward["cursor"]);
            forward["cursor"] = result["cursor"].clone();
        }
        w.archive.set_locked("sample", true).unwrap();
        assert_eq!(w.mac_phone_request(query.clone())["error"], "privacy");
        w.account_session += 1;
        assert_eq!(w.mac_phone_request(query)["error"], "account");
    }

    #[test]
    fn date_pages_seek_in_both_directions_preserve_ties_and_recheck_access() {
        let (mut w, events, _, _) = worker();
        w.chat_export.allowed = true;
        let bounds = json!({"op":"historyBounds","session":0,"account":w.me(),"chat":PEER});
        assert_eq!(
            w.mac_phone_request(bounds.clone()),
            json!({"first":0,"last":0})
        );
        let mut before = row("before");
        before["ts"] = json!(1000);
        let mut after = row("after");
        after["ts"] = json!(1800000000);
        let mut imported = row("middle");
        imported["sourceRow"] = json!(37);
        let mut other = row("before");
        other["ts"] = json!(50);
        other["chat"] = json!("42@g.us");
        w.mac_phone_page(&[other, row("z"), before, imported, row("a"), after], true)
            .unwrap();
        assert_eq!(
            w.mac_phone_request(bounds.clone()),
            json!({"first":1000,"last":1800000000})
        );
        let mut request = json!({"op":"historyPage","session":0,"account":w.me(),"chat":PEER,
            "at":1700000000,"older":false,"limit":2});
        let check = |result: Value, ids: &[&str], more: bool| {
            let messages = result["messages"].as_array().unwrap();
            assert_eq!(
                messages.iter().map(|m| field(m, "id")).collect::<Vec<_>>(),
                ids
            );
            assert!(
                messages
                    .iter()
                    .all(|m| m["chat"] == PEER && m["content"]["text"] == "שלום")
            );
            assert_eq!(result["more"], more);
        };
        check(w.mac_phone_request(request.clone()), &["middle", "z"], true);
        request["search"] = json!(true);
        check(w.mac_phone_request(request.clone()), &["middle", "z"], true);
        request["cursor"] = json!("z");
        check(w.mac_phone_request(request.clone()), &["a", "after"], false);
        request["older"] = json!(true);
        check(
            w.mac_phone_request(request.clone()),
            &["before", "middle"],
            false,
        );
        request["cursor"] = json!("a");
        check(w.mac_phone_request(request.clone()), &["middle", "z"], true);
        request["cursor"] = Value::Null;
        check(w.mac_phone_request(request.clone()), &["before"], false);
        request["at"] = json!(1000);
        check(w.mac_phone_request(request.clone()), &[], false);
        request["limit"] = json!(257);
        assert_eq!(w.mac_phone_request(request.clone())["error"], "format");
        request["limit"] = json!(1);
        w.archive.set_locked(PEER, true).unwrap();
        assert_eq!(w.mac_phone_request(request.clone())["error"], "privacy");
        assert_eq!(w.mac_phone_request(bounds.clone())["error"], "privacy");
        w.archive.set_locked(PEER, false).unwrap();
        w.chat_export.allowed = false;
        assert_eq!(w.mac_phone_request(request.clone())["error"], "account");
        w.chat_export.allowed = true;
        w.account_session += 1;
        assert_eq!(w.mac_phone_request(request)["error"], "account");
        assert_eq!(w.mac_phone_request(bounds)["error"], "account");
        assert!(events.try_recv().is_err());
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
