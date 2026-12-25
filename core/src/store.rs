//! The vault: Markdown files on disk, with SQLite holding only bookkeeping.

use crate::blocks::{self, BlockKind};
use crate::doc::{self, DocData};
use crate::inline::{self, SpanStyle};
use crate::merge::{self, Received, VersionVector};
use rusqlite::{params, Connection, OptionalExtension};
use serde::{Deserialize, Serialize};
use std::cmp::Ordering;
use std::collections::{BTreeMap, HashMap, HashSet};
use std::fs;
use std::io::Write;
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

#[derive(Debug, thiserror::Error, uniffi::Error)]
#[uniffi(flat_error)]
pub enum NotedError {
    #[error("文件读写失败:{0}")]
    Io(#[from] std::io::Error),
    #[error("索引数据库出错:{0}")]
    Db(#[from] rusqlite::Error),
    #[error("数据格式错误:{0}")]
    Data(#[from] serde_json::Error),
    #[error("找不到这项内容")]
    NotFound,
    #[error("{0}")]
    Other(String),
}
pub type Result<T> = std::result::Result<T, NotedError>;

pub fn other<T>(s: impl Into<String>) -> Result<T> {
    Err(NotedError::Other(s.into()))
}

#[derive(Debug, Clone, Default, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(default)]
pub struct FolderData {
    pub name: String,
    pub parent: Option<String>,
    pub icon: String,
    pub modified: i64,
}

#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "lowercase")]
pub enum Data {
    Doc(DocData),
    Folder(FolderData),
}

/// The unit of synchronisation.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Record {
    pub id: String,
    pub vv: VersionVector,
    pub deleted: bool,
    pub data: Data,
}

struct Entry {
    rec: Record,
    path: Option<String>,
    file_hash: String,
    shared: bool,
    opened: i64,
}

#[derive(Debug, Clone)]
pub struct Peer {
    pub id: String,
    pub name: String,
    pub key: Vec<u8>,
    pub last_sync: i64,
}

#[derive(Debug, PartialEq)]
pub enum Applied {
    Unchanged,
    Updated,
    /// Both sides had edits; true when the same lines were touched.
    Merged(bool),
}

pub struct Store {
    pub vault: PathBuf,
    db: Connection,
    pub device: String,
    entries: HashMap<String, Entry>,
}

const HISTORY_INTERVAL: i64 = 5 * 60 * 1000;
const HISTORY_KEEP: i64 = 100;

pub fn now() -> i64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |d| d.as_millis() as i64)
}

pub fn hex(b: &[u8]) -> String {
    b.iter().map(|x| format!("{x:02x}")).collect()
}

pub fn new_id() -> String {
    let mut b = [0u8; 10];
    getrandom::getrandom(&mut b).expect("system random source");
    hex(&b)
}

fn hash(b: &[u8]) -> String {
    blake3::hash(b).to_hex()[..32].to_string()
}

pub fn atomic_write(path: &Path, bytes: &[u8]) -> std::io::Result<()> {
    if let Some(p) = path.parent() {
        fs::create_dir_all(p)?;
    }
    let tmp = path.with_file_name(format!(".{}.tmp", new_id()));
    let result = (|| {
        let mut f = fs::File::create(&tmp)?;
        f.write_all(bytes)?;
        f.sync_all()?;
        fs::rename(&tmp, path)
    })();
    if result.is_err() {
        let _ = fs::remove_file(&tmp);
    }
    result
}

/// Makes a file name that is safe on every platform and cannot escape its directory.
pub fn sanitize(name: &str) -> String {
    let mut s: String =
        name.chars().map(|c| if c.is_control() || "/\\:*?\"<>|".contains(c) { '-' } else { c }).collect();
    while s.len() > 180 {
        s.pop();
    }
    let s = s.trim().trim_start_matches('.').trim_end_matches(['.', ' ']).to_string();
    if s.is_empty() { "无标题".into() } else if s.eq_ignore_ascii_case("assets") { format!("{s}-") } else { s }
}

pub fn valid_asset(name: &str) -> bool {
    !name.is_empty() && name.len() <= 250 && !name.starts_with('.') && !name.contains(['/', '\\', '\0'])
}

/// Asset names end in a content hash, so a received file can be verified by its name.
pub fn asset_matches(name: &str, bytes: &[u8]) -> bool {
    let stem = name.rsplit_once('.').map_or(name, |x| x.0);
    valid_asset(name) && stem.rsplit_once('-').is_some_and(|(_, h)| h.len() == 16 && hash(bytes).starts_with(h))
}

/// `name` or `name 2`, `name 3`…
pub(crate) fn stem_matches(stem: &str, want: &str) -> bool {
    stem == want
        || stem
            .strip_prefix(want)
            .and_then(|s| s.strip_prefix(' '))
            .is_some_and(|n| !n.is_empty() && n.bytes().all(|c| c.is_ascii_digit()))
}

