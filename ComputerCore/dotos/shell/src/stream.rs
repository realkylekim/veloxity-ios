//! `dot-shell windows <dpi> <scale>`: hands over every window by itself. Each one is redirected into a picture of its own, and only
//! what was redrawn in it leaves the system. While this runs the desktop around the windows is gone; when it ends, by itself
//! or not, the desktop comes back with everything still open.
//!
//! Out: a length (u32), a kind and the content. `J` is JSON, `P` is id u32, x, y, width, height u16 and the pixels as BGRX.
//! In: one JSON object per line.
use crate::Done;
use serde_json::{json, Value};
use std::collections::{BTreeMap, BTreeSet};
use std::io::Write;
use std::os::fd::AsRawFd;
use std::time::{Duration, Instant};
use x11rb::connection::Connection;
use x11rb::protocol::composite::{ConnectionExt as _, Redirect};
use x11rb::protocol::damage::{self, ConnectionExt as _};
use x11rb::protocol::xfixes::{ConnectionExt as _, Region};
use x11rb::protocol::{xproto::*, Event};
use x11rb::rust_connection::RustConnection;
use x11rb::wrapper::ConnectionExt as _;

x11rb::atom_manager! { Names: NamesCookies {
    _DOT_SEAM, _DOT_CLIENT, UTF8_STRING, _NET_WM_NAME, _NET_WM_PID, _NET_ACTIVE_WINDOW, _NET_CLOSE_WINDOW, _NET_WM_STATE, _NET_WM_STATE_FULLSCREEN, _NET_WM_STATE_HIDDEN,
    _NET_WM_STATE_MAXIMIZED_VERT, _NET_WM_STATE_MAXIMIZED_HORZ, _NET_WM_WINDOW_TYPE, _NET_WM_WINDOW_TYPE_DIALOG, _NET_WM_WINDOW_TYPE_SPLASH, _NET_WM_WINDOW_TYPE_TOOLTIP, _NET_WM_ICON, WM_CHANGE_STATE, _MOTIF_WM_HINTS,
    XdndAware, XdndEnter, XdndPosition, XdndStatus, XdndLeave, XdndDrop, XdndFinished, XdndSelection, XdndActionCopy, XdndProxy, URI_LIST: b"text/uri-list", TARGETS,
} }

/// `client` is 0 for menus, hints and everything else a program shows without asking the window manager.
struct Win { top: Window, client: Window, x: i16, y: i16, w: u16, h: u16, picture: Option<Pixmap>, damage: damage::Damage, dirty: bool, whole: bool, depth: u8 }
impl Win { fn id(&self) -> u32 { if self.client != 0 { self.client } else { self.top } } }
/// Files that hang on the pointer until the program below takes them.
struct Load { to: Window, by: Window, uris: String, since: Instant, dropped: bool, x: i16, y: i16 }

pub struct Stream { c: RustConnection, root: Window, me: Window, a: Names, region: Region, wins: BTreeMap<Window, Win>, seen: Option<BTreeSet<u32>>, pace: u64, input: Vec<u8>, size: (u16, u16), load: Option<Load> }

fn frame(kind: u8, parts: &[&[u8]]) -> Done {
    let size = 1 + parts.iter().map(|p| p.len()).sum::<usize>(); let mut out = std::io::stdout().lock();
    let mut head = [0u8; 5]; head[..4].copy_from_slice(&(size as u32).to_le_bytes()); head[4] = kind; out.write_all(&head)?; for p in parts { out.write_all(p)? } Ok(())
}
fn say(v: Value) -> Done { frame(b'J', &[v.to_string().as_bytes()]) }

