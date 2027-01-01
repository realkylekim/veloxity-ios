//! dot-agent: the service of Dot OS that answers the app.
//!
//! `serve` reads one JSON-RPC 2.0 request per line and writes one answer per line. It starts as root, keeps a small
//! helper with a fixed list of administrative calls, and gives up its own rights before it reads the first request.
//! `as dot -- program` runs a program as the person of this system. `watch task` looks after a task that outlives us.
mod access;
mod admin;
mod desk;
mod files;
mod host;
mod pack;
mod system;
mod tasks;

use serde_json::{json, Value};
use std::collections::HashMap;
use std::io::{BufRead, BufReader, Write};
use std::os::fd::{FromRawFd, RawFd};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{mpsc, Arc, Mutex, OnceLock};

pub type Answer = Result<Value, String>;
pub const USER: u32 = 1000;
pub const HOME: &str = "/home/dot";
pub const PATH: &str = "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin";

static OUT: OnceLock<Mutex<std::fs::File>> = OnceLock::new();
fn say(value: &Value) {
    let mut line = value.to_string();
    line.push('\n');
    if let Some(out) = OUT.get() { if out.lock().unwrap().write_all(line.as_bytes()).is_err() { std::process::exit(0) } }
}
/// Something happened that nobody asked about just now.
pub fn event(name: &str, params: Value) { say(&json!({"jsonrpc":"2.0","method":name,"params":params})) }

pub fn text<'a>(p: &'a Value, key: &str) -> Result<&'a str, String> { p[key].as_str().filter(|t| !t.is_empty()).ok_or(format!("'{key}' is missing")) }
pub fn list(p: &Value, key: &str) -> Vec<String> { p[key].as_array().map(|a| a.iter().filter_map(|v| v.as_str().map(String::from)).collect()).unwrap_or_default() }
pub fn fault<E: std::fmt::Display>(e: E) -> String { e.to_string() }

/// The way to the helper. Every call has a number, so several can be under way.
struct Helper { out: Mutex<std::fs::File>, waiting: Mutex<HashMap<u64, mpsc::Sender<Value>>>, next: AtomicU64 }
static HELPER: OnceLock<Arc<Helper>> = OnceLock::new();
fn ask(method: &str, params: &Value, tag: &Value) -> Answer {
    let helper = HELPER.get().ok_or("The administrative helper is not running.")?;
    let id = helper.next.fetch_add(1, Ordering::Relaxed);
    let (send, hear) = mpsc::channel();
    helper.waiting.lock().unwrap().insert(id, send);
    let line = json!({"id":id,"method":method,"params":params}).to_string() + "\n";
    helper.out.lock().unwrap().write_all(line.as_bytes()).map_err(fault)?;
    loop {
        let news = hear.recv().map_err(|_| "The administrative helper ended.")?;
        if let Some(progress) = news.get("progress") { event("progress", json!({"id":tag,"text":progress})); continue }
        return match news.get("error") { Some(e) => Err(e.as_str().unwrap_or("It did not work.").into()), None => Ok(news["result"].clone()) };
    }
}

fn answer(method: &str, p: &Value, tag: &Value) -> Answer {
    let (area, name) = method.split_once('.').unwrap_or((method, ""));
    match area {
        "ping" => Ok(json!("pong")),
        "system" => system::answer(name, p),
        "process" => system::process(name, p),
        "file" => files::answer(name, p),
        "task" => tasks::answer(name, p),
        "app" | "window" | "clipboard" | "display" => desk::answer(area, name, p),
        "ui" => access::answer(name, p),
        "host" => host::answer(name, p),
        "package" if pack::reads(name) && !(name == "repositories" && p["addresses"].is_array()) => {
            // What can be had is only known once the lists are here.
            if ["search", "about", "plan", "updates"].contains(&name) && pack::stale() { let _ = ask("package.refresh", &json!({}), &Value::Null); }
            pack::read(name, p)
        }
        "package" | "service" | "set" | "user" | "cron" | "undo" | "repair" => ask(method, p, tag),
        _ => Err(format!("There is no '{method}'.")),
    }
}

