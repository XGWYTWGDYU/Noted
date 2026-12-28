//! The document record and its on-disk form: YAML frontmatter followed by plain Markdown.

use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Default, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(default)]
pub struct DocData {
    pub title: String,
    /// Folder id; `None` means unfiled.
    pub folder: Option<String>,
    pub icon: String,
    pub aura: String,
    pub tags: Vec<String>,
    pub favorite: bool,
    pub trashed: Option<i64>,
    pub created: i64,
    pub modified: i64,
    /// Frontmatter lines written by other tools, kept verbatim.
    pub extra: String,
    pub body: String,
}

fn quote(s: &str) -> String {
    let plain = !s.is_empty()
        && s.trim() == s
        && !s.contains(['\n', '"', '\\', '#', ':', '[', ']', '{', '}', ',', '&', '*', '!', '|', '>', '%', '@', '`', '\''])
        && !s.starts_with(['-', '?', '='])
        && s.parse::<f64>().is_err()
        && !matches!(s.to_ascii_lowercase().as_str(), "true" | "false" | "null" | "yes" | "no" | "~" | "on" | "off");
    if plain { s.to_string() } else { serde_json::to_string(s).unwrap() }
}

fn unquote(s: &str) -> String {
    let s = s.trim();
    if s.starts_with('"') {
        if let Ok(v) = serde_json::from_str(s) {
            return v;
        }
    }
    if s.len() >= 2 && s.starts_with('\'') && s.ends_with('\'') {
        return s[1..s.len() - 1].replace("''", "'");
    }
    s.to_string()
}

fn parse_list(s: &str) -> Vec<String> {
    let s = s.trim();
    let s = s.strip_prefix('[').and_then(|s| s.strip_suffix(']')).unwrap_or(s);
    let (mut out, mut cur, mut quoted, mut esc) = (vec![], String::new(), false, false);
    for c in s.chars() {
        match c {
            _ if esc => {
                cur.push(c);
                esc = false;
            }
            '\\' if quoted => {
                cur.push(c);
                esc = true;
            }
            '"' => {
                quoted = !quoted;
                cur.push(c);
            }
            ',' if !quoted => out.push(std::mem::take(&mut cur)),
            c => cur.push(c),
        }
    }
    out.push(cur);
    out.iter().map(|x| unquote(x).trim_start_matches('#').to_string()).filter(|x| !x.is_empty()).collect()
}

/// Splits a file into frontmatter and body.
pub fn split(text: &str) -> (Option<&str>, &str) {
    let Some(rest) = text.strip_prefix("---\n") else { return (None, text) };
    if let Some(body) = rest.strip_prefix("---\n") {
        return (Some(""), body);
    }
    let mut from = 0;
    while let Some(p) = rest[from..].find("\n---") {
        let end = from + p;
        let after = &rest[end + 4..];
        if after.is_empty() || after.starts_with('\n') {
            let looks_yaml = rest[..end].lines().any(|l| l.contains(':'));
            return if looks_yaml { (Some(&rest[..end]), after.strip_prefix('\n').unwrap_or("")) } else { (None, text) };
        }
        from = end + 4;
    }
    (None, text)
}

/// Reads a Markdown file; returns the id stored in it, if any. `title` stays empty when absent.
pub fn read(text: &str) -> (Option<String>, DocData) {
    let text = text.trim_start_matches('\u{feff}').replace("\r\n", "\n");
    let (front, body) = split(&text);
    let mut d = DocData { body: body.trim_start_matches('\n').trim_end().to_string(), ..Default::default() };
    let mut id = None;
    let lines: Vec<&str> = front.unwrap_or("").lines().collect();
    let mut i = 0;
    while i < lines.len() {
        let start = i;
        i += 1;
        // Indented or `- ` lines belong to the key above.
        while i < lines.len() && (lines[i].starts_with([' ', '\t', '-'])) {
            i += 1;
        }
        let nested = &lines[start + 1..i];
        let (key, value) = lines[start].split_once(':').unwrap_or((lines[start], ""));
        let flag = value.trim() == "true";
        match key.trim() {
            "id" if nested.is_empty() && valid_id(&unquote(value)) => id = Some(unquote(value)),
            "title" if nested.is_empty() => d.title = unquote(value),
            "icon" if nested.is_empty() => d.icon = unquote(value),
            "aura" if nested.is_empty() => d.aura = unquote(value),
            "favorite" => d.favorite = flag,
            "tags" if nested.is_empty() => d.tags = parse_list(value),
            "tags" => {
                d.tags = nested
                    .iter()
                    .map(|l| unquote(l.trim().trim_start_matches('-')).trim_start_matches('#').to_string())
                    .filter(|s| !s.is_empty())
                    .collect()
            }
            "created" if parse_time(&unquote(value)).is_some() => d.created = parse_time(&unquote(value)).unwrap(),
            "modified" if parse_time(&unquote(value)).is_some() => d.modified = parse_time(&unquote(value)).unwrap(),
            _ => {
                for l in &lines[start..i] {
                    d.extra.push_str(l);
                    d.extra.push('\n');
                }
            }
        }
    }
    (id, d)
}

