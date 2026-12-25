//! Pairing, encrypted sessions and the sync engine.

use crate::dnssd::{self, Change, Found};
use crate::merge::VersionVector;
use crate::store::{self, asset_matches, hex, now, other, Applied, NotedError, Peer, Record, Result, Store};
use serde::{Deserialize, Serialize};
use snow::{Builder, HandshakeState, TransportState};
use spake2::{Ed25519Group, Identity, Password, Spake2};
use std::collections::{HashMap, HashSet};
use std::io::{Read, Write};
use std::net::{IpAddr, Ipv4Addr, Ipv6Addr, SocketAddr, TcpListener, TcpStream, ToSocketAddrs};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Condvar, Mutex, MutexGuard};
use std::thread;
use std::time::{Duration, Instant};

const PORT: u16 = 47321;
const PAIR: &[u8; 7] = b"NOTED1P";
const SYNC: &[u8; 7] = b"NOTED1S";
const PAIR_PATTERN: &str = "Noise_XXpsk0_25519_ChaChaPoly_BLAKE2s";
const SYNC_PATTERN: &str = "Noise_IK_25519_ChaChaPoly_BLAKE2s";
const CHUNK: usize = 65535 - 16;
const MAX_MESSAGE: usize = 1 << 30;
const CODE_LIFE: Duration = Duration::from_secs(120);
const CODE_TRIES: u8 = 5;

#[derive(Debug, Clone, uniffi::Enum)]
pub enum Event {
    LibraryChanged,
    SyncChanged,
    Paired { name: String },
    /// The same lines were edited on two devices; both versions were kept.
    Overlap { id: String, title: String },
}

#[uniffi::export(callback_interface)]
pub trait CoreListener: Send + Sync {
    fn on_event(&self, event: Event);
}

struct Code {
    digits: String,
    until: Instant,
    tries: u8,
}

struct Run {
    stop: Arc<AtomicBool>,
    port: u16,
}

#[derive(Default, Clone)]
struct PeerState {
    syncing: bool,
    online: bool,
    error: Option<String>,
}

pub struct Engine {
    pub store: Mutex<Store>,
    pub id: String,
    private: Vec<u8>,
    public: Vec<u8>,
    pub name: Mutex<String>,
    pub listener: Mutex<Option<Arc<dyn CoreListener>>>,
    found: Mutex<HashMap<String, Found>>,
    states: Mutex<HashMap<String, PeerState>>,
    code: Mutex<Option<Code>>,
    run: Mutex<Option<Run>>,
    pub problem: Mutex<Option<String>>,
    dirty: Mutex<bool>,
    wake: Condvar,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct PeerInfo {
    pub id: String,
    pub name: String,
    pub online: bool,
    pub syncing: bool,
    pub last_sync: i64,
    pub error: Option<String>,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct Nearby {
    pub id: String,
    pub name: String,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct SyncStatus {
    pub running: bool,
    pub port: u16,
    pub device_id: String,
    pub device_name: String,
    pub code: Option<String>,
    pub code_seconds: u32,
    pub peers: Vec<PeerInfo>,
    pub nearby: Vec<Nearby>,
    pub problem: Option<String>,
}

/// A panic in one session must not poison the whole library.
pub fn lock<T: ?Sized>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|e| e.into_inner())
}

fn noise<T>(r: std::result::Result<T, snow::Error>) -> Result<T> {
    r.map_err(|_| NotedError::Other("加密校验失败".into()))
}

pub fn device_id(public: &[u8]) -> String {
    hex(&blake3::hash(public).as_bytes()[..12])
}

struct Secure {
    tcp: TcpStream,
    noise: TransportState,
    buf: Vec<u8>,
}

fn write_frame(s: &mut impl Write, b: &[u8]) -> Result<()> {
    let mut v = Vec::with_capacity(b.len() + 2);
    v.extend_from_slice(&(b.len() as u16).to_be_bytes());
    v.extend_from_slice(b);
    Ok(s.write_all(&v)?)
}

fn read_frame(s: &mut impl Read) -> Result<Vec<u8>> {
    let mut n = [0u8; 2];
    s.read_exact(&mut n)?;
    let mut v = vec![0; u16::from_be_bytes(n) as usize];
    s.read_exact(&mut v)?;
    Ok(v)
}

fn hs_send(tcp: &mut TcpStream, hs: &mut HandshakeState, payload: &[u8]) -> Result<()> {
    let mut b = vec![0; 1024];
    let n = noise(hs.write_message(payload, &mut b))?;
    write_frame(tcp, &b[..n])
}

fn hs_recv(tcp: &mut TcpStream, hs: &mut HandshakeState) -> Result<Vec<u8>> {
    let m = read_frame(tcp)?;
    let mut b = vec![0; m.len() + 16];
    let n = noise(hs.read_message(&m, &mut b))?;
    b.truncate(n);
    Ok(b)
}

impl Secure {
    fn new(tcp: TcpStream, hs: HandshakeState) -> Result<Secure> {
        Ok(Secure { tcp, noise: noise(hs.into_transport_mode())?, buf: vec![0; 65535] })
    }

