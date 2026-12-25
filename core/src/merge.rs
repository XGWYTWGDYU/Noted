//! Version vectors and three-way merging. Everything here is deterministic and symmetric:
//! two devices that merge the same pair of versions independently get identical results.

//!
//! The small functions without strings or maps are the rules themselves; `proofs.rs` verifies
//! them for every input, and `tests/model.rs` explores the protocol built from `receive`.

use crate::doc::DocData;
use crate::store::{Data, Record};
use std::cmp::Ordering;
use std::collections::BTreeMap;

/// Counts what each device has contributed. A device's own edits are counted under its id,
/// the merges it performed under `~id`. Telling the two apart is what makes merging settle:
/// versions that contain the same edits are equally good, so one of them is simply chosen.
pub type VersionVector = BTreeMap<String, u64>;

const MERGE: char = '~';

/// Orders two vectors given their counters side by side. `None` means neither contains the other.
pub(crate) fn relation(pairs: impl Iterator<Item = (u64, u64)>) -> Option<Ordering> {
    let (mut less, mut more) = (false, false);
    for (x, y) in pairs {
        less |= x < y;
        more |= x > y;
    }
    match (less, more) {
        (false, false) => Some(Ordering::Equal),
        (true, false) => Some(Ordering::Less),
        (false, true) => Some(Ordering::Greater),
        _ => None,
    }
}

fn pairs<'a>(a: &'a VersionVector, b: &'a VersionVector) -> impl Iterator<Item = (&'a String, (u64, u64))> {
    a.keys().chain(b.keys()).map(|k| (k, (a.get(k).copied().unwrap_or(0), b.get(k).copied().unwrap_or(0))))
}

/// `None` means the two versions came about concurrently.
pub fn compare(a: &VersionVector, b: &VersionVector) -> Option<Ordering> {
    relation(pairs(a, b).map(|x| x.1))
}

/// Like `compare`, but only looks at what people changed, not at who merged it.
pub fn compare_edits(a: &VersionVector, b: &VersionVector) -> Option<Ordering> {
    relation(pairs(a, b).filter(|x| !x.0.starts_with(MERGE)).map(|x| x.1))
}

