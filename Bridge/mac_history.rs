//! Date navigation within one local conversation. Never walk from the latest
//! message to the target date or materialize the entire chat to find its ends.
use super::{Archive, Message, Result, SEARCH_COLUMNS, params, searched_message};
use crate::model::ChatLink;

const BOUNDS: &str = "
    SELECT COALESCE((SELECT timestamp FROM messages
                     WHERE chat=?1 AND timestamp>0 ORDER BY timestamp ASC LIMIT 1), 0),
           COALESCE((SELECT timestamp FROM messages
                     WHERE chat=?1 AND timestamp>0 ORDER BY timestamp DESC LIMIT 1), 0)";

fn page_sql(older: bool) -> String {
    let (direction, range, relation, include_boundary) = if older {
        ("DESC", "timestamp BETWEEN 1 AND ?2", "<", "0")
    } else {
        ("ASC", "timestamp >= MAX(1, ?2)", ">", "1")
    };
    // Keep the timestamp range outside the tie-breaking expression so either
    // direction can seek straight into messages_by_time(chat, timestamp).
    // Same-second order must match Archive::messages, including imports where
    // history_order differs from insertion order. Resolve the ID locally so
    // rowids never leave the archive. Without an ID, the boundary second
    // belongs entirely to the forward page.
    format!(
        "SELECT {SEARCH_COLUMNS} FROM messages
         WHERE chat=?1 AND {range}
         AND (timestamp != ?2 OR CASE WHEN ?3 IS NULL THEN {include_boundary}
              ELSE (COALESCE(history_order, 9223372036854775807), rowid) {relation}
                   (SELECT COALESCE(history_order, 9223372036854775807), rowid
                    FROM messages WHERE chat=?1 AND timestamp=?2 AND id=?3) END)
         ORDER BY timestamp {direction}, COALESCE(history_order, 9223372036854775807) {direction}, rowid {direction}
         LIMIT ?4"
    )
}

// Never hold up the worker for a whole chat when a category is sparse. The
// extra row gives the next seek position, even on a page with zero matches.
const SHARED_SCAN: usize = 2048;
type SharedKey = (i64, i64, usize); // timestamp, rowid, next link in this message

#[derive(Default)]
pub(crate) struct SharedPage {
    pub(crate) messages: Vec<Message>,
    pub(crate) links: Vec<ChatLink>,
    pub(crate) next: Option<SharedKey>,
}

fn shared_sql(section: &str, older: bool) -> String {
    // Match the pinned ChatShared categories, including its link candidates.
    // Only constant fragments are interpolated. Skip quote bodies, reaction
    // lists and mentions, keeping the column positions of searched_message.
    let matches = match section {
        "media" => "json_extract(content,'$.kind') IN ('image','video')",
        "docs" => "json_extract(content,'$.kind') = 'document'",
        "links" => {
            "json_extract(content,'$.kind') = 'text' AND
                  (json_extract(content,'$.preview') IS NOT NULL OR
                   json_extract(content,'$.text') LIKE '%http://%' OR
                   json_extract(content,'$.text') LIKE '%https://%' OR
                   json_extract(content,'$.text') LIKE '%www.%')"
        }
        _ => "0",
    };
    // The rowid is the final key of messages_by_time(chat, timestamp).
    // Scanning that index in reverse also reverses its same-second ties.
    let (relation, direction) = if older { ("<=", "DESC") } else { (">=", "ASC") };
    format!(
        "SELECT chat,id,sender,sender_name,from_me,timestamp,
                CASE WHEN json_valid(content) THEN CASE WHEN {matches} THEN content END END,
                status,NULL,'[]',edited,
                CASE WHEN ?5 AND length(thumbnail) <= 32768 THEN thumbnail END,
                '[]',forwarded,delivered_at,read_at,history_order,rowid
         FROM messages INDEXED BY messages_by_time
         WHERE chat=?1 AND (timestamp,rowid) {relation} (?2,?3)
         ORDER BY timestamp {direction},rowid {direction} LIMIT ?4"
    )
}

impl Archive {
    pub(crate) fn mac_history_bounds(&self, chat: &str) -> Result<(i64, i64)> {
        self.connection
            .query_row(BOUNDS, [chat], |row| Ok((row.get(0)?, row.get(1)?)))
    }