    fn send(&mut self, parts: &[&[u8]]) -> Result<()> {
        let total: usize = parts.iter().map(|p| p.len()).sum();
        let mut msg = Vec::with_capacity(total + 4);
        msg.extend_from_slice(&(total as u32).to_be_bytes());
        parts.iter().for_each(|p| msg.extend_from_slice(p));
        for c in msg.chunks(CHUNK) {
            let n = noise(self.noise.write_message(c, &mut self.buf))?;
            write_frame(&mut self.tcp, &self.buf[..n])?;
        }
        Ok(())
    }

    fn recv(&mut self) -> Result<Vec<u8>> {
        let mut out: Vec<u8> = vec![];
        let mut total = 0;
        loop {
            let f = read_frame(&mut self.tcp)?;
            let n = noise(self.noise.read_message(&f, &mut self.buf))?;
            let mut part = &self.buf[..n];
            if total == 0 {
                if n < 4 {
                    return other("收到了不完整的数据");
                }
                total = 4 + u32::from_be_bytes(part[..4].try_into().unwrap()) as usize;
                if total > MAX_MESSAGE {
                    return other("收到的数据过大");
                }
                part = &part[4..];
            }
            out.extend_from_slice(part);
            match (out.len() + 4).cmp(&total) {
                std::cmp::Ordering::Equal => return Ok(out),
                std::cmp::Ordering::Greater => return other("收到了错误的数据长度"),
                _ => {}
            }
        }
    }
}

#[derive(Serialize, Deserialize)]
struct Index {
    name: String,
    records: Vec<(String, VersionVector)>,
    assets: Vec<String>,
}

impl Engine {
    pub fn new(mut store: Store, name: &str) -> Result<Arc<Engine>> {
        let private = match store.kv("private_key")? {
            Some(k) if k.len() == 32 => k,
            _ => {
                let mut k = vec![0u8; 32];
                getrandom::getrandom(&mut k).map_err(|_| NotedError::Other("无法生成设备密钥".into()))?;
                store.set_kv("private_key", &k)?;
                k
            }
        };
        let public = {
            use snow::resolvers::{CryptoResolver, DefaultResolver};
            let mut dh = DefaultResolver.resolve_dh(&snow::params::DHChoice::Curve25519).expect("built-in curve");
            dh.set(&private);
            dh.pubkey().to_vec()
        };
        let id = device_id(&public);
        store.device = id.clone();
        let name = store.kv("name")?.and_then(|n| String::from_utf8(n).ok()).unwrap_or_else(|| name.to_string());
        Ok(Arc::new(Engine {
            store: Mutex::new(store),
            id,
            private,
            public,
            name: Mutex::new(name),
            listener: Mutex::new(None),
            found: Default::default(),
            states: Default::default(),
            code: Default::default(),
            run: Default::default(),
            problem: Default::default(),
            dirty: Mutex::new(false),
            wake: Condvar::new(),
        }))
    }

