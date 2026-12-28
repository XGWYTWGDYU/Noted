//! Inline Markdown. One tokenizer feeds the editor's live styling, HTML export and plain text,
//! so the three can never disagree about what a piece of text means.

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum SpanStyle {
    Bold,
    Italic,
    Strike,
    Code,
    Highlight,
    Math,
    Link,
    WikiLink,
    Image,
    Tag,
    /// Syntax characters such as `**`, shown dimmed or hidden.
    Marker,
}

/// Offsets are UTF-16 code units, which is what NSString and TextKit use.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct Span {
    pub start: u32,
    pub end: u32,
    pub style: SpanStyle,
    pub target: Option<String>,
}

#[derive(Debug, Clone, PartialEq)]
pub enum Node {
    Text(usize, usize),
    /// style, outer range, inner range, target, children
    Styled(SpanStyle, (usize, usize), (usize, usize), Option<String>, Vec<Node>),
}

const MAX_DEPTH: usize = 16;

pub fn parse(src: &str) -> Vec<Node> {
    parse_range(src, 0, src.len(), 0)
}

fn char_before(src: &str, i: usize) -> Option<char> {
    src[..i].chars().next_back()
}

fn is_word(c: Option<char>) -> bool {
    c.is_some_and(|c| c.is_alphanumeric())
}

fn find(src: &str, from: usize, end: usize, pat: &str) -> Option<usize> {
    src.get(from..end)?.find(pat).map(|p| p + from)
}

/// Finds the closing delimiter, skipping escapes and code spans.
fn find_close(src: &str, from: usize, end: usize, delim: &str) -> Option<usize> {
    let b = src.as_bytes();
    let d = delim.as_bytes()[0];
    let mut i = from;
    while i < end {
        match b[i] {
            b'\\' => i += 2,
            b'`' => i = find(src, i + 1, end, "`").map_or(i + 1, |p| p + 1),
            c if c == d => {
                let run = b[i..end].iter().take_while(|x| **x == d).count();
                let spaced = char_before(src, i).is_some_and(char::is_whitespace);
                if delim.len() == 1 {
                    let word_after = d == b'_' && is_word(src[i + run..].chars().next());
                    if run != 2 && i > from && !spaced && !word_after {
                        return Some(i + run - 1);
                    }
                } else if run >= delim.len() && i > from && !spaced {
                    return Some(i + run - delim.len());
                }
                i += run;
            }
            _ => i += 1,
        }
    }
    None
}

/// Matches `[label](target)` starting at the `[`; returns (label end, target, whole end).
fn link_at(src: &str, open: usize, end: usize) -> Option<(usize, String, usize)> {
    let b = src.as_bytes();
    let (mut depth, mut i) = (0usize, open);
    let close = loop {
        if i >= end {
            return None;
        }
        match b[i] {
            b'\\' => i += 1,
            b'[' => depth += 1,
            b']' => {
                depth -= 1;
                if depth == 0 {
                    break i;
                }
            }
            _ => {}
        }
        i += 1;
    };
    if b.get(close + 1) != Some(&b'(') || close + 1 >= end {
        return None;
    }
    let (mut depth, mut i) = (0usize, close + 1);
    while i < end {
        match b[i] {
            b'\\' => i += 1,
            b'(' => depth += 1,
            b')' => {
                depth -= 1;
                if depth == 0 {
                    let mut t = src[close + 2..i].trim();
                    if let Some(p) = t.find(" \"") {
                        t = t[..p].trim_end();
                    }
                    let t = t.strip_prefix('<').and_then(|t| t.strip_suffix('>')).unwrap_or(t);
                    return Some((close, t.to_string(), i + 1));
                }
            }
            b'\n' => return None,
            _ => {}
        }
        i += 1;
    }
    None
}

fn is_tag_char(c: char) -> bool {
    c.is_alphanumeric() || matches!(c, '_' | '-' | '/')
}

