//! Real sockets, real encryption, separate libraries in one process.
use noted_core::net::Engine;
use noted_core::store::Store;
use noted_core::Noted;
use std::sync::Arc;
use std::time::{Duration, Instant};
use tempfile::TempDir;

struct Dev(Arc<Noted>, #[allow(dead_code)] TempDir);
fn dev(name: &str) -> Dev {
    let t = tempfile::tempdir().unwrap();
    let p = |s: &str| t.path().join(s).to_string_lossy().into_owned();
    let n = Noted::new(p("v"), p("s"), name.into()).unwrap();
    n.sync_start().unwrap();
    Dev(n, t)
}
fn until(what: &str, f: impl Fn() -> bool) {
    let t = Instant::now();
    while !f() {
        assert!(t.elapsed() < Duration::from_secs(25), "timed out: {what}");
        std::thread::sleep(Duration::from_millis(50));
    }
}
fn addr(d: &Dev) -> String {
    format!("127.0.0.1:{}", d.0.sync_status().port)
}

#[test]
fn pair_then_sync_both_ways_with_assets() {
    let (a, b) = (dev("甲"), dev("乙"));
    let img = a.0.add_asset("图.png".into(), vec![7; 200_000]).unwrap();
    let id = a.0.create_doc("来自甲".into(), format!("你好\n\n![]({img})"), None).unwrap();
    let code = a.0.begin_pairing();
    assert_eq!(b.0.pair(addr(&a), code.clone()).unwrap(), "甲");
    until("note arrives", || b.0.body(id.clone()).is_ok());
    assert!(b.0.asset_path(img).is_some());
    let base = b.0.body(id.clone()).unwrap();
    b.0.save_body(id.clone(), base.clone(), base.replace("你好", "你好,乙改")).unwrap();
    until("edit returns", || a.0.body(id.clone()).unwrap().contains("乙改"));
    assert_eq!(a.0.sync_status().peers[0].name, "乙");
    // The code works once.
    assert!(dev("丙").0.pair(addr(&a), code).is_err());
}

#[test]
fn wrong_codes_are_limited() {
    let (a, b) = (dev("a"), dev("b"));
    let code = a.0.begin_pairing();
    let wrong = if code == "000000" { "000001" } else { "000000" };
    for _ in 0..5 {
        assert!(b.0.pair(addr(&a), wrong.into()).unwrap_err().to_string().contains("不正确"));
    }
    assert!(b.0.pair(addr(&a), code).unwrap_err().to_string().contains("过期"));
    assert!(a.0.sync_status().peers.is_empty() && a.0.sync_status().code.is_none());
}

#[test]
fn strangers_get_nothing() {
    let (a, b) = (dev("a"), dev("b"));
    a.0.create_doc("secret".into(), "x".into(), None).unwrap();
    // b claims to know a, but a never paired with b.
    let t = tempfile::tempdir().unwrap();
    let e = Engine::new(Store::open(&t.path().join("v"), &t.path().join("s")).unwrap(), "z").unwrap();
    let code = b.0.begin_pairing();
    e.pair(&addr(&b), &code).unwrap();
    b.0.unpair(e.id.clone()).unwrap();
    b.0.create_doc("later".into(), "x".into(), None).unwrap();
    let peer = e.store.lock().unwrap().peers().unwrap().remove(0);
    e.sync_with(&peer);
    assert_eq!(e.store.lock().unwrap().docs().count(), 0);
}

#[test]
fn changes_travel_through_a_middle_device() {
    let (a, b, c) = (dev("a"), dev("b"), dev("c"));
    let code = b.0.begin_pairing();
    a.0.pair(addr(&b), code).unwrap();
    let code = b.0.begin_pairing();
    c.0.pair(addr(&b), code).unwrap();
    let id = a.0.create_doc("t".into(), "x".into(), None).unwrap();
    until("reaches c", || c.0.body(id.clone()).is_ok());
}

#[cfg(target_os = "macos")]
#[test]
fn bonjour_finds_devices() {
    let (a, b) = (dev("发现甲"), dev("发现乙"));
    let id = b.0.sync_status().device_id;
    until("discovery", || a.0.sync_status().nearby.iter().any(|n| n.id == id && n.name == "发现乙"));
    let code = b.0.begin_pairing();
    a.0.pair(id, code).unwrap();
}
