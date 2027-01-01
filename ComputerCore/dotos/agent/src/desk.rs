//! The windows, the clipboard, the size of the screen and the programs with a window, without looking at pixels.
use crate::{fault, text, Answer, HOME};
use serde_json::{json, Value};
use std::fs;
use std::os::unix::process::CommandExt;
use std::process::{Command, Stdio};
use std::sync::Mutex;
use x11rb::connection::Connection;
use x11rb::protocol::randr::ConnectionExt as _;
use x11rb::protocol::xproto::*;
use x11rb::protocol::Event;
use x11rb::rust_connection::RustConnection;
use x11rb::wrapper::ConnectionExt as _;

/// What the desktop said when it began: DISPLAY and the rest, one per line.
pub fn surroundings() -> Vec<(String, String)> { crate::system::read("/run/dot/desk").lines().filter_map(|l| l.split_once('=').map(|(k, v)| (k.into(), v.into()))).collect() }
x11rb::atom_manager! { Atoms: Cookies {
    _NET_CLIENT_LIST, _NET_ACTIVE_WINDOW, _NET_WM_NAME, _NET_WM_PID, _NET_CLOSE_WINDOW, _NET_WM_STATE, _NET_WM_STATE_HIDDEN, _NET_WM_STATE_FULLSCREEN,
    _NET_WM_STATE_MAXIMIZED_VERT, _NET_WM_STATE_MAXIMIZED_HORZ, _DOT_FRAME, UTF8_STRING, WM_CHANGE_STATE, CLIPBOARD, TARGETS, DOT_CLIP,
} }
pub struct Desk { c: RustConnection, root: Window, a: Atoms }
impl Desk {
    pub fn open() -> Result<Self, String> {
        let name = surroundings().into_iter().find(|(k, _)| k == "DISPLAY").map(|(_, v)| v).ok_or("The desktop is not running.")?;
        let (c, n) = x11rb::connect(Some(&name)).map_err(|_| "The desktop is not running.")?;
        let root = c.setup().roots[n].root;
        let a = Atoms::new(&c).map_err(fault)?.reply().map_err(fault)?;
        Ok(Self { c, root, a })
    }
    fn words(&self, w: Window, atom: Atom) -> Vec<u32> { self.c.get_property(false, w, atom, AtomEnum::ANY, 0, 1024).ok().and_then(|r| r.reply().ok()).and_then(|r| r.value32().map(|v| v.collect())).unwrap_or_default() }
    fn text(&self, w: Window, atom: Atom) -> String { self.c.get_property(false, w, atom, AtomEnum::ANY, 0, 1024).ok().and_then(|r| r.reply().ok()).map(|r| String::from_utf8_lossy(&r.value).trim_end_matches('\0').replace('\0', "/")).unwrap_or_default() }
    fn windows(&self) -> Vec<Window> { self.words(self.root, self.a._NET_CLIENT_LIST) }
    fn about(&self, w: Window) -> Option<Value> {
        let g = self.c.get_geometry(w).ok()?.reply().ok()?;
        let at = self.c.translate_coordinates(w, self.root, 0, 0).ok()?.reply().ok()?;
        let mut title = self.text(w, self.a._NET_WM_NAME); if title.is_empty() { title = self.text(w, AtomEnum::WM_NAME.into()) }
        let state = self.words(w, self.a._NET_WM_STATE);
        Some(json!({"id":w,"title":title,"app":self.text(w, AtomEnum::WM_CLASS.into()).split('/').next_back(),"pid":self.words(w, self.a._NET_WM_PID).first(),"x":at.dst_x,"y":at.dst_y,"width":g.width,"height":g.height,
            "active":self.words(self.root, self.a._NET_ACTIVE_WINDOW).first() == Some(&w),"hidden":state.contains(&self.a._NET_WM_STATE_HIDDEN),"large":state.contains(&self.a._NET_WM_STATE_MAXIMIZED_VERT),"full":state.contains(&self.a._NET_WM_STATE_FULLSCREEN)}))
    }
    fn tell(&self, w: Window, kind: Atom, data: [u32; 5]) -> Result<(), String> {
        self.c.send_event(false, self.root, EventMask::SUBSTRUCTURE_REDIRECT | EventMask::SUBSTRUCTURE_NOTIFY, ClientMessageEvent::new(32, w, kind, data)).map_err(fault)?;
        self.c.sync().map_err(fault)
    }
}
fn windows(name: &str, p: &Value) -> Answer {
    let d = Desk::open()?;
    if name == "list" { return Ok(json!(d.windows().into_iter().filter_map(|w| d.about(w)).collect::<Vec<_>>())) }
    let w = match p["id"].as_u64() { Some(id) => id as u32, None => { let t = text(p, "title")?.to_lowercase(); d.windows().into_iter().find(|w| d.about(*w).is_some_and(|v| v["title"].as_str().unwrap_or("").to_lowercase().contains(&t) || v["app"].as_str().unwrap_or("").to_lowercase().contains(&t))).ok_or("There is no such window.")? } };
    if !d.windows().contains(&w) { return Err("There is no such window.".into()) }
    let a = &d.a;
    match name {
        "show" => d.tell(w, a._NET_ACTIVE_WINDOW, [2, 0, 0, 0, 0])?,
        "close" => { d.tell(w, a._NET_CLOSE_WINDOW, [0, 2, 0, 0, 0])?; return Ok(json!(true)) }
        "hide" => d.tell(w, a.WM_CHANGE_STATE, [3, 0, 0, 0, 0])?,
        "large" => d.tell(w, a._NET_WM_STATE, [if p["on"] == false { 0 } else { 1 }, a._NET_WM_STATE_MAXIMIZED_VERT, a._NET_WM_STATE_MAXIMIZED_HORZ, 2, 0])?,
        "full" => d.tell(w, a._NET_WM_STATE, [if p["on"] == false { 0 } else { 1 }, a._NET_WM_STATE_FULLSCREEN, 0, 2, 0])?,
        "place" => { let mut c = ConfigureWindowAux::new(); let n = |k: &str| p[k].as_i64(); if let Some(x) = n("x") { c = c.x(x as i32) } if let Some(y) = n("y") { c = c.y(y as i32) } if let Some(v) = n("width") { c = c.width(v.clamp(80, 8000) as u32) } if let Some(v) = n("height") { c = c.height(v.clamp(60, 8000) as u32) } d.c.configure_window(w, &c).map_err(fault)?; d.c.sync().map_err(fault)? }
        _ => return Err(format!("There is no 'window.{name}'.")),
    }
    std::thread::sleep(std::time::Duration::from_millis(80));
    Ok(d.about(w).unwrap_or(Value::Null))
}

