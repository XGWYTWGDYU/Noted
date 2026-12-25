//! Exhaustive model checking of the sync protocol, driving the decision function the app uses.
//!
//! A merge may be handed any common ancestor, or none, since devices keep different histories.
//! With two devices, any version that ever existed may also arrive at any moment: late,
//! repeatedly or out of order. With three, that is too much to enumerate, so devices hold
//! sessions as the app does: both send what they have and then both apply it, or the connection
//! breaks and only one does. Only the number of devices and edits is bounded. The search finishing at all is itself a result: vectors only ever grow, so
//! no state repeats, and a finite graph means the devices always stop exchanging.

use noted_core::doc::DocData;
use noted_core::merge::*;
use noted_core::store::{Data, FolderData, Record};
use std::cmp::Ordering;
use std::collections::{BTreeSet, HashMap, HashSet};
use std::convert::Infallible;

type Receive = fn(&str, &Record, &Record, Option<Data>) -> Received;

fn real(device: &str, mine: &Record, theirs: &Record, base: Option<Data>) -> Received {
    receive(device, mine, theirs, || Ok::<_, Infallible>(base)).unwrap()
}

/// The rule used before edits and merges were told apart: every merge counts as an edit.
fn old(device: &str, mine: &Record, theirs: &Record, base: Option<Data>) -> Received {
    match compare(&mine.vv, &theirs.vv) {
        Some(Ordering::Less) => return Received::Replace,
        Some(_) => return Received::Keep,
        None => {}
    }
    let mut vv = join(&mine.vv, &theirs.vv);
    if mine.data == theirs.data {
        return Received::Merged(Record { vv, ..mine.clone() }, false);
    }
    *vv.entry(device.into()).or_insert(0) += 1;
    let (Data::Doc(a), Data::Doc(b)) = (&mine.data, &theirs.data) else { unreachable!() };
    let o = match &base {
        Some(Data::Doc(d)) => Some(d),
        _ => None,
    };
    Received::Merged(Record { vv, data: Data::Doc(docs(o, a, b).0), ..mine.clone() }, false)
}

#[derive(Clone, Copy, Debug)]
enum Edit {
    /// Appends a line that names the edit.
    Line,
    Star,
    Trash,
    Purge,
    /// Changes a folder's icon.
    Icon,
}

struct Model {
    receive: Receive,
    devices: usize,
    /// Whether versions no longer held by anyone can still arrive.
    stale: bool,
    edits: usize,
    kinds: Vec<Edit>,
    /// Clock readings an edit may carry; clocks may disagree or tie.
    clocks: Vec<i64>,
    versions: Vec<Record>,
    ids: HashMap<String, u16>,
    memo: HashMap<(usize, u16, u16), Vec<u16>>,
}

/// What each device holds, every version that exists, and how many edits have been made.
type State = (Vec<u16>, BTreeSet<u16>, usize);

const DEV: [&str; 3] = ["a", "b", "c"];
/// Beyond this the search gives up without a verdict, which counts as a failure.
const LIMIT: usize = 1_500_000;
/// A device merging this often over so few edits is going round in circles.
const ENDLESS: u64 = 40;

impl Model {
    fn new(receive: Receive, devices: usize, edits: usize, kinds: &[Edit], clocks: &[i64]) -> Model {
        Model { receive, devices, stale: devices == 2, edits, kinds: kinds.into(), clocks: clocks.into(), versions: vec![], ids: HashMap::new(), memo: HashMap::new() }
    }

    fn intern(&mut self, r: Record) -> u16 {
        let key = format!("{r:?}");
        if let Some(i) = self.ids.get(&key) {
            return *i;
        }
        let i = u16::try_from(self.versions.len()).expect("too many versions");
        self.versions.push(r);
        self.ids.insert(key, i);
        i
    }