pub fn join(a: &VersionVector, b: &VersionVector) -> VersionVector {
    let mut out = a.clone();
    for (k, v) in b {
        let e = out.entry(k.clone()).or_default();
        *e = (*e).max(*v);
    }
    out
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Choice {
    Mine,
    Theirs,
    Combine,
}

/// What to do with two concurrent versions. `edits` compares the edits they contain, `rank` is
/// any total order on their contents.
pub(crate) fn choose(edits: Option<Ordering>, rank: Ordering) -> Choice {
    match edits.map(|e| e.then(rank)) {
        None => Choice::Combine,
        Some(Ordering::Less) => Choice::Theirs,
        Some(_) => Choice::Mine,
    }
}

#[derive(Debug, Clone, PartialEq)]
pub enum Received {
    /// Nothing new.
    Keep,
    /// Theirs contains everything in mine.
    Replace,
    /// The result, and whether the same lines were touched.
    Merged(Record, bool),
    /// A note and a folder under one id: not something a well-behaved device sends.
    Mismatch,
}

/// The whole decision a device makes about an incoming record. `base` looks up a common
/// ancestor and is only consulted when both sides have edits of their own.
pub fn receive<E>(
    device: &str,
    mine: &Record,
    theirs: &Record,
    base: impl FnOnce() -> Result<Option<Data>, E>,
) -> Result<Received, E> {
    match compare(&mine.vv, &theirs.vv) {
        Some(Ordering::Equal | Ordering::Greater) => return Ok(Received::Keep),
        Some(Ordering::Less) => return Ok(Received::Replace),
        None => {}
    }
    let mut vv = join(&mine.vv, &theirs.vv);
    if mine.data == theirs.data && mine.deleted == theirs.deleted {
        return Ok(Received::Merged(Record { vv, ..mine.clone() }, false));
    }
    *vv.entry(format!("{MERGE}{device}")).or_insert(0) += 1;
    // Something that still exists outranks a tombstone.
    let rank = (!mine.deleted, &mine.data).cmp(&(!theirs.deleted, &theirs.data));
    let mut overlap = false;
    let (data, deleted) = match choose(compare_edits(&mine.vv, &theirs.vv), rank) {
        Choice::Mine => (mine.data.clone(), mine.deleted),
        Choice::Theirs => (theirs.data.clone(), theirs.deleted),
        Choice::Combine => match (mine.deleted, theirs.deleted) {
            // An edit made elsewhere survives a concurrent deletion.
            (true, false) => (theirs.data.clone(), false),
            (false, true) => (mine.data.clone(), false),
            _ => match (&mine.data, &theirs.data) {
                (Data::Doc(a), Data::Doc(b)) => {
                    let base = base()?;
                    let base = match &base {
                        Some(Data::Doc(d)) => Some(d),
                        _ => None,
                    };
                    let (d, o) = docs(base, a, b);
                    overlap = o;
                    (Data::Doc(d), mine.deleted)
                }
                (Data::Folder(a), Data::Folder(b)) => {
                    // Falling back to the whole value leaves no ties, or the sides could disagree.
                    let f = if (a.modified, a) >= (b.modified, b) { a } else { b };
                    (Data::Folder(f.clone()), mine.deleted)
                }
                _ => return Ok(Received::Mismatch),
            },
        },
    };
    Ok(Received::Merged(Record { id: mine.id.clone(), vv, deleted, data }, overlap))
}

/// Merges text by line. The flag is true when both sides changed the same lines,
/// in which case both versions are kept, one after the other.
pub fn text(base: &str, a: &str, b: &str) -> (String, bool) {
    if a == b || b == base {
        return (a.to_string(), false);
    }
    if a == base {
        return (b.to_string(), false);
    }
    let (a, b) = if a <= b { (a, b) } else { (b, a) };
    let nl = |s: &str| if s.is_empty() || s.ends_with('\n') { s.to_string() } else { format!("{s}\n") };
    let mut opts = diffy::MergeOptions::new();
    opts.set_conflict_style(diffy::ConflictStyle::Merge);
    // Longer than any run in the texts themselves, so a user's line never looks like a marker.
    let run = |l: &str| l.bytes().take_while(|c| Some(c) == l.as_bytes().first()).count();
    let len = [base, a, b].iter().flat_map(|t| t.lines()).map(run).max().unwrap_or(0).max(6) + 1;
    opts.set_conflict_marker_length(len);
    match opts.merge(&nl(base), &nl(a), &nl(b)) {
        Ok(s) => (s.trim_end_matches('\n').to_string(), false),
        Err(s) => {
            let (open, mid, close) = ("<".repeat(len), "=".repeat(len), ">".repeat(len));
            let mut out: Vec<&str> = Vec::new();
            let mut side = 0;
            let mut left: Vec<&str> = Vec::new();
            let mut right: Vec<&str> = Vec::new();
            for l in s.lines() {
                if side == 0 && l.starts_with(&open) {
                    side = 1;
                } else if side == 1 && l == mid {
                    side = 2;
                } else if side == 2 && l.starts_with(&close) {
                    side = 0;
                    let (l, r) = (std::mem::take(&mut left), std::mem::take(&mut right));
                    out.extend(&l);
                    if l != r {
                        if !l.is_empty() && !r.is_empty() && !l.last().unwrap().is_empty() && !r[0].is_empty() {
                            out.push("");
                        }
                        out.extend(&r);
                    }
                } else {
                    match side {
                        0 => out.push(l),
                        1 => left.push(l),
                        _ => right.push(l),
                    }
                }
            }
            (out.join("\n").trim_end_matches('\n').to_string(), true)
        }
    }
}

/// One value changed on one side wins; changed on both, the newer document's does.
pub(crate) fn field<T: Clone + PartialEq + Ord>(base: Option<&T>, a: &T, b: &T, a_newer: Option<bool>) -> T {
    if a == b || Some(b) == base {
        a.clone()
    } else if Some(a) == base {
        b.clone()
    } else {
        match a_newer {
            Some(true) => a.clone(),
            Some(false) => b.clone(),
            None => a.max(b).clone(),
        }
    }
}

/// Editing a note on one device wins over trashing it on another.
pub(crate) fn trash(
    base: Option<&Option<i64>>,
    a: Option<i64>,
    b: Option<i64>,
    (a_edited, b_edited): (bool, bool),
    a_newer: Option<bool>,
) -> Option<i64> {
    match (a, b) {
        (Some(_), None) if b_edited => None,
        (None, Some(_)) if a_edited => None,
        _ => field(base, &a, &b, a_newer),
    }
}

/// The earlier time; zero means unknown.
pub(crate) fn created(a: i64, b: i64) -> i64 {
    match (a, b) {
        (0, x) | (x, 0) => x,
        (x, y) => x.min(y),
    }
}

/// A tag stays unless one side removed it.
pub(crate) fn keep_tag(was: bool, in_a: bool, in_b: bool) -> bool {
    if was { in_a && in_b } else { in_a || in_b }
}

pub fn docs(base: Option<&DocData>, a: &DocData, b: &DocData) -> (DocData, bool) {
    let newer = match a.modified.cmp(&b.modified) {
        Ordering::Greater => Some(true),
        Ordering::Less => Some(false),
        Ordering::Equal => None,
    };
    macro_rules! f {
        ($n:ident) => {
            field(base.map(|x| &x.$n), &a.$n, &b.$n, newer)
        };
    }
    let mut tags: Vec<String> = Vec::new();
    for t in a.tags.iter().chain(&b.tags) {
        let was = base.is_some_and(|x| x.tags.contains(t));
        if keep_tag(was, a.tags.contains(t), b.tags.contains(t)) && !tags.contains(t) {
            tags.push(t.clone());
        }
    }
    if a.tags != b.tags {
        tags.sort();
    }
    let empty = String::new();
    let (body, overlap) = text(base.map_or(&empty, |x| &x.body), &a.body, &b.body);
    let edited = |x: &DocData| base.is_some_and(|o| o.body != x.body || o.title != x.title);
    let merged = DocData {
        title: f!(title),
        folder: f!(folder),
        icon: f!(icon),
        aura: f!(aura),
        favorite: f!(favorite),
        extra: f!(extra),
        tags,
        trashed: trash(base.map(|x| &x.trashed), a.trashed, b.trashed, (edited(a), edited(b)), newer),
        created: created(a.created, b.created),
        modified: a.modified.max(b.modified),
        body,
    };
    (merged, overlap)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn separate_edits_combine() {
        let (m, o) = text("一\n\n二\n\n三", "一改\n\n二\n\n三", "一\n\n二\n\n三改");
        assert_eq!((m.as_str(), o), ("一改\n\n二\n\n三改", false));
    }

    #[test]
    fn overlapping_edits_keep_both_and_are_symmetric() {
        let (x, o) = text("一\n二", "一A\n二", "一B\n二");
        assert!(o && x.contains("一A") && x.contains("一B") && x.contains("二"));
        assert_eq!(text("一\n二", "一B\n二", "一A\n二").0, x);
    }

    #[test]
    fn metadata_merges_by_field() {
        let base = DocData { title: "t".into(), tags: vec!["k".into(), "gone".into()], modified: 1, ..Default::default() };
        let a = DocData { title: "新".into(), tags: vec!["k".into()], modified: 2, ..base.clone() };
        let b = DocData { favorite: true, tags: vec!["k".into(), "gone".into(), "n".into()], modified: 3, ..base.clone() };
        let (m, _) = docs(Some(&base), &a, &b);
        assert_eq!((m.title.as_str(), m.favorite, m.tags.clone()), ("新", true, vec!["k".into(), "n".into()]));
        assert_eq!(docs(Some(&base), &b, &a).0, m);
    }

    #[test]
    fn an_edit_beats_the_trash() {
        let base = DocData { body: "x".into(), ..Default::default() };
        let a = DocData { trashed: Some(5), modified: 5, ..base.clone() };
        let b = DocData { body: "xy".into(), modified: 4, ..base.clone() };
        assert_eq!(docs(Some(&base), &a, &b).0.trashed, None);
    }

    #[test]
    fn vectors() {
        let v = |x: &[(&str, u64)]| x.iter().map(|(k, n)| (k.to_string(), *n)).collect::<VersionVector>();
        assert_eq!(compare(&v(&[("a", 1)]), &v(&[("a", 1), ("b", 1)])), Some(Ordering::Less));
        assert_eq!(compare(&v(&[("a", 2)]), &v(&[("a", 1), ("b", 1)])), None);
    }
}
