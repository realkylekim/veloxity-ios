//! What is in the windows, as their programs describe it to somebody who cannot see: names, roles, places and what can be
//! done. It speaks AT-SPI over its own bus, and only while somebody asks.
use crate::{desk, fault, Answer};
use rustbus::connection::{ll_conn::DuplexConn, Timeout};
use rustbus::message_builder::{MarshalledMessage, MessageBuilder};
use rustbus::wire::unmarshal::traits::Variant;
use rustbus::{MessageType, RpcConn};
use serde_json::{json, Value};
use std::time::Duration;

const LONG: Timeout = Timeout::Duration(Duration::from_millis(2500));
type Place = (String, String);
struct Bus(RpcConn);
impl Bus {
    fn at(address: &str) -> Result<Self, String> {
        let path = address.split(',').find_map(|p| p.strip_prefix("unix:path=").or(p.strip_prefix("path="))).ok_or("The programs do not describe themselves here.")?;
        let to = nix::sys::socket::UnixAddr::new(path).map_err(fault)?;
        let mut c = DuplexConn::connect_to_bus(to, false).map_err(|e| format!("{e:?}"))?;
        c.send_hello(LONG).map_err(|e| format!("{e:?}"))?;
        Ok(Self(RpcConn::new(c)))
    }
    fn open() -> Result<Self, String> {
        let session = desk::surroundings().into_iter().find(|(k, _)| k == "DBUS_SESSION_BUS_ADDRESS").map(|(_, v)| v).ok_or("The desktop is not running.")?;
        let mut first = Self::at(&session)?;
        let call = MessageBuilder::new().call("GetAddress").on("/org/a11y/bus").with_interface("org.a11y.Bus").at("org.a11y.Bus").build();
        let got = first.ask(call)?; let address: String = got.body.parser().get().map_err(|e| format!("{e:?}"))?;
        Self::at(&address)
    }
    fn ask(&mut self, mut call: MarshalledMessage) -> Result<MarshalledMessage, String> {
        let id = self.0.send_message(&mut call).map_err(|e| format!("{e:?}"))?.write_all().map_err(|e| format!("{:?}", e.1))?;
        let got = self.0.wait_response(id, LONG).map_err(|_| "The program does not answer.".to_string())?;
        if matches!(got.typ, MessageType::Error) { return Err(got.dynheader.error_name.unwrap_or("It did not work.".into())) }
        Ok(got)
    }
    fn call(&mut self, at: &Place, face: &str, name: &str) -> Result<MarshalledMessage, String> { self.ask(MessageBuilder::new().call(name).on(at.1.as_str()).with_interface(format!("org.a11y.atspi.{face}")).at(at.0.as_str()).build()) }
    fn property(&mut self, at: &Place, face: &str, name: &str) -> Result<MarshalledMessage, String> {
        let mut m = MessageBuilder::new().call("Get").on(at.1.as_str()).with_interface("org.freedesktop.DBus.Properties").at(at.0.as_str()).build();
        m.body.push_param2(format!("org.a11y.atspi.{face}"), name).map_err(|e| format!("{e:?}"))?;
        self.ask(m)
    }
    fn word(&mut self, at: &Place, face: &str, name: &str) -> String { self.property(at, face, name).ok().and_then(|m| m.body.parser().get::<Variant>().ok().and_then(|v| v.get::<String>().ok())).unwrap_or_default() }
    fn count(&mut self, at: &Place) -> i32 { self.property(at, "Accessible", "ChildCount").ok().and_then(|m| m.body.parser().get::<Variant>().ok().and_then(|v| v.get::<i32>().ok())).unwrap_or(0) }
    fn child(&mut self, at: &Place, n: i32) -> Option<Place> {
        let mut m = MessageBuilder::new().call("GetChildAtIndex").on(at.1.as_str()).with_interface("org.a11y.atspi.Accessible").at(at.0.as_str()).build();
        m.body.push_param(n).ok()?;
        let got = self.ask(m).ok()?;
        let (name, path): (String, rustbus::wire::ObjectPath<String>) = got.body.parser().get().ok()?;
        (!path.as_ref().ends_with("/null")).then(|| (name, path.as_ref().to_string()))
    }
    fn role(&mut self, at: &Place) -> String { self.call(at, "Accessible", "GetRoleName").ok().and_then(|m| m.body.parser().get().ok()).unwrap_or_default() }
    fn states(&mut self, at: &Place) -> u64 { self.call(at, "Accessible", "GetState").ok().and_then(|m| m.body.parser().get::<Vec<u32>>().ok()).map(|v| v.iter().enumerate().fold(0u64, |a, (i, w)| a | (*w as u64) << (32 * i))).unwrap_or(0) }
    fn frame(&mut self, at: &Place) -> Option<[i32; 4]> {
        let mut m = MessageBuilder::new().call("GetExtents").on(at.1.as_str()).with_interface("org.a11y.atspi.Component").at(at.0.as_str()).build();
        m.body.push_param(0u32).ok()?;
        let (x, y, w, h): (i32, i32, i32, i32) = self.ask(m).ok()?.body.parser().get().ok()?;
        Some([x, y, w, h])
    }
    fn said(&mut self, at: &Place) -> Option<String> {
        let mut m = MessageBuilder::new().call("GetText").on(at.1.as_str()).with_interface("org.a11y.atspi.Text").at(at.0.as_str()).build();
        m.body.push_param2(0i32, -1i32).ok()?; self.ask(m).ok()?.body.parser().get().ok()
    }
}