    fn edit(&mut self, dev: usize, cur: u16, n: usize, kind: Edit, clock: i64) -> Option<u16> {
        let mut r = self.versions[cur as usize].clone();
        *r.vv.entry(DEV[dev].into()).or_insert(0) += 1;
        match (&mut r.data, kind) {
            (Data::Doc(d), _) if r.deleted => {
                let _ = d;
                return None;
            }
            (Data::Doc(d), Edit::Line) => {
                d.body += &format!("\n{}{n}", DEV[dev]);
                d.modified = clock;
            }
            (Data::Doc(d), Edit::Star) => d.favorite = !d.favorite,
            (Data::Doc(d), Edit::Trash) => d.trashed = if d.trashed.is_some() { None } else { Some(clock) },
            (Data::Doc(d), Edit::Purge) => {
                *d = DocData { title: d.title.clone(), ..Default::default() };
                r.deleted = true;
            }
            (Data::Folder(f), Edit::Icon) => {
                f.icon = format!("{}{n}", DEV[dev]);
                f.modified = clock;
            }
            _ => return None,
        }
        Some(self.intern(r))
    }

    /// Every version `dev` could end up with, over all ancestors it might find.
    fn deliver(&mut self, dev: usize, mine: u16, theirs: u16, all: &BTreeSet<u16>) -> Vec<u16> {
        let (m, t) = (self.versions[mine as usize].clone(), self.versions[theirs as usize].clone());
        let within = |x: &Record, y: &Record| matches!(compare(&x.vv, &y.vv), Some(Ordering::Less | Ordering::Equal));
        // Ancestors of both exist whenever both do, so the answer depends on the pair alone.
        if let Some(v) = self.memo.get(&(dev, mine, theirs)) {
            return v.clone();
        }
        let mut bases: Vec<Option<Data>> = vec![None];
        for b in all.iter().map(|i| &self.versions[*i as usize]).filter(|b| within(b, &m) && within(b, &t)) {
            if !bases.contains(&Some(b.data.clone())) {
                bases.push(Some(b.data.clone()));
            }
        }
        let mut out = vec![];
        for b in bases {
            let n = match (self.receive)(DEV[dev], &m, &t, b) {
                Received::Keep => mine,
                Received::Replace => theirs,
                Received::Merged(r, _) => self.intern(r),
                Received::Mismatch => panic!("types never mix here"),
            };
            if !out.contains(&n) {
                out.push(n);
            }
        }
        self.memo.insert((dev, mine, theirs), out.clone());
        out
    }

    /// Explores everything. Returns the number of states, or what went wrong.
    fn run(&mut self, start: Data) -> Result<usize, String> {
        let v0 = self.intern(Record { id: "document".into(), vv: [("a".to_string(), 1)].into(), deleted: false, data: start });
        let first: State = (vec![v0; self.devices], BTreeSet::from([v0]), 0);
        let mut seen = HashSet::from([first.clone()]);
        let mut todo = vec![first];
        while let Some((held, all, made)) = todo.pop() {
            let mut next: Vec<State> = vec![];
            for d in 0..self.devices {
                if made < self.edits {
                    for k in self.kinds.clone() {
                        for t in self.clocks.clone() {
                            if let Some(v) = self.edit(d, held[d], made, k, t) {
                                next.push(self.step(&held, &all, d, v, made + 1)?);
                            }
                        }
                    }
                }
                let sent: BTreeSet<u16> = if self.stale { all.clone() } else { held.iter().copied().collect() };
                for t in sent.into_iter().filter(|t| *t != held[d]) {
                    for v in self.deliver(d, held[d], t, &all) {
                        if v != held[d] {
                            next.push(self.step(&held, &all, d, v, made)?);
                        }
                    }
                }
            }
            if !self.stale {
                for a in 0..self.devices {
                    for b in a + 1..self.devices {
                        for x in self.deliver(a, held[a], held[b], &all) {
                            for y in self.deliver(b, held[b], held[a], &all) {
                                if x != held[a] && y != held[b] {
                                    let (h, v, _) = self.step(&held, &all, a, x, made)?;
                                    next.push(self.step(&h, &v, b, y, made)?);
                                }
                            }
                        }
                    }
                }
            }
            // Settled: no device has anything new for another.
            let settled = (0..self.devices).all(|d| held.iter().all(|t| self.deliver(d, held[d], *t, &all) == [held[d]]));
            if settled && held.iter().any(|v| *v != held[0]) {
                return Err(format!("settled on different contents: {:?}", held.iter().map(|v| &self.versions[*v as usize]).collect::<Vec<_>>()));
            }
            for s in next {
                if seen.insert(s.clone()) {
                    todo.push(s);
                }
            }
            if seen.len() > LIMIT {
                return Err(format!("undecided after {LIMIT} states, {} versions", self.versions.len()));
            }
        }
        Ok(seen.len())
    }

