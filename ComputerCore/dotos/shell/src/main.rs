//! dot-shell: manages the windows and draws what is around them.
mod draw;
mod dress;
mod programs;
mod stream;
mod parts;
mod parts_access;
use draw::{fill, line, path, petals, round, sign, Letters, Look};
use std::collections::BTreeMap;
use std::os::fd::AsRawFd;
use std::sync::atomic::{AtomicBool, Ordering};
use tiny_skia::Pixmap;
use x11rb::connection::{Connection, RequestConnection};
use x11rb::protocol::{randr, randr::ConnectionExt as _, shape, shape::ConnectionExt as _, xproto::*, Event};
use x11rb::rust_connection::RustConnection;
use x11rb::wrapper::ConnectionExt as _;

type Done<T = ()> = Result<T, Box<dyn std::error::Error>>;
static AGAIN: AtomicBool = AtomicBool::new(false);
extern "C" fn again(_: i32) { AGAIN.store(true, Ordering::Relaxed) }

x11rb::atom_manager! { Atoms: Cookies {
    WM_PROTOCOLS, WM_DELETE_WINDOW, WM_TAKE_FOCUS, WM_STATE, WM_CHANGE_STATE, UTF8_STRING, _MOTIF_WM_HINTS,
    _NET_SUPPORTED, _NET_SUPPORTING_WM_CHECK, _NET_WM_NAME, _NET_CLIENT_LIST, _NET_ACTIVE_WINDOW, _NET_CLOSE_WINDOW, _NET_WORKAREA, _NET_WM_STATE,
    _NET_WM_STATE_FULLSCREEN, _NET_WM_STATE_MAXIMIZED_VERT, _NET_WM_STATE_MAXIMIZED_HORZ, _NET_WM_STATE_HIDDEN, _NET_FRAME_EXTENTS,
    _NET_WM_WINDOW_TYPE, _NET_WM_WINDOW_TYPE_DIALOG, _NET_WM_WINDOW_TYPE_SPLASH, _XROOTPMAP_ID, _DOT_SEAM, _DOT_CLIENT, _XSETTINGS_S0, _XSETTINGS_SETTINGS, MANAGER,
} }

#[derive(Clone, Copy, PartialEq, Debug)]
struct Area { x: i32, y: i32, w: i32, h: i32 }
struct Client { frame: Window, grip: Window, at: Area, back: Option<Area>, title: String, class: String, large: bool, full: bool, hidden: bool, bare: bool, fixed: bool, skip: u32, was: Option<(Area, Option<Area>, bool, bool)> }
/// How wide the line around a window is. What has the whole screen, or is shown without a desktop, has none.
impl Client { fn rim(&self, seam: bool) -> i32 { if self.large || self.full || self.bare || seam { 0 } else { 1 } } }
#[derive(Clone, Copy)]
enum Pull { Move(i32, i32), Size(i32, i32) }
/// `id` is the name of its .desktop file, `icon` the picture it asks for.
struct App { kind: String, id: String, icon: String, name: String, class: String, command: String }

struct Shell {
    c: RustConnection, root: Window, a: Atoms, gc: Gcontext, w: u16, h: u16, look: Look, letters: Letters, paper: Pixmap,
    bar: Window, dock: Window, board: Window, open: bool, clients: BTreeMap<Window, Client>, order: Vec<Window>, active: Option<Window>,
    pull: Option<(Window, Pull)>, apps: Vec<App>, tiles: Vec<(f32, Option<Window>, usize)>, cells: Vec<(f32, f32, usize)>, clock: String, last: (Window, u32), arrow: Cursor, corner: Cursor, tab: u8, f4: u8,
    /// Who shows the windows without a desktop around them, and how large letters are to be.
    seam: Option<Window>, dpi: (u32, u32), told: Window, check: Window, serial: u32, icons: dress::Icons,
}

fn look() -> Look { let home = "/home/dot/.dot/preferences"; Look { dark: std::fs::read_to_string(format!("{home}/theme")).map(|t| t.trim() != "light").unwrap_or(true), touch: std::path::Path::new(&format!("{home}/touch")).exists() } }
fn time() -> String { let mut t = 0; let mut n: libc::tm = unsafe { std::mem::zeroed() }; unsafe { libc::time(&mut t); libc::tzset(); libc::localtime_r(&t, &mut n); } format!("{:02}:{:02}", n.tm_hour, n.tm_min) }
fn run(command: &str) { use std::os::unix::process::CommandExt; use std::process::Stdio; if let Ok(mut c) = std::process::Command::new("/bin/sh").arg("-c").arg(format!("exec {command}")).stdin(Stdio::null()).stdout(Stdio::null()).stderr(Stdio::null()).process_group(0).spawn() { std::thread::spawn(move || c.wait()); } }
/// The first ones stand in the dock. The rest is in the launcher.
fn apps() -> Vec<App> {
    let mut all: Vec<App> = std::fs::read_to_string("/usr/share/dot/dock").unwrap_or_default().lines().filter_map(|l| { let f: Vec<&str> = l.split('|').collect(); (f.len() == 5).then(|| App { kind: f[0].into(), id: f[4].into(), icon: f[4].into(), name: f[1].into(), class: f[2].into(), command: f[3].into() }) }).collect();
    let mut more: Vec<App> = std::fs::read_dir("/usr/share/applications").into_iter().flatten().flatten().filter_map(|e| {
        if e.file_name().to_string_lossy().starts_with("dot-") { return None } let t = std::fs::read_to_string(e.path()).ok()?; let t = t.split("\n[Desktop Action").next()?.to_string();
        let get = |k: &str| t.lines().find_map(|l| l.strip_prefix(k)).map(|v| v.trim().to_string()).unwrap_or_default();
        let command: String = get("Exec=").split(' ').filter(|w| !w.starts_with('%')).collect::<Vec<_>>().join(" ");
        if get("NoDisplay=") == "true" || command.is_empty() { return None }
        let class = command.split(' ').next()?.rsplit('/').next()?.to_string();
        Some(App { kind: String::new(), id: e.path().file_stem()?.to_string_lossy().into_owned(), icon: get("Icon="), name: get("Name="), class, command: if get("Terminal=") == "true" { format!("dot-terminal -e {command}") } else { command } })
    }).filter(|a| !all.iter().any(|b| b.class.eq_ignore_ascii_case(&a.class))).collect();
    more.sort_by_key(|a| a.name.to_lowercase()); all.append(&mut more); all
}