const ACTIVE: u64 = 1 << 1; const CHECKED: u64 = 1 << 4; const EDITABLE: u64 = 1 << 7; const ENABLED: u64 = 1 << 8; const FOCUSED: u64 = 1 << 12; const SELECTED: u64 = 1 << 23; const SHOWING: u64 = 1 << 25;
fn key(at: &Place) -> String { format!("{}|{}", at.0, at.1) }
fn unkey(p: &Value) -> Result<Place, String> { let t = crate::text(p, "id")?; t.split_once('|').filter(|(a, b)| a.starts_with(':') && b.starts_with('/')).map(|(a, b)| (a.into(), b.into())).ok_or("That is not a part of a window. ui.tree gives their ids.".into()) }

const ROOT: &str = "/org/a11y/atspi/accessible/root";
const OUTSIDE: &str = "This part is outside your workspace or its window cannot be identified. Read your windows again.";

fn scope<'a>(name: &'a str, p: &Value) -> Result<(&'a str, Option<Vec<u32>>), String> {
    // Old agents reject these names. They would ignore an extra parameter on a familiar call.
    let scoped = name.strip_prefix("only.");
    if scoped.is_none() && p.get("only").is_none() { return Ok((name, None)) }
    let name = scoped.unwrap_or(name);
    if !matches!(name, "tree" | "press" | "write") { return Err("Only read, press and write work in a workspace.".into()) }
    let bad = "Give a nonempty list of window numbers in 'only'.";
    let ids: Option<Vec<u32>> = p["only"].as_array().ok_or(bad)?.iter()
        .map(|v| u32::try_from(v.as_u64()?).ok().filter(|id| *id > 0)).collect();
    Ok((name, Some(ids.filter(|v| !v.is_empty()).ok_or(bad)?)))
}

// Compare with every client, including the person's. Never guess from an app name or a title alone.
fn client(windows: &Value, pid: u32, frame: [i32; 4], title: &str) -> Option<u32> {
    if pid == 0 || title.is_empty() || frame[2] <= 0 || frame[3] <= 0 { return None }
    let mut matches = windows.as_array()?.iter().filter(|w| w["pid"] == pid && w["title"] == title &&
        w["x"] == frame[0] && w["y"] == frame[1] && w["width"] == frame[2] && w["height"] == frame[3]);
    let id = u32::try_from(matches.next()?["id"].as_u64()?).ok()?;
    (id != 0 && matches.next().is_none()).then_some(id)
}

impl Bus {
    fn parent(&mut self, at: &Place) -> Option<Place> {
        let reply = self.property(at, "Accessible", "Parent").ok()?;
        let (app, path): (String, rustbus::wire::ObjectPath<String>) = reply.body.parser().get::<Variant>().ok()?.get().ok()?;
        (app == at.0 && !path.as_ref().ends_with("/null")).then(|| (app, path.as_ref().to_string()))
    }
    fn window(&mut self, top: &Place, clients: &mut Option<Value>) -> Option<u32> {
        if !matches!(self.role(top).as_str(), "frame" | "dialog" | "window" | "alert") { return None }
        let mut m = MessageBuilder::new().call("GetConnectionUnixProcessID").on("/org/freedesktop/DBus")
            .with_interface("org.freedesktop.DBus").at("org.freedesktop.DBus").build();
        m.body.push_param(&top.0).ok()?;
        let pid: u32 = self.ask(m).ok()?.body.parser().get().ok()?;
        let title = self.word(top, "Accessible", "Name");
        let frame = self.frame(top)?;
        // One X11 list per tree. An action always starts with a fresh list.
        let all = clients.get_or_insert_with(|| desk::answer("window", "list", &Value::Null).unwrap_or_default());
        client(all, pid, frame, &title)
    }
    fn containing(&mut self, at: &Place) -> Option<u32> {
        let mut here = at.clone();
        for _ in 0..24 {
            let up = self.parent(&here)?;
            if up.1 == ROOT { return self.window(&here, &mut None) }
            here = up;
        }
        None
    }
    // Resolve the actual object again in this call, just before sending the action.
    fn act(&mut self, at: &Place, only: Option<&[u32]>, m: MarshalledMessage) -> Result<bool, String> {
        if let Some(ids) = only {
            if !self.containing(at).is_some_and(|w| ids.contains(&w)) { return Err(OUTSIDE.into()) }
        }
        self.ask(m)?.body.parser().get().map_err(|e| format!("{e:?}"))
    }
}