impl Store {
    pub fn open(vault: &Path, state: &Path) -> Result<Store> {
        fs::create_dir_all(vault.join("assets"))?;
        fs::create_dir_all(state)?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            fs::set_permissions(state, fs::Permissions::from_mode(0o700))?;
        }
        let db = Connection::open(state.join("noted.sqlite"))?;
        db.busy_timeout(std::time::Duration::from_secs(5))?;
        db.execute_batch(
            "PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL;
             CREATE TABLE IF NOT EXISTS records(id TEXT PRIMARY KEY, vv TEXT NOT NULL, data TEXT NOT NULL,
                deleted INTEGER NOT NULL, path TEXT, file_hash TEXT NOT NULL, shared INTEGER NOT NULL, opened INTEGER NOT NULL);
             CREATE TABLE IF NOT EXISTS history(n INTEGER PRIMARY KEY AUTOINCREMENT, id TEXT NOT NULL,
                vv TEXT NOT NULL, data TEXT NOT NULL, at INTEGER NOT NULL);
             CREATE INDEX IF NOT EXISTS history_id ON history(id, n);
             CREATE TABLE IF NOT EXISTS peers(id TEXT PRIMARY KEY, name TEXT NOT NULL, key BLOB NOT NULL, last_sync INTEGER NOT NULL);
             CREATE TABLE IF NOT EXISTS kv(key TEXT PRIMARY KEY, value BLOB NOT NULL);",
        )?;
        let mut store = Store { vault: vault.into(), db, device: String::new(), entries: HashMap::new() };
        store.load()?;
        Ok(store)
    }

    fn load(&mut self) -> Result<()> {
        let mut q = self.db.prepare("SELECT id, vv, data, deleted, path, file_hash, shared, opened FROM records")?;
        let rows = q.query_map([], |r| {
            Ok((
                r.get::<_, String>(0)?,
                r.get::<_, String>(1)?,
                r.get::<_, String>(2)?,
                r.get::<_, bool>(3)?,
                r.get::<_, Option<String>>(4)?,
                r.get::<_, String>(5)?,
                r.get::<_, bool>(6)?,
                r.get::<_, i64>(7)?,
            ))
        })?;
        for row in rows {
            let (id, vv, data, deleted, path, file_hash, shared, opened) = row?;
            let rec = Record { id: id.clone(), vv: serde_json::from_str(&vv)?, deleted, data: serde_json::from_str(&data)? };
            self.entries.insert(id, Entry { rec, path, file_hash, shared, opened });
        }
        Ok(())
    }

    // ---- small persistent values ----

    pub fn kv(&self, key: &str) -> Result<Option<Vec<u8>>> {
        Ok(self.db.query_row("SELECT value FROM kv WHERE key=?1", [key], |r| r.get(0)).optional()?)
    }

    pub fn set_kv(&self, key: &str, value: &[u8]) -> Result<()> {
        self.db.execute("INSERT OR REPLACE INTO kv VALUES(?1, ?2)", params![key, value])?;
        Ok(())
    }

    pub fn peers(&self) -> Result<Vec<Peer>> {
        let mut q = self.db.prepare("SELECT id, name, key, last_sync FROM peers ORDER BY name")?;
        let v = q
            .query_map([], |r| Ok(Peer { id: r.get(0)?, name: r.get(1)?, key: r.get(2)?, last_sync: r.get(3)? }))?
            .collect::<std::result::Result<_, _>>()?;
        Ok(v)
    }

    pub fn save_peer(&self, p: &Peer) -> Result<()> {
        self.db.execute(
            "INSERT OR REPLACE INTO peers VALUES(?1, ?2, ?3, ?4)",
            params![p.id, p.name, p.key, p.last_sync],
        )?;
        Ok(())
    }

    pub fn remove_peer(&self, id: &str) -> Result<()> {
        self.db.execute("DELETE FROM peers WHERE id=?1", [id])?;
        Ok(())
    }

    // ---- reading ----

    pub fn docs(&self) -> impl Iterator<Item = (&String, &DocData, i64)> {
        self.entries.iter().filter_map(|(id, e)| match &e.rec.data {
            Data::Doc(d) if !e.rec.deleted => Some((id, d, e.opened)),
            _ => None,
        })
    }

    pub fn folders(&self) -> impl Iterator<Item = (&String, &FolderData)> {
        self.entries.iter().filter_map(|(id, e)| match &e.rec.data {
            Data::Folder(f) if !e.rec.deleted => Some((id, f)),
            _ => None,
        })
    }

    pub fn doc(&self, id: &str) -> Result<&DocData> {
        match self.entries.get(id) {
            Some(Entry { rec: Record { data: Data::Doc(d), deleted: false, .. }, .. }) => Ok(d),
            _ => Err(NotedError::NotFound),
        }
    }

    pub fn folder(&self, id: &str) -> Option<&FolderData> {
        match self.entries.get(id) {
            Some(Entry { rec: Record { data: Data::Folder(f), deleted: false, .. }, .. }) => Some(f),
            _ => None,
        }
    }

    pub fn doc_path(&self, id: &str) -> Option<PathBuf> {
        self.entries.get(id)?.path.as_ref().map(|p| self.vault.join(p))
    }

    pub fn mark_opened(&mut self, id: &str) -> Result<()> {
        if let Some(e) = self.entries.get_mut(id) {
            e.opened = now();
            self.db.execute("UPDATE records SET opened=?2 WHERE id=?1", params![id, e.opened])?;
        }
        Ok(())
    }

    /// Finds the page a `[[title]]` refers to, preferring the most recently edited match.
    pub fn resolve(&self, title: &str) -> Option<String> {
        let t = title.split('#').next().unwrap_or("").trim().to_lowercase();
        self.docs()
            .filter(|(_, d, _)| d.trashed.is_none() && d.title.trim().to_lowercase() == t)
            .max_by_key(|(id, d, _)| (d.modified, id.to_string()))
            .map(|(id, ..)| id.clone())
    }

    pub fn backlinks(&self, id: &str) -> Result<Vec<String>> {
        let title = self.doc(id)?.title.trim().to_lowercase();
        let mut v: Vec<_> = self
            .docs()
            .filter(|(other, d, _)| *other != id && d.trashed.is_none() && links_to(&d.body, &title))
            .map(|(id, d, _)| (d.modified, id.clone()))
            .collect();
        v.sort_by(|a, b| b.cmp(a));
        Ok(v.into_iter().map(|x| x.1).collect())
    }

    // ---- paths ----

    fn folder_path(&self, id: &str) -> Option<PathBuf> {
        let (mut parts, mut cur, mut seen) = (vec![], Some(id.to_string()), HashSet::new());
        while let Some(id) = cur {
            // Two devices can move folders into each other; the loop is cut at the top.
            if !seen.insert(id.clone()) {
                break;
            }
            match self.folder(&id) {
                Some(f) => {
                    parts.push(sanitize(&f.name));
                    cur = f.parent.clone();
                }
                None if parts.is_empty() => return None,
                None => break,
            }
        }
        Some(parts.iter().rev().collect())
    }

    fn wanted_path(&self, id: &str, d: &DocData) -> String {
        let dir = if d.trashed.is_some() {
            PathBuf::from(".trash")
        } else {
            d.folder.as_deref().and_then(|f| self.folder_path(f)).unwrap_or_default()
        };
        let stem = sanitize(&d.title);
        let current = self.entries.get(id).and_then(|e| e.path.clone());
        if let Some(cur) = &current {
            let p = Path::new(cur);
            let s = p.file_stem().unwrap_or_default().to_string_lossy();
            if p.parent() == Some(&dir) && stem_matches(&s, &stem) {
                return cur.clone();
            }
        }
        let used: HashSet<String> = self
            .entries
            .iter()
            .filter(|(k, _)| *k != id)
            .filter_map(|(_, e)| e.path.as_ref().map(|p| p.to_lowercase()))
            .collect();
        for n in 1.. {
            let name = if n == 1 { format!("{stem}.md") } else { format!("{stem} {n}.md") };
            let p = dir.join(name).to_string_lossy().into_owned();
            let mine = current.as_ref().is_some_and(|c| c.to_lowercase() == p.to_lowercase());
            if mine || (!used.contains(&p.to_lowercase()) && !self.vault.join(&p).exists()) {
                return p;
            }
        }
        unreachable!()
    }

    // ---- writing ----

    fn persist(&self, id: &str) -> Result<()> {
        let e = &self.entries[id];
        self.db.execute(
            "INSERT OR REPLACE INTO records VALUES(?1,?2,?3,?4,?5,?6,?7,?8)",
            params![
                id,
                serde_json::to_string(&e.rec.vv)?,
                serde_json::to_string(&e.rec.data)?,
                e.rec.deleted,
                e.path,
                e.file_hash,
                e.shared,
                e.opened
            ],
        )?;
        Ok(())
    }

    /// Brings the file on disk in line with the record.
    fn sync_file(&mut self, id: &str) -> Result<()> {
        let e = &self.entries[id];
        let old = e.path.clone();
        let (path, file_hash) = match &e.rec.data {
            Data::Doc(d) if !e.rec.deleted => {
                let path = self.wanted_path(id, d);
                let stem = Path::new(&path).file_stem().unwrap_or_default().to_string_lossy().into_owned();
                let text = doc::write(id, d, stem != d.title);
                let h = hash(text.as_bytes());
                if old.as_deref() != Some(&path) || h != e.file_hash || !self.vault.join(&path).exists() {
                    atomic_write(&self.vault.join(&path), text.as_bytes())?;
                }
                (Some(path), h)
            }
            _ => (None, String::new()),
        };
        if let Some(old) = old.filter(|o| Some(o) != path.as_ref()) {
            // On a case-insensitive disk a case-only rename is the same file.
            let same = path.as_ref().is_some_and(|p| p.to_lowercase() == old.to_lowercase());
            if same {
                let _ = fs::rename(self.vault.join(&old), self.vault.join(path.as_ref().unwrap()));
            } else {
                match fs::remove_file(self.vault.join(&old)) {
                    Err(e) if e.kind() != std::io::ErrorKind::NotFound => return Err(e.into()),
                    _ => {}
                }
            }
        }
        let e = self.entries.get_mut(id).unwrap();
        e.path = path;
        e.file_hash = file_hash;
        Ok(())
    }

    /// Creates folder directories and moves files whose folder was renamed or removed.
    fn relocate(&mut self) -> Result<()> {
        let dirs: Vec<PathBuf> = self.folders().filter_map(|(id, _)| self.folder_path(id)).collect();
        for d in &dirs {
            fs::create_dir_all(self.vault.join(d))?;
        }
        let ids: Vec<String> = self.docs().map(|x| x.0.clone()).collect();
        for id in ids {
            let e = &self.entries[&id];
            let Data::Doc(d) = &e.rec.data else { continue };
            if e.path.as_deref() != Some(self.wanted_path(&id, d).as_str()) {
                self.sync_file(&id)?;
                self.persist(&id)?;
            }
        }
        let keep: HashSet<PathBuf> = dirs.into_iter().collect();
        self.prune_dirs(Path::new(""), &keep);
        Ok(())
    }

    /// Removes empty directories that no longer belong to a folder. Never deletes files.
    fn prune_dirs(&self, rel: &Path, keep: &HashSet<PathBuf>) {
        let Ok(list) = fs::read_dir(self.vault.join(rel)) else { return };
        for f in list.flatten() {
            let name = f.file_name().to_string_lossy().into_owned();
            if !f.file_type().is_ok_and(|t| t.is_dir()) || name.starts_with('.') || (rel == Path::new("") && name == "assets") {
                continue;
            }
            let p = rel.join(&name);
            self.prune_dirs(&p, keep);
            if !keep.contains(&p) {
                let dir = self.vault.join(&p);
                let _ = fs::remove_file(dir.join(".DS_Store"));
                let _ = fs::remove_dir(dir);
            }
        }
    }

    fn snapshot(&self, id: &str) -> Result<()> {
        let e = &self.entries[id];
        if !matches!(e.rec.data, Data::Doc(_)) {
            return Ok(());
        }
        let vv = serde_json::to_string(&e.rec.vv)?;
        let last: Option<String> = self
            .db
            .query_row("SELECT vv FROM history WHERE id=?1 ORDER BY n DESC LIMIT 1", [id], |r| r.get(0))
            .optional()?;
        if last.as_ref() != Some(&vv) {
            self.db.execute(
                "INSERT INTO history(id, vv, data, at) VALUES(?1,?2,?3,?4)",
                params![id, vv, serde_json::to_string(&e.rec.data)?, now()],
            )?;
            self.db.execute(
                "DELETE FROM history WHERE id=?1 AND n <= (SELECT n FROM history WHERE id=?1 ORDER BY n DESC LIMIT 1 OFFSET ?2)",
                params![id, HISTORY_KEEP],
            )?;
        }
        Ok(())
    }

    /// Records a change made on this device.
    fn commit(&mut self, id: &str, data: Data, deleted: bool) -> Result<()> {
        let is_folder = matches!(data, Data::Folder(_));
        if let Some(e) = self.entries.get(id) {
            if e.rec.data == data && e.rec.deleted == deleted {
                return Ok(());
            }
            let last: Option<i64> = self
                .db
                .query_row("SELECT at FROM history WHERE id=?1 ORDER BY n DESC LIMIT 1", [id], |r| r.get(0))
                .optional()?;
            // A version another device has seen may become a merge base, so it is always kept.
            if e.shared || last.map_or(true, |t| now() - t > HISTORY_INTERVAL) {
                self.snapshot(id)?;
            }
        }
        let e = self.entries.entry(id.to_string()).or_insert_with(|| Entry {
            rec: Record { id: id.into(), vv: BTreeMap::new(), deleted, data: data.clone() },
            path: None,
            file_hash: String::new(),
            shared: false,
            opened: 0,
        });
        *e.rec.vv.entry(self.device.clone()).or_insert(0) += 1;
        e.rec.data = data;
        e.rec.deleted = deleted;
        e.shared = false;
        self.persist(id)?;
        if is_folder {
            self.relocate()?;
        } else {
            self.sync_file(id)?;
            self.persist(id)?;
        }
        Ok(())
    }

    pub fn put_doc(&mut self, id: &str, mut d: DocData) -> Result<()> {
        self.refresh(id)?;
        d.modified = now();
        if d.created == 0 {
            d.created = d.modified;
        }
        self.commit(id, Data::Doc(d), false)
    }

    /// Changes metadata without touching the body or the edit time.
    pub fn edit_doc(&mut self, id: &str, f: impl FnOnce(&mut DocData)) -> Result<()> {
        self.refresh(id)?;
        let mut d = self.doc(id)?.clone();
        f(&mut d);
        self.commit(id, Data::Doc(d), false)
    }

    pub fn put_folder(&mut self, id: &str, mut f: FolderData) -> Result<()> {
        // A folder cannot live inside itself.
        let (mut cur, mut hops) = (f.parent.clone(), 0);
        while let Some(p) = cur {
            if p == id || hops > 64 {
                return other("不能把文件夹移动到它自己里面");
            }
            hops += 1;
            cur = self.folder(&p).and_then(|x| x.parent.clone());
        }
        f.modified = now();
        self.commit(id, Data::Folder(f), false)
    }

    /// Saves an edited body. `base` is the text the editor started from, so changes that
    /// arrived in the meantime are merged instead of overwritten.
    pub fn save_body(&mut self, id: &str, base: &str, body: &str) -> Result<String> {
        self.refresh(id)?;
        let mut d = self.doc(id)?.clone();
        let body = body.replace("\r\n", "\n");
        let merged = if d.body == base { body } else { merge::text(base, &d.body, &body).0 };
        if merged != d.body {
            d.body = merged.clone();
            self.put_doc(id, d)?;
        }
        Ok(merged)
    }

    /// Renames a page and updates every `[[link]]` that pointed to it.
    pub fn rename(&mut self, id: &str, title: &str) -> Result<()> {
        let title = title.replace(['\n', '[', ']', '|'], " ").trim().to_string();
        let mut d = self.doc(id)?.clone();
        if d.title == title {
            return Ok(());
        }
        let old = d.title.clone();
        let sole = self.resolve(&old).as_deref() == Some(id) && !old.is_empty() && !title.is_empty();
        let affected = if sole { self.backlinks(id)? } else { vec![] };
        d.title = title.clone();
        self.put_doc(id, d)?;
        for other in affected {
            let mut d = self.doc(&other)?.clone();
            for end in ["]]", "|", "#"] {
                d.body = d.body.replace(&format!("[[{old}{end}"), &format!("[[{title}{end}"));
            }
            self.put_doc(&other, d)?;
        }
        Ok(())
    }

    /// Removes a document for good; a tombstone tells other devices to do the same.
    pub fn purge(&mut self, id: &str) -> Result<()> {
        let title = self.doc(id)?.title.clone();
        self.commit(id, Data::Doc(DocData { title, ..Default::default() }), true)?;
        self.db.execute("DELETE FROM history WHERE id=?1", [id])?;
        Ok(())
    }

    /// Moves everything inside to the trash, then removes the folder and its subfolders.
    pub fn remove_folder(&mut self, id: &str) -> Result<()> {
        let mut all = vec![id.to_string()];
        let mut i = 0;
        while i < all.len() {
            let kids: Vec<String> = self
                .folders()
                .filter(|(k, f)| f.parent.as_deref() == Some(&all[i]) && !all.contains(k))
                .map(|x| x.0.clone())
                .collect();
            all.extend(kids);
            i += 1;
        }
        let docs: Vec<String> = self
            .docs()
            .filter(|(_, d, _)| d.trashed.is_none() && d.folder.as_ref().is_some_and(|f| all.contains(f)))
            .map(|x| x.0.clone())
            .collect();
        let t = now();
        for d in docs {
            self.edit_doc(&d, |d| d.trashed = Some(t))?;
        }
        for f in all.iter().rev() {
            if let Some(data) = self.folder(f).cloned() {
                self.commit(f, Data::Folder(data), true)?;
            }
        }
        Ok(())
    }

    // ---- history ----

    pub fn history(&self, id: &str) -> Result<Vec<(i64, i64, DocData)>> {
        let mut q = self.db.prepare("SELECT n, at, data FROM history WHERE id=?1 ORDER BY n DESC")?;
        let rows = q.query_map([id], |r| Ok((r.get::<_, i64>(0)?, r.get::<_, i64>(1)?, r.get::<_, String>(2)?)))?;
        let mut out = vec![];
        for r in rows {
            let (n, at, data) = r?;
            if let Data::Doc(d) = serde_json::from_str(&data)? {
                out.push((n, at, d));
            }
        }
        Ok(out)
    }

    pub fn restore(&mut self, id: &str, version: i64) -> Result<()> {
        let Some((_, _, old)) = self.history(id)?.into_iter().find(|v| v.0 == version) else {
            return Err(NotedError::NotFound);
        };
        self.snapshot(id)?;
        let mut d = self.doc(id)?.clone();
        d.body = old.body;
        d.title = old.title;
        self.put_doc(id, d)
    }

    fn base_for(&self, id: &str, a: &VersionVector, b: &VersionVector) -> Result<Option<Data>> {
        let mut q = self.db.prepare("SELECT vv, data FROM history WHERE id=?1 ORDER BY n DESC")?;
        let rows = q.query_map([id], |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?)))?;
        for r in rows {
            let (vv, data) = r?;
            let vv: VersionVector = serde_json::from_str(&vv)?;
            let covered = |x| matches!(merge::compare(&vv, x), Some(Ordering::Less | Ordering::Equal));
            if covered(a) && covered(b) {
                return Ok(Some(serde_json::from_str(&data)?));
            }
        }
        Ok(None)
    }

    // ---- synchronisation ----

    pub fn index(&self) -> Vec<(String, VersionVector)> {
        self.entries.iter().map(|(id, e)| (id.clone(), e.rec.vv.clone())).collect()
    }

    /// Records the other side is missing. Marks them as shared.
    pub fn newer_than(&mut self, theirs: &HashMap<String, VersionVector>) -> Result<Vec<Record>> {
        let empty = VersionVector::new();
        let ids: Vec<String> = self
            .entries
            .iter()
            .filter(|(id, e)| {
                let t = theirs.get(*id).unwrap_or(&empty);
                !matches!(merge::compare(&e.rec.vv, t), Some(Ordering::Less | Ordering::Equal))
            })
            .map(|(id, _)| id.clone())
            .collect();
        let mut out = vec![];
        for id in ids {
            let e = self.entries.get_mut(&id).unwrap();
            e.shared = true;
            out.push(e.rec.clone());
            self.persist(&id)?;
        }
        Ok(out)
    }

    pub fn apply(&mut self, r: Record) -> Result<Applied> {
        if !doc::valid_id(&r.id) {
            return other("对方发来了无效的记录");
        }
        self.refresh(&r.id)?;
        let is_folder = matches!(r.data, Data::Folder(_));
        let id = r.id.clone();
        let (rec, outcome) = match self.entries.get(&id).map(|e| &e.rec) {
            None => (r, Applied::Updated),
            Some(mine) => match merge::receive(&self.device, mine, &r, || self.base_for(&id, &mine.vv, &r.vv))? {
                Received::Keep => return Ok(Applied::Unchanged),
                Received::Mismatch => return other("对方发来的记录类型不一致"),
                Received::Replace => {
                    self.snapshot(&id)?;
                    (r, Applied::Updated)
                }
                Received::Merged(rec, overlap) => {
                    let same = mine.data == r.data && mine.deleted == r.deleted;
                    self.snapshot(&id)?;
                    (rec, if same { Applied::Updated } else { Applied::Merged(overlap) })
                }
            },
        };
        let gone = rec.deleted;
        let (path, file_hash, opened) =
            self.entries.get(&id).map_or((None, String::new(), 0), |e| (e.path.clone(), e.file_hash.clone(), e.opened));
        self.entries.insert(id.clone(), Entry { rec, path, file_hash, shared: true, opened });
        self.persist(&id)?;
        if is_folder {
            self.relocate()?;
        } else {
            self.sync_file(&id)?;
            self.persist(&id)?;
        }
        if gone {
            self.db.execute("DELETE FROM history WHERE id=?1", [&id])?;
        }
        Ok(outcome)
    }

    // ---- external edits ----

    /// Picks up a change another program made to this document's file.
    fn refresh(&mut self, id: &str) -> Result<()> {
        let Some(e) = self.entries.get(id) else { return Ok(()) };
        let Some(path) = e.path.clone() else { return Ok(()) };
        let Ok(text) = fs::read_to_string(self.vault.join(&path)) else { return Ok(()) };
        let h = hash(text.as_bytes());
        if h == e.file_hash {
            return Ok(());
        }
        let Data::Doc(old) = e.rec.data.clone() else { return Ok(()) };
        let (_, mut d) = doc::read(&text);
        let stem = Path::new(&path).file_stem().unwrap_or_default().to_string_lossy().into_owned();
        if d.title.is_empty() {
            d.title = if stem_matches(&stem, &sanitize(&old.title)) { old.title.clone() } else { stem };
        }
        d.folder = old.folder.clone();
        d.trashed = old.trashed;
        d.created = if d.created == 0 { old.created } else { d.created };
        d.modified = now();
        self.entries.get_mut(id).unwrap().file_hash = h;
        self.commit(id, Data::Doc(d), false)
    }

    /// Compares the vault with the index. Returns true if anything changed.
    pub fn scan(&mut self) -> Result<bool> {
        let before = self.index();
        let mut files = vec![];
        self.walk(Path::new(""), &mut files, 0)?;
        let known_docs = self.docs().filter(|(_, d, _)| d.trashed.is_none()).count();
        if files.is_empty() && known_docs > 0 {
            // The folder was emptied or replaced as a whole: rebuild it rather than trash everything.
            let ids: Vec<String> = self.docs().map(|x| x.0.clone()).collect();
            for id in ids {
                self.sync_file(&id)?;
                self.persist(&id)?;
            }
            return Ok(false);
        }
        let by_path: HashMap<String, String> =
            self.entries.iter().filter_map(|(id, e)| e.path.clone().map(|p| (p, id.clone()))).collect();
        let mut seen: HashSet<String> = HashSet::new();
        let mut strangers = vec![];
        for rel in files {
            let key = rel.to_string_lossy().into_owned();
            match by_path.get(&key) {
                Some(id) => {
                    seen.insert(id.clone());
                    self.refresh(id)?;
                }
                None => strangers.push(rel),
            }
        }
        for rel in strangers {
            let Ok(text) = fs::read_to_string(self.vault.join(&rel)) else { continue };
            let (id, mut d) = doc::read(&text);
            let stem = rel.file_stem().unwrap_or_default().to_string_lossy().into_owned();
            let folder = self.folder_for_dir(rel.parent().unwrap_or(Path::new("")))?;
            let key = rel.to_string_lossy().into_owned();
            let moved = id.filter(|id| !seen.contains(id) && self.doc(id).is_ok());
            let id = match moved {
                Some(id) => {
                    let old = self.doc(&id)?.clone();
                    let old_stem = self.doc_path(&id).and_then(|p| p.file_stem().map(|s| s.to_string_lossy().into_owned()));
                    d.title = if old_stem.as_ref() == Some(&stem) { old.title } else { stem };
                    d.modified = now();
                    id
                }
                None => {
                    // A note without a title stays that way when its file is indexed afresh.
                    let untitled = doc::is_untitled(&text) && stem_matches(&stem, &sanitize(""));
                    if !untitled && (d.title.is_empty() || sanitize(&d.title) != stem) {
                        d.title = stem;
                    }
                    let meta = fs::metadata(self.vault.join(&rel))?;
                    let ms = |t: std::io::Result<SystemTime>| {
                        t.ok().and_then(|t| t.duration_since(UNIX_EPOCH).ok()).map_or_else(now, |d| d.as_millis() as i64)
                    };
                    d.modified = ms(meta.modified());
                    if d.created == 0 {
                        d.created = ms(meta.created()).min(d.modified);
                    }
                    new_id()
                }
            };
            d.folder = folder;
            d.trashed = None;
            seen.insert(id.clone());
            // Adopt the file where it is, so committing rewrites it in place.
            if let Some(e) = self.entries.get_mut(&id) {
                e.path = Some(key);
                e.file_hash.clear();
                self.commit(&id, Data::Doc(d), false)?;
            } else {
                let e = Entry {
                    rec: Record { id: id.clone(), vv: BTreeMap::new(), deleted: false, data: Data::Doc(DocData::default()) },
                    path: Some(key),
                    file_hash: String::new(),
                    shared: false,
                    opened: 0,
                };
                self.entries.insert(id.clone(), e);
                self.commit(&id, Data::Doc(d), false)?;
            }
        }
        let missing: Vec<String> = self
            .docs()
            .filter(|(id, d, _)| d.trashed.is_none() && !seen.contains(*id))
            .map(|x| x.0.clone())
            .collect();
        for id in missing {
            self.edit_doc(&id, |d| d.trashed = Some(now()))?;
        }
        self.relocate()?;
        let before: HashMap<_, _> = before.into_iter().collect();
        Ok(self.entries.len() != before.len() || self.entries.iter().any(|(id, e)| before.get(id) != Some(&e.rec.vv)))
    }

    fn walk(&self, rel: &Path, out: &mut Vec<PathBuf>, depth: usize) -> Result<()> {
        if depth > 32 {
            return Ok(());
        }
        for f in fs::read_dir(self.vault.join(rel))?.flatten() {
            let name = f.file_name().to_string_lossy().into_owned();
            let Ok(t) = f.file_type() else { continue };
            if name.starts_with('.') || (rel == Path::new("") && name == "assets") {
                continue;
            }
            // Symbolic links are neither files nor directories here, so they are never followed.
            if t.is_dir() {
                self.walk(&rel.join(&name), out, depth + 1)?;
            } else if t.is_file() && name.to_lowercase().ends_with(".md") {
                out.push(rel.join(&name));
            }
        }
        Ok(())
    }

    fn folder_for_dir(&mut self, dir: &Path) -> Result<Option<String>> {
        let mut parent: Option<String> = None;
        for part in dir.components() {
            let name = part.as_os_str().to_string_lossy().into_owned();
            let found = self.folders().find(|(_, f)| f.parent == parent && sanitize(&f.name) == name).map(|x| x.0.clone());
            parent = Some(match found {
                Some(id) => id,
                None => {
                    let id = new_id();
                    self.put_folder(&id, FolderData { name, parent, ..Default::default() })?;
                    id
                }
            });
        }
        Ok(parent)
    }

    // ---- assets ----

    pub fn assets(&self) -> Vec<String> {
        fs::read_dir(self.vault.join("assets"))
            .map(|d| d.flatten().filter(|f| f.file_type().is_ok_and(|t| t.is_file())).map(|f| f.file_name().to_string_lossy().into_owned()).filter(|n| valid_asset(n)).collect())
            .unwrap_or_default()
    }

    pub fn asset_file(&self, name: &str) -> Option<PathBuf> {
        let name = name.strip_prefix("assets/").unwrap_or(name);
        valid_asset(name).then(|| self.vault.join("assets").join(name))
    }

    /// Stores a file under a name derived from its content and returns the Markdown path.
    pub fn add_asset(&self, name: &str, bytes: &[u8]) -> Result<String> {
        let (stem, ext) = name.rsplit_once('.').unwrap_or((name, "bin"));
        let clean = |s: &str, n: usize| -> String {
            let s: String = s.chars().map(|c| if c.is_alphanumeric() || c == '_' { c } else { '-' }).collect();
            s.trim_matches('-').chars().take(n).collect()
        };
        let (mut stem, ext) = (clean(stem, 40), clean(ext, 10).to_lowercase());
        // Re-adding an asset does not grow its name.
        if let Some((s, h)) = stem.clone().rsplit_once('-') {
            if h.len() == 16 && h.bytes().all(|c| c.is_ascii_hexdigit()) {
                stem = s.into();
            }
        }
        let stem = if stem.is_empty() { "file".into() } else { stem };
        let file = format!("{stem}-{}.{}", &hash(bytes)[..16], if ext.is_empty() { "bin" } else { &ext });
        let path = self.vault.join("assets").join(&file);
        if !path.exists() {
            atomic_write(&path, bytes)?;
        }
        Ok(format!("assets/{file}"))
    }

    // ---- search ----

    /// Every word must appear in the title, tags or body. Works for any script.
    pub fn search(&self, query: &str) -> Vec<(String, String)> {
        let words: Vec<String> = query.to_lowercase().split_whitespace().map(String::from).collect();
        if words.is_empty() {
            return vec![];
        }
        let mut hits = vec![];
        for (id, d, _) in self.docs().filter(|(_, d, _)| d.trashed.is_none()) {
            let title = d.title.to_lowercase();
            let tags = d.tags.join(" ").to_lowercase();
            let body = d.body.to_lowercase();
            let mut score = 0;
            let all = words.iter().all(|w| {
                let tag = w.trim_start_matches('#');
                let s = if title == *w { 100 } else if title.contains(w) { 40 } else { 0 }
                    + if !tag.is_empty() && tags.contains(tag) { 20 } else { 0 }
                    + body.matches(w.as_str()).take(10).count();
                score += s;
                s > 0
            });
            if all {
                hits.push((score, d.modified, id.clone(), snippet(&d.body, &words)));
            }
        }
        hits.sort_by(|a, b| (b.0, b.1, &b.2).cmp(&(a.0, a.1, &a.2)));
        hits.into_iter().take(200).map(|h| (h.2, h.3)).collect()
    }
}