static HELD: Mutex<Option<String>> = Mutex::new(None);
/// Whoever copied has to answer for it, so one thread stays for as long as this is what the clipboard holds.
fn copy(new: String) -> Result<(), String> {
    let d = Desk::open()?;
    let w = d.c.generate_id().map_err(fault)?;
    d.c.create_window(0, w, d.root, 0, 0, 1, 1, 0, WindowClass::INPUT_ONLY, 0, &CreateWindowAux::new()).map_err(fault)?;
    d.c.set_selection_owner(w, d.a.CLIPBOARD, x11rb::CURRENT_TIME).map_err(fault)?;
    d.c.sync().map_err(fault)?;
    *HELD.lock().unwrap() = Some(new.clone());
    std::thread::spawn(move || while let Ok(e) = d.c.wait_for_event() {
        match e {
            Event::SelectionClear(_) => break,
            Event::SelectionRequest(r) => {
                let to = if r.property == 0 { r.target } else { r.property };
                let done = if r.target == d.a.TARGETS { d.c.change_property32(PropMode::REPLACE, r.requestor, to, AtomEnum::ATOM, &[d.a.TARGETS, d.a.UTF8_STRING, AtomEnum::STRING.into()]).is_ok() }
                    else if r.target == d.a.UTF8_STRING || r.target == u32::from(AtomEnum::STRING) { d.c.change_property8(PropMode::REPLACE, r.requestor, to, r.target, new.as_bytes()).is_ok() } else { false };
                let _ = d.c.send_event(false, r.requestor, EventMask::NO_EVENT, SelectionNotifyEvent { response_type: SELECTION_NOTIFY_EVENT, sequence: 0, time: r.time, requestor: r.requestor, selection: r.selection, target: r.target, property: if done { to } else { 0 } });
                let _ = d.c.flush();
            }
            _ => {}
        }
    });
    Ok(())
}
fn paste() -> Result<String, String> {
    let d = Desk::open()?;
    let w = d.c.generate_id().map_err(fault)?;
    d.c.create_window(0, w, d.root, 0, 0, 1, 1, 0, WindowClass::INPUT_ONLY, 0, &CreateWindowAux::new()).map_err(fault)?;
    d.c.convert_selection(w, d.a.CLIPBOARD, d.a.UTF8_STRING, d.a.DOT_CLIP, x11rb::CURRENT_TIME).map_err(fault)?;
    d.c.flush().map_err(fault)?;
    let end = std::time::Instant::now() + std::time::Duration::from_millis(1500);
    while std::time::Instant::now() < end {
        if let Some(Event::SelectionNotify(n)) = d.c.poll_for_event().map_err(fault)? {
            if n.property == 0 { return Ok(String::new()) }
            let r = d.c.get_property(true, w, d.a.DOT_CLIP, AtomEnum::ANY, 0, 1 << 18).map_err(fault)?.reply().map_err(fault)?;
            return Ok(String::from_utf8_lossy(&r.value).into_owned())
        }
        std::thread::sleep(std::time::Duration::from_millis(10));
    }
    Ok(String::new())
}