impl Shell {
    fn begin() -> Done<Self> {
        let (c, n) = x11rb::connect(None)?; let s = &c.setup().roots[n]; let (root, w, h) = (s.root, s.width_in_pixels, s.height_in_pixels);
        c.change_window_attributes(root, &ChangeWindowAttributesAux::new().event_mask(EventMask::SUBSTRUCTURE_REDIRECT | EventMask::SUBSTRUCTURE_NOTIFY | EventMask::BUTTON_PRESS))?.check().map_err(|_| "Another program manages the windows.")?;
        let a = Atoms::new(&c)?.reply()?; let gc = c.generate_id()?; c.create_gc(gc, root, &CreateGCAux::new().graphics_exposures(0))?;
        c.randr_select_input(root, randr::NotifyMask::SCREEN_CHANGE)?;
        let db = x11rb::resource_manager::new_from_default(&c)?; let hands = x11rb::cursor::Handle::new(&c, n, &db)?.reply()?;
        let (arrow, corner) = (hands.load_cursor(&c, "left_ptr")?, hands.load_cursor(&c, "bottom_right_corner")?);
        c.change_window_attributes(root, &ChangeWindowAttributesAux::new().cursor(arrow))?;
        let window = |mask| -> Done<Window> { let id = c.generate_id()?; c.create_window(0, id, root, 0, 0, 1, 1, 0, WindowClass::INPUT_OUTPUT, 0, &CreateWindowAux::new().override_redirect(1).event_mask(mask))?; Ok(id) };
        let mask = EventMask::BUTTON_PRESS | EventMask::EXPOSURE; let (bar, dock, board) = (window(mask)?, window(mask)?, window(mask)?);
        let check = window(EventMask::NO_EVENT)?; for w in [root, check] { c.change_property32(PropMode::REPLACE, w, a._NET_SUPPORTING_WM_CHECK, AtomEnum::WINDOW, &[check])?; }
        c.change_property8(PropMode::REPLACE, check, a._NET_WM_NAME, a.UTF8_STRING, b"Dot Desktop")?;
        c.change_property32(PropMode::REPLACE, root, a._NET_SUPPORTED, AtomEnum::ATOM, &[a._NET_WM_NAME, a._NET_CLIENT_LIST, a._NET_ACTIVE_WINDOW, a._NET_CLOSE_WINDOW, a._NET_WORKAREA, a._NET_WM_STATE, a._NET_WM_STATE_FULLSCREEN, a._NET_WM_STATE_MAXIMIZED_VERT, a._NET_WM_STATE_MAXIMIZED_HORZ, a._NET_WM_STATE_HIDDEN, a._NET_FRAME_EXTENTS, a._NET_WM_WINDOW_TYPE, a._NET_WM_WINDOW_TYPE_DIALOG])?;
        let (lo, hi) = (c.setup().min_keycode, c.setup().max_keycode); let map = c.get_keyboard_mapping(lo, hi - lo + 1)?.reply()?; let per = map.keysyms_per_keycode.max(1) as usize;
        let key = |sym: u32| map.keysyms.chunks(per).position(|k| k.contains(&sym)).map(|i| lo + i as u8).unwrap_or(0); let (tab, f4) = (key(0xff09), key(0xffc1));
        for k in [tab, f4] { if k > 0 { c.grab_key(true, root, ModMask::M1, k, GrabMode::ASYNC, GrabMode::ASYNC)?; } }
        let look = look();
        let mut s = Self { root, a, gc, w, h, look, letters: Letters::load(), paper: draw::wallpaper(w, h, look), bar, dock, board, open: false, clients: BTreeMap::new(), order: vec![], active: None, pull: None, apps: apps(), tiles: vec![], cells: vec![], clock: time(), last: (0, 0), arrow, corner, tab, f4, seam: None, dpi: (0, 0), told: 0, check, serial: 0, icons: Default::default(), c };
        s.set_out()?; s.letters_of(96, 1)?;
        let there = s.c.query_tree(s.root)?.reply()?.children;
        for w in there { let Ok(at) = s.c.get_window_attributes(w)?.reply() else { continue }; if !at.override_redirect && at.map_state == MapState::VIEWABLE { s.take(w)? } }
        s.c.map_window(s.bar)?; s.c.map_window(s.dock)?; s.c.flush()?; Ok(s)
    }
    /// The room between the bar and the dock.
    fn room(&self) -> Area { if self.seam.is_some() { return Area { x: 0, y: 0, w: self.w as i32, h: self.h as i32 } } Area { x: 0, y: self.look.bar() as i32, w: self.w as i32, h: self.h as i32 - self.look.bar() as i32 - self.look.dock() as i32 } }
    fn set_out(&mut self) -> Done {
        let p = std::mem::replace(&mut self.paper, Pixmap::new(1, 1).unwrap());
        let map = self.c.generate_id()?; self.c.create_pixmap(self.c.setup().roots[0].root_depth, map, self.root, self.w, self.h)?; self.put(map, &p, 0, 0)?;
        self.c.change_window_attributes(self.root, &ChangeWindowAttributesAux::new().background_pixmap(map))?; self.c.clear_area(false, self.root, 0, 0, 0, 0)?; self.c.free_pixmap(map)?; self.paper = p;
        let r = self.room(); self.c.change_property32(PropMode::REPLACE, self.root, self.a._NET_WORKAREA, AtomEnum::CARDINAL, &[r.x as u32, r.y as u32, r.w as u32, r.h as u32])?;
        self.c.configure_window(self.bar, &ConfigureWindowAux::new().x(0).y(0).width(self.w as u32).height(self.look.bar() as u32).stack_mode(StackMode::BELOW))?;
        self.draw_bar()?; self.draw_dock()
    }
    /// In pieces that fit in one request.
    fn put(&self, to: Drawable, p: &Pixmap, x: i16, y: i16) -> Done {
        let (w, h) = (p.width() as usize, p.height() as usize); let most = (self.c.maximum_request_bytes() - 64).min(1 << 20) / (w * 4).max(1); let mut data = Vec::with_capacity(w * 4 * most.min(h));
        for from in (0..h).step_by(most.max(1)) { let n = most.max(1).min(h - from); data.clear(); for q in p.data()[from * w * 4..(from + n) * w * 4].chunks_exact(4) { data.extend_from_slice(&[q[2], q[1], q[0], 0]) } self.c.put_image(ImageFormat::Z_PIXMAP, to, self.gc, w as u16, n as u16, x, y + from as i16, 0, self.c.setup().roots[0].root_depth, &data)?; }
        Ok(())
    }
    /// What the wallpaper shows there, so that surfaces can have soft corners without a compositor.
    fn behind(&self, x: i32, y: i32, w: u32, h: u32) -> Pixmap {
        let mut p = Pixmap::new(w.max(1), h.max(1)).unwrap(); let (pw, ph) = (self.paper.width() as i32, self.paper.height() as i32);
        for r in 0..h as i32 { for q in 0..w as i32 { let (sx, sy) = (x + q, y + r); if sx >= 0 && sy >= 0 && sx < pw && sy < ph { let (i, o) = (((sy * pw + sx) * 4) as usize, ((r * w as i32 + q) * 4) as usize); p.data_mut()[o..o + 4].copy_from_slice(&self.paper.data()[i..i + 4]) } } }
        p
    }
    fn draw_bar(&self) -> Done {
        if self.seam.is_some() { return Ok(()) }
        let h = self.look.bar(); let mut p = self.behind(0, 0, self.w as u32, h as u32); let l = self.look; let mid = h as f32 / 2.0; let size = if l.touch { 15.0 } else { 12.5 };
        petals(&mut p, 24.0, mid + size * 0.55, size * 1.2, [tiny_skia::Color::from_rgba8(0x8A, 0x3F, 0x25, 255), tiny_skia::Color::from_rgba8(0xB8, 0x52, 0x2F, 255), l.accent()]);
        let title = self.active.and_then(|w| self.clients.get(&w)).map(|c| self.apps.iter().find(|a| a.class.eq_ignore_ascii_case(&c.class)).map(|a| a.name.clone()).unwrap_or(c.title.clone())).unwrap_or("Dot OS".into());
        self.letters.put(&mut p, &title, 46.0, mid, size, self.w as f32 * 0.6, l.ink());
        let wide = self.letters.wide(&self.clock, size); self.letters.put(&mut p, &self.clock, self.w as f32 - wide - 16.0, mid, size, wide + 4.0, l.ink());
        self.put(self.bar, &p, 0, 0)
    }
    fn draw_dock(&mut self) -> Done {
        if self.seam.is_some() { return Ok(()) }
        let (l, t) = (self.look, self.look.tile()); let gap = t * 0.2;
        let first = self.apps.iter().filter(|a| !a.kind.is_empty()).count();
        // A program that is open but has no place of its own gets one for as long as it is.
        let mut tiles: Vec<(Option<Window>, usize, String)> = (0..first).map(|i| (self.order.iter().rev().copied().find(|w| self.clients[w].class.eq_ignore_ascii_case(&self.apps[i].class)), i, String::new())).collect();
        for w in self.clients.iter().filter(|(_, c)| !c.fixed && !self.apps[..first].iter().any(|a| a.class.eq_ignore_ascii_case(&c.class))) { tiles.push((Some(*w.0), usize::MAX, w.1.title.clone())) }
        let most = ((self.w as f32 - 40.0) / (t + gap)) as usize; tiles.truncate(most.max(1));
        let (w, h) = (tiles.len() as f32 * (t + gap) + gap, l.dock() as f32 - 6.0); let (x, y) = ((self.w as f32 - w) / 2.0, self.h as f32 - l.dock() as f32);
        let mut p = self.behind(x as i32, y as i32, w as u32, h as u32);
        dress::glass(&mut p, 0.0, 0.0, w.floor(), h, h * 0.36, l);
        self.tiles.clear();
        for (n, (win, app, title)) in tiles.iter().enumerate() {
            let tx = gap + n as f32 * (t + gap); let ty = (h - t) / 2.0 - 2.0; let (kind, name) = self.apps.get(*app).map(|a| (a.kind.as_str(), a.name.as_str())).unwrap_or(("", title));
            let (id, icon) = self.apps.get(*app).map(|a| (a.id.as_str(), a.icon.as_str())).unwrap_or(("", "")); if !self.icons.put(&mut p, id, icon, tx, ty, t) { sign(&mut p, &self.letters, l, kind, name, tx, ty, t) }
            if let Some(w) = win { let on = self.active == Some(*w); let wide = if on { t * 0.3 } else { 4.0 }; fill(&mut p, &round(tx + (t - wide) / 2.0, ty + t + 2.5, wide, 3.0, 1.5), if on { l.accent() } else { l.faint() }) }
            self.tiles.push((tx, *win, *app));
        }
        self.c.configure_window(self.dock, &ConfigureWindowAux::new().x(x as i32).y(y as i32).width(w as u32).height(h as u32).stack_mode(StackMode::BELOW))?; self.put(self.dock, &p, 0, 0)
    }
    fn launcher(&mut self, on: bool) -> Done {
        self.open = on; if !on { self.c.unmap_window(self.board)?; return Ok(()) }
        self.apps = apps(); let (l, t) = (self.look, self.look.tile() * 1.2); let (cw, ch) = (t * 2.0, t * 1.95); let pad = 20.0;
        let cols = (((self.w as f32 - 40.0 - pad * 2.0) / cw) as usize).clamp(1, 5).min(self.apps.len().max(1)); let rows = self.apps.len().div_ceil(cols).min((((self.h as f32) - 160.0) / ch) as usize).max(1);
        let (w, h) = (cols as f32 * cw + pad * 2.0, rows as f32 * ch + pad * 2.0 - 8.0); let (x, y) = (10.0, l.bar() as f32 + 6.0);
        let mut p = self.behind(x as i32, y as i32, w as u32, h as u32); dress::glass(&mut p, 0.0, 0.0, w.floor(), h.floor(), 24.0, l); self.icons.forget();
        self.cells.clear();
        for (i, a) in self.apps.iter().enumerate().take(cols * rows) { let (cx, cy) = (pad + (i % cols) as f32 * cw, pad + (i / cols) as f32 * ch); if !self.icons.put(&mut p, &a.id, &a.icon, cx + (cw - t) / 2.0, cy, t) { sign(&mut p, &self.letters, l, &a.kind, &a.name, cx + (cw - t) / 2.0, cy, t) } let wide = self.letters.wide(&a.name, 12.0).min(cw - 10.0); self.letters.put(&mut p, &a.name, cx + (cw - wide) / 2.0, cy + t + 14.0, 12.0, cw - 10.0, l.ink()); self.cells.push((cx, cy, i)) }
        self.c.configure_window(self.board, &ConfigureWindowAux::new().x(x as i32).y(y as i32).width(w as u32).height(h as u32).stack_mode(StackMode::ABOVE))?; self.c.map_window(self.board)?; self.put(self.board, &p, 0, 0)
    }

