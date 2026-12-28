//! Splits a Markdown body into blocks and joins them back without changing the text.
//! A block is always a verbatim slice of Markdown; `kind` and friends are derived from it.

use crate::inline;

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum BlockKind {
    Paragraph,
    Heading,
    Bullet,
    Ordered,
    Toggle,
    Check,
    Quote,
    Callout,
    Code,
    Mermaid,
    Math,
    Table,
    Divider,
    PageBreak,
    Image,
    File,
    PageLink,
    PageCard,
    Bookmark,
    Html,
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct Block {
    pub kind: BlockKind,
    /// Verbatim Markdown.
    pub text: String,
    /// Blank lines before this block.
    pub gap: u32,
    /// UTF-16 length of the leading syntax (`## `, `- `, `> `).
    pub prefix: u32,
    /// Heading level, list depth, or divider style (0 regular, 1 thick, 2 thin, 3 dotted).
    pub level: u32,
    /// Text without block syntax: code body, formula, list item text, image caption…
    pub content: String,
    /// URL, page title, code language, callout type or list number.
    pub target: String,
    pub checked: bool,
}

pub const PAGE_BREAK: &str = "<!-- pagebreak -->";

struct ListMark {
    kind: BlockKind,
    indent: usize,
    len: usize,
    number: String,
    checked: bool,
}

fn list_mark(line: &str) -> Option<ListMark> {
    let body = line.trim_start_matches([' ', '\t']);
    let lead = &line[..line.len() - body.len()];
    let indent = lead.chars().map(|c| if c == '\t' { 4 } else { 1 }).sum();
    let b = body.as_bytes();
    let (mut kind, mut len, mut number) = match b.first()? {
        b'-' | b'*' => (BlockKind::Bullet, 1, String::new()),
        b'+' => (BlockKind::Toggle, 1, String::new()),
        c if c.is_ascii_digit() => {
            let n = b.iter().take_while(|c| c.is_ascii_digit()).count();
            if n > 9 || !matches!(b.get(n), Some(b'.' | b')')) {
                return None;
            }
            (BlockKind::Ordered, n + 1, body[..n].to_string())
        }
        _ => return None,
    };
    match b.get(len) {
        Some(b' ' | b'\t') => len += 1,
        _ => return None,
    }
    let mut checked = false;
    let rest = &body[len..];
    if kind == BlockKind::Bullet && (rest.starts_with("[ ] ") || rest == "[ ]") {
        kind = BlockKind::Check;
        len += rest.len().min(4);
    } else if kind == BlockKind::Bullet && (rest.starts_with("[x] ") || rest.starts_with("[X] ")) {
        kind = BlockKind::Check;
        checked = true;
        len += 4;
    }
    if kind != BlockKind::Ordered {
        number.clear();
    }
    Some(ListMark { kind, indent, len: lead.len() + len, number, checked })
}

fn heading(line: &str) -> Option<usize> {
    let n = line.bytes().take_while(|c| *c == b'#').count();
    ((1..=6).contains(&n) && line.as_bytes().get(n) == Some(&b' ')).then_some(n)
}

fn divider(line: &str) -> Option<u32> {
    let t = line.trim();
    let c = t.chars().next()?;
    if !matches!(c, '-' | '*' | '_') || t.chars().any(|x| x != c && x != ' ') || t.matches(c).count() < 3 {
        return None;
    }
    Some(match c {
        '*' => 1,
        '_' => 2,
        _ if t.contains(' ') => 3,
        _ => 0,
    })
}

fn fence(line: &str) -> Option<(char, usize, &str)> {
    let t = line.trim_start();
    if line.len() - t.len() > 3 {
        return None;
    }
    let c = t.chars().next().filter(|c| matches!(c, '`' | '~'))?;
    let n = t.chars().take_while(|x| *x == c).count();
    let info = t[n..].trim();
    (n >= 3 && !info.contains('`')).then_some((c, n, info))
}

fn is_table_rule(line: &str) -> bool {
    let t = line.trim();
    t.contains('-') && t.contains('|') && t.chars().all(|c| matches!(c, '|' | '-' | ':' | ' '))
}

fn is_view(line: &str) -> bool {
    line.trim().starts_with("<!-- view:") && line.trim().ends_with("-->")
}

fn table_starts(lines: &[&str], i: usize) -> bool {
    lines.get(i).is_some_and(|l| l.contains('|')) && lines.get(i + 1).is_some_and(|l| is_table_rule(l))
}

fn starts_block(lines: &[&str], i: usize) -> bool {
    let l = lines[i];
    heading(l).is_some()
        || divider(l).is_some()
        || fence(l).is_some()
        || list_mark(l).is_some()
        || l.starts_with('>')
        || l.trim_start().starts_with("$$")
        || l.trim_start().starts_with("<!--")
        || standalone(l).is_some()
        || table_starts(lines, i)
}

/// Lines that are a single link, image or page reference and nothing else.
fn standalone(line: &str) -> Option<(BlockKind, String, String)> {
    let t = line.trim();
    if let Some(inner) = t.strip_prefix("![[").and_then(|s| s.strip_suffix("]]")) {
        if !inner.contains(['[', ']']) && !inner.trim().is_empty() {
            return Some((BlockKind::PageCard, inner.trim().into(), inner.trim().into()));
        }
    }
    if !(t.starts_with('[') || t.starts_with("![") || t.starts_with("http")) {
        return None;
    }
    let nodes = inline::parse(t);
    let [inline::Node::Styled(style, _, i, Some(target), _)] = nodes.as_slice() else { return None };
    let label = t[i.0..i.1].to_string();
    let kind = match style {
        inline::SpanStyle::Image => BlockKind::Image,
        inline::SpanStyle::WikiLink => BlockKind::PageLink,
        inline::SpanStyle::Link if target.starts_with("assets/") => BlockKind::File,
        inline::SpanStyle::Link if target.starts_with("http") && t.starts_with("http") => BlockKind::Bookmark,
        _ => return None,
    };
    Some((kind, label, target.clone()))
}

fn utf16(s: &str) -> u32 {
    s.encode_utf16().count() as u32
}

/// Derives the block's meaning from its text. Used on load and on every keystroke.
pub fn classify(text: &str) -> Block {
    let first = text.lines().next().unwrap_or("");
    let mut b = Block {
        kind: BlockKind::Paragraph,
        text: text.to_string(),
        gap: 0,
        prefix: 0,
        level: 0,
        content: text.to_string(),
        target: String::new(),
        checked: false,
    };
    let after_first = || text.split_once('\n').map_or("", |x| x.1);
    if let Some(n) = heading(first) {
        b.kind = BlockKind::Heading;
        b.level = n as u32;
        b.prefix = n as u32 + 1;
        b.content = text[n + 1..].trim().to_string();
    } else if let Some(style) = divider(first).filter(|_| !text.trim().contains('\n')) {
        b.kind = BlockKind::Divider;
        b.level = style;
        b.content.clear();
    } else if let Some((c, n, info)) = fence(first).filter(|_| text.contains('\n')) {
        b.kind = if info == "mermaid" { BlockKind::Mermaid } else { BlockKind::Code };
        b.target = info.to_string();
        let body = after_first();
        let closing = body.rsplit('\n').next().unwrap_or("").trim();
        let closed = closing.len() >= n && closing.chars().all(|x| x == c);
        b.content = if closed { body.rsplit_once('\n').map_or("", |x| x.0) } else { body }.to_string();
    } else if text.trim_start().starts_with("$$") {
        let t = text.trim().trim_start_matches("$$");
        b.kind = BlockKind::Math;
        b.content = t.strip_suffix("$$").unwrap_or(t).trim_matches('\n').to_string();
    } else if let Some(m) = list_mark(first) {
        b.kind = m.kind;
        b.level = (m.indent / 2).min(8) as u32;
        b.prefix = utf16(&first[..m.len.min(first.len())]);
        b.content = text[m.len.min(first.len())..].to_string();
        b.target = m.number;
        b.checked = m.checked;
    } else if text.starts_with('>') {
        let strip = |l: &str| {
            let l = l.strip_prefix('>').unwrap_or(l);
            l.strip_prefix(' ').unwrap_or(l).to_string()
        };
        let lines: Vec<String> = text.lines().map(strip).collect();
        b.prefix = if first.starts_with("> ") { 2 } else { 1 };
        let tag = lines[0].trim().strip_prefix("[!").and_then(|s| s.strip_suffix(']'));
        if let Some(tag) = tag {
            b.kind = BlockKind::Callout;
            b.target = tag.to_ascii_lowercase();
            b.content = lines[1..].join("\n");
        } else {
            b.kind = BlockKind::Quote;
            b.content = lines.join("\n");
        }
    } else if text.trim() == PAGE_BREAK {
        b.kind = BlockKind::PageBreak;
        b.content.clear();
    } else {
        let lines: Vec<&str> = text.lines().collect();
        let skip = lines.first().is_some_and(|l| is_view(l)) as usize;
        if table_starts(&lines, skip) {
            b.kind = BlockKind::Table;
        } else if text.starts_with("<!--") || text.starts_with('<') && text.trim_end().ends_with('>') {
            b.kind = BlockKind::Html;
        } else if let Some((kind, label, target)) = standalone(first).filter(|_| lines.len() == 1) {
            b.kind = kind;
            b.content = label;
            b.target = target;
        }
    }
    b
}

pub fn parse(body: &str) -> Vec<Block> {
    let body = body.replace("\r\n", "\n");
    let lines: Vec<&str> = body.split('\n').collect();
    let mut out = Vec::new();
    let (mut i, mut gap) = (0, 0u32);
    while i < lines.len() {
        let line = lines[i];
        if line.trim().is_empty() {
            gap += 1;
            i += 1;
            continue;
        }
        let start = i;
        i += 1;
        if let Some((c, n, _)) = fence(line) {
            while i < lines.len() {
                let t = lines[i].trim();
                i += 1;
                if t.len() >= n && t.chars().all(|x| x == c) {
                    break;
                }
            }
        } else if line.trim_start().starts_with("$$") {
            let one_line = line.trim().len() > 4 && line.trim().ends_with("$$");
            while !one_line && i < lines.len() {
                i += 1;
                if lines[i - 1].trim_end().ends_with("$$") {
                    break;
                }
            }
        } else if table_starts(&lines, start) || (is_view(line) && table_starts(&lines, start + 1)) {
            while i < lines.len() && lines[i].contains('|') {
                i += 1;
            }
        } else if line.trim_start().starts_with("<!--") {
            while !lines[i - 1].contains("-->") && i < lines.len() {
                i += 1;
            }
        } else if line.starts_with('>') {
            while i < lines.len() && lines[i].starts_with('>') {
                i += 1;
            }
        } else if heading(line).is_some() || divider(line).is_some() || standalone(line).is_some() {
        } else {
            // Paragraphs and list items take their continuation lines with them.
            while i < lines.len() && !lines[i].trim().is_empty() && !starts_block(&lines, i) {
                i += 1;
            }
        }
        let mut b = classify(&lines[start..i].join("\n"));
        b.gap = gap;
        gap = 0;
        out.push(b);
    }
    out
}

fn is_list(k: BlockKind) -> bool {
    matches!(k, BlockKind::Bullet | BlockKind::Ordered | BlockKind::Toggle | BlockKind::Check)
}

/// Blank lines needed so that two neighbours stay separate blocks when read back.
pub fn min_gap(prev: &Block, next: &Block) -> u32 {
    let tight = is_list(prev.kind) && is_list(next.kind);
    if tight { 0 } else { 1 }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct BlockText {
    pub text: String,
    /// `None` for blocks created in the editor: spacing is chosen automatically.
    pub gap: Option<u32>,
}

pub fn join(blocks: &[BlockText]) -> String {
    let mut out = String::new();
    let mut prev: Option<Block> = None;
    for b in blocks {
        if b.text.trim().is_empty() {
            continue;
        }
        let cur = classify(&b.text);
        if let Some(p) = &prev {
            let mut gap = b.gap.unwrap_or_else(|| min_gap(p, &cur));
            // Text that would be absorbed by the block above always needs a blank line.
            let joined = format!("{}\n{}", p.text, cur.text);
            if gap == 0 && parse(&joined).len() < 2 {
                gap = 1;
            }
            out.push('\n');
            out.push_str(&"\n".repeat(gap as usize));
        }
        out.push_str(&b.text);
        prev = Some(cur);
    }
    out
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct Table {
    /// `table`, `gallery` or `board`.
    pub view: String,
    /// Column the board is grouped by.
    pub group: String,
    pub header: Vec<String>,
    /// `l`, `c`, `r` or empty.
    pub aligns: Vec<String>,
    pub rows: Vec<Vec<String>>,
}

fn cells(line: &str) -> Vec<String> {
    let t = line.trim();
    let t = t.strip_prefix('|').unwrap_or(t);
    let mut out = vec![String::new()];
    let mut chars = t.chars().peekable();
    while let Some(c) = chars.next() {
        match c {
            '\\' if chars.peek() == Some(&'|') => {
                chars.next();
                out.last_mut().unwrap().push('|');
            }
            '|' => out.push(String::new()),
            c => out.last_mut().unwrap().push(c),
        }
    }
    if out.len() > 1 && out.last().unwrap().trim().is_empty() {
        out.pop();
    }
    out.iter().map(|c| c.trim().replace("<br>", "\n")).collect()
}

pub fn parse_table(text: &str) -> Table {
    let mut t = Table { view: "table".into(), group: String::new(), header: vec![], aligns: vec![], rows: vec![] };
    let mut lines = text.lines().peekable();
    if let Some(l) = lines.next_if(|l| is_view(l)) {
        let inner = l.trim().trim_start_matches("<!-- view:").trim_end_matches("-->").trim();
        let (view, group) = inner.split_once(" group:").unwrap_or((inner, ""));
        t.view = view.trim().into();
        t.group = group.trim().into();
    }
    t.header = cells(lines.next().unwrap_or(""));
    let n = t.header.len();
    t.aligns = cells(lines.next().unwrap_or(""))
        .iter()
        .map(|c| match (c.starts_with(':'), c.ends_with(':')) {
            (true, true) => "c",
            (true, false) => "l",
            (false, true) => "r",
            _ => "",
        })
        .map(String::from)
        .collect();
    t.aligns.resize(n, String::new());
    for l in lines {
        let mut row = cells(l);
        row.resize(n, String::new());
        t.rows.push(row);
    }
    t
}

pub fn format_table(t: &Table) -> String {
    let esc = |s: &String| s.trim().replace('|', "\\|").replace('\n', "<br>");
    let line = |r: &[String]| format!("| {} |", r.iter().map(esc).collect::<Vec<_>>().join(" | "));
    let mut out = String::new();
    if t.view != "table" && !t.view.is_empty() {
        let safe = |s: &str| s.replace("--", "-").replace(['\n', '>'], " ");
        out += &format!("<!-- view: {}", safe(&t.view));
        if !t.group.is_empty() {
            out += &format!(" group: {}", safe(&t.group));
        }
        out += " -->\n";
    }
    out += &line(&t.header);
    out += "\n|";
    for i in 0..t.header.len() {
        out += match t.aligns.get(i).map(String::as_str) {
            Some("c") => " :---: |",
            Some("l") => " :--- |",
            Some("r") => " ---: |",
            _ => " --- |",
        };
    }
    for r in &t.rows {
        out.push('\n');
        out += &line(r);
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use BlockKind::*;

    pub const SAMPLE: &str = "# 标题\n正文第一行\n第二行\n\n\n- 甲\n  续行\n  - 乙\n- [x] 丙\n+ 折叠\n1. 一\n\n> 引用\n> 两行\n\n> [!TIP]\n> 提示\n\n```rust\nfn a() {\n\n}\n```\n\n$$\nx^2\n$$\n\n<!-- view: board group: 状态 -->\n| 名 | 状态 |\n| --- | :---: |\n| a\\|b | 进行 |\n\n***\n![图](assets/a.png)\n[[子页]]\n![[卡片]]\n[附件](assets/b.pdf)\nhttps://example.com\n<!-- pagebreak -->\n```mermaid\ngraph TD\n```";

    fn rejoin(s: &str) -> String {
        join(&parse(s).into_iter().map(|b| BlockText { text: b.text, gap: Some(b.gap) }).collect::<Vec<_>>())
    }

    #[test]
    fn kinds_and_lossless_round_trip() {
        let kinds: Vec<_> = parse(SAMPLE).iter().map(|b| b.kind).collect();
        assert_eq!(kinds, vec![
            Heading, Paragraph, Bullet, Bullet, Check, Toggle, Ordered, Quote, Callout, Code, Math, Table, Divider,
            Image, PageLink, PageCard, File, Bookmark, PageBreak, Mermaid
        ]);
        assert_eq!(rejoin(SAMPLE), SAMPLE);
    }

    #[test]
    fn contents() {
        let b = parse(SAMPLE);
        assert_eq!(b[2].content, "甲\n  续行");
        assert_eq!((b[3].level, b[4].checked), (1, true));
        assert_eq!(b[8].target, "tip");
        assert_eq!(b[9].content, "fn a() {\n\n}");
        assert_eq!(b[10].content, "x^2");
    }

    #[test]
    fn tables_survive_editing() {
        let b = parse(SAMPLE);
        let t = parse_table(&b[11].text);
        assert_eq!((t.view.as_str(), t.group.as_str()), ("board", "状态"));
        assert_eq!(t.rows, vec![vec!["a|b".to_string(), "进行".into()]]);
        assert_eq!(parse_table(&format_table(&t)), t);
    }

    #[test]
    fn new_blocks_never_fuse() {
        let mk = |t: &str| BlockText { text: t.into(), gap: Some(0) };
        let s = join(&[mk("甲"), mk(""), mk("乙"), mk("- a"), mk("- b")]);
        assert_eq!(parse(&s).len(), 4, "{s}");
    }

    #[test]
    fn random_documents_reach_a_fixed_point() {
        let parts = ["a", "# b", "- c", "  - d", "```", "$$", "> q", "| a | b |", "| - | - |", "", "---", "<!-- x", "-->", "    e", "1. f", "[[p]]", "\t"];
        let mut seed = 3u64;
        for _ in 0..5000 {
            let mut v = vec![];
            for _ in 0..10 {
                seed = seed.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
                v.push(parts[(seed >> 33) as usize % parts.len()]);
            }
            let once = rejoin(&v.join("\n"));
            assert_eq!(rejoin(&once), once, "{v:?}");
        }
    }
}