impl Stream {
    pub fn begin(dpi: u32, scale: u32) -> Done<Self> {
        let (c, n) = x11rb::connect(None)?; let s = &c.setup().roots[n]; let (root, size) = (s.root, (s.width_in_pixels, s.height_in_pixels)); let a = Names::new(&c)?.reply()?;
        c.composite_query_version(0, 4)?.reply()?; c.damage_query_version(1, 1)?.reply()?; c.xfixes_query_version(5, 0)?.reply()?;
        c.change_window_attributes(root, &ChangeWindowAttributesAux::new().event_mask(EventMask::SUBSTRUCTURE_NOTIFY | EventMask::PROPERTY_CHANGE | EventMask::STRUCTURE_NOTIFY))?;
        let me = c.generate_id()?; c.create_window(0, me, root, -5, -5, 1, 1, 0, WindowClass::INPUT_ONLY, 0, &CreateWindowAux::new().override_redirect(1))?;
        let region = c.generate_id()?; c.xfixes_create_region(region, &[])?;
        // The window manager takes away the desktop first, so nothing of it is ever sent. It watches `me` to know when to bring it back.
        c.send_event(false, root, EventMask::SUBSTRUCTURE_REDIRECT, ClientMessageEvent::new(32, root, a._DOT_SEAM, [1, me, dpi, scale, 0]))?; c.sync()?;
        for _ in 0..100 { if c.get_property(false, root, a._DOT_SEAM, AtomEnum::ANY, 0, 1)?.reply()?.value32().and_then(|mut v| v.next()) == Some(me) { break } std::thread::sleep(Duration::from_millis(10)); }
        c.composite_redirect_subwindows(root, Redirect::MANUAL)?.check().map_err(|_| "Another program shows the windows.")?;
        let mut s = Self { c, root, me, a, region, wins: BTreeMap::new(), seen: None, pace: 16, input: vec![], size, load: None };
        s.tell_size()?; let all = s.c.query_tree(root)?.reply()?.children; for w in all { let _ = s.add(w); }
        s.tell_active()?; say(json!({"t":"ready"}))?; Ok(s)
    }
    fn tell_size(&self) -> Done { say(json!({"t":"size","w":self.size.0,"h":self.size.1})) }
    fn words(&self, w: Window, p: Atom, most: u32) -> Vec<u32> { self.c.get_property(false, w, p, AtomEnum::ANY, 0, most).ok().and_then(|r| r.reply().ok()).and_then(|r| r.value32().map(|v| v.collect())).unwrap_or_default() }
    fn text(&self, w: Window, p: Atom) -> String { self.c.get_property(false, w, p, AtomEnum::ANY, 0, 256).ok().and_then(|r| r.reply().ok()).map(|r| String::from_utf8_lossy(&r.value).trim_end_matches('\0').to_string()).unwrap_or_default() }
    fn tell_active(&self) -> Done { say(json!({"t":"active","id":self.words(self.root, self.a._NET_ACTIVE_WINDOW, 1).first().copied().unwrap_or(0)})) }