    fn words(&self, w: Window, p: Atom) -> Vec<u32> { self.c.get_property(false, w, p, AtomEnum::ANY, 0, 64).ok().and_then(|r| r.reply().ok()).and_then(|r| r.value32().map(|v| v.collect())).unwrap_or_default() }
    fn string(&self, w: Window, p: Atom) -> String { self.c.get_property(false, w, p, AtomEnum::ANY, 0, 256).ok().and_then(|r| r.reply().ok()).map(|r| String::from_utf8_lossy(&r.value).trim_end_matches('\0').to_string()).unwrap_or_default() }
    fn title(&self, w: Window) -> String { let t = self.string(w, self.a._NET_WM_NAME); if t.is_empty() { self.string(w, AtomEnum::WM_NAME.into()) } else { t } }
    /// What a window has above it. Without a desktop that is drawn elsewhere.
    fn top(&self, bare: bool) -> i32 { if bare || self.seam.is_some() { 0 } else { self.look.head() as i32 } }
    fn head(&self, c: &Client) -> i32 { self.top(c.bare || c.full) }

    fn take(&mut self, w: Window) -> Done {
        if self.clients.contains_key(&w) { return Ok(()) }
        let Ok(g) = self.c.get_geometry(w)?.reply() else { return Ok(()) };
        let r = self.room(); let kind = self.words(w, self.a._NET_WM_WINDOW_TYPE); let over = self.words(w, AtomEnum::WM_TRANSIENT_FOR.into()).first().copied().filter(|o| self.clients.contains_key(o));
        let fixed = over.is_some() || kind.contains(&self.a._NET_WM_WINDOW_TYPE_DIALOG) || kind.contains(&self.a._NET_WM_WINDOW_TYPE_SPLASH);
        let motif = self.words(w, self.a._MOTIF_WM_HINTS); let bare = kind.contains(&self.a._NET_WM_WINDOW_TYPE_SPLASH) || (motif.len() > 2 && motif[0] & 2 != 0 && motif[2] == 0);
        let head = self.top(bare);
        // Without a desktop a question may be larger than the screen: whoever shows it makes it smaller, or gives the screen more room.
        let least = if self.seam.is_some() { self.least(w) } else { (0, 0) };
        let (cw, ch) = ((g.width as i32).min(r.w - 2).max(least.0), (g.height as i32).min(r.h - head - 2).max(least.1)); let step = (self.clients.len() as i32 % 6) * 26;
        let rim = if bare || self.seam.is_some() { 0 } else { 1 }; let (cw, ch) = (cw + rim * 2, ch + rim);
        let at = match over.map(|o| self.clients[&o].at) { Some(p) => Area { x: (p.x + (p.w - cw) / 2).clamp(r.x, (r.x + r.w - cw).max(r.x)), y: (p.y + (p.h - ch) / 2).clamp(r.y, (r.y + r.h - ch - head).max(r.y)), w: cw, h: ch }, None => Area { x: (r.x + (r.w - cw) / 2 + step - 40).clamp(r.x, (r.x + r.w - cw).max(r.x)), y: (r.y + (r.h - ch - head) / 2 + step - 40).clamp(r.y, (r.y + r.h - ch - head).max(r.y)), w: cw, h: ch } };
        let class = String::from_utf8_lossy(&self.c.get_property(false, w, AtomEnum::WM_CLASS, AtomEnum::ANY, 0, 64)?.reply().map(|r| r.value).unwrap_or_default()).trim_end_matches('\0').rsplit('\0').next().unwrap_or("").rsplit('.').next().unwrap_or("").to_string();
        let frame = self.c.generate_id()?; let mask = EventMask::SUBSTRUCTURE_REDIRECT | EventMask::SUBSTRUCTURE_NOTIFY | EventMask::BUTTON_PRESS | EventMask::BUTTON_RELEASE | EventMask::BUTTON_MOTION | EventMask::EXPOSURE;
        self.c.create_window(0, frame, self.root, at.x as i16, at.y as i16, at.w as u16, (at.h + head) as u16, 0, WindowClass::INPUT_OUTPUT, 0, &CreateWindowAux::new().event_mask(mask).cursor(self.arrow).bit_gravity(Gravity::NORTH_WEST))?;
        self.c.change_window_attributes(w, &ChangeWindowAttributesAux::new().event_mask(EventMask::PROPERTY_CHANGE | EventMask::STRUCTURE_NOTIFY))?;
        self.c.grab_button(true, w, EventMask::BUTTON_PRESS, GrabMode::SYNC, GrabMode::ASYNC, x11rb::NONE, x11rb::NONE, ButtonIndex::ANY, ModMask::ANY)?;
        // Above the program's own corner and without a picture of its own.
        let grip = self.c.generate_id()?; self.c.create_window(0, grip, frame, 0, 0, 20, 20, 0, WindowClass::INPUT_ONLY, 0, &CreateWindowAux::new().event_mask(EventMask::BUTTON_PRESS | EventMask::BUTTON_RELEASE | EventMask::BUTTON_MOTION).cursor(self.corner))?;
        self.c.change_save_set(SetMode::INSERT, w)?; self.c.configure_window(w, &ConfigureWindowAux::new().border_width(0))?;
        let was = self.c.get_window_attributes(w)?.reply().map(|a| a.map_state != MapState::UNMAPPED).unwrap_or(false); self.c.reparent_window(w, frame, 0, head as i16)?;
        self.clients.insert(w, Client { frame, grip, at, back: None, title: self.title(w), class, large: false, full: false, hidden: false, bare, fixed, skip: if was { 1 } else { 0 }, was: None }); self.c.change_property32(PropMode::REPLACE, frame, self.a._DOT_CLIENT, AtomEnum::WINDOW, &[w])?; self.order.push(w);
        // On a small screen a window that is not a question gets all the room.
        let want = self.words(w, self.a._NET_WM_STATE); if want.contains(&self.a._NET_WM_STATE_FULLSCREEN) { self.full(w, true)? } else if !fixed && self.seam.is_none() && (self.look.touch || self.w < 700 || want.contains(&self.a._NET_WM_STATE_MAXIMIZED_VERT)) { self.large(w, true)? } else { self.fit(w)? }
        self.c.map_window(w)?; self.c.map_window(frame)?; self.c.change_property32(PropMode::REPLACE, w, self.a.WM_STATE, self.a.WM_STATE, &[1, 0])?;
        self.list()?; self.show(w)
    }
    /// The smallest size a program can still show everything in.
    fn least(&self, w: Window) -> (i32, i32) { let n = self.words(w, AtomEnum::WM_NORMAL_HINTS.into()); if n.len() > 6 && n[0] & 16 != 0 { (n[5].min(4000) as i32, n[6].min(4000) as i32) } else { (0, 0) } }
    fn list(&mut self) -> Done { let all: Vec<u32> = self.clients.keys().copied().collect(); self.c.change_property32(PropMode::REPLACE, self.root, self.a._NET_CLIENT_LIST, AtomEnum::WINDOW, &all)?; Ok(()) }
    /// Puts a window where it belongs and draws its head.
    fn fit(&mut self, w: Window) -> Done {
        let Some(c) = self.clients.get(&w) else { return Ok(()) }; let head = self.head(c); let at = c.at;
        self.c.configure_window(c.frame, &ConfigureWindowAux::new().x(at.x).y(at.y).width(at.w as u32).height((at.h + head) as u32))?;
        // One fine line all around, or two windows of the same colour would run into each other.
        let e = c.rim(self.seam.is_some()); if e > 0 { let l = self.look.line().to_color_u8(); self.c.change_window_attributes(c.frame, &ChangeWindowAttributesAux::new().background_pixel((l.red() as u32) << 16 | (l.green() as u32) << 8 | l.blue() as u32))?; }
        self.c.configure_window(w, &ConfigureWindowAux::new().x(e).y(head).width((at.w - e * 2).max(1) as u32).height((at.h - e).max(1) as u32))?;
        if c.large || c.full || c.fixed || c.bare || self.seam.is_some() { self.c.unmap_window(c.grip)?; } else { let g = if self.look.touch { 34 } else { 18 }; self.c.configure_window(c.grip, &ConfigureWindowAux::new().x(at.w - g).y(at.h + head - g).width(g as u32).height(g as u32).stack_mode(StackMode::ABOVE))?; self.c.map_window(c.grip)?; }
        self.c.send_event(false, w, EventMask::STRUCTURE_NOTIFY, ConfigureNotifyEvent { response_type: CONFIGURE_NOTIFY_EVENT, sequence: 0, event: w, window: w, above_sibling: 0, x: (at.x + e) as i16, y: (at.y + head) as i16, width: (at.w - e * 2).max(1) as u16, height: (at.h - e).max(1) as u16, border_width: 0, override_redirect: false })?;
        let mut state = vec![]; if c.large { state.extend([self.a._NET_WM_STATE_MAXIMIZED_VERT, self.a._NET_WM_STATE_MAXIMIZED_HORZ]) } if c.full { state.push(self.a._NET_WM_STATE_FULLSCREEN) } if c.hidden { state.push(self.a._NET_WM_STATE_HIDDEN) }
        self.c.change_property32(PropMode::REPLACE, w, self.a._NET_WM_STATE, AtomEnum::ATOM, &state)?; self.c.change_property32(PropMode::REPLACE, w, self.a._NET_FRAME_EXTENTS, AtomEnum::CARDINAL, &[e as u32, e as u32, head as u32, e as u32])?;
        // The corners are cut from the window itself.
        let r = if c.large || c.full || self.seam.is_some() { 0 } else { 11 }; let (fw, fh) = (at.w, at.h + head); let mut rows: Vec<Rectangle> = (0..r).map(|i| { let d = (r - i) as f32 - 0.5; let cut = (r as f32 - ((r * r) as f32 - d * d).sqrt()).round() as i32; (i, cut) }).flat_map(|(i, cut)| [i, fh - 1 - i].map(|y| Rectangle { x: cut as i16, y: y as i16, width: (fw - cut * 2).max(1) as u16, height: 1 })).collect();
        rows.push(Rectangle { x: 0, y: r as i16, width: fw as u16, height: (fh - r * 2).max(1) as u16 }); self.c.shape_rectangles(shape::SO::SET, shape::SK::BOUNDING, ClipOrdering::UNSORTED, c.frame, 0, 0, &rows)?;
        // What the program shows is rounded with it, so that the line goes on around the lower corners.
        if e > 0 {
            let (r, iw, ih) = (r - e, (at.w - e * 2).max(1), (at.h - e).max(1)); let mut rows: Vec<Rectangle> = (0..r).map(|i| { let d = (r - i) as f32 - 0.5; let cut = (r as f32 - ((r * r) as f32 - d * d).sqrt()).round() as i32; Rectangle { x: cut as i16, y: (ih - 1 - i) as i16, width: (iw - cut * 2).max(1) as u16, height: 1 } }).collect();
            rows.push(Rectangle { x: 0, y: 0, width: iw as u16, height: (ih - r).max(1) as u16 }); self.c.shape_rectangles(shape::SO::SET, shape::SK::BOUNDING, ClipOrdering::UNSORTED, w, 0, 0, &rows)?; self.c.change_property32(PropMode::REPLACE, w, self.a._DOT_CLIENT, AtomEnum::CARDINAL, &[1])?;
        } else if !self.words(w, self.a._DOT_CLIENT).is_empty() { self.c.shape_mask(shape::SO::SET, shape::SK::BOUNDING, w, 0, 0, x11rb::NONE)?; self.c.delete_property(w, self.a._DOT_CLIENT)?; }
        self.draw_head(w)
    }
    fn draw_head(&self, w: Window) -> Done {
        let Some(c) = self.clients.get(&w) else { return Ok(()) }; let head = self.head(c); if head == 0 { return Ok(()) }
        let l = self.look; let on = self.active == Some(w); let mut p = Pixmap::new(c.at.w.max(1) as u32, head as u32).unwrap(); p.fill(l.face()); if !c.large && !c.full { line(&mut p, &round(0.5, 0.5, c.at.w as f32 - 1.0, head as f32 + 40.0, 11.0), l.line(), 1.0) }
        let (ink, mid, size) = (if on { l.ink() } else { l.faint() }, head as f32 / 2.0, if l.touch { 15.0 } else { 12.5 }); self.letters.put(&mut p, &c.title, 14.0, mid, size, c.at.w as f32 - head as f32 * 3.0 - 20.0, ink);
        let s = if l.touch { 6.0 } else { 4.5 }; let x = |n: f32| c.at.w as f32 - head as f32 * (n + 0.5) - 2.0; let dim = if on { l.ink() } else { l.faint() };
        line(&mut p, &path(|b| { b.move_to(x(0.0) - s, mid - s); b.line_to(x(0.0) + s, mid + s); b.move_to(x(0.0) + s, mid - s); b.line_to(x(0.0) - s, mid + s) }), dim, 1.5);
        if !c.fixed { line(&mut p, &round(x(1.0) - s, mid - s, s * 2.0, s * 2.0, 2.5), dim, 1.5); line(&mut p, &path(|b| { b.move_to(x(2.0) - s, mid); b.line_to(x(2.0) + s, mid) }), dim, 1.5) }
        self.put(c.frame, &p, 0, 0)
    }
    fn show(&mut self, w: Window) -> Done {
        if !self.clients.contains_key(&w) { return Ok(()) }
        let before = self.active.replace(w); self.order.retain(|o| *o != w); self.order.push(w); let c = self.clients.get_mut(&w).unwrap(); let (frame, was) = (c.frame, c.hidden); c.hidden = false;
        if was { self.c.map_window(frame)?; self.fit(w)? }
        self.c.configure_window(frame, &ConfigureWindowAux::new().stack_mode(StackMode::ABOVE))?;
        self.c.set_input_focus(InputFocus::POINTER_ROOT, w, x11rb::CURRENT_TIME)?; let known = self.words(w, self.a.WM_PROTOCOLS);
        if known.contains(&self.a.WM_TAKE_FOCUS) { self.c.send_event(false, w, EventMask::NO_EVENT, ClientMessageEvent::new(32, w, self.a.WM_PROTOCOLS, [self.a.WM_TAKE_FOCUS, 0, 0, 0, 0]))?; }
        self.c.change_property32(PropMode::REPLACE, self.root, self.a._NET_ACTIVE_WINDOW, AtomEnum::WINDOW, &[w])?;
        if let Some(b) = before.filter(|b| *b != w) { self.draw_head(b)? } self.draw_head(w)?; self.draw_bar()?; self.draw_dock()
    }
    fn next(&mut self) -> Done { match self.order.iter().rev().copied().find(|w| self.clients.get(w).is_some_and(|c| !c.hidden)) { Some(w) => self.show(w), None => { self.active = None; self.c.set_input_focus(InputFocus::POINTER_ROOT, self.root, x11rb::CURRENT_TIME)?; self.c.change_property32(PropMode::REPLACE, self.root, self.a._NET_ACTIVE_WINDOW, AtomEnum::WINDOW, &[0])?; self.draw_bar()?; self.draw_dock() } } }
    fn hide(&mut self, w: Window) -> Done { let Some(c) = self.clients.get_mut(&w) else { return Ok(()) }; c.hidden = true; let f = c.frame; self.c.unmap_window(f)?; self.fit(w)?; self.next() }
    fn large(&mut self, w: Window, on: bool) -> Done { let r = self.room(); if self.seam.is_some() { if let Some(c) = self.clients.get_mut(&w) { c.large = on } return self.fit(w) } let head = self.look.head() as i32; let Some(c) = self.clients.get_mut(&w) else { return Ok(()) }; if c.large == on || c.full { return Ok(()) } c.large = on; let head = if c.bare { 0 } else { head }; if on { c.back = Some(c.at); c.at = Area { x: r.x, y: r.y, w: r.w, h: r.h - head } } else if let Some(b) = c.back.take() { c.at = b } self.fit(w) }
    fn full(&mut self, w: Window, on: bool) -> Done { if self.seam.is_some() { if let Some(c) = self.clients.get_mut(&w) { c.full = on } return self.fit(w) } let all = Area { x: 0, y: 0, w: self.w as i32, h: self.h as i32 }; let Some(c) = self.clients.get_mut(&w) else { return Ok(()) }; if c.full == on { return Ok(()) } c.full = on; if on { if c.back.is_none() { c.back = Some(c.at) } c.at = all } else { c.large = false; if let Some(b) = c.back.take() { c.at = b } } self.fit(w) }
    fn close(&mut self, w: Window) -> Done { if self.words(w, self.a.WM_PROTOCOLS).contains(&self.a.WM_DELETE_WINDOW) { self.c.send_event(false, w, EventMask::NO_EVENT, ClientMessageEvent::new(32, w, self.a.WM_PROTOCOLS, [self.a.WM_DELETE_WINDOW, 0, 0, 0, 0]))?; } else { self.c.kill_client(w)?; } Ok(()) }
    fn drop(&mut self, w: Window, gone: bool) -> Done {
        let Some(c) = self.clients.remove(&w) else { return Ok(()) }; self.order.retain(|o| *o != w); if !gone { let _ = self.c.reparent_window(w, self.root, c.at.x as i16, c.at.y as i16)?.check(); let _ = self.c.change_property32(PropMode::REPLACE, w, self.a.WM_STATE, self.a.WM_STATE, &[0, 0])?.check(); }
        self.c.destroy_window(c.frame)?; self.list()?; if self.active == Some(w) { self.next() } else { self.draw_dock() }
    }
    /// Takes the desktop away from around the windows, or brings it back. No program is asked, and each window returns to where it was.
    fn seamless(&mut self, who: Option<Window>) -> Done {
        if let Some(w) = who { let c = &self.c; if c.change_window_attributes(w, &ChangeWindowAttributesAux::new().event_mask(EventMask::STRUCTURE_NOTIFY))?.check().is_err() { return Ok(()) } }
        let fresh = self.seam.is_none(); if self.open { self.launcher(false)? } self.pull = None; self.seam = who;
        if who.is_some() {
            if fresh { let head = self.look.head() as i32; for c in self.clients.values_mut() { c.was = Some((c.at, c.back, c.large, c.full)); if !c.bare && !c.full { c.at.y += head } } }
            for b in [self.bar, self.dock] { self.c.unmap_window(b)?; }
            for w in self.clients.keys().copied().collect::<Vec<_>>() { self.fit(w)? }
        } else {
            self.paper = draw::wallpaper(self.w, self.h, self.look); let r = self.room(); let small = self.look.touch || self.w < 700; self.letters_of(96, 1)?;
            for w in self.clients.keys().copied().collect::<Vec<_>>() {
                let c = self.clients.get_mut(&w).unwrap(); let top = if c.bare { 0 } else { self.look.head() as i32 };
                match c.was.take() { Some((at, back, large, full)) => { c.at = at; c.back = back; c.large = large; c.full = full } None => { c.back = None; c.full = false; c.large = false } }
                if c.full { c.at = Area { x: 0, y: 0, w: self.w as i32, h: self.h as i32 } } else if c.large || (small && !c.fixed) { if !c.large { c.back = Some(c.at); c.large = true } c.at = Area { x: r.x, y: r.y, w: r.w, h: r.h - top } }
                else { c.at.w = c.at.w.min(r.w); c.at.h = c.at.h.min(r.h - top); c.at.x = c.at.x.clamp(r.x, r.x + r.w - c.at.w); c.at.y = c.at.y.clamp(r.y, r.y + r.h - c.at.h - top) }
                self.fit(w)?;
            }
            self.set_out()?; for b in [self.bar, self.dock] { self.c.map_window(b)?; }
        }
        self.c.change_property32(PropMode::REPLACE, self.root, self.a._DOT_SEAM, AtomEnum::WINDOW, &[who.unwrap_or(0)])?; Ok(())
    }
    /// How large everything is: `dpi` for letters, and a whole number that all else is multiplied with. Programs that are open hear
    /// of it by XSETTINGS, the others find it when they begin.
    fn letters_of(&mut self, dpi: u32, scale: u32) -> Done {
        let (dpi, scale) = (dpi.clamp(60, 300), scale.clamp(1, 3)); if (dpi, scale) == self.dpi { return Ok(()) } let first = self.dpi.0 == 0; self.dpi = (dpi, scale); self.serial += 1;
        let mut d = vec![0u8; 4]; d.extend(self.serial.to_le_bytes()); d.extend(3u32.to_le_bytes());
        for (name, v) in [("Gdk/UnscaledDPI", dpi * 1024), ("Gdk/WindowScalingFactor", scale), ("Xft/DPI", dpi * scale * 1024)] { d.extend([0, 0, name.len() as u8, 0]); d.extend(name.as_bytes()); while d.len() % 4 != 0 { d.push(0) } d.extend(self.serial.to_le_bytes()); d.extend(v.to_le_bytes()) }
        // Programs that are open miss a change of the settings they have read, but not that somebody else has them now.
        let own = self.c.generate_id()?; self.c.create_window(0, own, self.root, -10, -10, 1, 1, 0, WindowClass::INPUT_ONLY, 0, &CreateWindowAux::new().override_redirect(1))?;
        self.c.change_property8(PropMode::REPLACE, own, self.a._XSETTINGS_SETTINGS, self.a._XSETTINGS_SETTINGS, &d)?;
        self.c.set_selection_owner(own, self.a._XSETTINGS_S0, x11rb::CURRENT_TIME)?; self.c.send_event(false, self.root, EventMask::STRUCTURE_NOTIFY, ClientMessageEvent::new(32, self.root, self.a.MANAGER, [x11rb::CURRENT_TIME, self.a._XSETTINGS_S0, own, 0, 0]))?;
        if self.told != 0 { self.c.destroy_window(self.told)?; } self.told = own;
        if !first { run(&format!("printf 'Xft.dpi: {}\\n' | xrdb -nocpp -merge", dpi * scale)) } Ok(())
    }
    fn owner(&self, frame: Window) -> Option<Window> { self.clients.iter().find(|(_, c)| c.frame == frame).map(|(w, _)| *w) }