fn parse_range(src: &str, start: usize, end: usize, depth: usize) -> Vec<Node> {
    let b = src.as_bytes();
    let mut out = Vec::new();
    let (mut i, mut text) = (start, start);
    if depth > MAX_DEPTH {
        return vec![Node::Text(start, end)];
    }
    while i < end {
        let rest = &src[i..end];
        let mut hit: Option<Node> = None;
        let c = b[i];
        match c {
            b'\\' if i + 1 < end && b[i + 1].is_ascii_punctuation() => {
                hit = Some(Node::Styled(SpanStyle::Marker, (i, i + 1), (i + 1, i + 1), None, vec![]));
            }
            b'`' => {
                let n = rest.bytes().take_while(|x| *x == b'`').count();
                if let Some(e) = find(src, i + n, end, &"`".repeat(n)) {
                    hit = Some(Node::Styled(SpanStyle::Code, (i, e + n), (i + n, e), None, vec![]));
                }
            }
            b'$' if !rest.starts_with("$$") => {
                if let Some(e) = find(src, i + 1, end, "$") {
                    let inner = &src[i + 1..e];
                    let digit_after = src[e + 1..end].starts_with(|c: char| c.is_ascii_digit());
                    if !inner.is_empty()
                        && !inner.starts_with(' ')
                        && !inner.ends_with(' ')
                        && !inner.contains('\n')
                        && !digit_after
                    {
                        hit = Some(Node::Styled(SpanStyle::Math, (i, e + 1), (i + 1, e), None, vec![]));
                    }
                }
            }
            b'[' if rest.starts_with("[[") => {
                if let Some(e) = find(src, i + 2, end, "]]") {
                    let inner = &src[i + 2..e];
                    if !inner.trim().is_empty() && !inner.contains(['\n', '[']) {
                        let (target, shown) = match inner.find('|') {
                            Some(p) => (&inner[..p], i + 2 + p + 1),
                            None => (inner, i + 2),
                        };
                        hit = Some(Node::Styled(
                            SpanStyle::WikiLink,
                            (i, e + 2),
                            (shown, e),
                            Some(target.trim().to_string()),
                            vec![],
                        ));
                    }
                }
            }
            b'!' if rest.starts_with("![") && !rest.starts_with("![[") => {
                if let Some((close, t, e)) = link_at(src, i + 1, end) {
                    hit = Some(Node::Styled(SpanStyle::Image, (i, e), (i + 2, close), Some(t), vec![]));
                }
            }
            b'[' => {
                if let Some((close, t, e)) = link_at(src, i, end) {
                    if close > i + 1 {
                        let kids = parse_range(src, i + 1, close, depth + 1);
                        hit = Some(Node::Styled(SpanStyle::Link, (i, e), (i + 1, close), Some(t), kids));
                    }
                }
            }
            b'h' if (rest.starts_with("http://") || rest.starts_with("https://"))
                && !is_word(char_before(src, i).filter(|c| c.is_ascii())) =>
            {
                let len = rest
                    .find(|c: char| c.is_whitespace() || "<>\"，。；！？、（）「」".contains(c))
                    .unwrap_or(rest.len());
                let mut url = &rest[..len];
                while url.ends_with(['.', ',', ';', ':', '!', '?', ')', '\'']) {
                    if url.ends_with(')') && url.matches('(').count() >= url.matches(')').count() {
                        break;
                    }
                    url = &url[..url.len() - 1];
                }
                if url.len() > 8 {
                    let e = i + url.len();
                    hit = Some(Node::Styled(SpanStyle::Link, (i, e), (i, e), Some(url.into()), vec![Node::Text(i, e)]));
                }
            }
            b'*' | b'_' | b'~' | b'=' => {
                let double: &str = match c {
                    b'*' => "**",
                    b'_' => "__",
                    b'~' => "~~",
                    _ => "==",
                };
                let (delim, style) = if rest.starts_with(double) {
                    let s = match c {
                        b'~' => SpanStyle::Strike,
                        b'=' => SpanStyle::Highlight,
                        _ => SpanStyle::Bold,
                    };
                    (double, s)
                } else {
                    (&double[..1], SpanStyle::Italic)
                };
                let n = delim.len();
                let single_ok = n == 2 || c == b'*' || c == b'_';
                let intraword = c == b'_' && is_word(char_before(src, i));
                let opens = src[i + n..end].chars().next().is_some_and(|c| !c.is_whitespace());
                if single_ok && !intraword && opens {
                    if let Some(e) = find_close(src, i + n, end, delim) {
                        let kids = parse_range(src, i + n, e, depth + 1);
                        hit = Some(Node::Styled(style, (i, e + n), (i + n, e), None, kids));
                    }
                }
                if hit.is_none() {
                    // An unmatched run is plain text as a whole.
                    i += rest.bytes().take_while(|x| *x == c).count();
                    continue;
                }
            }
            b'#' if !is_word(char_before(src, i)) && char_before(src, i) != Some('#') => {
                let len = rest[1..].find(|c| !is_tag_char(c)).unwrap_or(rest.len() - 1);
                let name = &rest[1..1 + len];
                if name.chars().any(|c| !c.is_ascii_digit()) {
                    let e = i + 1 + len;
                    hit = Some(Node::Styled(SpanStyle::Tag, (i, e), (i, e), Some(name.into()), vec![Node::Text(i, e)]));
                }
            }
            _ => {}
        }
        match hit {
            Some(node) => {
                if text < i {
                    out.push(Node::Text(text, i));
                }
                let Node::Styled(style, outer, ..) = &node else { unreachable!() };
                // An escaped character must not be tokenized again.
                let skip = if *style == SpanStyle::Marker { 1 } else { 0 };
                i = outer.1;
                text = i;
                i += skip;
                out.push(node);
            }
            None => i += src[i..].chars().next().map_or(1, char::len_utf8),
        }
    }
    if text < end {
        out.push(Node::Text(text, end));
    }
    out
}