    /// A window that can be seen now. Whatever sits directly on the root is one picture, with all that is inside of it.
    fn add(&mut self, top: Window) -> Done {
        if top == self.me || self.wins.contains_key(&top) { return Ok(()) }
        let at = self.c.get_window_attributes(top)?.reply()?; if at.map_state != MapState::VIEWABLE || at.class == WindowClass::INPUT_ONLY { return Ok(()) }
        let g = self.c.get_geometry(top)?.reply()?; let client = self.words(top, self.a._DOT_CLIENT, 1).first().copied().unwrap_or(0);
        if g.x as i32 + g.width as i32 <= 0 && client == 0 { return Ok(()) }
        if client != 0 { self.c.change_window_attributes(client, &ChangeWindowAttributesAux::new().event_mask(EventMask::PROPERTY_CHANGE))?; }
        let damage = self.c.generate_id()?; self.c.damage_create(damage, top, damage::ReportLevel::NON_EMPTY)?.check()?;
        self.wins.insert(top, Win { top, client, x: g.x, y: g.y, w: g.width, h: g.height, picture: None, damage, dirty: true, whole: true, depth: g.depth });
        self.tell(top)?; if client != 0 { self.tell_icon(client)? } Ok(())
    }
    fn tell(&self, top: Window) -> Done {
        let Some(w) = self.wins.get(&top) else { return Ok(()) }; let of = if w.client != 0 { w.client } else { top }; let a = &self.a;
        let mut v = json!({"t":"win","id":w.id(),"x":w.x,"y":w.y,"w":w.w,"h":w.h,"pop":w.client == 0,"alpha":w.depth == 32,"over":self.words(of, AtomEnum::WM_TRANSIENT_FOR.into(), 1).first().copied().unwrap_or(0)});
        let kind = self.words(of, a._NET_WM_WINDOW_TYPE, 8); if w.client == 0 { v["hint"] = json!(kind.contains(&a._NET_WM_WINDOW_TYPE_TOOLTIP)); return say(v) }
        let state = self.words(of, a._NET_WM_STATE, 32); let motif = self.words(of, a._MOTIF_WM_HINTS, 5); let mut title = self.text(of, a._NET_WM_NAME); if title.is_empty() { title = self.text(of, AtomEnum::WM_NAME.into()) }
        // WM_NORMAL_HINTS: which fields count, then four that are of no use any more, then the least, the most, the steps, two shapes and the base.
        let n = self.words(of, AtomEnum::WM_NORMAL_HINTS.into(), 18); let pair = |bit: u32, i: usize| if n.len() > i + 1 && n[0] & bit != 0 { [n[i].min(20000), n[i + 1].min(20000)] } else { [0, 0] };
        let m = v.as_object_mut().unwrap();
        for (k, x) in [("title", json!(title)), ("class", json!(self.text(of, AtomEnum::WM_CLASS.into()).split('\0').next_back())), ("pid", json!(self.words(of, a._NET_WM_PID, 1).first())), ("dialog", json!(kind.contains(&a._NET_WM_WINDOW_TYPE_DIALOG))), ("splash", json!(kind.contains(&a._NET_WM_WINDOW_TYPE_SPLASH))),
            ("bare", json!(motif.len() > 2 && motif[0] & 2 != 0 && motif[2] == 0)), ("large", json!(state.contains(&a._NET_WM_STATE_MAXIMIZED_VERT))), ("full", json!(state.contains(&a._NET_WM_STATE_FULLSCREEN))), ("least", json!(pair(16, 5))), ("most", json!(pair(32, 7)))] { m.insert(k.into(), x); }
        say(v)
    }
    /// The picture a program gives its own window, the one nearest to 96 dots.
    fn tell_icon(&self, w: Window) -> Done {
        let all = self.words(w, self.a._NET_WM_ICON, 1 << 18); let mut best: Option<(usize, usize, usize)> = None; let mut i = 0;
        while i + 2 < all.len() { let (iw, ih) = (all[i] as usize, all[i + 1] as usize); if iw == 0 || ih == 0 || iw > 1024 || ih > 1024 || i + 2 + iw * ih > all.len() { break } if best.is_none_or(|b| iw.abs_diff(96) < b.0.abs_diff(96)) { best = Some((iw, ih, i + 2)) } i += 2 + iw * ih }
        let Some((iw, ih, at)) = best else { return Ok(()) }; let mut p = tiny_skia::Pixmap::new(iw as u32, ih as u32).ok_or("size")?;
        for (q, v) in p.pixels_mut().iter_mut().zip(&all[at..]) { *q = tiny_skia::ColorU8::from_rgba((v >> 16) as u8, (v >> 8) as u8, *v as u8, (v >> 24) as u8).premultiply() }
        say(json!({"t":"icon","id":w,"png":crate::programs::base64(&p.encode_png()?)}))
    }
    fn forget(&mut self, top: Window) -> Done {
        let Some(w) = self.wins.remove(&top) else { return Ok(()) }; let _ = self.c.damage_destroy(w.damage)?.check(); if let Some(p) = w.picture { let _ = self.c.free_pixmap(p)?.check(); }
        // Put away is not closed: then the program still has its window.
        let hidden = w.client != 0 && self.words(w.client, self.a._NET_WM_STATE, 32).contains(&self.a._NET_WM_STATE_HIDDEN); say(json!({"t":if hidden { "hidden" } else { "gone" },"id":w.id()}))
    }