    fn press(&mut self, e: ButtonPressEvent) -> Done {
        if self.clients.contains_key(&e.event) { if self.active != Some(e.event) { self.show(e.event)? } if self.open { self.launcher(false)? } self.c.allow_events(Allow::REPLAY_POINTER, e.time)?; return Ok(()) }
        if e.event == self.bar { let on = e.event_x < 40 || e.event_x < (self.w / 2) as i16; return self.launcher(on && !self.open) }
        if e.event == self.board { let t = self.look.tile() * 1.2; if let Some((_, _, i)) = self.cells.iter().find(|(x, y, _)| { let (px, py) = (e.event_x as f32 - x, e.event_y as f32 - y); px >= 0.0 && py >= 0.0 && px < t * 2.0 && py < t * 1.9 }).copied() { run(&self.apps[i].command.clone()); return self.launcher(false) } return Ok(()) }
        if self.open { self.launcher(false)? }
        if e.event == self.dock { let t = self.look.tile() * 1.2; let hit = self.tiles.iter().rev().find(|(x, _, _)| e.event_x as f32 >= x - 4.0 && (e.event_x as f32) < x + t).cloned(); if let Some((_, win, app)) = hit { match win { Some(w) if self.active == Some(w) && !self.clients[&w].hidden => return self.hide(w), Some(w) => return self.show(w), None => if let Some(a) = self.apps.get(app) { run(&a.command) } } } return Ok(()) }
        if let Some(w) = self.clients.iter().find(|(_, c)| c.grip == e.event).map(|(w, _)| *w) { if self.active != Some(w) { self.show(w)? } let (c, head) = (&self.clients[&w], self.look.head() as i32); self.pull = Some((w, Pull::Size(c.at.x + c.at.w - e.root_x as i32, c.at.y + head + c.at.h - e.root_y as i32))); return Ok(()) }
        let Some(w) = self.owner(e.event) else { return Ok(()) }; let twice = self.last.0 == w && e.time.wrapping_sub(self.last.1) < 350; self.last = (w, e.time);
        if self.active != Some(w) { self.show(w)? }
        let (c, head) = (&self.clients[&w], self.look.head() as i32); let from_right = c.at.w - 2 - e.event_x as i32;
        match from_right.div_euclid(head) { 0 => return self.close(w), 1 if !c.fixed => { let on = !c.large; return self.large(w, on) } 2 if !c.fixed => return self.hide(w), _ => {} }
        if twice && !c.fixed { let on = !c.large; self.last = (0, 0); return self.large(w, on) }
        if !c.large { self.pull = Some((w, Pull::Move(e.root_x as i32 - c.at.x, e.root_y as i32 - c.at.y))) } Ok(())
    }
    fn motion(&mut self, e: MotionNotifyEvent) -> Done {
        let Some((w, pull)) = self.pull else { return Ok(()) }; let (r, head) = (self.room(), self.look.head() as i32); let Some(c) = self.clients.get_mut(&w) else { self.pull = None; return Ok(()) };
        match pull {
            Pull::Move(dx, dy) => { c.at.x = (e.root_x as i32 - dx).clamp(60 - c.at.w, r.w - 60); c.at.y = (e.root_y as i32 - dy).clamp(r.y, r.y + r.h - head); let (f, a) = (c.frame, c.at); self.c.configure_window(f, &ConfigureWindowAux::new().x(a.x).y(a.y))?; }
            Pull::Size(dx, dy) => { let to = (((e.root_x as i32) - c.at.x + dx).clamp(160, r.w), ((e.root_y as i32) - c.at.y - head + dy).clamp(80, r.h - head)); if to != (c.at.w, c.at.h) { c.at.w = to.0; c.at.h = to.1; self.fit(w)? } }
        }
        Ok(())
    }
    fn screen(&mut self, w: u16, h: u16) -> Done {
        if (w, h) == (self.w, self.h) && look() == self.look { return Ok(()) }
        // Whoever shows the windows by themselves also says where they belong.
        if self.seam.is_some() { self.w = w; self.h = h; self.look = look(); return Ok(()) }
        let old = self.room(); self.w = w; self.h = h; self.look = look(); self.paper = draw::wallpaper(w, h, self.look); self.set_out()?; if self.open { self.launcher(false)? }
        let r = self.room(); let head = self.look.head() as i32; let small = self.look.touch || w < 700;
        for id in self.clients.keys().copied().collect::<Vec<_>>() {
            let c = self.clients.get_mut(&id).unwrap(); let top = if c.bare { 0 } else { head };
            if c.full { c.at = Area { x: 0, y: 0, w: w as i32, h: h as i32 } } else if c.large || (small && !c.fixed) { if !c.large { c.back = Some(c.at); c.large = true } c.at = Area { x: r.x, y: r.y, w: r.w, h: r.h - top } }
            else { c.at.w = c.at.w.min(r.w); c.at.h = c.at.h.min(r.h - top); let share = |v: i32, room: i32, size: i32| if room > size { v as f32 / (room - size) as f32 } else { 0.0 }; let (fx, fy) = (share(c.at.x, old.w, c.at.w).clamp(0.0, 1.0), share(c.at.y - old.y, old.h, c.at.h + top).clamp(0.0, 1.0)); c.at.x = (fx * (r.w - c.at.w) as f32) as i32; c.at.y = r.y + (fy * (r.h - c.at.h - top) as f32) as i32 }
            self.fit(id)?;
        }
        Ok(())
    }
    fn hear(&mut self, e: Event) -> Done {
        match e {
            Event::MapRequest(e) => if self.clients.contains_key(&e.window) { self.show(e.window)? } else { self.take(e.window)? },
            Event::UnmapNotify(e) => if let Some(c) = self.clients.get_mut(&e.window) { if e.event == e.window || e.event == c.frame { if e.event != e.window { return Ok(()) } if c.skip > 0 { c.skip -= 1 } else { self.drop(e.window, false)? } } },
            Event::DestroyNotify(e) => if self.seam == Some(e.window) { self.seamless(None)? } else { self.drop(e.window, true)? },
            Event::ConfigureRequest(e) => {
                let r = self.room(); let head = self.look.head() as i32;
                if self.seam.is_some() && self.clients.contains_key(&e.window) {
                    let c = self.clients.get_mut(&e.window).unwrap(); let m = e.value_mask; if m.contains(ConfigWindow::WIDTH) { c.at.w = e.width.max(1) as i32 } if m.contains(ConfigWindow::HEIGHT) { c.at.h = e.height.max(1) as i32 } if m.contains(ConfigWindow::X) { c.at.x = e.x as i32 } if m.contains(ConfigWindow::Y) { c.at.y = e.y as i32 } self.fit(e.window)?
                } else if let Some(c) = self.clients.get_mut(&e.window) { if !c.large && !c.full { let top = if c.bare { 0 } else { head }; let rim = c.rim(false); // It speaks of itself, we of it with the line around it.
                    if e.value_mask.contains(ConfigWindow::WIDTH) { c.at.w = (e.width as i32 + rim * 2).clamp(1, r.w) } if e.value_mask.contains(ConfigWindow::HEIGHT) { c.at.h = (e.height as i32 + rim).clamp(1, r.h - top) } if e.value_mask.contains(ConfigWindow::X) { c.at.x = e.x as i32 } if e.value_mask.contains(ConfigWindow::Y) { c.at.y = (e.y as i32).max(r.y) } c.at.x = c.at.x.min(r.w - c.at.w).max(r.x); c.at.y = c.at.y.min(r.y + r.h - c.at.h - top).max(r.y) } self.fit(e.window)? }
                else { self.c.configure_window(e.window, &ConfigureWindowAux::from_configure_request(&e))?; }
            }
            Event::ButtonPress(e) => self.press(e)?,
            Event::MotionNotify(mut e) => { while let Some(n) = self.c.poll_for_event()? { if let Event::MotionNotify(n) = n { e = n } else { self.motion(e)?; return self.hear(n) } } self.motion(e)? }
            Event::ButtonRelease(_) => if let Some((w, _)) = self.pull.take() { self.fit(w)? },
            Event::Expose(e) if e.count == 0 => { if e.window == self.bar { self.draw_bar()? } else if e.window == self.dock { self.draw_dock()? } else if let Some(w) = self.owner(e.window) { self.draw_head(w)? } }
            Event::PropertyNotify(e) if e.atom == self.a._NET_WM_NAME || e.atom == u32::from(AtomEnum::WM_NAME) => { let t = self.title(e.window); let mut same = true; if let Some(c) = self.clients.get_mut(&e.window) { same = c.title == t; c.title = t } if !same { self.draw_head(e.window)?; if self.active == Some(e.window) { self.draw_bar()? } } }
            Event::KeyPress(e) => { if e.detail == self.f4 { if let Some(w) = self.active { self.close(w)? } } else if e.detail == self.tab { if let Some(w) = self.order.first().copied() { self.show(w)? } } }
            Event::RandrScreenChangeNotify(e) => { self.screen(e.width, e.height)? }
            Event::ClientMessage(e) => {
                let (w, d) = (e.window, e.data.as_data32()); if e.type_ == self.a._DOT_SEAM { self.letters_of(d[2], d[3])?; return if d[0] == 1 && self.seam != Some(d[1]) { self.seamless(Some(d[1])) } else { Ok(()) } } if !self.clients.contains_key(&w) { return Ok(()) }
                if e.type_ == self.a._NET_ACTIVE_WINDOW { self.show(w)? } else if e.type_ == self.a._NET_CLOSE_WINDOW { self.close(w)? } else if e.type_ == self.a.WM_CHANGE_STATE && d[0] == 3 { self.hide(w)? }
                else if e.type_ == self.a._NET_WM_STATE { let c = &self.clients[&w]; let on = |now: bool| match d[0] { 0 => false, 1 => true, _ => !now }; if d[1] == self.a._NET_WM_STATE_FULLSCREEN { let v = on(c.full); self.full(w, v)? } else if d[1..3].contains(&self.a._NET_WM_STATE_MAXIMIZED_VERT) { let v = on(c.large); self.large(w, v)? } else if d[1] == self.a._NET_WM_STATE_HIDDEN && on(c.hidden) { self.hide(w)? } }
            }
            _ => {}
        }
        Ok(())
    }
    fn live(&mut self) -> Done {
        loop {
            // A window can go away while it is being looked at. That is no reason to stop.
            while let Some(e) = self.c.poll_for_event()? { if let Err(e) = self.hear(e) { eprintln!("{e}") } }
            if AGAIN.swap(false, Ordering::Relaxed) { let (w, h) = (self.w, self.h); self.screen(w, h)? }
            let now = time(); if now != self.clock { self.clock = now; self.draw_bar()? } if self.seam.is_none() && self.icons.news() { self.draw_dock()? }
            self.c.flush()?;
            // While it waited for an answer, events may have come in with it. The line is silent about those.
            if let Some(e) = self.c.poll_for_event()? { if let Err(e) = self.hear(e) { eprintln!("{e}") } continue }
            // Asleep until something happens, or the minute is over. The dock looks for new pictures from the app every few seconds.
            let mut t = 0; let left = unsafe { libc::time(&mut t); (60 - t % 60).min(if self.seam.is_none() { 4 } else { 60 }) }; let mut p = libc::pollfd { fd: self.c.stream().as_raw_fd(), events: libc::POLLIN, revents: 0 };
            if unsafe { libc::poll(&mut p, 1, left as i32 * 1000 + 50) } > 0 && p.revents & libc::POLLHUP != 0 { return Ok(()) }
        }
    }
}
fn main() {
    let words: Vec<String> = std::env::args().skip(1).collect(); let number = |i: usize, usual: u32| words.get(i).and_then(|w| w.parse().ok()).unwrap_or(usual);
    match words.first().map(String::as_str) {
        Some("parts") => { if let Err(e) = parts::run() { eprintln!("dot-shell: {e}"); std::process::exit(1) } return }
        Some("windows") => { if let Err(e) = stream::Stream::begin(number(1, 96), number(2, 1)).and_then(|mut s| s.live()) { eprintln!("dot-shell: {e}"); std::process::exit(1) } return }
        Some("version") => return println!("{}", concat!("dot-shell-", env!("CARGO_PKG_VERSION"))),
        Some("programs") => return programs::list(words.get(1).map_or("en", |w| w.as_str()), number(2, 128)),
        Some("folders") => return dress::folders(words.get(1).map_or(".", |w| w.as_str())),
        Some("known") => return dress::known(),
        Some(what @ ("folder" | "look" | "style" | "thumb")) => { if let Err(e) = if what == "folder" { dress::folder(&words[1..]) } else { dress::device(what, &words[1..]) } { eprintln!("{e}"); std::process::exit(1) } return }
        _ => {}
    }
    unsafe { libc::signal(libc::SIGHUP, again as *const () as usize); } if let Err(e) = Shell::begin().and_then(|mut s| s.live()) { eprintln!("dot-shell: {e}"); std::process::exit(1) } }