fn thread(work: impl FnOnce() + Send + 'static) { let _ = std::thread::Builder::new().stack_size(256 << 10).spawn(work); }

fn helper(fd: RawFd) -> ! {
    let input = BufReader::new(unsafe { std::fs::File::from_raw_fd(fd) });
    let out = Arc::new(Mutex::new(unsafe { std::fs::File::from_raw_fd(libc::dup(fd)) }));
    for line in input.lines() {
        let Ok(line) = line else { break };
        let Ok(call) = serde_json::from_str::<Value>(&line) else { continue };
        let out = out.clone();
        thread(move || {
            let id = call["id"].clone();
            let tell = |v: Value| { let _ = out.lock().unwrap().write_all((v.to_string() + "\n").as_bytes()); };
            let done = admin::answer(call["method"].as_str().unwrap_or(""), &call["params"], &|t: &str| tell(json!({"id":id,"progress":t})));
            tell(match done { Ok(v) => json!({"id":id,"result":v}), Err(e) => json!({"id":id,"error":e}) });
        });
    }
    std::process::exit(0)
}

/// From here on this process is the ordinary person of the system.
pub fn step_down(user: u32) -> Result<(), String> {
    unsafe {
        if libc::getuid() != 0 { return Ok(()) }
        let name = std::ffi::CString::new("dot").unwrap();
        if libc::initgroups(name.as_ptr(), user as _) != 0 || libc::setgid(user) != 0 || libc::setuid(user) != 0 { return Err("The rights could not be given up.".into()) }
        if user != 0 && libc::setuid(0) == 0 { return Err("The rights came back.".into()) }
    }
    for (k, v) in [("HOME", HOME), ("USER", "dot"), ("LOGNAME", "dot"), ("PATH", PATH), ("SHELL", "/bin/bash"), ("LANG", "C.UTF-8")] { std::env::set_var(k, v) }
    let _ = std::env::set_current_dir(HOME);
    Ok(())
}

fn serve() {
    system::ready();
    let mut pair = [0; 2];
    unsafe {
        if libc::socketpair(libc::AF_UNIX, libc::SOCK_STREAM, 0, pair.as_mut_ptr()) != 0 { std::process::exit(1) }
        match libc::fork() {
            -1 => std::process::exit(1),
            0 => { libc::close(pair[0]); libc::close(0); libc::close(1); libc::open(c"/dev/null".as_ptr(), libc::O_RDWR); libc::dup(0); helper(pair[1]) }
            _ => { libc::close(pair[1]); }
        }
    }
    // What is started later must not hold the line to the helper.
    unsafe { libc::fcntl(pair[0], libc::F_SETFD, libc::FD_CLOEXEC); }
    if let Err(e) = step_down(USER) { eprintln!("{e}"); std::process::exit(1) }
    let _ = OUT.set(Mutex::new(unsafe { std::fs::File::from_raw_fd(libc::dup(1)) }));
    let line = Arc::new(Helper { out: Mutex::new(unsafe { std::fs::File::from_raw_fd(libc::dup(pair[0])) }), waiting: Mutex::default(), next: AtomicU64::new(1) });
    let _ = HELPER.set(line.clone());
    thread(move || {
        for news in BufReader::new(unsafe { std::fs::File::from_raw_fd(pair[0]) }).lines().map_while(Result::ok) {
            let Ok(news) = serde_json::from_str::<Value>(&news) else { continue };
            let id = news["id"].as_u64().unwrap_or(0);
            let last = news.get("progress").is_none();
            let mut all = line.waiting.lock().unwrap();
            if let Some(to) = all.get(&id) { let _ = to.send(news); }
            if last { all.remove(&id); }
        }
        line.waiting.lock().unwrap().clear();
    });
    event("ready", json!({"version":env!("CARGO_PKG_VERSION"),"user":"dot","protocol":1}));
    tasks::resume();
    host::listen();
    let mut line = String::new();
    let mut input = BufReader::with_capacity(8192, std::io::stdin());
    loop {
        line.clear();
        match input.read_line(&mut line) { Ok(0) | Err(_) => break, _ => {} }
        let call: Value = match serde_json::from_str(&line) { Ok(v) => v, Err(e) => { say(&json!({"jsonrpc":"2.0","id":null,"error":{"code":-32700,"message":e.to_string()}})); continue } };
        let work = move || {
            let id = call["id"].clone();
            let done = answer(call["method"].as_str().unwrap_or(""), &call["params"], &id);
            if id.is_null() { return }
            say(&match done { Ok(v) => json!({"jsonrpc":"2.0","id":id,"result":v}), Err(e) => json!({"jsonrpc":"2.0","id":id,"error":{"code":-32000,"message":e}}) });
        };
        // The quickest ones need no thread of their own.
        if line.contains("\"ping\"") || line.contains("\"system.stats\"") { work() } else { thread(work) }
    }
}

fn main() {
    // A reader that went away must not end us in the middle of a write.
    unsafe { libc::signal(libc::SIGPIPE, libc::SIG_IGN); }
    let mut words: Vec<String> = std::env::args().collect();
    if words.remove(0).rsplit('/').next() == Some("dot") {
        match host::command(&words) { Ok(t) => println!("{t}"), Err(e) => { eprintln!("{e}"); std::process::exit(1) } }
        return
    }
    match words.first().map(String::as_str) {
        Some("serve") => serve(),
        Some("as") if words.len() > 3 => {
            use std::os::unix::process::CommandExt;
            let here = std::env::current_dir().ok();
            if words[1] != "root" { if let Err(e) = step_down(USER) { eprintln!("{e}"); std::process::exit(126) } }
            if let Some(here) = here.filter(|h| h.starts_with(HOME) || h.starts_with("/tmp")) { let _ = std::env::set_current_dir(here); }
            unsafe { libc::signal(libc::SIGPIPE, libc::SIG_DFL); }
            eprintln!("{}: {}", words[3], std::process::Command::new(&words[3]).args(&words[4..]).exec());
            std::process::exit(127)
        }
        Some("watch") if words.len() == 2 => tasks::watch(&words[1]),
        // What `apk add` of an ordinary person comes to, through doas. Names only: no files, no options.
        Some("packages") if words.len() >= 2 => {
            let names: Vec<&String> = words[2..].iter().filter(|w| !w.starts_with('-')).collect();
            // Leaving an option out in silence would do something else than what was asked.
            if let Some(o) = words[2..].iter().find(|w| w.starts_with('-') && !["-q", "--quiet", "-U", "--update-cache", "--no-cache", "--no-progress", "--no-interactive"].contains(&w.as_str())) { eprintln!("{o} needs the administrator. It can be turned on in the app."); std::process::exit(2) }
            let method = match words[1].as_str() { "add" => "package.add", "del" => "package.remove", "upgrade" => "package.upgrade", "update" => "package.refresh", "fix" => "package.repair", _ => { eprintln!("add, del, upgrade, update or fix"); std::process::exit(2) } };
            if names.iter().any(|n| n.contains('/')) { eprintln!("Only packages of the package sources. A file can be added in the app."); std::process::exit(1) }
            match admin::answer(method, &json!({"names":names}), &|t| println!("{t}")) { Ok(_) => {} Err(e) => { eprintln!("{e}"); std::process::exit(1) } }
        }
        Some("paint") => std::process::exit(match desk::paint(words.get(1).map(String::as_str).unwrap_or("dark")) { Ok(_) => 0, Err(e) => { eprintln!("{e}"); 1 } }),
        // The same calls from a terminal or a script: dot-agent call system.info '{}'
        Some("call") if words.len() >= 2 => {
            let p = words.get(2).and_then(|t| serde_json::from_str(t).ok()).unwrap_or(json!({}));
            let root = unsafe { libc::getuid() } == 0;
            let mut done = answer(&words[1], &p, &Value::Null);
            if root && HELPER.get().is_none() && done.as_ref().is_err_and(|e| e.contains("helper")) { done = admin::answer(&words[1], &p, &|t| eprintln!("{t}")) }
            match done { Ok(v) => println!("{}", serde_json::to_string_pretty(&v).unwrap_or_default()), Err(e) => { eprintln!("{e}"); std::process::exit(1) } }
        }
        _ => { eprintln!("dot-agent {}\nserve | call <method> [json] | as dot -- <program>", env!("CARGO_PKG_VERSION")); std::process::exit(2) }
    }
}