    fn hear(&mut self, e: Event) -> Done {
        match e {
            Event::DamageNotify(e) => if let Some(w) = self.wins.get_mut(&e.drawable) { w.dirty = true },
            Event::MapNotify(e) if e.event == self.root => { let _ = self.add(e.window); }
            Event::UnmapNotify(e) if e.event == self.root => self.forget(e.window)?,
            Event::DestroyNotify(e) if e.event == self.root => self.forget(e.window)?,
            Event::ReparentNotify(e) if e.event == self.root && e.parent != self.root => self.forget(e.window)?,
            Event::ConfigureNotify(e) if e.window == self.root => if (e.width, e.height) != self.size { self.size = (e.width, e.height); self.tell_size()? },
            Event::ConfigureNotify(e) => if let Some(w) = self.wins.get_mut(&e.window) {
                let (moved, sized) = ((w.x, w.y) != (e.x, e.y), (w.w, w.h) != (e.width, e.height)); (w.x, w.y, w.w, w.h) = (e.x, e.y, e.width, e.height);
                if sized { w.dirty = true; w.whole = true; if let Some(p) = w.picture.take() { self.c.free_pixmap(p)?; } }
                if moved || sized { let w = &self.wins[&e.window]; say(json!({"t":"at","id":w.id(),"x":w.x,"y":w.y,"w":w.w,"h":w.h}))? }
            },
            Event::PropertyNotify(e) if e.window == self.root => if e.atom == self.a._NET_ACTIVE_WINDOW { self.tell_active()? },
            Event::PropertyNotify(e) => if let Some(top) = self.wins.values().find(|w| w.client == e.window).map(|w| w.top) { if e.atom == self.a._NET_WM_ICON { self.tell_icon(e.window)? } else if [self.a._NET_WM_NAME, AtomEnum::WM_NAME.into(), self.a._NET_WM_STATE, AtomEnum::WM_NORMAL_HINTS.into(), AtomEnum::WM_TRANSIENT_FOR.into()].contains(&e.atom) { self.tell(top)? } },
            Event::SelectionRequest(r) => self.hand_over(r)?,
            Event::ClientMessage(e) if e.type_ == self.a.XdndStatus => if self.load.as_ref().is_some_and(|l| l.to == e.window || e.data.as_data32()[0] == l.to) { if e.data.as_data32()[1] & 1 != 0 { self.let_go()? } },
            Event::ClientMessage(e) if e.type_ == self.a.XdndFinished => if self.load.take().is_some() { say(json!({"t":"dropped","ok":true}))? },
            _ => {}
        }
        Ok(())
    }
    /// Sends what changed in the windows that can be seen. The rest keeps in mind that something did.
    fn send(&mut self) -> Done {
        let due: Vec<Window> = self.wins.values().filter(|w| w.dirty && self.seen.as_ref().is_none_or(|s| w.client == 0 || s.contains(&w.id()))).map(|w| w.top).collect();
        for top in due { if self.draw(top).is_err() { if let Some(w) = self.wins.get_mut(&top) { w.picture = None; w.dirty = false } } }
        Ok(())
    }
    fn draw(&mut self, top: Window) -> Done {
        let w = self.wins.get_mut(&top).unwrap(); let (id, ww, wh, damage) = (w.id(), w.w, w.h, w.damage); w.dirty = false; let whole = std::mem::take(&mut w.whole);
        let p = match w.picture { Some(p) => p, None => { let p = self.c.generate_id()?; self.c.composite_name_window_pixmap(top, p)?.check()?; w.picture = Some(p); p } };
        self.c.damage_subtract(damage, x11rb::NONE, self.region)?;
        let mut parts: Vec<Rectangle> = if whole { vec![] } else { self.c.xfixes_fetch_region(self.region)?.reply()?.rectangles };
        let area = |r: &Rectangle| r.width as u64 * r.height as u64;
        // Many small pieces cost more to ask for than the piece that holds them all.
        let hull = parts.iter().fold(None, |a: Option<(i32, i32, i32, i32)>, r| { let b = (r.x as i32, r.y as i32, r.x as i32 + r.width as i32, r.y as i32 + r.height as i32); Some(a.map_or(b, |a| (a.0.min(b.0), a.1.min(b.1), a.2.max(b.2), a.3.max(b.3)))) });
        if let Some(b) = hull { let one = Rectangle { x: b.0 as i16, y: b.1 as i16, width: (b.2 - b.0) as u16, height: (b.3 - b.1) as u16 }; if parts.len() > 6 || area(&one) < parts.iter().map(area).sum::<u64>() * 3 / 2 + 4096 { parts = vec![one] } }
        if whole { parts = vec![Rectangle { x: 0, y: 0, width: ww, height: wh }] }
        let mut left = parts.len();
        for r in parts {
            left -= 1; let (x, y) = (r.x.max(0), r.y.max(0)); let (x2, y2) = ((r.x as i32 + r.width as i32).min(ww as i32), (r.y as i32 + r.height as i32).min(wh as i32)); if x2 <= x as i32 || y2 <= y as i32 { if left == 0 { frame(b'P', &[&id.to_le_bytes(), &[0; 8], &[1]])? } continue }
            let (pw, ph) = ((x2 - x as i32) as u16, (y2 - y as i32) as u16);
            let image = self.c.get_image(ImageFormat::Z_PIXMAP, p, x, y, pw, ph, !0)?.reply()?.data; if image.len() != pw as usize * ph as usize * 4 { return Err("depth".into()) }
            // The last byte of the head says that the picture is complete with this piece.
            let mut h = [0u8; 13]; h[..4].copy_from_slice(&id.to_le_bytes()); for (i, v) in [x as u16, y as u16, pw, ph].iter().enumerate() { h[4 + i * 2..6 + i * 2].copy_from_slice(&v.to_le_bytes()) } h[12] = (left == 0) as u8;
            frame(b'P', &[&h, &image])?;
        }
        Ok(())
    }

