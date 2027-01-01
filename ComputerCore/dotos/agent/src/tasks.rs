//! Work that goes on when nobody waits for it. Every task has a folder in ~/.dot/tasks with what it is, what it said and
//! how it ended. A task that was cut off with the system says so, and starts again when it was made that way.
use crate::{event, fault, text, Answer, HOME, USER};
use serde_json::{json, Value};
use std::fs;
use std::io::{Read, Seek, SeekFrom};
use std::os::unix::process::CommandExt;
use std::path::PathBuf;
use std::process::{Command, Stdio};

fn home() -> PathBuf { format!("{HOME}/.dot/tasks").into() }
fn place(id: &str) -> Result<PathBuf, String> { if id.is_empty() || !id.chars().all(|c| c.is_ascii_alphanumeric() || c == '-') { return Err("There is no such task.".into()) } Ok(home().join(id)) }
fn now() -> u64 { std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0) }
fn load(id: &str) -> Answer {
    let mut t: Value = serde_json::from_slice(&fs::read(place(id)?.join("task.json")).map_err(|_| "There is no such task.")?).map_err(fault)?;
    if t["state"] == "running" && !lives(&t) { t["state"] = json!("cut"); }
    Ok(t)
}
fn save(t: &Value) -> Result<(), String> { crate::files::replace(&place(text(t, "id")?)?.join("task.json"), t.to_string().as_bytes()) }
/// A number alone could belong to somebody else by now.
fn lives(t: &Value) -> bool { t["pid"].as_u64().is_some_and(|p| fs::read(format!("/proc/{p}/cmdline")).is_ok_and(|c| String::from_utf8_lossy(&c).contains(t["id"].as_str().unwrap_or("?")))) }
fn all() -> Vec<Value> {
    let mut all: Vec<Value> = fs::read_dir(home()).into_iter().flatten().flatten().filter_map(|e| load(&e.file_name().to_string_lossy()).ok()).collect();
    all.sort_by_key(|t| std::cmp::Reverse(t["began"].as_u64().unwrap_or(0))); all
}
fn begin(id: &str) -> Answer {
    // The watcher is on its own, so the task outlives us.
    let me = std::env::current_exe().map_err(fault)?;
    let mut c = Command::new(me); c.args(["watch", id]).stdin(Stdio::null()).stdout(Stdio::null()).stderr(Stdio::null()).process_group(0);
    let mut child = c.spawn().map_err(fault)?;
    let mut t = load(id)?; t["pid"] = json!(child.id()); t["state"] = json!("running"); t["began"] = json!(now()); save(&t)?;
    let id = id.to_string();
    std::thread::spawn(move || { let _ = child.wait(); if let Ok(t) = load(&id) { event("task", t) } });
    Ok(t)
}
pub fn resume() { for t in all() { if t["state"] == "cut" && t["again"] == true { if let Some(id) = t["id"].as_str() { let _ = begin(id); } } } }
pub fn watch(id: &str) {
    let _ = crate::step_down(USER);
    // Its number is written by the one who started us.
    std::thread::sleep(std::time::Duration::from_millis(60));
    let Ok(t) = load(id) else { return };
    let Ok(dir) = place(id) else { return };
    let Ok(log) = fs::OpenOptions::new().create(true).append(true).open(dir.join("log")) else { return };
    let Ok(err) = log.try_clone() else { return };
    let mut c = Command::new("/bin/sh");
    c.arg("-c").arg(t["command"].as_str().unwrap_or("")).stdin(Stdio::null()).stdout(log).stderr(err);
    let folder = crate::files::place(t["folder"].as_str().unwrap_or("~/Workspace"));
    if folder.is_dir() { c.current_dir(folder); }
    let code = c.status().ok().and_then(|s| s.code());
    if let Ok(mut t) = load(id) { if t["state"] != "stopped" { t["state"] = json!(if code == Some(0) { "done" } else { "failed" }); } t["status"] = json!(code); t["ended"] = json!(now()); let _ = save(&t); }
}
pub fn answer(name: &str, p: &Value) -> Answer {
    match name {
        "list" => Ok(json!(all().into_iter().filter(|t| p["open"] != true || ["running", "cut"].contains(&t["state"].as_str().unwrap_or(""))).take(100).collect::<Vec<_>>())),
        "start" => {
            let command = text(p, "command")?;
            let id = format!("{:x}-{:x}", now(), std::process::id() ^ (command.len() as u32) << 8 ^ std::time::Instant::now().elapsed().subsec_nanos());
            fs::create_dir_all(home().join(&id)).map_err(fault)?;
            save(&json!({"id":id,"title":p["title"].as_str().unwrap_or(command).chars().take(80).collect::<String>(),"command":command,"folder":p["folder"],"again":p["again"] == true,"state":"new","agent":p["agent"]}))?;
            begin(&id)
        }
        "again" => { let id = text(p, "id")?; if load(id)?["state"] == "running" { return Err("It is running.".into()) } begin(id) }
        "log" => {
            let id = text(p, "id")?; let t = load(id)?;
            let mut said = vec![];
            if let Ok(mut f) = fs::File::open(place(id)?.join("log")) { let size = f.metadata().map(|m| m.len()).unwrap_or(0); let from = p["from"].as_u64().unwrap_or(size.saturating_sub(16000)); let _ = f.seek(SeekFrom::Start(from)); let _ = f.take(64000).read_to_end(&mut said); return Ok(json!({"task":t,"text":String::from_utf8_lossy(&said),"next":from + said.len() as u64})) }
            Ok(json!({"task":t,"text":"","next":0}))
        }
        "stop" => {
            let id = text(p, "id")?; let mut t = load(id)?;
            if t["state"] == "running" { let pid = t["pid"].as_i64().unwrap_or(0) as i32; t["state"] = json!("stopped"); t["again"] = json!(false); t["ended"] = json!(now()); save(&t)?; unsafe { libc::kill(-pid, 15); } std::thread::sleep(std::time::Duration::from_millis(400)); unsafe { libc::kill(-pid, 9); } }
            Ok(t)
        }
        "remove" => { let id = text(p, "id")?; if load(id)?["state"] == "running" { return Err("Stop it first.".into()) } fs::remove_dir_all(place(id)?).map_err(fault)?; Ok(json!(true)) }
        _ => Err(format!("There is no 'task.{name}'.")),
    }
}
