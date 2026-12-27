"""Small, checked hooks into the pinned worker. Leave Vendor unchanged."""
from pathlib import Path

src = Path("build/zapfast-main/src")

def replace_once(file, old, new):
    path = src / file
    text = path.read_text()
    if text.count(new) == 1:
        return
    if text.count(old) != 1:
        raise SystemExit(f"Unexpected source in {file} for iPhone import")
    path.write_text(text.replace(old, new))

replace_once("backend.rs", "pub enum Command {", """pub enum Command {
    MacPhone {
        request: serde_json::Value,
        reply: std::sync::mpsc::Sender<serde_json::Value>,
    },""")
replace_once("backend/worker.rs", "mod archive_chats;", """mod archive_chats;
mod mac_phone;""")
replace_once("archive.rs", "mod broadcast_lists;", """mod broadcast_lists;
mod mac_history;""")
replace_once("backend/worker.rs", "            Command::SetHistoryPrefetch { on, focused } => {", """            Command::MacPhone { request, reply } => {
                let _ = reply.send(self.mac_phone_request(request));
            }
            Command::SetHistoryPrefetch { on, focused } => {""")
replace_once("archive.rs", """    pub fn begin_batch(&self) -> Result<()> {
        self.connection.execute_batch("SAVEPOINT outer_batch")
    }""", """    pub fn begin_batch(&self) -> Result<()> {
        self.connection.execute_batch("SAVEPOINT outer_batch")
    }

    pub(crate) fn mac_phone_batch(&self) -> Result<Batch<'_>> {
        Batch::begin(&self.connection)
    }

    pub(crate) fn mac_phone_protected(&self, chat: &str) -> Result<bool> {
        self.connection.query_row(
            "SELECT EXISTS(SELECT 1 FROM chats WHERE id=?1 AND locked!=0)",
            [chat], |row| row.get(0))
    }""")