pub fn spans(src: &str) -> Vec<Span> {
    let mut map = vec![0u32; src.len() + 1];
    let mut n = 0u32;
    for (i, c) in src.char_indices() {
        map[i] = n;
        n += c.len_utf16() as u32;
    }
    map[src.len()] = n;
    let mut out = Vec::new();
    collect(&parse(src), &map, &mut out);
    out
}

fn collect(nodes: &[Node], map: &[u32], out: &mut Vec<Span>) {
    for node in nodes {
        let Node::Styled(style, o, i, target, kids) = node else { continue };
        let mut push = |a: usize, b: usize, style, target| {
            if a < b {
                out.push(Span { start: map[a], end: map[b], style, target });
            }
        };
        if *style == SpanStyle::Marker {
            push(o.0, o.1, SpanStyle::Marker, None);
            continue;
        }
        push(i.0, i.1, *style, target.clone());
        push(o.0, i.0, SpanStyle::Marker, None);
        push(i.1, o.1, SpanStyle::Marker, None);
        collect(kids, map, out);
    }
}

pub fn plain(src: &str) -> String {
    fn go(src: &str, nodes: &[Node], out: &mut String) {
        for n in nodes {
            match n {
                Node::Text(a, b) => out.push_str(&src[*a..*b]),
                Node::Styled(_, _, i, _, kids) if kids.is_empty() => out.push_str(&src[i.0..i.1]),
                Node::Styled(_, _, _, _, kids) => go(src, kids, out),
            }
        }
    }
    let mut out = String::new();
    go(src, &parse(src), &mut out);
    out
}

pub fn escape_html(s: &str) -> String {
    s.replace('&', "&amp;").replace('<', "&lt;").replace('>', "&gt;").replace('"', "&quot;")
}

/// Only schemes that cannot run script survive into exported HTML.
pub fn safe_url(url: &str) -> String {
    let head = url.split(['/', '?', '#']).next().unwrap_or("");
    let ok = match head.split_once(':') {
        Some((scheme, _)) => matches!(scheme.to_ascii_lowercase().as_str(), "http" | "https" | "mailto" | "noted" | "tel"),
        None => true,
    };
    if ok { escape_html(url) } else { "#".into() }
}

