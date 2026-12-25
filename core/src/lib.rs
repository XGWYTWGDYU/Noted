//! Noted's core: everything that is not drawing pixels. Exposed to Swift through UniFFI.

uniffi::setup_scaffolding!();

pub mod blocks;
pub mod dnssd;
pub mod doc;
pub mod inline;
pub mod merge;
pub mod net;
#[cfg(kani)]
mod proofs;
pub mod store;
pub mod transfer;

use blocks::{Block, BlockKind, BlockText, Table};
use doc::DocData;
use inline::Span;
use net::{lock, CoreListener, Engine, Event, SyncStatus};
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use store::{new_id, now, FolderData, NotedError, Result, Store};

#[derive(Debug, Clone, uniffi::Record)]
pub struct DocMeta {
    pub title: String,
    pub folder: Option<String>,
    pub icon: String,
    pub aura: String,
    pub tags: Vec<String>,
    pub favorite: bool,
}

/// Everything a library card needs, without the body.
#[derive(Debug, Clone, uniffi::Record)]
pub struct DocSummary {
    pub id: String,
    pub meta: DocMeta,
    /// Tags from the metadata and from `#tags` in the text.
    pub all_tags: Vec<String>,
    pub preview: String,
    pub image: Option<String>,
    pub words: u32,
    pub trashed: Option<i64>,
    pub created: i64,
    pub modified: i64,
    pub opened: i64,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct Folder {
    pub id: String,
    pub name: String,
    pub parent: Option<String>,
    pub icon: String,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct SearchHit {
    pub id: String,
    pub snippet: String,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct Version {
    pub number: i64,
    pub at: i64,
    pub title: String,
    pub body: String,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct Stats {
    pub characters: u32,
    pub words: u32,
    pub paragraphs: u32,
    pub minutes: u32,
}

fn count(text: &str) -> (u32, u32) {
    let (mut words, mut chars, mut in_word) = (0, 0, false);
    for c in text.chars() {
        if !c.is_whitespace() {
            chars += 1;
        }
        // Chinese, Japanese and Korean text is counted by character.
        let cjk = matches!(c as u32, 0x3040..=0x30ff | 0x3400..=0x9fff | 0xac00..=0xd7af | 0xf900..=0xfaff | 0x20000..=0x3ffff);
        let latin = !cjk && (c.is_alphanumeric() || (in_word && matches!(c, '\'' | '-' | '’')));
        words += (cjk || (latin && !in_word)) as u32;
        in_word = latin;
    }
    (words, chars)
}

fn meta(d: &DocData) -> DocMeta {
    DocMeta {
        title: d.title.clone(),
        folder: d.folder.clone(),
        icon: d.icon.clone(),
        aura: d.aura.clone(),
        tags: d.tags.clone(),
        favorite: d.favorite,
    }
}

fn summarize(id: &str, d: &DocData, opened: i64) -> DocSummary {
    let (mut preview, mut image, mut words) = (String::new(), None, 0);
    for b in blocks::parse(&d.body) {
        if b.kind == BlockKind::Image && image.is_none() {
            image = Some(b.target.clone());
        }
        if matches!(b.kind, BlockKind::Divider | BlockKind::PageBreak | BlockKind::Html | BlockKind::Image) {
            continue;
        }
        let text = match b.kind {
            BlockKind::Code | BlockKind::Mermaid | BlockKind::Math => b.content.clone(),
            BlockKind::Table => blocks::parse_table(&b.text).header.join(" · "),
            _ => inline::plain(&b.content),
        };
        words += count(&text).0;
        if preview.chars().count() < 260 && !text.trim().is_empty() {
            let mark = match b.kind {
                BlockKind::Bullet | BlockKind::Toggle => "• ",
                BlockKind::Check if b.checked => "☑ ",
                BlockKind::Check => "☐ ",
                _ => "",
            };
            preview += &format!("{mark}{}\n", text.trim());
        }
    }
    let mut all_tags = d.tags.clone();
    for t in store::body_tags(&d.body) {
        if !all_tags.contains(&t) {
            all_tags.push(t);
        }
    }
    DocSummary {
        id: id.into(),
        meta: meta(d),
        all_tags,
        preview: preview.trim_end().chars().take(400).collect(),
        image,
        words,
        trashed: d.trashed,
        created: d.created,
        modified: d.modified,
        opened,
    }
}

#[derive(uniffi::Object)]
pub struct Noted {
    engine: Arc<Engine>,
    cache: Mutex<HashMap<String, (DocData, DocSummary)>>,
}

impl Noted {
    fn write<T>(&self, f: impl FnOnce(&mut Store) -> Result<T>) -> Result<T> {
        let r = f(&mut lock(&self.engine.store));
        self.engine.emit(Event::LibraryChanged);
        self.engine.trigger();
        r
    }
    fn store(&self) -> std::sync::MutexGuard<'_, Store> {
        lock(&self.engine.store)
    }
}

#[uniffi::export]
impl Noted {
    #[uniffi::constructor]
    pub fn new(vault: String, state: String, device_name: String) -> Result<Arc<Self>> {
        // The engine assigns the device id, which has to be known before the first write.
        let engine = Engine::new(Store::open(Path::new(&vault), Path::new(&state))?, &device_name)?;
        lock(&engine.store).scan()?;
        Ok(Arc::new(Noted { engine, cache: Default::default() }))
    }

    pub fn set_listener(&self, listener: Box<dyn CoreListener>) {
        *lock(&self.engine.listener) = Some(Arc::from(listener));
    }

    // ---- library ----

    pub fn docs(&self) -> Vec<DocSummary> {
        let s = self.store();
        let mut cache = lock(&self.cache);
        let mut next = HashMap::new();
        let mut out = vec![];
        for (id, d, opened) in s.docs() {
            let entry = match cache.remove(id) {
                Some((old, mut sum)) if old == *d => {
                    sum.opened = opened;
                    (old, sum)
                }
                _ => (d.clone(), summarize(id, d, opened)),
            };
            out.push(entry.1.clone());
            next.insert(id.clone(), entry);
        }
        *cache = next;
        out.sort_by(|a, b| (b.modified, &b.id).cmp(&(a.modified, &a.id)));
        out
    }

    pub fn folders(&self) -> Vec<Folder> {
        let s = self.store();
        let mut v: Vec<Folder> = s
            .folders()
            .map(|(id, f)| Folder {
                id: id.clone(),
                name: f.name.clone(),
                parent: f.parent.clone().filter(|p| s.folder(p).is_some()),
                icon: f.icon.clone(),
            })
            .collect();
        v.sort_by(|a, b| (a.name.to_lowercase(), &a.id).cmp(&(b.name.to_lowercase(), &b.id)));
        v
    }

    pub fn body(&self, id: String) -> Result<String> {
        Ok(self.store().doc(&id)?.body.clone())
    }

    pub fn mark_opened(&self, id: String) -> Result<()> {
        self.store().mark_opened(&id)
    }

    pub fn create_doc(&self, title: String, body: String, folder: Option<String>) -> Result<String> {
        let id = new_id();
        self.write(|s| s.put_doc(&id, DocData { title, body, folder, ..Default::default() }))?;
        Ok(id)
    }

    /// Creates a page to be linked as `[[title]]`; the title is made unique so the link is unambiguous.
    pub fn create_page(&self, title: String, folder: Option<String>) -> Result<String> {
        let title = title.replace(['[', ']', '|', '#', '\n'], " ");
        let base = if title.trim().is_empty() { "无标题".to_string() } else { title.trim().to_string() };
        self.write(|s| {
            let title = (1..).map(|n| if n == 1 { base.clone() } else { format!("{base} {n}") }).find(|t| s.resolve(t).is_none()).unwrap();
            s.put_doc(&new_id(), DocData { title: title.clone(), folder, ..Default::default() })?;
            Ok(title)
        })
    }

    pub fn duplicate(&self, id: String, title: String) -> Result<String> {
        let mut d = self.store().doc(&id)?.clone();
        d.title = title;
        d.favorite = false;
        d.created = 0;
        let new = new_id();
        self.write(|s| s.put_doc(&new, d))?;
        Ok(new)
    }

    pub fn save_body(&self, id: String, base: String, body: String) -> Result<String> {
        self.write(|s| s.save_body(&id, &base, &body))
    }

    pub fn rename(&self, id: String, title: String) -> Result<()> {
        self.write(|s| s.rename(&id, &title))
    }

    /// Updates everything except the title, which has to go through `rename`.
    pub fn set_meta(&self, id: String, m: DocMeta) -> Result<()> {
        self.write(|s| {
            s.edit_doc(&id, |d| {
                d.folder = m.folder;
                d.icon = m.icon;
                d.aura = m.aura;
                d.tags = m.tags;
                d.favorite = m.favorite;
            })
        })
    }

    pub fn trash(&self, id: String) -> Result<()> {
        self.write(|s| s.edit_doc(&id, |d| d.trashed = Some(now())))
    }

    pub fn untrash(&self, id: String) -> Result<()> {
        self.write(|s| s.edit_doc(&id, |d| d.trashed = None))
    }

    pub fn purge(&self, id: String) -> Result<()> {
        self.write(|s| s.purge(&id))
    }

    pub fn create_folder(&self, name: String, parent: Option<String>) -> Result<String> {
        let id = new_id();
        self.write(|s| s.put_folder(&id, FolderData { name, parent, ..Default::default() }))?;
        Ok(id)
    }

    pub fn update_folder(&self, folder: Folder) -> Result<()> {
        self.write(|s| s.put_folder(&folder.id, FolderData { name: folder.name, parent: folder.parent, icon: folder.icon, modified: 0 }))
    }

    pub fn remove_folder(&self, id: String) -> Result<()> {
        self.write(|s| s.remove_folder(&id))
    }

    pub fn search(&self, query: String) -> Vec<SearchHit> {
        self.store().search(&query).into_iter().map(|(id, snippet)| SearchHit { id, snippet }).collect()
    }

    pub fn resolve(&self, title: String) -> Option<String> {
        self.store().resolve(&title)
    }

    pub fn backlinks(&self, id: String) -> Vec<String> {
        self.store().backlinks(&id).unwrap_or_default()
    }

    pub fn history(&self, id: String) -> Result<Vec<Version>> {
        let v = self.store().history(&id)?;
        Ok(v.into_iter().map(|(number, at, d)| Version { number, at, title: d.title, body: d.body }).collect())
    }

    pub fn restore(&self, id: String, version: i64) -> Result<()> {
        self.write(|s| s.restore(&id, version))
    }

    /// Looks for changes made by other programs.
    pub fn rescan(&self) -> Result<bool> {
        let changed = self.store().scan()?;
        if changed {
            self.engine.emit(Event::LibraryChanged);
            self.engine.trigger();
        }
        Ok(changed)
    }

    // ---- files ----

    pub fn add_asset(&self, name: String, bytes: Vec<u8>) -> Result<String> {
        self.store().add_asset(&name, &bytes)
    }

    pub fn asset_path(&self, path: String) -> Option<String> {
        self.store().asset_file(&path).filter(|p| p.is_file()).map(|p| p.to_string_lossy().into_owned())
    }

    pub fn file_path(&self, id: String) -> Option<String> {
        self.store().doc_path(&id).map(|p| p.to_string_lossy().into_owned())
    }

    pub fn import_path(&self, path: String, folder: Option<String>) -> Result<Vec<String>> {
        self.write(|s| transfer::import(s, Path::new(&path), folder))
    }

    pub fn export_doc(&self, id: String, format: String, directory: String) -> Result<String> {
        transfer::export(&self.store(), &id, &format, Path::new(&directory)).map(text)
    }

    pub fn export_all(&self, directory: String) -> Result<String> {
        transfer::export_all(&self.store(), Path::new(&directory)).map(text)
    }

    pub fn doc_markdown(&self, id: String) -> Result<String> {
        Ok(transfer::markdown(self.store().doc(&id)?))
    }

    pub fn doc_html(&self, id: String) -> Result<String> {
        let s = self.store();
        Ok(transfer::html_page(&s, s.doc(&id)?))
    }

    pub fn html_fragment(&self, markdown: String) -> String {
        transfer::html_body(&self.store(), &markdown)
    }

    // ---- sync ----

    pub fn sync_start(&self) -> Result<()> {
        self.engine.start()
    }

    pub fn sync_stop(&self) {
        self.engine.stop()
    }

    pub fn sync_now(&self) {
        self.engine.trigger()
    }

    pub fn sync_status(&self) -> SyncStatus {
        self.engine.status()
    }

    pub fn set_device_name(&self, name: String) -> Result<()> {
        self.store().set_kv("name", name.as_bytes())?;
        *lock(&self.engine.name) = name;
        self.engine.emit(Event::SyncChanged);
        Ok(())
    }

    pub fn begin_pairing(&self) -> String {
        self.engine.begin_pairing()
    }

    pub fn cancel_pairing(&self) {
        self.engine.cancel_pairing()
    }

    pub fn pair(&self, target: String, code: String) -> Result<String> {
        self.engine.pair(&target, &code)
    }

    pub fn unpair(&self, id: String) -> Result<()> {
        self.engine.unpair(&id)
    }
}

fn text(p: PathBuf) -> String {
    p.to_string_lossy().into_owned()
}

#[uniffi::export]
pub fn parse_blocks(body: String) -> Vec<Block> {
    blocks::parse(&body)
}

#[uniffi::export]
pub fn classify_block(text: String) -> Block {
    blocks::classify(&text)
}

#[uniffi::export]
pub fn join_blocks(blocks: Vec<BlockText>) -> String {
    blocks::join(&blocks)
}

#[uniffi::export]
pub fn inline_spans(text: String) -> Vec<Span> {
    inline::spans(&text)
}

#[uniffi::export]
pub fn plain_text(markdown: String) -> String {
    blocks::parse(&markdown).into_iter().map(|b| inline::plain(&b.content)).collect::<Vec<_>>().join("\n")
}

#[uniffi::export]
pub fn parse_table(text: String) -> Table {
    blocks::parse_table(&text)
}

#[uniffi::export]
pub fn format_table(table: Table) -> String {
    blocks::format_table(&table)
}

#[uniffi::export]
pub fn text_stats(markdown: String) -> Stats {
    let parsed = blocks::parse(&markdown);
    let text = parsed.iter().map(|b| inline::plain(&b.content)).collect::<Vec<_>>().join("\n");
    let (words, characters) = count(&text);
    let paragraphs = parsed.iter().filter(|b| !matches!(b.kind, BlockKind::Divider | BlockKind::PageBreak)).count() as u32;
    Stats { characters, words, paragraphs, minutes: words.div_ceil(350) }
}

impl From<uniffi::UnexpectedUniFFICallbackError> for NotedError {
    fn from(e: uniffi::UnexpectedUniFFICallbackError) -> Self {
        NotedError::Other(e.reason)
    }
}