fn apps() -> Vec<Value> {
    let mut all = vec![];
    for dir in ["/usr/share/applications".to_string(), format!("{HOME}/.local/share/applications")] {
        for e in fs::read_dir(dir).into_iter().flatten().flatten() {
            let t = crate::system::read(&e.path().to_string_lossy());
            let t = t.split("\n[Desktop Action").next().unwrap_or("");
            let get = |k: &str| t.lines().find_map(|l| l.strip_prefix(k)).map(str::trim).unwrap_or("");
            if get("NoDisplay=") == "true" || get("Hidden=") == "true" || get("Exec=").is_empty() { continue }
            all.push(json!({"id":e.path().file_stem().map(|n| n.to_string_lossy()),"name":get("Name="),"about":get("Comment="),"command":get("Exec=").split(' ').filter(|w| !w.starts_with('%')).collect::<Vec<_>>().join(" "),"terminal":get("Terminal=") == "true"}));
        }
    }
    all.sort_by_key(|v| v["name"].as_str().unwrap_or("").to_lowercase()); all
}
pub fn start(command: &str) -> Result<u32, String> {
    let desk = surroundings(); if desk.is_empty() { return Err("The desktop is not running.".into()) }
    let mut c = Command::new("/bin/sh");
    c.arg("-c").arg(format!("exec {command}")).envs(desk).current_dir(HOME).stdin(Stdio::null()).stdout(Stdio::null()).stderr(Stdio::null()).process_group(0);
    let mut child = c.spawn().map_err(fault)?; let id = child.id();
    std::thread::spawn(move || child.wait());
    Ok(id)
}

