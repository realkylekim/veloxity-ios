//! Each program has its own connection. A dialog can run its own event loop while
//! the command that opened it is still on the stack.
use crate::{parts_access, Done};
use serde_json::{json, Value};
use std::collections::{BTreeMap, BTreeSet};
use std::io::{BufRead, BufReader, Write};
use std::os::unix::net::UnixStream;
use std::sync::mpsc::{channel, Sender};
use std::thread;
use x11rb::connection::Connection;
use x11rb::protocol::{xproto::*, Event};

x11rb::atom_manager! { Names: Cookies { _NET_CLIENT_LIST, _DOT_CLIENT, _NET_WM_PID, _NET_WM_NAME, } }

#[derive(Clone)]
pub struct WindowInfo { pub win: u32, pub pid: u32, pub title: String, program: String, kit: &'static str }
impl WindowInfo {
    pub fn announce(&self, kit: &str) {
        say(json!({"t":"app","win":self.win,"pid":self.pid,"program":self.program,"kit":kit}));
    }
}
enum News { Empty(u32), Windows(Vec<WindowInfo>), Command(Value), Lost(u32, u64), End }
pub fn say(v: Value) { line(&v.to_string()) }
fn line(s: &str) {
    if writeln!(std::io::stdout().lock(), "{s}").is_err() { std::process::exit(0) }
}
pub fn done(v: &Value, error: Option<&str>) {
    if let Some(n) = v["n"].as_i64() {
        let mut m = json!({"t":"done","n":n});
        if let Some(why) = error { m["error"] = json!(why) }
        say(m)
    }
}
fn windows(news: &Sender<News>) -> Done {
    let (c, screen) = x11rb::connect(None)?;
    let root = c.setup().roots[screen].root;
    let a = Names::new(&c)?.reply()?;
    c.change_window_attributes(root, &ChangeWindowAttributesAux::new().event_mask(EventMask::PROPERTY_CHANGE | EventMask::SUBSTRUCTURE_NOTIFY))?;
    let read = |w, key| c.get_property(false, w, key, AtomEnum::ANY, 0, 4096).ok()?.reply().ok();
    let first = |w, key| read(w, key)?.value32()?.next();
    let mut known = BTreeMap::new();
    loop {
        let clients: Vec<u32> = if let Some(list) = read(root, a._NET_CLIENT_LIST).filter(|l| l.format == 32) {
            list.value32().into_iter().flatten().collect()
        } else {
            c.query_tree(root)?.reply()?.children.into_iter().filter_map(|w| first(w, a._DOT_CLIENT).filter(|id| *id > 1)).collect()
        };
        known.retain(|w, _| clients.contains(w));
        for win in clients {
            if known.contains_key(&win) { continue }
            let pid = first(win, a._NET_WM_PID).unwrap_or(0);
            let string = |key| read(win, key).map(|r| String::from_utf8_lossy(&r.value).into_owned()).unwrap_or_default();
            let program = string(AtomEnum::WM_CLASS.into()).split('\0').next().unwrap_or("").to_string();
            let mut title = string(a._NET_WM_NAME);
            if title.is_empty() { title = string(AtomEnum::WM_NAME.into()) }
            let kit = if pid != 0 && !program.eq_ignore_ascii_case("xterm") && std::path::Path::new(&format!("/run/dot/ui/{pid}")).exists() { "gtk3" } else { "none" };
            known.insert(win, WindowInfo { win, pid, program, title, kit });
        }
        news.send(News::Windows(known.values().cloned().collect()))?;
        loop {
            match c.wait_for_event()? {
                Event::PropertyNotify(e) if e.atom == a._NET_CLIENT_LIST => break,
                Event::DestroyNotify(e) if known.contains_key(&e.window) => break,
                Event::MapNotify(_) if known.is_empty() => break,
                _ => {}
            }
        }
    }
}

// Only the hub parses JSON commands. Backslash quoting keeps tabs and line breaks
// in text, and a file chooser may take more than one name.
fn command(v: &Value) -> Option<String> {
    let mut fields = vec![];
    for key in ["do","n","win","id","v","rev","from","to","put","count","key","act","column","on","name","size"] {
        let s = match &v[key] {
            Value::Null | Value::Array(_) => String::new(),
            Value::String(_) if !matches!(key, "do" | "id" | "v" | "put" | "key" | "act" | "name") => return None,
            Value::String(s) => s.clone(),
            Value::Bool(b) => i32::from(*b).to_string(),
            Value::Number(n) => n.to_string(),
            _ => return None,
        };
        fields.push(s)
    }
    if v.get("n").is_some() && v["n"].as_i64().is_none() { return None }
    for key in ["kinds","v"] {
        if let Some(list) = v[key].as_array() {
            for item in list { fields.push(item.as_str()?.into()) }
        }
    }
    let mut s = String::new();
    for (i, word) in fields.iter().enumerate() {
        if i > 0 { s.push('\t') }
        for ch in word.chars() {
            match ch { '\\' => s.push_str("\\\\"), '\n' => s.push_str("\\n"), '\t' => s.push_str("\\t"), '\0' => return None, _ => s.push(ch) }
        }
    }
    s.push('\n'); Some(s)
}

struct Guest { serial: u64, write: Sender<String>, windows: BTreeSet<u32> }
fn connect(pid: u32, serial: u64, news: Sender<News>) -> Done<Guest> {
    let mut socket = UnixStream::connect(format!("/run/dot/ui/{pid}"))?;
    let read = socket.try_clone()?;
    let (write, queue) = channel::<String>();
    thread::spawn(move || {
        for s in queue { if socket.write_all(s.as_bytes()).is_err() { break } }
        let _ = socket.shutdown(std::net::Shutdown::Write);
    });
    thread::spawn(move || {
        for s in BufReader::new(read).lines().map_while(Result::ok) {
            if s.starts_with("{\"t\":\"put\"") && s.contains("\"full\":true") {
                if let Ok(v) = serde_json::from_str::<Value>(&s) {
                    let useful = v["nodes"].as_array().is_some_and(|nodes| nodes.iter().any(|n|
                        !matches!(n["kind"].as_str(), Some("window"|"box"|"grid"|"scroll"|"split"|"other"|"canvas"))));
                    if !useful { let _ = news.send(News::Empty(v["win"].as_u64().unwrap_or(0) as u32)); continue }
                }
            }
            line(&s)
        }
        let _ = news.send(News::Lost(pid, serial));
    });
    Ok(Guest { serial, write, windows: BTreeSet::new() })
}

pub fn run() -> Done {
    if let Ok(desk) = std::fs::read_to_string("/run/dot/desk") {
        for (k, v) in desk.lines().filter_map(|l| l.split_once('=')) {
            if matches!(k, "DISPLAY" | "DBUS_SESSION_BUS_ADDRESS" | "XDG_RUNTIME_DIR") { std::env::set_var(k, v) }
        }
    }
    say(json!({"t":"hello","version":1}));
    let (tx, rx) = channel();
    let send = tx.clone();
    thread::spawn(move || {
        if let Err(e) = windows(&send) { eprintln!("dot-shell: {e}") }
        let _ = send.send(News::End);
    });
    let send = tx.clone();
    thread::spawn(move || {
        for s in std::io::stdin().lock().lines().map_while(Result::ok) {
            if let Ok(v) = serde_json::from_str(&s) { if send.send(News::Command(v)).is_err() { break } }
        }
        let _ = send.send(News::End);
    });
    let mut clients = BTreeMap::<u32, WindowInfo>::new();
    let mut guests = BTreeMap::<u32, Guest>::new();
    let mut access = BTreeMap::new();
    let mut serial = 0;
    for event in rx {
        let v = match event {
            News::End => return Ok(()),
            News::Empty(win) => {
                if let Some(w) = clients.get(&win) {
                    w.announce("none");
                    if let Some(g) = guests.get_mut(&w.pid) {
                        g.windows.remove(&win);
                        let _ = g.write.send(command(&json!({"do":"leave","win":win})).unwrap());
                    }
                }
                continue
            }
            News::Lost(pid, number) => {
                if guests.get(&pid).is_some_and(|g| g.serial == number) {
                    guests.remove(&pid);
                    for w in clients.values().filter(|w| w.pid == pid) { w.announce("none") }
                }
                continue
            }
            News::Windows(all) => {
                clients.retain(|win, w| {
                    if all.iter().any(|x| x.win == *win && x.pid == w.pid) { return true }
                    access.remove(win);
                    if let Some(g) = guests.get_mut(&w.pid) {
                        if g.windows.remove(win) { let _ = g.write.send(command(&json!({"do":"leave","win":win})).unwrap()); }
                    }
                    say(json!({"t":"gone","win":win})); false
                });
                guests.retain(|pid, _| all.iter().any(|w| w.pid == *pid));
                for w in all {
                    if clients.contains_key(&w.win) { continue }
                    if w.kit == "none" && w.pid != 0 && !w.program.eq_ignore_ascii_case("xterm") {
                        if let Some(bus) = parts_access::start(w.clone()) { access.insert(w.win, bus); } else { w.announce("none") }
                    } else { w.announce(w.kit) }
                    clients.insert(w.win, w);
                }
                continue
            }
            News::Command(v) => v,
        };
        let op = v["do"].as_str().unwrap_or("");
        let id = v["id"].as_str().unwrap_or("");
        let win = v["win"].as_u64().and_then(|n| u32::try_from(n).ok()).or_else(|| id.strip_prefix('a')?.split_once('.')?.0.parse().ok());
        if let Some(bus) = win.and_then(|w| access.get(&w)) {
            if bus.send(v.clone()).is_err() { done(&v, Some("The program is no longer available.")) }
            continue
        }
        let pid = if let Some(w) = win { clients.get(&w).filter(|c| c.kit == "gtk3").map(|c| c.pid) }
            else if op == "icon" { guests.keys().next().copied().or_else(|| clients.values().find(|c| c.kit == "gtk3").map(|c| c.pid)) }
            else { id.split_once('.').and_then(|(p, _)| p.parse().ok()).filter(|p| guests.contains_key(p)) };
        let Some(pid) = pid else { done(&v, Some("This window cannot describe its controls.")); continue };
        let Some(s) = command(&v) else { done(&v, Some("The command is incomplete.")); continue };
        if !guests.contains_key(&pid) {
            if op != "open" && op != "icon" { done(&v, Some("Open the window first.")); continue }
            serial += 1;
            let Ok(g) = connect(pid, serial, tx.clone()) else {
                // A previous desktop may have left a socket at a reused process
                // number. A failed connection is not evidence of a GTK window.
                if let Some(w) = win.and_then(|id| clients.get(&id)).filter(|_| op=="open") {
                    if let Some(bus) = parts_access::start(w.clone()) {
                        if bus.send(v.clone()).is_ok() { access.insert(w.win,bus); continue }
                    }
                }
                done(&v, Some("The program did not answer.")); continue
            };
            guests.insert(pid, g);
        }
        let g = guests.get_mut(&pid).unwrap();
        if let Some(w) = win {
            if op == "open" { g.windows.insert(w); }
            if op == "leave" { g.windows.remove(&w); }
        }
        if g.write.send(s).is_err() { done(&v, Some("The program disconnected.")) }
        // Keep the idle socket until the process leaves. Closing it here can
        // overtake a queued leave, before GTK gets to write its answer.
    }
    Ok(())
}