    fn step(&self, held: &[u16], all: &BTreeSet<u16>, dev: usize, v: u16, made: usize) -> Result<State, String> {
        let new = &self.versions[v as usize];
        if compare(&self.versions[held[dev] as usize].vv, &new.vv) != Some(Ordering::Less) {
            return Err("a device moved backwards".into());
        }
        if new.vv.values().any(|n| *n > ENDLESS) {
            return Err("the devices never stop merging".into());
        }
        // Equal vectors must mean equal contents, or devices would think they agree when they do not.
        for o in all.iter().map(|i| &self.versions[*i as usize]) {
            if compare(&o.vv, &new.vv) == Some(Ordering::Equal) && o != new {
                return Err(format!("one vector, two contents: {o:?} / {new:?}"));
            }
        }
        // Every line typed by an edit this version contains is still there, unless it was purged.
        if self.kinds.iter().all(|k| matches!(k, Edit::Line | Edit::Star | Edit::Trash)) {
            for o in all.iter().map(|i| &self.versions[*i as usize]) {
                if matches!(compare_edits(&o.vv, &new.vv), Some(Ordering::Less | Ordering::Equal)) {
                    if let (Data::Doc(o), Data::Doc(n)) = (&o.data, &new.data) {
                        if let Some(l) = o.body.lines().find(|l| !l.is_empty() && !n.body.lines().any(|x| x == *l)) {
                            return Err(format!("lost the line {l:?}: {o:?} / {n:?}"));
                        }
                    }
                }
            }
        }
        let (mut held, mut all) = (held.to_vec(), all.clone());
        held[dev] = v;
        all.insert(v);
        Ok((held, all, made))
    }
}

fn note() -> Data {
    Data::Doc(DocData { title: "t".into(), body: "0".into(), modified: 1, created: 1, ..Default::default() })
}

fn check(name: &str, mut m: Model, start: Data) {
    let t = std::time::Instant::now();
    match m.run(start) {
        Ok(n) => println!("{name}: {n} states, {} versions, {:.1?}", m.versions.len(), t.elapsed()),
        Err(e) => panic!("{name}: {e}"),
    }
}