    /// Must never be called while holding the store lock: the listener may call back in.
    pub fn emit(&self, e: Event) {
        let l = lock(&self.listener).clone();
        if let Some(l) = l {
            l.on_event(e);
        }
    }

    /// Asks the scheduler to sync with every reachable device.
    pub fn trigger(&self) {
        *lock(&self.dirty) = true;
        self.wake.notify_all();
    }

    pub fn start(self: &Arc<Self>) -> Result<()> {
        let mut run = lock(&self.run);
        if run.is_some() {
            return Ok(());
        }
        let any6 = IpAddr::V6(Ipv6Addr::UNSPECIFIED);
        let any4 = IpAddr::V4(Ipv4Addr::UNSPECIFIED);
        let mut bound = None;
        for (ip, port) in [(any6, PORT), (any6, 0), (any4, PORT), (any4, 0)] {
            if let Ok(l) = TcpListener::bind(SocketAddr::new(ip, port)) {
                bound = Some(l);
                break;
            }
        }
        let Some(tcp) = bound else { return other("无法打开本地网络端口") };
        let port = tcp.local_addr()?.port();
        let stop = Arc::new(AtomicBool::new(false));
        *run = Some(Run { stop: stop.clone(), port });
        drop(run);
        *lock(&self.problem) = None;

        let (me, s) = (self.clone(), stop.clone());
        thread::spawn(move || {
            for c in tcp.incoming() {
                if s.load(Ordering::Relaxed) {
                    return;
                }
                let Ok(c) = c else {
                    thread::sleep(Duration::from_millis(100));
                    continue;
                };
                let me = me.clone();
                thread::spawn(move || {
                    let _ = me.serve(c);
                });
            }
        });

        let (me, s) = (self.clone(), stop.clone());
        thread::spawn(move || {
            let name = lock(&me.name).clone();
            dnssd::run(&me.id, &name, port, s, |c| {
                match c {
                    Change::Up(key, f) if f.id != me.id => {
                        lock(&me.found).insert(key, f);
                        me.trigger();
                    }
                    Change::Up(..) => return,
                    Change::Down(key) => {
                        lock(&me.found).remove(&key);
                    }
                    Change::Failed(code) => {
                        *lock(&me.problem) = Some(match code {
                            -65570 | -65555 => "没有本地网络权限。请在系统设置的「隐私与安全性 › 本地网络」里允许 Noted。".into(),
                            c => format!("无法发现附近设备(系统代码 {c})"),
                        });
                    }
                }
                me.emit(Event::SyncChanged);
            });
        });

        let (me, s) = (self.clone(), stop);
        thread::spawn(move || me.schedule(s));
        self.trigger();
        self.emit(Event::SyncChanged);
        Ok(())
    }

    pub fn stop(&self) {
        let Some(r) = lock(&self.run).take() else { return };
        r.stop.store(true, Ordering::Relaxed);
        // Unblocks accept().
        let _ = TcpStream::connect_timeout(&SocketAddr::from((Ipv4Addr::LOCALHOST, r.port)), Duration::from_millis(300));
        lock(&self.found).clear();
        lock(&self.states).clear();
        self.wake.notify_all();
        self.emit(Event::SyncChanged);
    }

    fn schedule(self: Arc<Self>, stop: Arc<AtomicBool>) {
        while !stop.load(Ordering::Relaxed) {
            {
                let d = lock(&self.dirty);
                let (mut d, _) = self.wake.wait_timeout_while(d, Duration::from_secs(30), |d| !*d && !stop.load(Ordering::Relaxed)).unwrap_or_else(|e| e.into_inner());
                *d = false;
            }
            // Lets a burst of keystrokes or discoveries settle into one session.
            thread::sleep(Duration::from_millis(400));
            if stop.load(Ordering::Relaxed) {
                return;
            }
            for p in lock(&self.store).peers().unwrap_or_default() {
                let me = self.clone();
                thread::spawn(move || me.sync_with(&p));
            }
        }
    }