pub fn html(src: &str) -> String {
    fn go(src: &str, nodes: &[Node], out: &mut String) {
        for n in nodes {
            match n {
                Node::Text(a, b) => out.push_str(&escape_html(&src[*a..*b]).replace('\n', "<br>")),
                Node::Styled(style, _, i, target, kids) => {
                    let inner = if kids.is_empty() {
                        escape_html(&src[i.0..i.1])
                    } else {
                        let mut s = String::new();
                        go(src, kids, &mut s);
                        s
                    };
                    let url = safe_url(target.as_deref().unwrap_or(""));
                    out.push_str(&match style {
                        SpanStyle::Bold => format!("<strong>{inner}</strong>"),
                        SpanStyle::Italic => format!("<em>{inner}</em>"),
                        SpanStyle::Strike => format!("<del>{inner}</del>"),
                        SpanStyle::Code => format!("<code>{inner}</code>"),
                        SpanStyle::Highlight => format!("<mark>{inner}</mark>"),
                        SpanStyle::Math => format!("<span class=\"math\">{inner}</span>"),
                        SpanStyle::Link => format!("<a href=\"{url}\">{inner}</a>"),
                        SpanStyle::WikiLink => format!("<span class=\"wiki\">{inner}</span>"),
                        SpanStyle::Image => format!("<img src=\"{url}\" alt=\"{inner}\">"),
                        SpanStyle::Tag => format!("<span class=\"tag\">{inner}</span>"),
                        SpanStyle::Marker => String::new(),
                    });
                }
            }
        }
    }
    let mut out = String::new();
    go(src, &parse(src), &mut out);
    out
}

/// Every link-like target in the text: (style, target).
pub fn targets(src: &str) -> Vec<(SpanStyle, String)> {
    spans(src).into_iter().filter_map(|s| s.target.map(|t| (s.style, t))).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn styles(s: &str) -> Vec<(SpanStyle, String)> {
        let u: Vec<u16> = s.encode_utf16().collect();
        spans(s)
            .into_iter()
            .filter(|x| x.style != SpanStyle::Marker)
            .map(|x| (x.style, String::from_utf16(&u[x.start as usize..x.end as usize]).unwrap()))
            .collect()
    }

    #[test]
    fn emphasis_works_next_to_cjk_punctuation() {
        assert_eq!(styles("他说**你好。**然后*走*了"), vec![
            (SpanStyle::Bold, "你好。".into()),
            (SpanStyle::Italic, "走".into())
        ]);
        assert_eq!(plain("***粗斜***"), "粗斜");
        assert_eq!(plain("**a *b* c**"), "a b c");
    }

    #[test]
    fn plain_text_is_left_alone() {
        for s in ["2 * 3 * 4", "snake_case_name", "a ** b", "$5 and $6", "#1", "C#", "\\*x\\*", "[a]", "****", "a == b"] {
            assert!(styles(s).is_empty(), "{s}: {:?}", styles(s));
        }
        assert_eq!(plain("\\*x\\*"), "*x*");
    }

    #[test]
    fn links_tags_and_offsets() {
        assert_eq!(styles("😀 [[笔记|别名]] #标签 https://a.b/c。"), vec![
            (SpanStyle::WikiLink, "别名".into()),
            (SpanStyle::Tag, "#标签".into()),
            (SpanStyle::Link, "https://a.b/c".into())
        ]);
        assert_eq!(targets("[x](a_(b).png)")[0].1, "a_(b).png");
    }

    #[test]
    fn html_is_escaped() {
        assert_eq!(html("<b>&[x](javascript:alert(1))"), "&lt;b&gt;&amp;<a href=\"#\">x</a>");
    }

    #[test]
    fn never_panics_on_odd_input() {
        let parts = ["*", "**", "_", "`", "[", "]", "(", ")", "[[", "]]", "!", "\\", "$", "#", "é", "中", "😀", "~~", "==", " ", "\n", "|", "http://"];
        let mut seed = 7u64;
        for _ in 0..20000 {
            let mut s = String::new();
            for _ in 0..12 {
                seed = seed.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
                s.push_str(parts[(seed >> 33) as usize % parts.len()]);
            }
            spans(&s);
            html(&s);
            plain(&s);
        }
    }
}
