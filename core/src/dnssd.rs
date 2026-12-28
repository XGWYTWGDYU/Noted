//! Bonjour through the system's own responder. Using it instead of raw multicast sockets means
//! iOS needs only the local-network prompt, not Apple's multicast entitlement.

use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;

pub const SERVICE: &str = "_noted-sync._tcp";

#[derive(Debug, Clone, PartialEq)]
pub struct Found {
    pub id: String,
    pub name: String,
    pub host: String,
    pub port: u16,
}

pub enum Change {
    Up(String, Found),
    Down(String),
    Failed(i32),
}

#[cfg(any(target_os = "macos", target_os = "ios"))]
mod sys {
    use super::*;
    use std::ffi::{c_char, c_void, CStr, CString};
    use std::ptr;

    type Ref = *mut c_void;
    type RegisterCb = extern "C" fn(Ref, u32, i32, *const c_char, *const c_char, *const c_char, *mut c_void);
    type BrowseCb = extern "C" fn(Ref, u32, u32, i32, *const c_char, *const c_char, *const c_char, *mut c_void);
    type ResolveCb = extern "C" fn(Ref, u32, u32, i32, *const c_char, *const c_char, u16, u16, *const u8, *mut c_void);

    extern "C" {
        fn DNSServiceRegister(r: *mut Ref, flags: u32, interface: u32, name: *const c_char, regtype: *const c_char, domain: *const c_char, host: *const c_char, port: u16, txt_len: u16, txt: *const u8, cb: RegisterCb, ctx: *mut c_void) -> i32;
        fn DNSServiceBrowse(r: *mut Ref, flags: u32, interface: u32, regtype: *const c_char, domain: *const c_char, cb: BrowseCb, ctx: *mut c_void) -> i32;
        fn DNSServiceResolve(r: *mut Ref, flags: u32, interface: u32, name: *const c_char, regtype: *const c_char, domain: *const c_char, cb: ResolveCb, ctx: *mut c_void) -> i32;
        fn DNSServiceProcessResult(r: Ref) -> i32;
        fn DNSServiceRefSockFD(r: Ref) -> i32;
        fn DNSServiceRefDeallocate(r: Ref);
    }

    struct Service(Ref);
    impl Drop for Service {
        fn drop(&mut self) {
            unsafe { DNSServiceRefDeallocate(self.0) }
        }
    }
    impl Service {
        /// Waits for one reply. `Ok(false)` is a timeout.
        fn pump(&self, ms: i32) -> Result<bool, i32> {
            unsafe {
                let mut p = libc::pollfd { fd: DNSServiceRefSockFD(self.0), events: libc::POLLIN, revents: 0 };
                if libc::poll(&mut p, 1, ms) <= 0 {
                    return Ok(false);
                }
                match DNSServiceProcessResult(self.0) {
                    0 => Ok(true),
                    e => Err(e),
                }
            }
        }
    }

    extern "C" fn on_register(_: Ref, _: u32, err: i32, _: *const c_char, _: *const c_char, _: *const c_char, ctx: *mut c_void) {
        unsafe { *(ctx as *mut i32) = err }
    }

    struct Seen {
        up: bool,
        interface: u32,
        name: CString,
        domain: CString,
    }
    struct BrowseOut {
        seen: Vec<Seen>,
        err: i32,
    }

    extern "C" fn on_browse(_: Ref, flags: u32, interface: u32, err: i32, name: *const c_char, _: *const c_char, domain: *const c_char, ctx: *mut c_void) {
        unsafe {
            let out = &mut *(ctx as *mut BrowseOut);
            if err != 0 {
                out.err = err;
                return;
            }
            out.seen.push(Seen {
                up: flags & 2 != 0,
                interface,
                name: CStr::from_ptr(name).to_owned(),
                domain: CStr::from_ptr(domain).to_owned(),
            });
        }
    }