    pub fn sync_with(&self, p: &Peer) {
        {
            let mut s = lock(&self.states);
            let st = s.entry(p.id.clone()).or_default();
            if st.syncing {
                // The running session may have read its index already, so go again afterwards.
                drop(s);
                thread::sleep(Duration::from_millis(500));
                if lock(&self.states).get(&p.id).is_some_and(|s| s.syncing) {
                    return self.trigger();
                }
                return self.sync_with(p);
            }
            st.syncing = true;
        }
        self.emit(Event::SyncChanged);
        let r = self.connect(&p.id).and_then(|c| self.sync_as_initiator(c, p));
        let mut s = lock(&self.states);
        let st = s.entry(p.id.clone()).or_default();
        st.syncing = false;
        st.online = r.is_ok();
        let reachable = lock(&self.found).values().any(|f| f.id == p.id);
        st.error = r.err().filter(|_| reachable).map(|e| e.to_string());
        drop(s);
        self.emit(Event::SyncChanged);
    }

    fn dial(host: &str, port: u16) -> Result<TcpStream> {
        let mut addrs: Vec<SocketAddr> = (host.trim_end_matches('.'), port)
            .to_socket_addrs()
            .map_err(|_| NotedError::Other("找不到这台设备的地址".into()))?
            .collect();
        addrs.sort_by_key(|a| !a.is_ipv4());
        for a in addrs {
            if let Ok(s) = TcpStream::connect_timeout(&a, Duration::from_secs(3)) {
                prepare(&s)?;
                return Ok(s);
            }
        }
        other("无法连接到这台设备,请确认两台设备在同一网络且 Noted 都已打开")
    }

    /// Tries every place the device was seen at, then the last address that worked.
    fn connect(&self, id: &str) -> Result<TcpStream> {
        let mut places: Vec<(String, u16)> =
            lock(&self.found).values().filter(|f| f.id == id).map(|f| (f.host.clone(), f.port)).collect();
        places.dedup();
        if let Some(a) = lock(&self.store).kv(&format!("addr:{id}"))?.and_then(|b| String::from_utf8(b).ok()) {
            if let Ok(a) = a.parse::<SocketAddr>() {
                places.push((a.ip().to_string(), a.port()));
            }
        }
        let mut last = other("设备不在线");
        for (h, p) in places {
            last = Self::dial(&h, p);
            if last.is_ok() {
                break;
            }
        }
        last
    }

    fn remember(&self, id: &str, tcp: &TcpStream) {
        if let Ok(a) = tcp.peer_addr() {
            let _ = lock(&self.store).set_kv(&format!("addr:{id}"), a.to_string().as_bytes());
        }
    }

    // ---- pairing ----

    pub fn begin_pairing(&self) -> String {
        let n = loop {
            let mut b = [0u8; 4];
            getrandom::getrandom(&mut b).expect("system random source");
            let n = u32::from_be_bytes(b);
            // Rejection keeps every code equally likely.
            if n < 4_294_000_000 {
                break n % 1_000_000;
            }
        };
        let digits = format!("{n:06}");
        *lock(&self.code) = Some(Code { digits: digits.clone(), until: Instant::now() + CODE_LIFE, tries: 0 });
        self.emit(Event::SyncChanged);
        digits
    }

    pub fn cancel_pairing(&self) {
        *lock(&self.code) = None;
        self.emit(Event::SyncChanged);
    }