fn snippet(body: &str, words: &[String]) -> String {
    let line = body
        .lines()
        .find(|l| {
            let l = l.to_lowercase();
            words.iter().any(|w| l.contains(w))
        })
        .or_else(|| body.lines().find(|l| !l.trim().is_empty()))
        .unwrap_or("");
    let text = inline::plain(&blocks::classify(line).content);
    let chars: Vec<char> = text.chars().collect();
    let low: Vec<char> = chars.iter().map(|c| c.to_lowercase().next().unwrap_or(*c)).collect();
    let at = words
        .iter()
        .filter_map(|w| {
            let w: Vec<char> = w.chars().collect();
            low.windows(w.len().max(1)).position(|x| x == w)
        })
        .min()
        .unwrap_or(0);
    let from = at.saturating_sub(18);
    let mut s: String = chars.iter().skip(from).take(110).collect();
    if from > 0 {
        s.insert(0, '…');
    }
    s
}

fn links_to(body: &str, title: &str) -> bool {
    body.contains("[[")
        && page_links(body).iter().any(|t| t.split('#').next().unwrap_or("").trim().to_lowercase() == title)
}

pub fn page_links(body: &str) -> Vec<String> {
    let mut out = vec![];
    for b in blocks::parse(body) {
        match b.kind {
            BlockKind::Code | BlockKind::Mermaid | BlockKind::Math => {}
            BlockKind::PageCard | BlockKind::PageLink => out.push(b.target),
            _ => out.extend(inline::targets(&b.text).into_iter().filter(|t| t.0 == SpanStyle::WikiLink).map(|t| t.1)),
        }
    }
    out
}

/// `#tags` written in the text itself.
pub fn body_tags(body: &str) -> Vec<String> {
    let mut out = vec![];
    if !body.contains('#') {
        return out;
    }
    for b in blocks::parse(body) {
        if !matches!(b.kind, BlockKind::Code | BlockKind::Mermaid | BlockKind::Math) {
            out.extend(inline::targets(&b.content).into_iter().filter(|t| t.0 == SpanStyle::Tag).map(|t| t.1));
        }
    }
    out
}
