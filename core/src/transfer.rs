//! Import and export.

use crate::blocks::{self, BlockKind};
use crate::doc::{self, DocData};
use crate::inline::{self, escape_html, safe_url, SpanStyle};
use crate::store::{atomic_write, new_id, other, sanitize, stem_matches, FolderData, NotedError, Result, Store};
use std::fs;
use std::path::{Path, PathBuf};

const IMAGES: [&str; 9] = ["png", "jpg", "jpeg", "gif", "webp", "heic", "svg", "tiff", "bmp"];

fn ext(p: &Path) -> String {
    p.extension().map_or(String::new(), |e| e.to_string_lossy().to_lowercase())
}

fn percent_decode(s: &str) -> String {
    let (b, mut out, mut i) = (s.as_bytes(), vec![], 0);
    while i < b.len() {
        let hex = s.get(i + 1..i + 3).and_then(|h| u8::from_str_radix(h, 16).ok());
        match (b[i], hex) {
            (b'%', Some(v)) => {
                out.push(v);
                i += 3;
            }
            (c, _) => {
                out.push(c);
                i += 1;
            }
        }
    }
    String::from_utf8(out).unwrap_or_else(|_| s.to_string())
}

/// Imports a Markdown file, a TextBundle or a whole folder. Returns the new document ids.
pub fn import(store: &mut Store, path: &Path, folder: Option<String>) -> Result<Vec<String>> {
    let mut out = vec![];
    if path.is_dir() && ext(path) != "textbundle" {
        import_dir(store, path, path, folder, &mut out, 0)?;
    } else {
        let root = if path.is_dir() { path } else { path.parent().unwrap_or(path) };
        out.push(import_one(store, path, root, folder)?);
    }
    Ok(out)
}

fn import_dir(s: &mut Store, dir: &Path, root: &Path, parent: Option<String>, out: &mut Vec<String>, depth: usize) -> Result<()> {
    if depth > 32 {
        return Ok(());
    }
    let mut list: Vec<PathBuf> = fs::read_dir(dir)?
        .flatten()
        .filter(|f| !f.file_name().to_string_lossy().starts_with('.') && !f.file_type().is_ok_and(|t| t.is_symlink()))
        .map(|f| f.path())
        .collect();
    list.sort();
    // The folder is created only once it turns out to contain notes.
    let mut here: Option<String> = None;
    for p in list {
        let bundle = ext(&p) == "textbundle";
        let note = p.is_file() && matches!(ext(&p).as_str(), "md" | "markdown" | "txt");
        if !(bundle || note || (p.is_dir() && has_notes(&p, 0))) {
            continue;
        }
        if here.is_none() {
            let name = dir.file_name().map_or("导入".into(), |n| n.to_string_lossy().into_owned());
            let id = new_id();
            s.put_folder(&id, FolderData { name, parent: parent.clone(), ..Default::default() })?;
            here = Some(id);
        }
        if bundle || note {
            out.push(import_one(s, &p, if bundle { &p } else { root }, here.clone())?);
        } else {
            import_dir(s, &p, root, here.clone(), out, depth + 1)?;
        }
    }
    Ok(())
}

fn has_notes(dir: &Path, depth: usize) -> bool {
    depth < 32
        && fs::read_dir(dir).is_ok_and(|l| {
            l.flatten().any(|f| {
                let p = f.path();
                matches!(ext(&p).as_str(), "md" | "markdown" | "txt" | "textbundle")
                    || f.file_type().is_ok_and(|t| t.is_dir()) && has_notes(&p, depth + 1)
            })
        })
}

fn import_one(s: &mut Store, path: &Path, root: &Path, folder: Option<String>) -> Result<String> {
    let file = if path.is_dir() {
        match ["text.md", "text.markdown", "text.txt"].iter().map(|n| path.join(n)).find(|p| p.is_file()) {
            Some(p) => p,
            None => return other("这个 TextBundle 里没有 text.md"),
        }
    } else {
        path.to_path_buf()
    };
    let text = String::from_utf8_lossy(&fs::read(&file)?).into_owned();
    let (_, mut d) = doc::read(&text);
    if d.title.is_empty() {
        let mut lines = d.body.splitn(2, '\n');
        match lines.next().and_then(|l| l.strip_prefix("# ")) {
            Some(h) => {
                d.title = inline::plain(h.trim());
                d.body = lines.next().unwrap_or("").trim_start_matches('\n').to_string();
            }
            None => {
                let stem = path.file_stem().map_or(String::new(), |s| s.to_string_lossy().into_owned());
                // Our own exports of untitled notes carry the placeholder name and no heading.
                d.title = if stem_matches(&stem, &sanitize("")) { String::new() } else { stem };
            }
        }
    }
    d.body = import_assets(s, &d.body, file.parent().unwrap_or(root), root)?;
    d.folder = folder;
    d.trashed = None;
    let id = new_id();
    s.put_doc(&id, d)?;
    Ok(id)
}

