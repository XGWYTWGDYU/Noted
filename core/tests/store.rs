use noted_core::doc::DocData;
use noted_core::store::*;
use noted_core::transfer;
use std::collections::HashMap;
use std::fs;
use tempfile::TempDir;

struct Dev(Store, TempDir);
fn dev(name: &str) -> Dev {
    let t = tempfile::tempdir().unwrap();
    let mut s = Store::open(&t.path().join("vault"), &t.path().join("state")).unwrap();
    s.device = name.into();
    Dev(s, t)
}
fn add(s: &mut Store, title: &str, body: &str) -> String {
    let id = new_id();
    s.put_doc(&id, DocData { title: title.into(), body: body.into(), ..Default::default() }).unwrap();
    id
}
/// One direction of a sync session, as the network engine performs it.
fn push(from: &mut Store, to: &mut Store) -> Vec<Applied> {
    let theirs: HashMap<_, _> = to.index().into_iter().collect();
    from.newer_than(&theirs).unwrap().into_iter().map(|r| to.apply(r).unwrap()).collect()
}
fn sync(a: &mut Store, b: &mut Store) {
    push(b, a);
    push(a, b);
}
fn body(s: &Store, id: &str) -> String {
    s.doc(id).unwrap().body.clone()
}
fn files(s: &Store) -> Vec<String> {
    let mut v = vec![];
    fn go(p: &std::path::Path, root: &std::path::Path, v: &mut Vec<String>) {
        for f in fs::read_dir(p).unwrap().flatten() {
            if f.path().is_dir() { go(&f.path(), root, v) } else { v.push(f.path().strip_prefix(root).unwrap().to_string_lossy().into_owned()) }
        }
    }
    go(&s.vault, &s.vault, &mut v);
    v.sort();
    v
}

#[test]
fn files_follow_titles_and_folders() {
    let Dev(mut s, _t) = dev("a");
    let f = new_id();
    s.put_folder(&f, FolderData { name: "旅行".into(), ..Default::default() }).unwrap();
    let id = add(&mut s, "a/b: c", "x");
    let twin = add(&mut s, "a/b: c", "y");
    assert_eq!(files(&s), ["a-b- c 2.md", "a-b- c.md"]);
    s.edit_doc(&id, |d| d.folder = Some(f.clone())).unwrap();
    s.purge(&twin).unwrap();
    s.put_folder(&f, FolderData { name: "远行".into(), ..Default::default() }).unwrap();
    assert_eq!(files(&s), ["远行/a-b- c.md"]);
    assert!(!s.vault.join("旅行").exists());
    s.remove_folder(&f).unwrap();
    assert_eq!(files(&s), [".trash/a-b- c.md"]);
}

#[test]
fn everything_survives_reopening() {
    let t = tempfile::tempdir().unwrap();
    let (v, st) = (t.path().join("v"), t.path().join("s"));
    let mut s = Store::open(&v, &st).unwrap();
    s.device = "a".into();
    let id = add(&mut s, "标题", "正文");
    drop(s);
    let mut s = Store::open(&v, &st).unwrap();
    s.device = "a".into();
    assert!(!s.scan().unwrap());
    assert_eq!(body(&s, &id), "正文");
}

#[test]
fn external_edits_moves_and_deletions() {
    let Dev(mut s, _t) = dev("a");
    let id = add(&mut s, "n", "one");
    let keep = add(&mut s, "keep", "k");
    let p = s.doc_path(&id).unwrap();
    fs::write(&p, fs::read_to_string(&p).unwrap().replace("one", "two")).unwrap();
    assert!(s.scan().unwrap());
    assert_eq!(body(&s, &id), "two");
    fs::create_dir(s.vault.join("sub")).unwrap();
    fs::rename(&p, s.vault.join("sub/renamed.md")).unwrap();
    fs::write(s.vault.join("sub/new.md"), "全新 #标签").unwrap();
    s.scan().unwrap();
    let d = s.doc(&id).unwrap();
    assert_eq!(d.title, "renamed");
    assert_eq!(s.folder(d.folder.as_ref().unwrap()).unwrap().name, "sub");
    assert_eq!(s.docs().count(), 3);
    fs::remove_file(s.vault.join("sub/renamed.md")).unwrap();
    s.scan().unwrap();
    assert!(s.doc(&id).unwrap().trashed.is_some());
    // Losing the whole folder must not wipe the library.
    fs::remove_dir_all(s.vault.join("sub")).unwrap();
    fs::remove_file(s.doc_path(&keep).unwrap()).unwrap();
    s.scan().unwrap();
    assert!(s.doc(&keep).unwrap().trashed.is_none() && s.doc_path(&keep).unwrap().exists());
}