struct Walk { left: usize, words: String, only: Option<Vec<u32>>, clients: Option<Value> }
impl Walk {
    fn go(&mut self, bus: &mut Bus, at: &Place, deep: usize, mut window: Option<u32>, out: &mut Vec<Value>) {
        if self.left == 0 || deep > 24 { return }
        if deep == 1 {
            window = bus.window(at, &mut self.clients);
            if let Some(ids) = &self.only {
                if !window.is_some_and(|w| ids.contains(&w)) { return }
            }
        }
        let states = bus.states(at);
        if deep > 1 && states & SHOWING == 0 { return }
        let (role, name) = (bus.role(at), bus.word(at, "Accessible", "Name"));
        // Boxes that only hold others say nothing.
        let plain = name.is_empty() && ["filler", "panel", "separator", "scroll pane", "split pane", "layered pane", "redundant object", "unknown", "viewport", "section"].contains(&role.as_str());
        if !plain && (deep > 0 || self.only.is_none()) {
            let mut v = json!({"role":role,"id":key(at)});
            if let Some(w) = window { v["window"] = json!(w) }
            if !name.is_empty() { v["name"] = json!(name) }
            if let Some(f) = bus.frame(at) { v["frame"] = json!(f) }
            if states & EDITABLE != 0 || role == "text" || role == "terminal" { if let Some(t) = bus.said(at).filter(|t| !t.is_empty()) { let n = t.chars().count(); v["text"] = json!(if n > 1500 { t.chars().skip(n - 1500).collect::<String>() } else { t }) } }
            let is: Vec<&str> = [(CHECKED, "checked"), (FOCUSED, "focused"), (SELECTED, "selected"), (EDITABLE, "editable"), (ACTIVE, "active")].iter().filter(|(b, _)| states & b != 0).map(|(_, n)| *n).collect();
            if !is.is_empty() { v["is"] = json!(is) }
            if states & ENABLED == 0 && deep > 1 { v["off"] = json!(true) }
            if self.words.is_empty() || name.to_lowercase().contains(&self.words) { out.push(v); self.left -= 1 }
        }
        for n in 0..bus.count(at).min(200) {
            if self.left == 0 { return }
            let Some(c) = bus.child(at, n) else { continue };
            if self.only.is_some() && bus.parent(&c).as_ref() != Some(at) { continue }
            self.go(bus, &c, deep + 1, window, out)
        }
    }
}
pub fn answer(name: &str, p: &Value) -> Answer {
    let (name, only) = scope(name, p)?;
    let mut bus = Bus::open()?;
    match name {
        "tree" => {
            let root: Place = ("org.a11y.atspi.Registry".into(), ROOT.into());
            let (app, mut out) = (p["app"].as_str().unwrap_or("").to_lowercase(), vec![]);
            let mut walk = Walk { only, clients: None, left: p["most"].as_u64().unwrap_or(150).min(600) as usize, words: p["name"].as_str().unwrap_or("").to_lowercase() };
            for n in 0..bus.count(&root) { if let Some(a) = bus.child(&root, n) { if app.is_empty() || bus.word(&a, "Accessible", "Name").to_lowercase().contains(&app) { walk.go(&mut bus, &a, 0, None, &mut out) } } }
            Ok(json!({"parts":out,"more":walk.left == 0}))
        }
        "press" => {
            let at = unkey(p)?;
            let mut m = MessageBuilder::new().call("DoAction").on(at.1.as_str()).with_interface("org.a11y.atspi.Action").at(at.0.as_str()).build();
            m.body.push_param(p["action"].as_i64().unwrap_or(0) as i32).map_err(|e| format!("{e:?}"))?;
            let ok = bus.act(&at, only.as_deref(), m)?; if ok { Ok(json!(true)) } else { Err("This part cannot be pressed.".into()) }
        }
        "focus" => { let at = unkey(p)?; let ok: bool = bus.call(&at, "Component", "GrabFocus")?.body.parser().get().map_err(|e| format!("{e:?}"))?; Ok(json!(ok)) }
        "write" => {
            let at = unkey(p)?;
            let mut m = MessageBuilder::new().call("SetTextContents").on(at.1.as_str()).with_interface("org.a11y.atspi.EditableText").at(at.0.as_str()).build();
            m.body.push_param(p["text"].as_str().ok_or("'text' is missing")?).map_err(|e| format!("{e:?}"))?;
            let ok = bus.act(&at, only.as_deref(), m)?; if ok { Ok(json!(true)) } else { Err("This part takes no text.".into()) }
        }
        _ => Err(format!("There is no 'ui.{name}'.")),
    }
}