/// Copies files the text refers to. Only files inside `root` are ever read.
fn import_assets(s: &Store, body: &str, dir: &Path, root: &Path) -> Result<String> {
    let mut body = body.to_string();
    let Ok(root) = root.canonicalize() else { return Ok(body) };
    let mut seen = vec![];
    for (style, target) in inline::targets(&body) {
        let embed = style == SpanStyle::WikiLink && IMAGES.contains(&ext(Path::new(&target)).as_str());
        if !(matches!(style, SpanStyle::Image | SpanStyle::Link) || embed) || target.contains("://") || seen.contains(&target) {
            continue;
        }
        let name = percent_decode(&target);
        let found = [dir.join(&name), root.join(&name), root.join("assets").join(&name)]
            .into_iter()
            .filter_map(|p| p.canonicalize().ok())
            .find(|p| p.starts_with(&root) && p.is_file());
        let Some(p) = found.filter(|p| !matches!(ext(p).as_str(), "md" | "markdown")) else { continue };
        let file = p.file_name().unwrap_or_default().to_string_lossy().into_owned();
        let new = s.add_asset(&file, &fs::read(&p)?)?;
        if embed {
            body = body.replace(&format!("![[{target}]]"), &format!("![]({new})"));
        } else {
            for (a, b) in [("(", ")"), ("(", " \""), ("(<", ">")] {
                body = body.replace(&format!("]{a}{target}{b}"), &format!("]({new}{}", if b == " \"" { b } else { ")" }));
            }
        }
        seen.push(target);
    }
    Ok(body)
}

pub fn markdown(d: &DocData) -> String {
    let mut s = String::new();
    if !d.title.is_empty() {
        s = format!("# {}\n\n", d.title);
    }
    s += &d.body;
    s.push('\n');
    s
}

fn used_assets(d: &DocData) -> Vec<String> {
    let mut v: Vec<String> = inline::targets(&d.body).into_iter().map(|t| t.1).filter(|t| t.starts_with("assets/")).collect();
    v.sort();
    v.dedup();
    v
}

fn free_path(dir: &Path, stem: &str, ext: &str) -> PathBuf {
    (1..)
        .map(|n| dir.join(if n == 1 { format!("{stem}{ext}") } else { format!("{stem} {n}{ext}") }))
        .find(|p| !p.exists())
        .unwrap()
}

fn copy_assets(s: &Store, d: &DocData, dir: &Path) -> Result<()> {
    for a in used_assets(d) {
        if let Some(p) = s.asset_file(&a).filter(|p| p.is_file()) {
            fs::create_dir_all(dir.join("assets"))?;
            fs::copy(&p, dir.join("assets").join(p.file_name().unwrap()))?;
        }
    }
    Ok(())
}