macro_rules! models {
    ($($(#[$m:meta])* $name:ident: $devices:literal devices, $edits:literal edits, $kinds:expr, $clocks:expr;)*) => {$(
        #[test]
        $(#[$m])*
        fn $name() {
            check(stringify!($name), Model::new(real, $devices, $edits, &$kinds, &$clocks), note());
        }
    )*};
}
models! {
    two_text: 2 devices, 3 edits, [Edit::Line], [1, 2];
    two_star: 2 devices, 3 edits, [Edit::Star, Edit::Line], [1];
    two_trash: 2 devices, 3 edits, [Edit::Trash, Edit::Line], [1];
    two_purge: 2 devices, 3 edits, [Edit::Purge, Edit::Line], [1];
}
// Minutes without optimisation; `scripts/verify.sh` runs them.
models! {
    #[ignore] three_text: 3 devices, 2 edits, [Edit::Line], [1, 2];
    #[ignore] three_star: 3 devices, 2 edits, [Edit::Star, Edit::Line], [1];
    #[ignore] three_trash: 3 devices, 2 edits, [Edit::Trash, Edit::Line], [1];
    #[ignore] three_purge: 3 devices, 2 edits, [Edit::Purge, Edit::Line], [1];
}

#[test]
fn folders() {
    let f = || Data::Folder(FolderData { name: "f".into(), modified: 1, ..Default::default() });
    check("two folders", Model::new(real, 2, 3, &[Edit::Icon], &[1, 2]), f());
    check("three folders", Model::new(real, 3, 2, &[Edit::Icon], &[1, 2]), f());
}

/// The checker is only worth something if it catches the fault it was written for.
#[test]
fn the_old_rule_is_caught() {
    let e = Model::new(old, 2, 2, &[Edit::Star, Edit::Line], &[1]).run(note()).unwrap_err();
    println!("old rule: {e}");
}

/// `text` relies on a diff library, so it is checked on every combination of short texts instead.
#[test]
#[ignore]
fn text_on_every_small_input() {
    // 7 is the marker length the library uses by default, 8 the shortest chosen here.
    let lines = ["", "x", "y", "=======", "<<<<<<< a"];
    let mut all = vec![String::new()];
    let mut last = vec![vec![]];
    for _ in 0..3 {
        last = last.iter().flat_map(|p: &Vec<&str>| lines.iter().map(move |l| [p.clone(), vec![*l]].concat())).collect();
        all.extend(last.iter().map(|v| v.join("\n")));
    }
    all.sort();
    all.dedup();
    let mut n = 0;
    for o in &all {
        for a in &all {
            for b in &all {
                let (r, clash) = text(o, a, b);
                assert_eq!((&r, clash), (&text(o, b, a).0, text(o, b, a).1), "not symmetric: {o:?} {a:?} {b:?}");
                if a == b || o == b {
                    assert_eq!(&r, a);
                }
                for l in a.lines().chain(b.lines()).filter(|l| !l.is_empty() && !o.lines().any(|x| x == *l)) {
                    assert!(r.lines().any(|x| x == l), "lost {l:?}: {o:?} {a:?} {b:?} -> {r:?}");
                }
                for l in r.lines().filter(|l| !l.is_empty()) {
                    assert!(a.lines().chain(b.lines()).any(|x| x == l), "invented {l:?}: {o:?} {a:?} {b:?} -> {r:?}");
                }
                n += 1;
            }
        }
    }
    println!("text: {n} combinations");
}

/// The map-based functions agree with the counters the proofs reason about.
#[test]
fn vectors_on_every_small_input() {
    let keys = ["a", "b", "~a"];
    let all: Vec<[u64; 3]> = (0..27).map(|i| [i % 3, i / 3 % 3, i / 9]).collect();
    // Zero is written both as a missing and as an explicit entry.
    let map = |v: &[u64; 3], zeros: bool| -> VersionVector {
        keys.iter().zip(v).filter(|(_, n)| zeros || **n > 0).map(|(k, n)| (k.to_string(), *n)).collect()
    };
    let order = |a: &[u64], b: &[u64]| match (a.iter().zip(b).all(|(x, y)| x <= y), a.iter().zip(b).all(|(x, y)| x >= y)) {
        (true, true) => Some(Ordering::Equal),
        (true, _) => Some(Ordering::Less),
        (_, true) => Some(Ordering::Greater),
        _ => None,
    };
    for a in &all {
        for b in &all {
            for z in [false, true] {
                let (x, y) = (map(a, z), map(b, false));
                assert_eq!(compare(&x, &y), order(a, b));
                assert_eq!(compare_edits(&x, &y), order(&a[..2], &b[..2]));
                let j = join(&x, &y);
                for (i, k) in keys.iter().enumerate() {
                    assert_eq!(j.get(*k).copied().unwrap_or(0), a[i].max(b[i]));
                }
            }
        }
    }
}