    fn message(&self, w: Window, kind: Atom, data: [u32; 5]) -> Done { self.c.send_event(false, self.root, EventMask::SUBSTRUCTURE_REDIRECT | EventMask::SUBSTRUCTURE_NOTIFY, ClientMessageEvent::new(32, w, kind, data))?; Ok(()) }
    fn act(&mut self, v: &Value) -> Done {
        let id = v["id"].as_u64().unwrap_or(0) as u32; let on = v["on"] != false; let a = &self.a; let n = |k: &str| v[k].as_i64();
        match v["do"].as_str().unwrap_or("") {
            "place" => { let mut c = ConfigureWindowAux::new(); if let Some(x) = n("x") { c = c.x(x.clamp(-30000, 30000) as i32) } if let Some(y) = n("y") { c = c.y(y.clamp(-30000, 30000) as i32) } if let Some(w) = n("w") { c = c.width(w.clamp(1, 8000) as u32) } if let Some(h) = n("h") { c = c.height(h.clamp(1, 8000) as u32) } self.c.configure_window(id, &c)?; }
            "show" => self.message(id, a._NET_ACTIVE_WINDOW, [2, 0, 0, 0, 0])?,
            "close" => self.message(id, a._NET_CLOSE_WINDOW, [0, 2, 0, 0, 0])?,
            "hide" => self.message(id, a.WM_CHANGE_STATE, [3, 0, 0, 0, 0])?,
            "large" => self.message(id, a._NET_WM_STATE, [on as u32, a._NET_WM_STATE_MAXIMIZED_VERT, a._NET_WM_STATE_MAXIMIZED_HORZ, 2, 0])?,
            "full" => self.message(id, a._NET_WM_STATE, [on as u32, a._NET_WM_STATE_FULLSCREEN, 0, 2, 0])?,
            "dpi" => self.message(self.root, a._DOT_SEAM, [1, self.me, n("v").unwrap_or(96) as u32, n("scale").unwrap_or(1) as u32, 0])?,
            "see" => self.seen = v["ids"].as_array().map(|l| l.iter().filter_map(|i| i.as_u64().map(|i| i as u32)).collect()),
            "again" => for w in self.wins.values_mut().filter(|w| w.id() == id || id == 0) { w.dirty = true; w.whole = true },
            "pace" => self.pace = n("ms").unwrap_or(16).clamp(4, 2000) as u64,
            "drop" => { let uris: String = v["files"].as_array().map(|l| l.iter().filter_map(|f| f.as_str()).map(|f| format!("file://{}\r\n", f.bytes().map(|b| if b.is_ascii_alphanumeric() || b"/-_.~".contains(&b) { (b as char).to_string() } else { format!("%{b:02X}") }).collect::<String>())).collect()).unwrap_or_default(); if !self.carry(id, n("x").unwrap_or(0) as i16, n("y").unwrap_or(0) as i16, uris)? { say(json!({"t":"dropped","ok":false}))? } }
            _ => {}
        }
        Ok(())
    }