#[test]
fn unscanned_external_edit_is_not_overwritten() {
    let Dev(mut s, _t) = dev("a");
    let id = add(&mut s, "n", "一\n\n二");
    let p = s.doc_path(&id).unwrap();
    fs::write(&p, fs::read_to_string(&p).unwrap().replace("二", "二外部")).unwrap();
    assert_eq!(s.save_body(&id, "一\n\n二", "一编辑器\n\n二").unwrap(), "一编辑器\n\n二外部");
}

#[test]
fn three_devices_converge() {
    let (mut a, mut b, mut c) = (dev("a"), dev("b"), dev("c"));
    let id = add(&mut a.0, "t", "1\n\n2\n\n3");
    sync(&mut a.0, &mut b.0);
    sync(&mut b.0, &mut c.0);
    a.0.save_body(&id, "1\n\n2\n\n3", "1a\n\n2\n\n3").unwrap();
    c.0.save_body(&id, "1\n\n2\n\n3", "1\n\n2\n\n3c").unwrap();
    b.0.edit_doc(&id, |d| d.favorite = true).unwrap();
    for _ in 0..3 {
        sync(&mut a.0, &mut b.0);
        sync(&mut b.0, &mut c.0);
    }
    for s in [&a.0, &b.0, &c.0] {
        assert_eq!(body(s, &id), "1a\n\n2\n\n3c");
        assert!(s.doc(&id).unwrap().favorite);
    }
    let sorted = |s: &Store| { let mut v = s.index(); v.sort(); v };
    assert_eq!(sorted(&a.0), sorted(&c.0));
    assert!(push(&mut a.0, &mut c.0).is_empty());
}

#[test]
fn simultaneous_merges_settle() {
    let (mut a, mut b) = (dev("a"), dev("b"));
    let id = add(&mut a.0, "t", "x");
    sync(&mut a.0, &mut b.0);
    a.0.save_body(&id, "x", "xa").unwrap();
    b.0.save_body(&id, "x", "xb").unwrap();
    let ia: HashMap<_, _> = a.0.index().into_iter().collect();
    let ib: HashMap<_, _> = b.0.index().into_iter().collect();
    let (ra, rb) = (a.0.newer_than(&ib).unwrap(), b.0.newer_than(&ia).unwrap());
    for r in ra { assert_eq!(b.0.apply(r).unwrap(), Applied::Merged(true)); }
    for r in rb { a.0.apply(r).unwrap(); }
    let first = body(&a.0, &id);
    assert_eq!(first, body(&b.0, &id));
    for _ in 0..3 { sync(&mut a.0, &mut b.0); }
    assert_eq!(body(&a.0, &id), first);
    assert!(push(&mut a.0, &mut b.0).is_empty() && push(&mut b.0, &mut a.0).is_empty());
    assert!(a.0.history(&id).unwrap().iter().any(|h| h.2.body == "xa"));
}

#[test]
fn deletion_spreads_but_edits_win() {
    let (mut a, mut b) = (dev("a"), dev("b"));
    let x = add(&mut a.0, "x", "x");
    let y = add(&mut a.0, "y", "y");
    sync(&mut a.0, &mut b.0);
    a.0.purge(&x).unwrap();
    a.0.purge(&y).unwrap();
    b.0.save_body(&y, "y", "y2").unwrap();
    sync(&mut a.0, &mut b.0);
    assert!(a.0.doc(&x).is_err() && b.0.doc(&x).is_err());
    assert_eq!((body(&a.0, &y), body(&b.0, &y)), ("y2".into(), "y2".into()));
}