/// True when the file says outright that the document has no title, as opposed to not mentioning one.
pub fn is_untitled(text: &str) -> bool {
    let text = text.trim_start_matches('\u{feff}').replace("\r\n", "\n");
    split(&text).0.is_some_and(|f| f.lines().any(|l| l.split_once(':').is_some_and(|(k, v)| k == "title" && unquote(v).is_empty())))
}

/// `title_in_file` is set when the file name cannot carry the exact title.
pub fn write(id: &str, d: &DocData, title_in_file: bool) -> String {
    let mut s = format!("---\nid: {id}\n");
    if title_in_file {
        s += &format!("title: {}\n", quote(&d.title));
    }
    for (k, v) in [("icon", &d.icon), ("aura", &d.aura)] {
        if !v.is_empty() {
            s += &format!("{k}: {}\n", quote(v));
        }
    }
    if d.favorite {
        s += "favorite: true\n";
    }
    if !d.tags.is_empty() {
        s += &format!("tags: [{}]\n", d.tags.iter().map(|t| quote(t)).collect::<Vec<_>>().join(", "));
    }
    s += &format!("created: {}\nmodified: {}\n", format_time(d.created), format_time(d.modified));
    s += &d.extra;
    s += "---\n\n";
    s += &d.body;
    if !d.body.is_empty() {
        s.push('\n');
    }
    s
}

pub fn valid_id(s: &str) -> bool {
    (8..=64).contains(&s.len()) && s.bytes().all(|c| c.is_ascii_alphanumeric() || c == b'-')
}

fn valid_day(s: &str) -> bool {
    let b = s.as_bytes();
    b.len() == 10 && b.iter().enumerate().all(|(i, c)| if i == 4 || i == 7 { *c == b'-' } else { c.is_ascii_digit() })
}

/// Milliseconds since the epoch to RFC 3339 in UTC.
pub fn format_time(ms: i64) -> String {
    let secs = ms.div_euclid(1000);
    let (days, t) = (secs.div_euclid(86400), secs.rem_euclid(86400));
    // Howard Hinnant's civil_from_days.
    let z = days + 719468;
    let era = z.div_euclid(146097);
    let doe = z.rem_euclid(146097);
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let (d, m) = (doy - (153 * mp + 2) / 5 + 1, if mp < 10 { mp + 3 } else { mp - 9 });
    let y = yoe + era * 400 + (m <= 2) as i64;
    format!("{y:04}-{m:02}-{d:02}T{:02}:{:02}:{:02}Z", t / 3600, t / 60 % 60, t % 60)
}

pub fn parse_time(s: &str) -> Option<i64> {
    let n = |a: usize, b: usize| s.get(a..b)?.parse::<i64>().ok();
    if !valid_day(s.get(..10)?) {
        return None;
    }
    let (y, m, d) = (n(0, 4)?, n(5, 7)?, n(8, 10)?);
    let y = if m <= 2 { y - 1 } else { y };
    let (era, yoe) = (y.div_euclid(400), y.rem_euclid(400));
    let doy = (153 * (if m > 2 { m - 3 } else { m + 9 }) + 2) / 5 + d - 1;
    let days = era * 146097 + yoe * 365 + yoe / 4 - yoe / 100 + doy - 719468;
    let time = if s.len() >= 19 { n(11, 13)? * 3600 + n(14, 16)? * 60 + n(17, 19)? } else { 0 };
    // Honour an explicit offset such as +08:00.
    let tail = s.get(19..).unwrap_or("").trim_start_matches(|c: char| c == '.' || c.is_ascii_digit());
    let offset = match (tail.get(..1), tail.get(1..3), tail.get(tail.len().saturating_sub(2)..)) {
        (Some(sign @ ("+" | "-")), Some(h), Some(mm)) => {
            let v = h.parse::<i64>().ok()? * 3600 + mm.parse::<i64>().ok()? * 60;
            if sign == "+" { v } else { -v }
        }
        _ => 0,
    };
    Some((days * 86400 + time - offset) * 1000)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn round_trip_keeps_foreign_fields() {
        let d = DocData {
            title: "a: b".into(),
            icon: "🌊".into(),
            tags: vec!["x".into(), "y, z".into()],
            favorite: true,
            created: 1_797_940_000_000,
            modified: 1_797_940_001_000,
            extra: "aliases:\n  - q\ncustom: 1\n".into(),
            body: "正文\n\n---\n\n末尾".into(),
            ..Default::default()
        };
        assert_eq!(read(&write("abcdefgh", &d, true)), (Some("abcdefgh".into()), d));
    }

    #[test]
    fn files_without_frontmatter_are_untouched() {
        assert_eq!(read("---\n\nhello\n\n---\nx").1.body, "---\n\nhello\n\n---\nx");
        assert_eq!(read("plain").1.body, "plain");
        assert_eq!(read("---\ntags:\n- a\n- b\n---\nz").1.tags, vec!["a", "b"]);
    }

    #[test]
    fn times() {
        assert_eq!(format_time(0), "1970-01-01T00:00:00Z");
        for t in [0, 951_782_400_000, 1_797_940_000_000, 4_102_444_800_000] {
            assert_eq!(parse_time(&format_time(t)), Some(t));
        }
        assert_eq!(parse_time("1970-01-01T08:00:00+08:00"), Some(0));
    }
}