/// `format` is `md`, `textbundle` or `html`. Existing files are never overwritten.
pub fn export(s: &Store, id: &str, format: &str, dest: &Path) -> Result<PathBuf> {
    let d = s.doc(id)?;
    let stem = sanitize(&d.title);
    fs::create_dir_all(dest)?;
    match format {
        "md" => {
            if used_assets(d).is_empty() {
                let p = free_path(dest, &stem, ".md");
                atomic_write(&p, markdown(d).as_bytes())?;
                return Ok(p);
            }
            let dir = free_path(dest, &stem, "");
            copy_assets(s, d, &dir)?;
            atomic_write(&dir.join(format!("{stem}.md")), markdown(d).as_bytes())?;
            Ok(dir)
        }
        "textbundle" => {
            let dir = free_path(dest, &stem, ".textbundle");
            copy_assets(s, d, &dir)?;
            atomic_write(&dir.join("text.md"), markdown(d).as_bytes())?;
            atomic_write(&dir.join("info.json"), br#"{"version":2,"type":"net.daringfireball.markdown","transient":false}"#)?;
            Ok(dir)
        }
        "html" => {
            let p = free_path(dest, &stem, ".html");
            atomic_write(&p, html_page(s, d).as_bytes())?;
            Ok(p)
        }
        _ => other("不支持的导出格式"),
    }
}

/// Exports every document as plain Markdown, keeping the folder structure.
pub fn export_all(s: &Store, dest: &Path) -> Result<PathBuf> {
    let root = free_path(dest, "Noted", "");
    fs::create_dir_all(&root)?;
    for (id, d, _) in s.docs().filter(|x| x.1.trashed.is_none()) {
        let Some(p) = s.doc_path(id) else { continue };
        let rel = p.strip_prefix(&s.vault).map_err(|_| NotedError::NotFound)?;
        atomic_write(&root.join(rel), markdown(d).as_bytes())?;
        copy_assets(s, d, &root)?;
        if let Some(depth) = rel.parent().map(|p| p.components().count()).filter(|n| *n > 0) {
            // Links are relative to the note, so nested notes point back up to the shared folder.
            let up = "../".repeat(depth);
            let text = markdown(d).replace("](assets/", &format!("]({up}assets/"));
            atomic_write(&root.join(rel), text.as_bytes())?;
        }
    }
    Ok(root)
}

fn base64(b: &[u8]) -> String {
    const T: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut s = String::with_capacity(b.len() * 4 / 3 + 4);
    for c in b.chunks(3) {
        let n = (c[0] as u32) << 16 | (*c.get(1).unwrap_or(&0) as u32) << 8 | *c.get(2).unwrap_or(&0) as u32;
        for i in 0..4 {
            s.push(if i <= c.len() { T[(n >> (18 - 6 * i)) as usize & 63] as char } else { '=' });
        }
    }
    s
}

fn embed(s: &Store, url: &str) -> String {
    let Some(p) = s.asset_file(url).filter(|p| url.starts_with("assets/") && p.is_file()) else { return safe_url(url) };
    let mime = match ext(&p).as_str() {
        "svg" => "image/svg+xml".into(),
        "jpg" => "image/jpeg".into(),
        e => format!("image/{e}"),
    };
    fs::read(&p).map_or_else(|_| safe_url(url), |b| format!("data:{mime};base64,{}", base64(&b)))
}

pub fn html_body(s: &Store, body: &str) -> String {
    let mut out = String::new();
    let mut lists: Vec<&str> = vec![];
    for b in blocks::parse(body) {
        let tag = match b.kind {
            BlockKind::Bullet | BlockKind::Toggle | BlockKind::Check => "ul",
            BlockKind::Ordered => "ol",
            _ => "",
        };
        let depth = if tag.is_empty() { 0 } else { b.level as usize + 1 };
        while lists.len() > depth || (lists.len() == depth && depth > 0 && lists[depth - 1] != tag) {
            out += &format!("</li></{}>", lists.pop().unwrap());
        }
        if depth > 0 {
            if lists.len() == depth {
                out += "</li>";
            }
            while lists.len() < depth {
                out += &format!("<{tag}>");
                lists.push(tag);
                if lists.len() < depth {
                    out += "<li>";
                }
            }
        }
        let text = inline::html(&b.content);
        out += &match b.kind {
            BlockKind::Heading => format!("<h{0}>{text}</h{0}>\n", b.level),
            BlockKind::Bullet | BlockKind::Toggle => format!("<li>{text}"),
            BlockKind::Ordered => format!("<li value=\"{}\">{text}", b.target),
            BlockKind::Check => {
                format!("<li class=\"check\"><input type=\"checkbox\" disabled{}> {text}", if b.checked { " checked" } else { "" })
            }
            BlockKind::Quote => format!("<blockquote>{text}</blockquote>\n"),
            BlockKind::Callout => format!("<aside class=\"{}\">{text}</aside>\n", escape_html(&b.target)),
            BlockKind::Code => format!("<pre><code class=\"language-{}\">{}</code></pre>\n", escape_html(&b.target), escape_html(&b.content)),
            BlockKind::Mermaid => format!("<pre class=\"mermaid\">{}</pre>\n", escape_html(&b.content)),
            BlockKind::Math => format!("<div class=\"math\">{}</div>\n", escape_html(&b.content)),
            BlockKind::Divider => "<hr>\n".into(),
            BlockKind::PageBreak => "<div class=\"pagebreak\"></div>\n".into(),
            BlockKind::Image => format!("<figure><img src=\"{}\" alt=\"{1}\"><figcaption>{1}</figcaption></figure>\n", embed(s, &b.target), escape_html(&b.content)),
            BlockKind::Table => {
                let t = blocks::parse_table(&b.text);
                let row = |r: &[String], tag: &str| {
                    let c: String = r.iter().map(|c| format!("<{tag}>{}</{tag}>", inline::html(c))).collect();
                    format!("<tr>{c}</tr>")
                };
                let rows: String = t.rows.iter().map(|r| row(r, "td")).collect();
                format!("<table><thead>{}</thead><tbody>{rows}</tbody></table>\n", row(&t.header, "th"))
            }
            BlockKind::PageLink | BlockKind::PageCard => format!("<p class=\"page\">{}</p>\n", escape_html(&b.content)),
            BlockKind::Html => format!("<pre>{}</pre>\n", escape_html(&b.text)),
            BlockKind::Paragraph | BlockKind::File | BlockKind::Bookmark => format!("<p>{}</p>\n", inline::html(&b.text)),
        };
    }
    while let Some(t) = lists.pop() {
        out += &format!("</li></{t}>");
    }
    out
}

pub fn html_page(s: &Store, d: &DocData) -> String {
    let title = escape_html(&d.title);
    let heading = if title.is_empty() { String::new() } else { format!("<h1>{title}</h1>\n") };
    format!(
        "<!DOCTYPE html>\n<html><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width\"><title>{title}</title><style>{}</style></head><body>{heading}{}</body></html>\n",
        include_str!("export.css"),
        html_body(s, &d.body)
    )
}