#[test]
fn hostile_records_stay_inside_the_vault() {
    let Dev(mut s, t) = dev("a");
    let d = DocData { title: "../../evil".into(), ..Default::default() };
    s.apply(Record { id: "abcdefgh".into(), vv: [("z".to_string(), 1)].into(), deleted: false, data: Data::Doc(d) }).unwrap();
    assert!(s.apply(Record { id: "../x/../y".into(), vv: Default::default(), deleted: false, data: Data::Doc(DocData::default()) }).is_err());
    assert!(!t.path().join("evil.md").exists() && files(&s).len() == 1);
    assert!(s.asset_file("../secret").is_none() && !asset_matches("a-0000000000000000.png", b"x"));
}

#[test]
fn renaming_updates_links_and_history_restores() {
    let Dev(mut s, _t) = dev("a");
    let p = add(&mut s, "旧名", "v1");
    let q = add(&mut s, "引用者", "见 [[旧名]] 与 [[旧名|别名]]\n\n![[旧名]]");
    assert_eq!(s.backlinks(&p).unwrap(), [q.clone()]);
    s.rename(&p, "新名").unwrap();
    assert_eq!(body(&s, &q), "见 [[新名]] 与 [[新名|别名]]\n\n![[新名]]");
    s.save_body(&p, "v1", "v2").unwrap();
    let h = s.history(&p).unwrap();
    s.restore(&p, h.last().unwrap().0).unwrap();
    assert_eq!(body(&s, &p), "v1");
    assert!(s.history(&p).unwrap().iter().any(|h| h.2.body == "v2"));
}

#[test]
fn search_handles_chinese() {
    let Dev(mut s, _t) = dev("a");
    let a = add(&mut s, "杂记", "今天在杭州散步 Coffee");
    add(&mut s, "别的", "没有");
    assert_eq!(s.search("杭州 coffee").iter().map(|h| h.0.clone()).collect::<Vec<_>>(), [a]);
    assert!(s.search("杭州 没有").is_empty());
}

#[test]
fn import_and_export_round_trip() {
    let Dev(mut s, t) = dev("a");
    let src = t.path().join("in");
    fs::create_dir_all(src.join("img")).unwrap();
    fs::create_dir_all(src.join("空")).unwrap();
    fs::write(t.path().join("secret.txt"), "no").unwrap();
    fs::write(src.join("img/a b.png"), [1, 2, 3]).unwrap();
    fs::write(src.join("n.md"), "# 真标题\n\n![图](img/a%20b.png)\n\n[s](../secret.txt)").unwrap();
    let ids = transfer::import(&mut s, &src, None).unwrap();
    let d = s.doc(&ids[0]).unwrap().clone();
    assert_eq!(d.title, "真标题");
    assert!(d.body.starts_with("![图](assets/a-b-") && d.body.contains("../secret.txt"), "{}", d.body);
    assert_eq!((s.assets().len(), s.folders().count()), (1, 1));
    assert!(asset_matches(&s.assets()[0], &[1, 2, 3]));
    let bundle = transfer::export(&s, &ids[0], "textbundle", &t.path().join("out")).unwrap();
    let again = transfer::import(&mut s, &bundle, None).unwrap();
    assert_eq!(s.doc(&again[0]).unwrap().body, d.body);
    let html = fs::read_to_string(transfer::export(&s, &ids[0], "html", &t.path().join("out")).unwrap()).unwrap();
    assert!(html.contains("data:image/png;base64,AQID"));
    let all = transfer::export_all(&s, &t.path().join("out")).unwrap();
    assert!(fs::read_to_string(all.join("in/真标题.md")).unwrap().contains("](../assets/"));
}

#[test]
fn html_lists_nest() {
    let Dev(s, _t) = dev("a");
    assert_eq!(transfer::html_body(&s, "- a\n  - b\n- c"), "<ul><li>a<ul><li>b</li></ul></li><li>c</li></ul>");
}