    extern "C" fn on_resolve(_: Ref, _: u32, _: u32, err: i32, _: *const c_char, host: *const c_char, port: u16, len: u16, txt: *const u8, ctx: *mut c_void) {
        if err != 0 {
            return;
        }
        unsafe {
            let out = &mut *(ctx as *mut Option<Found>);
            let txt = if txt.is_null() { &[][..] } else { std::slice::from_raw_parts(txt, len as usize) };
            let get = |key: &str| {
                let (mut i, mut v) = (0, String::new());
                while i < txt.len() {
                    let n = txt[i] as usize;
                    let item = txt.get(i + 1..i + 1 + n).unwrap_or(&[]);
                    if let Some(x) = item.strip_prefix(key.as_bytes()) {
                        v = String::from_utf8_lossy(x).into_owned();
                    }
                    i += n + 1;
                }
                v
            };
            *out = Some(Found {
                id: get("id="),
                name: get("name=").chars().filter(|c| !c.is_control()).take(60).collect(),
                host: CStr::from_ptr(host).to_string_lossy().into_owned(),
                port: u16::from_be(port),
            });
        }
    }

    fn resolve(s: &Seen) -> Option<Found> {
        let kind = CString::new(SERVICE).unwrap();
        let mut found: Option<Found> = None;
        let mut r: Ref = ptr::null_mut();
        let e = unsafe {
            DNSServiceResolve(&mut r, 0, s.interface, s.name.as_ptr(), kind.as_ptr(), s.domain.as_ptr(), on_resolve, &mut found as *mut _ as *mut c_void)
        };
        if e != 0 {
            return None;
        }
        let service = Service(r);
        for _ in 0..3 {
            if service.pump(1500).is_err() || found.is_some() {
                break;
            }
        }
        drop(service);
        found.filter(|f| !f.id.is_empty() && f.port != 0)
    }

    pub fn run(id: &str, name: &str, port: u16, stop: Arc<AtomicBool>, mut change: impl FnMut(Change)) {
        let kind = CString::new(SERVICE).unwrap();
        let service_name = CString::new(format!("Noted-{}", &id[..8.min(id.len())])).unwrap();
        let mut txt = vec![];
        let mut short = name.to_string();
        while short.len() > 180 {
            short.pop();
        }
        for item in [format!("id={id}"), format!("name={short}")] {
            txt.push(item.len() as u8);
            txt.extend_from_slice(item.as_bytes());
        }
        let mut reg_err = 0i32;
        let mut out = BrowseOut { seen: vec![], err: 0 };
        let (mut a, mut b): (Ref, Ref) = (ptr::null_mut(), ptr::null_mut());
        unsafe {
            let e = DNSServiceRegister(&mut a, 0, 0, service_name.as_ptr(), kind.as_ptr(), ptr::null(), ptr::null(), port.to_be(), txt.len() as u16, txt.as_ptr(), on_register, &mut reg_err as *mut _ as *mut c_void);
            if e != 0 {
                return change(Change::Failed(e));
            }
        }
        let register = Service(a);
        unsafe {
            let e = DNSServiceBrowse(&mut b, 0, 0, kind.as_ptr(), ptr::null(), on_browse, &mut out as *mut _ as *mut c_void);
            if e != 0 {
                return change(Change::Failed(e));
            }
        }
        let browse = Service(b);
        while !stop.load(Ordering::Relaxed) {
            let r = register.pump(0).and_then(|_| browse.pump(400));
            let err = r.err().unwrap_or(if reg_err != 0 { reg_err } else { out.err });
            if err != 0 {
                return change(Change::Failed(err));
            }
            for s in std::mem::take(&mut out.seen) {
                let key = format!("{}@{}", s.name.to_string_lossy(), s.interface);
                if !s.up {
                    change(Change::Down(key));
                } else if let Some(f) = resolve(&s) {
                    change(Change::Up(key, f));
                }
            }
        }
    }
}

#[cfg(any(target_os = "macos", target_os = "ios"))]
pub use sys::run;

/// Other systems have no built-in responder here; devices can still be added by address.
#[cfg(not(any(target_os = "macos", target_os = "ios")))]
pub fn run(_: &str, _: &str, _: u16, _: Arc<AtomicBool>, _: impl FnMut(Change)) {}