    // Files from outside arrive the way they do between two programs here: by the XDND protocol.
    fn carry(&mut self, id: Window, x: i16, y: i16, uris: String) -> Done<bool> {
        // The part of the window under the pointer that says it takes something.
        let mut to = 0; let mut at = id; loop { if !self.words(at, self.a.XdndAware, 1).is_empty() { to = at } let r = self.c.translate_coordinates(self.root, at, x, y)?.reply()?; if r.child == 0 { break } at = r.child }
        if to == 0 { return Ok(false) }
        let by = match self.words(to, self.a.XdndProxy, 1).first() { Some(p) => *p, None => to };
        self.c.set_selection_owner(self.me, self.a.XdndSelection, x11rb::CURRENT_TIME)?;
        self.c.send_event(false, by, EventMask::NO_EVENT, ClientMessageEvent::new(32, to, self.a.XdndEnter, [self.me, 5 << 24, self.a.URI_LIST, 0, 0]))?;
        self.c.send_event(false, by, EventMask::NO_EVENT, ClientMessageEvent::new(32, to, self.a.XdndPosition, [self.me, 0, ((x as u32) << 16) | (y as u16 as u32), x11rb::CURRENT_TIME, self.a.XdndActionCopy]))?;
        self.load = Some(Load { to, by, uris, since: Instant::now(), dropped: false, x, y }); Ok(true)
    }
    fn let_go(&mut self) -> Done { let Some(l) = self.load.as_mut() else { return Ok(()) }; if l.dropped { return Ok(()) } l.dropped = true; let (to, by) = (l.to, l.by); self.c.send_event(false, by, EventMask::NO_EVENT, ClientMessageEvent::new(32, to, self.a.XdndDrop, [self.me, 0, x11rb::CURRENT_TIME, 0, 0]))?; Ok(()) }
    fn hand_over(&mut self, r: SelectionRequestEvent) -> Done {
        let to = if r.property == 0 { r.target } else { r.property }; let mut done = false;
        if let Some(l) = &self.load { if r.target == self.a.TARGETS { self.c.change_property32(PropMode::REPLACE, r.requestor, to, AtomEnum::ATOM, &[self.a.TARGETS, self.a.URI_LIST])?; done = true } else if r.target == self.a.URI_LIST { self.c.change_property8(PropMode::REPLACE, r.requestor, to, r.target, l.uris.as_bytes())?; done = true } }
        self.c.send_event(false, r.requestor, EventMask::NO_EVENT, SelectionNotifyEvent { response_type: SELECTION_NOTIFY_EVENT, sequence: 0, time: r.time, requestor: r.requestor, selection: r.selection, target: r.target, property: if done { to } else { 0 } })?; Ok(())
    }
    /// A program that answers nothing gets a second position, and after three seconds nobody waits for it any more.
    fn wait_for_load(&mut self) -> Done {
        let Some(l) = &self.load else { return Ok(()) }; if l.since.elapsed() < Duration::from_secs(3) { return Ok(()) }
        if !l.dropped { self.c.send_event(false, l.by, EventMask::NO_EVENT, ClientMessageEvent::new(32, l.to, self.a.XdndLeave, [self.me, 0, 0, 0, 0]))?; let _ = (l.x, l.y); }
        let ok = l.dropped; self.load = None; say(json!({"t":"dropped","ok":ok}))
    }

    pub fn live(&mut self) -> Done {
        unsafe { let f = libc::fcntl(0, libc::F_GETFL); libc::fcntl(0, libc::F_SETFL, f | libc::O_NONBLOCK); }
        let mut last = Instant::now() - Duration::from_secs(1);
        loop {
            while let Some(e) = self.c.poll_for_event()? { self.hear(e)? }
            self.wait_for_load()?;
            let waiting = self.wins.values().any(|w| w.dirty && self.seen.as_ref().is_none_or(|s| w.client == 0 || s.contains(&w.id())));
            let since = last.elapsed().as_millis() as u64; if waiting && since >= self.pace { last = Instant::now(); self.send()? }
            // What was said must be out before waiting; without a new picture nothing else would push it.
            self.c.flush()?; std::io::stdout().flush()?;
            if let Some(e) = self.c.poll_for_event()? { self.hear(e)?; continue }
            let still = self.wins.values().any(|w| w.dirty && self.seen.as_ref().is_none_or(|s| w.client == 0 || s.contains(&w.id())));
            let rest = if still { self.pace.saturating_sub(last.elapsed().as_millis() as u64).max(1) as i32 } else if self.load.is_some() { 200 } else { -1 };
            let mut p = [libc::pollfd { fd: self.c.stream().as_raw_fd(), events: libc::POLLIN, revents: 0 }, libc::pollfd { fd: 0, events: libc::POLLIN, revents: 0 }];
            unsafe { libc::poll(p.as_mut_ptr(), 2, rest) };
            if p[1].revents != 0 {
                let mut b = [0u8; 4096]; let n = unsafe { libc::read(0, b.as_mut_ptr().cast(), b.len()) };
                if n == 0 || (n < 0 && p[1].revents & libc::POLLHUP != 0) { return Ok(()) }
                if n > 0 { self.input.extend_from_slice(&b[..n as usize]); while let Some(end) = self.input.iter().position(|b| *b == b'\n') { let line: Vec<u8> = self.input.drain(..=end).collect(); if let Ok(v) = serde_json::from_slice::<Value>(&line) { self.act(&v)? } } }
            }
            if p[0].revents & libc::POLLHUP != 0 { return Ok(()) }
        }
    }
}