/// Both devices send before either has applied anything, as in a real session.
/// Returns how many records crossed the wire.
fn exchange(a: &mut Store, b: &mut Store) -> usize {
    let ia: HashMap<_, _> = a.index().into_iter().collect();
    let ib: HashMap<_, _> = b.index().into_iter().collect();
    let (ra, rb) = (a.newer_than(&ib).unwrap(), b.newer_than(&ia).unwrap());
    let n = ra.len() + rb.len();
    for r in ra {
        b.apply(r).unwrap();
    }
    for r in rb {
        a.apply(r).unwrap();
    }
    n
}

/// `b` starred a note and took it back; `c` only saw the first change, `a` only the result.
/// The two then find different common ancestors in their histories.
#[test]
fn different_ancestors_still_converge() {
    let (mut a, mut b, mut c) = (dev("a"), dev("b"), dev("c"));
    let id = add(&mut b.0, "t", "1\n\n2\n\n3");
    sync(&mut a.0, &mut b.0);
    sync(&mut b.0, &mut c.0);
    b.0.edit_doc(&id, |d| d.favorite = true).unwrap();
    sync(&mut b.0, &mut c.0);
    b.0.edit_doc(&id, |d| d.favorite = false).unwrap();
    sync(&mut a.0, &mut b.0);
    a.0.edit_doc(&id, |d| d.icon = "A".into()).unwrap();
    c.0.save_body(&id, "1\n\n2\n\n3", "1\n\n2\n\n3c").unwrap();
    let sent: Vec<usize> = (0..12).map(|_| exchange(&mut a.0, &mut c.0)).collect();
    assert_eq!(sent.last(), Some(&0), "devices never stop exchanging: {sent:?}");
    assert_eq!(a.0.doc(&id).unwrap(), c.0.doc(&id).unwrap());
    assert_eq!((body(&a.0, &id).as_str(), a.0.doc(&id).unwrap().icon.as_str()), ("1\n\n2\n\n3c", "A"));
}

#[test]
fn folders_changed_in_the_same_instant_converge() {
    let (mut a, mut b) = (dev("a"), dev("b"));
    let r = |dev: &str, icon: &str| Record {
        id: "folder01".into(),
        vv: [(dev.to_string(), 1)].into(),
        deleted: false,
        data: Data::Folder(FolderData { name: "f".into(), icon: icon.into(), modified: 7, parent: None }),
    };
    a.0.apply(r("a", "1")).unwrap();
    b.0.apply(r("b", "2")).unwrap();
    let sent: Vec<usize> = (0..12).map(|_| exchange(&mut a.0, &mut b.0)).collect();
    assert_eq!(sent.last(), Some(&0), "devices never stop exchanging: {sent:?}");
    assert_eq!(a.0.folder("folder01"), b.0.folder("folder01"));
}

/// A note may have no title; that must survive edits, a lost index, and an export.
#[test]
fn untitled_notes_stay_untitled() {
    let Dev(mut s, t) = dev("A");
    let a = add(&mut s, "", "first line\nsecond");
    add(&mut s, "", "other");
    assert_eq!(files(&s), ["无标题 2.md", "无标题.md"]);
    let path = s.vault.join("无标题.md");
    fs::write(&path, fs::read_to_string(&path).unwrap().replace("second", "edited")).unwrap();
    s.scan().unwrap();
    assert_eq!((s.doc(&a).unwrap().title.as_str(), body(&s, &a).as_str()), ("", "first line\nedited"));
    assert!(!transfer::html_page(&s, s.doc(&a).unwrap()).contains("<h1>"));

    let vault = s.vault.clone();
    drop(s);
    let mut fresh = Store::open(&vault, &t.path().join("state2")).unwrap();
    fresh.scan().unwrap();
    // A new index hands out new ids, so look at whatever it adopted.
    let mut found: Vec<_> = fresh.docs().map(|(_, d, _)| (d.title.clone(), d.body.clone())).collect();
    found.sort();
    assert_eq!(found, [(String::new(), "first line\nedited".into()), (String::new(), "other".into())]);

    // An exported untitled note is imported as one.
    let out = t.path().join("无标题.md");
    fs::write(&out, transfer::markdown(fresh.docs().next().unwrap().1)).unwrap();
    let id = transfer::import(&mut fresh, &out, None).unwrap();
    assert!(id.iter().all(|id| fresh.doc(id).unwrap().title.is_empty()));
}