    pub(crate) fn mac_history_page(
        &self,
        chat: &str,
        at: i64,
        older: bool,
        cursor: Option<&str>,
        limit: usize,
    ) -> Result<(Vec<Message>, bool)> {
        let mut statement = self.connection.prepare_cached(&page_sql(older))?;
        let mut rows = statement.query(params![chat, at, cursor, limit as i64 + 1])?;
        let mut messages = Vec::with_capacity(limit);
        while messages.len() < limit {
            let Some(row) = rows.next()? else { break };
            messages.push(searched_message(row)?);
        }
        if older {
            messages.reverse();
        }
        let more = messages.len() == limit && rows.next()?.is_some();
        Ok((messages, more))
    }

    pub(crate) fn mac_shared_page(
        &self,
        chat: &str,
        section: &str,
        start: SharedKey,
        older: bool,
        limit: usize,
        posters: bool,
    ) -> Result<SharedPage> {
        let mut statement = self
            .connection
            .prepare_cached(&shared_sql(section, older))?;
        let mut rows = statement.query(params![
            chat,
            start.0,
            start.1,
            SHARED_SCAN as i64 + 1,
            posters && section != "links"
        ])?;
        let mut page = SharedPage::default();
        let mut scanned = 0;
        while let Some(row) = rows.next()? {
            let (time, rid) = (row.get(5)?, row.get(17)?);
            if scanned == SHARED_SCAN {
                page.next = Some((time, rid, 0));
                break;
            }
            scanned += 1;
            if row.get_ref(6)? == rusqlite::types::ValueRef::Null {
                continue;
            }
            if section == "links" {
                let message = searched_message(row)?;
                // A page can stop in one message containing many URLs. If
                // it disappeared, never apply its ordinal to the next row.
                let skip = if (time, rid) == (start.0, start.1) {
                    start.2
                } else {
                    0
                };
                // The client reverses newer pages for a newest-first view.
                // Reverse the within-message order too, even across pages.
                let mut links = message.content.web_links();
                if !older {
                    links.reverse();
                }
                for (index, (url, title)) in links.into_iter().enumerate().skip(skip) {
                    if page.links.len() == limit {
                        page.next = Some((time, rid, index));
                        return Ok(page);
                    }
                    page.links.push(ChatLink {
                        message: message.id.clone(),
                        timestamp: time,
                        url,
                        title,
                    });
                }
            } else {
                if page.messages.len() == limit {
                    page.next = Some((time, rid, 0));
                    break;
                }
                let mut message = searched_message(row)?;
                if message
                    .content
                    .media()
                    .is_some_and(|media| media.path.is_some())
                {
                    message.thumbnail = None;
                }
                page.messages.push(message);
            }
        }
        Ok(page)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use rusqlite::StatementStatus::VmStep;

    #[test]
    fn date_lookup_work_does_not_scale_with_distance_from_latest() {
        let archive = Archive::in_memory().unwrap();
        archive.execute_for_tests(
            "WITH RECURSIVE series(t) AS
                 (SELECT 1 UNION ALL SELECT t+1 FROM series WHERE t<20000)
             INSERT INTO messages(chat,id,sender,from_me,timestamp,content)
             SELECT 'sample', CAST(t AS TEXT), 'sample', 0, t, '{}' FROM series;",
        );
        let mut ends = archive.connection.prepare(BOUNDS).unwrap();
        let bounds: (i64, i64) = ends
            .query_row(["sample"], |row| Ok((row.get(0)?, row.get(1)?)))
            .unwrap();
        assert_eq!(bounds, (1, 20000));
        assert!(ends.get_status(VmStep) < 500);
        for older in [true, false] {
            let mut page = archive.connection.prepare(&page_sql(older)).unwrap();
            let count = page
                .query_map(params!["sample", 10000, "10000", 10], |row| {
                    row.get::<_, i64>(5)
                })
                .unwrap()
                .collect::<Result<Vec<_>>>()
                .unwrap();
            assert_eq!(count.len(), 10);
            assert_eq!(count[0], if older { 9999 } else { 10001 });
            let steps = page.get_status(VmStep);
            assert!(steps < 5000, "{steps} VM steps for 10 rows");
            let mut shared = archive
                .connection
                .prepare(&shared_sql("media", older))
                .unwrap();
            let rid = if older { i64::MAX } else { i64::MIN };
            let scanned = shared
                .query_map(params!["sample", 10000, rid, 10, false], |row| {
                    row.get::<_, i64>(5)
                })
                .unwrap()
                .collect::<Result<Vec<_>>>()
                .unwrap();
            assert_eq!(scanned.len(), 10);
            assert_eq!(scanned[0], 10000);
            let steps = shared.get_status(VmStep);
            assert!(steps < 5000, "{steps} VM steps for 10 shared rows");
        }
    }
}