    /// `target` is a discovered device id, or an address such as `192.168.1.5`.
    pub fn pair(&self, target: &str, digits: &str) -> Result<String> {
        let digits: String = digits.chars().filter(char::is_ascii_digit).collect();
        if digits.len() != 6 {
            return other("请输入 6 位配对码");
        }
        let known = lock(&self.found).values().any(|f| f.id == target);
        let mut tcp = if known {
            self.connect(target)?
        } else {
            let t = target.trim();
            match t.parse::<SocketAddr>() {
                Ok(a) => Self::dial(&a.ip().to_string(), a.port())?,
                Err(_) => Self::dial(t, PORT)?,
            }
        };
        tcp.write_all(PAIR)?;
        let (pake, msg) = Spake2::<Ed25519Group>::start_a(&Password::new(digits), &Identity::new(PAIR), &Identity::new(b"responder"));
        write_frame(&mut tcp, &msg)?;
        let reply = read_frame(&mut tcp).unwrap_or_default();
        if reply.is_empty() {
            return other("对方没有在显示配对码,或配对码已过期");
        }
        let psk = pake.finish(&reply).map_err(|_| NotedError::Other("配对失败".into()))?;
        let mut hs = noise(Builder::new(PAIR_PATTERN.parse().unwrap()).local_private_key(&self.private).psk(0, &psk).prologue(PAIR).build_initiator())?;
        hs_send(&mut tcp, &mut hs, &[])?;
        let name = hs_recv(&mut tcp, &mut hs).map_err(|_| NotedError::Other("配对码不正确".into()))?;
        let mine = lock(&self.name).clone();
        hs_send(&mut tcp, &mut hs, mine.as_bytes())?;
        let key = hs.get_remote_static().unwrap_or(&[]).to_vec();
        if known && device_id(&key) != target {
            return other("连接到的不是所选的设备");
        }
        let mut s = Secure::new(tcp, hs)?;
        s.recv()?;
        self.remember(&device_id(&key), &s.tcp);
        self.finish_pairing(key, name)
    }

    fn finish_pairing(&self, key: Vec<u8>, name: Vec<u8>) -> Result<String> {
        let id = device_id(&key);
        if key.len() != 32 || id == self.id {
            return other("不能与自己配对");
        }
        let name: String = String::from_utf8_lossy(&name).chars().filter(|c| !c.is_control()).take(60).collect();
        lock(&self.store).save_peer(&Peer { id, name: name.clone(), key, last_sync: 0 })?;
        self.emit(Event::Paired { name: name.clone() });
        self.trigger();
        Ok(name)
    }

    fn serve_pairing(&self, mut tcp: TcpStream) -> Result<()> {
        let digits = {
            let mut c = lock(&self.code);
            match c.as_mut() {
                Some(x) if x.until > Instant::now() && x.tries < CODE_TRIES => {
                    x.tries += 1;
                    Some(x.digits.clone())
                }
                _ => {
                    *c = None;
                    None
                }
            }
        };
        let Some(digits) = digits else {
            self.emit(Event::SyncChanged);
            return write_frame(&mut tcp, &[]);
        };
        let theirs = read_frame(&mut tcp)?;
        let (pake, msg) = Spake2::<Ed25519Group>::start_b(&Password::new(digits), &Identity::new(PAIR), &Identity::new(b"responder"));
        write_frame(&mut tcp, &msg)?;
        let psk = pake.finish(&theirs).map_err(|_| NotedError::Other("配对失败".into()))?;
        let mut hs = noise(Builder::new(PAIR_PATTERN.parse().unwrap()).local_private_key(&self.private).psk(0, &psk).prologue(PAIR).build_responder())?;
        hs_recv(&mut tcp, &mut hs)?;
        let mine = lock(&self.name).clone();
        hs_send(&mut tcp, &mut hs, mine.as_bytes())?;
        let name = hs_recv(&mut tcp, &mut hs)?;
        let key = hs.get_remote_static().unwrap_or(&[]).to_vec();
        *lock(&self.code) = None;
        let mut s = Secure::new(tcp, hs)?;
        self.finish_pairing(key, name)?;
        s.send(&[b"ok"])
    }

    pub fn unpair(&self, id: &str) -> Result<()> {
        lock(&self.store).remove_peer(id)?;
        lock(&self.states).remove(id);
        self.emit(Event::SyncChanged);
        Ok(())
    }

    // ---- sessions ----

    fn serve(&self, mut tcp: TcpStream) -> Result<()> {
        prepare(&tcp)?;
        let mut magic = [0u8; 7];
        tcp.read_exact(&mut magic)?;
        match &magic {
            PAIR => self.serve_pairing(tcp),
            SYNC => self.sync_as_responder(tcp),
            _ => Ok(()),
        }
    }