pub fn answer(area: &str, name: &str, p: &Value) -> Answer {
    match (area, name) {
        ("window", _) => windows(name, p),
        ("clipboard", "read") => Ok(json!({"text":paste()?})),
        ("clipboard", "write") => { copy(p["text"].as_str().ok_or("'text' is missing")?.into())?; Ok(json!(true)) }
        ("app", "list") => Ok(json!(apps())),
        ("app", "open") => {
            let what = text(p, "name")?.to_lowercase();
            let app = apps().into_iter().find(|a| a["id"].as_str().unwrap_or("").to_lowercase() == what || a["name"].as_str().unwrap_or("").to_lowercase() == what).ok_or("There is no such program. app.list knows all.")?;
            let mut command = app["command"].as_str().unwrap_or("").to_string();
            if app["terminal"] == true { command = format!("dot-terminal -e {command}") }
            if let Some(f) = p["file"].as_str() { command += &format!(" '{}'", crate::files::place(f).to_string_lossy().replace('\'', "'\\''")) }
            Ok(json!({"pid":start(&command)?,"name":app["name"]}))
        }
        ("display", "about") => {
            let d = Desk::open()?; let g = d.c.get_geometry(d.root).map_err(fault)?.reply().map_err(fault)?;
            Ok(json!({"width":g.width,"height":g.height,"theme":Some(crate::system::read(&format!("{HOME}/.dot/preferences/theme")).trim()).filter(|t| !t.is_empty()).unwrap_or("dark"),"touch":std::path::Path::new(&format!("{HOME}/.dot/preferences/touch")).exists()}))
        }
        // The shell hears of it by itself and sets out its windows anew.
        ("display", "size") => {
            let d = Desk::open()?;
            let (w, h) = (p["width"].as_u64().unwrap_or(0).clamp(320, 3840) as u16 & !1, p["height"].as_u64().unwrap_or(0).clamp(240, 3840) as u16 & !1);
            let r = d.c.randr_get_screen_resources(d.root).map_err(fault)?.reply().map_err(fault)?;
            let (crtc, out) = (*r.crtcs.first().ok_or("This screen has one size.")?, *r.outputs.first().ok_or("This screen has one size.")?);
            let name = format!("dot-{w}x{h}");
            let known = r.modes.iter().find(|m| m.width == w && m.height == h).map(|m| m.id);
            let mode = match known { Some(id) => id, None => {
                let info = x11rb::protocol::randr::ModeInfo { id: 0, width: w, height: h, dot_clock: w as u32 * h as u32 * 60, hsync_start: w, hsync_end: w, htotal: w, hskew: 0, vsync_start: h, vsync_end: h, vtotal: h, name_len: name.len() as u16, mode_flags: Default::default() };
                let id = d.c.randr_create_mode(d.root, info, name.as_bytes()).map_err(fault)?.reply().map_err(fault)?.mode; d.c.randr_add_output_mode(out, id).map_err(fault)?; id } };
            let mm = |v: u16| (v as u32 * 254 / 960).max(1);
            d.c.randr_set_crtc_config(crtc, 0, r.config_timestamp, 0, 0, 0, x11rb::protocol::randr::Rotation::ROTATE0, &[]).map_err(fault)?.reply().map_err(fault)?;
            d.c.randr_set_screen_size(d.root, w, h, mm(w), mm(h)).map_err(fault)?.check().map_err(fault)?;
            d.c.randr_set_crtc_config(crtc, 0, r.config_timestamp, 0, 0, mode, x11rb::protocol::randr::Rotation::ROTATE0, &[out]).map_err(fault)?.reply().map_err(fault)?;
            Ok(json!({"width":w,"height":h}))
        }
        ("display", "theme") => {
            let t = text(p, "theme")?; if !["dark", "light"].contains(&t) { return Err("dark or light".into()) }
            fs::write(format!("{HOME}/.dot/preferences/theme"), t).map_err(fault)?;
            let f = format!("{HOME}/.dot/preferences/touch"); if p["touch"] == true { let _ = fs::write(&f, ""); } else if p["touch"] == false { let _ = fs::remove_file(&f); }
            dress(t)?; let _ = Command::new("pkill").args(["-HUP", "-x", "dot-shell"]).status(); Ok(json!(true))
        }
        _ => Err(format!("There is no '{area}.{name}'.")),
    }
}
/// The programs follow the look of the desktop when they are opened the next time.
fn dress(theme: &str) -> Result<(), String> {
    let dir = format!("{HOME}/.config/gtk-3.0"); fs::create_dir_all(&dir).map_err(fault)?;
    let ini = crate::system::read("/usr/share/dot/gtk.ini").replace("@DARK@", if theme == "dark" { "1" } else { "0" });
    fs::write(format!("{dir}/settings.ini"), ini).map_err(fault)?;
    fs::write(format!("{dir}/gtk.css"), crate::system::read(&format!("/usr/share/dot/gtk-{theme}.css"))).map_err(fault)
}
pub fn paint(theme: &str) -> Result<(), String> { dress(theme) }