    fn sync_as_initiator(&self, mut tcp: TcpStream, p: &Peer) -> Result<()> {
        tcp.write_all(SYNC)?;
        let mut hs = noise(
            Builder::new(SYNC_PATTERN.parse().unwrap()).local_private_key(&self.private).remote_public_key(&p.key).prologue(SYNC).build_initiator(),
        )?;
        hs_send(&mut tcp, &mut hs, &[])?;
        hs_recv(&mut tcp, &mut hs).map_err(|_| NotedError::Other("对方没有接受连接,可能已取消配对".into()))?;
        self.remember(&p.id, &tcp);
        let mut s = Secure::new(tcp, hs)?;
        self.send_index(&mut s)?;
        let theirs = self.recv_index(&mut s, &p.id)?;
        let changed = self.recv_changes(&mut s);
        self.after(&p.id, changed)?;
        self.send_changes(&mut s, &theirs)?;
        s.recv()?;
        self.finish(&p.id)
    }

    fn sync_as_responder(&self, mut tcp: TcpStream) -> Result<()> {
        let mut hs = noise(Builder::new(SYNC_PATTERN.parse().unwrap()).local_private_key(&self.private).prologue(SYNC).build_responder())?;
        hs_recv(&mut tcp, &mut hs)?;
        let key = hs.get_remote_static().unwrap_or(&[]).to_vec();
        let Some(p) = lock(&self.store).peers()?.into_iter().find(|p| p.key == key) else {
            return Ok(());
        };
        hs_send(&mut tcp, &mut hs, &[])?;
        let mut s = Secure::new(tcp, hs)?;
        let theirs = self.recv_index(&mut s, &p.id)?;
        self.send_index(&mut s)?;
        self.send_changes(&mut s, &theirs)?;
        let changed = self.recv_changes(&mut s);
        self.after(&p.id, changed)?;
        s.send(&[b"ok"])?;
        lock(&self.states).entry(p.id.clone()).or_default().online = true;
        self.finish(&p.id)
    }

    fn finish(&self, id: &str) -> Result<()> {
        let s = lock(&self.store);
        if let Some(mut p) = s.peers()?.into_iter().find(|p| p.id == id) {
            p.last_sync = now();
            s.save_peer(&p)?;
        }
        drop(s);
        self.emit(Event::SyncChanged);
        Ok(())
    }

    fn send_index(&self, s: &mut Secure) -> Result<()> {
        let name = lock(&self.name).clone();
        let i = {
            let st = lock(&self.store);
            Index { name, records: st.index(), assets: st.assets() }
        };
        s.send(&[&serde_json::to_vec(&i)?])
    }

    fn recv_index(&self, s: &mut Secure, peer: &str) -> Result<Index> {
        let i: Index = serde_json::from_slice(&s.recv()?)?;
        let st = lock(&self.store);
        if let Some(mut p) = st.peers()?.into_iter().find(|p| p.id == peer && p.name != i.name) {
            p.name = i.name.chars().filter(|c| !c.is_control()).take(60).collect();
            st.save_peer(&p)?;
        }
        Ok(i)
    }

    fn send_changes(&self, s: &mut Secure, theirs: &Index) -> Result<()> {
        // Attachments go first, so a note never shows up before its pictures.
        let have: HashSet<&String> = theirs.assets.iter().collect();
        let mine = lock(&self.store).assets();
        for a in mine.iter().filter(|a| !have.contains(a)) {
            let Some(p) = lock(&self.store).asset_file(a) else { continue };
            let Ok(b) = std::fs::read(p) else { continue };
            if b.len() < MAX_MESSAGE - 1024 && asset_matches(a, &b) {
                s.send(&[b"A", &(a.len() as u16).to_be_bytes(), a.as_bytes(), &b])?;
            }
        }
        let known: HashMap<String, VersionVector> = theirs.records.iter().cloned().collect();
        let mut records = lock(&self.store).newer_than(&known)?;
        records.sort_by_key(|r| matches!(r.data, store::Data::Doc(_)));
        for r in records {
            s.send(&[b"R", &serde_json::to_vec(&r)?])?;
        }
        s.send(&[b"E"])
    }

    /// Returns what was applied even if the connection broke halfway.
    fn recv_changes(&self, s: &mut Secure) -> (bool, Vec<(String, String)>, Result<()>) {
        let (mut changed, mut overlaps) = (false, vec![]);
        let mut step = || -> Result<bool> {
            let m = s.recv()?;
            match m.first() {
                Some(b'R') => {
                    let r: Record = serde_json::from_slice(&m[1..])?;
                    let id = r.id.clone();
                    let mut st = lock(&self.store);
                    match st.apply(r)? {
                        Applied::Unchanged => {}
                        Applied::Merged(true) => {
                            changed = true;
                            overlaps.push((id.clone(), st.doc(&id).map_or(String::new(), |d| d.title.clone())));
                        }
                        _ => changed = true,
                    }
                }
                Some(b'A') if m.len() > 3 => {
                    let n = u16::from_be_bytes([m[1], m[2]]) as usize;
                    let name = m.get(3..3 + n).and_then(|b| std::str::from_utf8(b).ok()).unwrap_or("");
                    let bytes = m.get(3 + n..).unwrap_or(&[]);
                    if !asset_matches(name, bytes) {
                        return other("收到的附件已损坏");
                    }
                    let path = lock(&self.store).asset_file(name).unwrap();
                    if !path.exists() {
                        store::atomic_write(&path, bytes)?;
                        changed = true;
                    }
                }
                _ => return Ok(false),
            }
            Ok(true)
        };
        let end = loop {
            match step() {
                Ok(true) => {}
                Ok(false) => break Ok(()),
                Err(e) => break Err(e),
            }
        };
        (changed, overlaps, end)
    }

    fn after(&self, _peer: &str, (changed, overlaps, end): (bool, Vec<(String, String)>, Result<()>)) -> Result<()> {
        if changed {
            self.emit(Event::LibraryChanged);
            // Pass the news on to devices the sender may not reach.
            self.trigger();
        }
        for (id, title) in overlaps {
            self.emit(Event::Overlap { id, title });
        }
        end
    }

    pub fn status(&self) -> SyncStatus {
        let peers = lock(&self.store).peers().unwrap_or_default();
        let states = lock(&self.states).clone();
        let found = lock(&self.found).clone();
        let code = lock(&self.code).as_ref().filter(|c| c.until > Instant::now() && c.tries < CODE_TRIES).map(|c| {
            (c.digits.clone(), (c.until - Instant::now()).as_secs() as u32)
        });
        let mut nearby: Vec<Nearby> = vec![];
        for f in found.values() {
            if !peers.iter().any(|p| p.id == f.id) && !nearby.iter().any(|n| n.id == f.id) {
                nearby.push(Nearby { id: f.id.clone(), name: f.name.clone() });
            }
        }
        nearby.sort_by(|a, b| (&a.name, &a.id).cmp(&(&b.name, &b.id)));
        let run = lock(&self.run);
        SyncStatus {
            running: run.is_some(),
            port: run.as_ref().map_or(0, |r| r.port),
            device_id: self.id.clone(),
            device_name: lock(&self.name).clone(),
            code: code.as_ref().map(|c| c.0.clone()),
            code_seconds: code.map_or(0, |c| c.1),
            peers: peers
                .into_iter()
                .map(|p| {
                    let s = states.get(&p.id).cloned().unwrap_or_default();
                    PeerInfo { online: s.online, syncing: s.syncing, error: s.error, id: p.id, name: p.name, last_sync: p.last_sync }
                })
                .collect(),
            nearby,
            problem: lock(&self.problem).clone(),
        }
    }

    pub fn public_key(&self) -> &[u8] {
        &self.public
    }
}

fn prepare(s: &TcpStream) -> Result<()> {
    s.set_nodelay(true)?;
    s.set_read_timeout(Some(Duration::from_secs(20)))?;
    s.set_write_timeout(Some(Duration::from_secs(20)))?;
    Ok(())
}
