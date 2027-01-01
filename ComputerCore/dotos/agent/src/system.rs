//! What this computer is, how it is doing, and what runs on it.
use crate::{admin, text, Answer, HOME};
use serde_json::{json, Value};
use std::fs;
use std::path::Path;
use std::sync::Mutex;

pub fn read(path: &str) -> String { fs::read_to_string(path).unwrap_or_default() }
pub fn has(program: &str) -> bool { crate::PATH.split(':').any(|d| Path::new(d).join(program).exists()) }
fn number(text: &str, key: &str) -> u64 { text.lines().find(|l| l.starts_with(key)).and_then(|l| l.split_whitespace().nth(1)).and_then(|v| v.parse().ok()).unwrap_or(0) }
fn uname() -> (String, String, String) {
    let mut u: libc::utsname = unsafe { std::mem::zeroed() };
    unsafe { libc::uname(&mut u) };
    let s = |p: *const libc::c_char| unsafe { std::ffi::CStr::from_ptr(p) }.to_string_lossy().into_owned();
    (s(u.nodename.as_ptr()), s(u.release.as_ptr()), s(u.machine.as_ptr()))
}
pub fn space(path: &str) -> Value {
    let mut s: libc::statvfs = unsafe { std::mem::zeroed() };
    let c = std::ffi::CString::new(path).unwrap_or_default();
    if unsafe { libc::statvfs(c.as_ptr(), &mut s) } != 0 { return Value::Null }
    json!({"path":path,"total":s.f_blocks as u64 * s.f_frsize as u64,"free":s.f_bavail as u64 * s.f_frsize as u64})
}
/// The folders every Dot can count on.
fn own_run() { unsafe { libc::chown(c"/run/dot".as_ptr(), crate::USER, crate::USER); } }
pub fn ready() {
    let own = |p: &str| { let c = std::ffi::CString::new(p).unwrap(); unsafe { libc::chown(c.as_ptr(), crate::USER, crate::USER); } };
    for d in ["", "/Desktop", "/Documents", "/Downloads", "/Projects", "/Workspace", "/Artifacts", "/Shared", "/.dot", "/.dot/tasks", "/.dot/checkpoints", "/.dot/preferences", "/.dot/sessions", "/.dot/environment"] {
        let path = format!("{HOME}{d}");
        if !Path::new(&path).exists() { let _ = fs::create_dir_all(&path); own(&path) }
    }
    let _ = fs::create_dir_all("/run/dot"); own_run();
    if let Ok(name) = fs::read("/etc/hostname") { let name = name.trim_ascii(); if !name.is_empty() { unsafe { libc::sethostname(name.as_ptr() as _, name.len() as _); } } }
    // The app writes the name servers of the current network. What the person chose goes over them.
    if let Ok(chosen) = fs::read("/etc/dot/resolv.conf") { let _ = fs::write("/etc/resolv.conf", chosen); }
}
/// Only what really works here. The settings show nothing else.
fn abilities() -> Value {
    let real = Path::new("/sys/fs/cgroup").exists() && !uname().1.contains("ish");
    json!({
        "packages": has("apk"), "services": has("rc-service"), "cron": has("crond"), "users": has("adduser"),
        "desktop": has("Xvnc"), "accessibility": Path::new("/usr/libexec/at-spi-bus-launcher").exists(),
        "ssh": has("sshd"), "doas": has("doas"),
        // These need a kernel of its own.
        "sysctl": real, "firewall": real && has("iptables"), "network": real, "mounts": real, "swap": real, "audio": real, "partitions": real
    })
}
fn uptime() -> f64 { read("/proc/uptime").split_whitespace().next().and_then(|v| v.parse().ok()).unwrap_or(0.0) }

static LAST: Mutex<Option<(f64, std::time::Instant)>> = Mutex::new(None);
fn stats() -> Value {
    let m = read("/proc/meminfo"); // in kB
    let list = all();
    let used: u64 = list.iter().map(|p| p["own"].as_u64().unwrap_or(0)).sum();
    let (now, at) = (list.iter().map(|p| p["cpu"].as_f64().unwrap_or(0.0)).sum::<f64>(), std::time::Instant::now());
    let mut last = LAST.lock().unwrap();
    let share = last.map(|(w, t)| ((now - w).max(0.0) / at.duration_since(t).as_secs_f64().max(0.05) * 100.0).round());
    *last = Some((now, at));
    json!({"uptime":uptime(),"cpu":share,"processes":list.len(),"load":read("/proc/loadavg").split_whitespace().take(3).collect::<Vec<_>>(),
        "memory":{"total":number(&m,"MemTotal:")*1024,"free":number(&m,"MemAvailable:").max(number(&m,"MemFree:"))*1024,"programs":used},"disk":space("/")})
}

pub fn answer(name: &str, p: &Value) -> Answer {
    Ok(match name {
        "info" => {
            let (host, kernel, machine) = uname();
            let tools: Vec<_> = ["python3","pip3","uv","node","git","bash","sqlite3","curl","wget","ssh","tmux","vim","jq","rg","zip","gcc"].iter().filter(|t| has(t)).collect::<Vec<_>>();
            let zone = read("/etc/timezone").trim().to_string();
            json!({"name":"Dot OS","version":read("/etc/dot/version").trim(),"edition":if has("Xvnc") {"desktop"} else {"core"},"base":format!("Alpine Linux {}",read("/etc/alpine-release").trim()),
                "kernel":kernel,"machine":machine,"hostname":host,"timezone":if zone.is_empty() {"UTC"} else {&zone},"language":admin::language(),"cores":unsafe { libc::sysconf(libc::_SC_NPROCESSORS_ONLN) },
                "abilities":abilities(),"tools":tools})
        }
        "stats" => stats(),
        // Short on purpose: this is what a model gets to read when it begins.
        "context" => {
            let s = stats();
            let open = crate::desk::answer("window", "list", &json!({})).unwrap_or(json!([]));
            let tasks = crate::tasks::answer("list", &json!({"open":true}))?;
            let (memory, disk) = (s["memory"]["free"].as_u64().unwrap_or(0) >> 20, s["disk"]["free"].as_u64().unwrap_or(0) >> 20);
            let note: String = read(&format!("{HOME}/.dot/environment/notes")).chars().take(1200).collect();
            json!({"home":HOME,"projects":names("/Projects"),"artifacts":names("/Artifacts"),"tasks":tasks,"windows":open,"memory_free_mb":memory,"disk_free_mb":disk,"note":note})
        }
        "settings" => admin::settings()?,
        "log" => {
            let source = p["source"].as_str().unwrap_or("messages");
            let path = match source { "messages" => "/var/log/messages", "packages" => "/var/log/apk.log", "desktop" => "/run/dot/x.log", "shell" => "/run/dot/shell.log", "changes" => "/var/lib/dot/changes.log", _ => return Err("Known logs: messages, packages, shell, desktop, changes".into()) };
            let all = read(path); let lines: Vec<&str> = all.lines().collect();
            json!(lines[lines.len().saturating_sub(p["lines"].as_u64().unwrap_or(200).min(1000) as usize)..].join("\n"))
        }
        _ => return Err(format!("There is no 'system.{name}'.")),
    })
}
fn names(dir: &str) -> Vec<String> {
    let mut all: Vec<_> = fs::read_dir(format!("{HOME}{dir}")).into_iter().flatten().flatten().map(|e| e.file_name().to_string_lossy().into_owned()).filter(|n| !n.starts_with('.')).collect();
    all.sort(); all.truncate(20); all
}

/// Everything that runs. `cpu` is in seconds since it began.
fn all() -> Vec<Value> {
    let beat = unsafe { libc::sysconf(libc::_SC_CLK_TCK) }.max(1) as f64;
    let page = unsafe { libc::sysconf(libc::_SC_PAGESIZE) }.max(4096) as u64;
    fs::read_dir("/proc").into_iter().flatten().flatten().filter_map(|e| {
        let pid: u32 = e.file_name().to_str()?.parse().ok()?;
        let stat = read(&format!("/proc/{pid}/stat"));
        let (head, tail) = stat.rsplit_once(')')?;
        let name = head.split_once('(')?.1.to_string();
        let f: Vec<&str> = tail.split_whitespace().collect();
        let n = |i: usize| f.get(i).and_then(|v| v.parse::<f64>().ok()).unwrap_or(0.0);
        let status = read(&format!("/proc/{pid}/status"));
        let line = fs::read(format!("/proc/{pid}/cmdline")).unwrap_or_default();
        let line = String::from_utf8_lossy(&line).trim_end_matches('\0').replace('\0', " ");
        let resident = number(&status, "VmRSS:") * 1024;
        Some(json!({"pid":pid,"parent":n(1) as u32,"name":name,"command":line.chars().take(300).collect::<String>(),"state":f.first().unwrap_or(&"?"),"user":number(&status,"Uid:"),
            "cpu":(n(11) + n(12)) / beat,"memory":if resident > 0 { resident } else { n(21) as u64 * page },"own":number(&status,"RssAnon:") * 1024}))
    }).collect()
}
pub fn process(name: &str, p: &Value) -> Answer {
    match name {
        "list" => Ok(json!(all())),
        "signal" => {
            let pid = p["pid"].as_i64().filter(|p| *p > 1).ok_or("'pid' is missing")? as i32;
            let signal = match p["signal"].as_str().unwrap_or("term") { "term" => 15, "kill" => 9, "stop" => 19, "continue" => 18, "hangup" => 1, s => return Err(format!("Unknown signal '{s}'")) };
            if unsafe { libc::kill(pid, signal) } != 0 { return Err(std::io::Error::last_os_error().to_string()) }
            Ok(json!(true))
        }
        "run" => {
            use std::process::{Command, Stdio};
            let mut c = Command::new("/bin/sh");
            c.arg("-c").arg(text(p, "command")?).stdin(Stdio::null());
            if let Some(d) = p["folder"].as_str() { c.current_dir(d); }
            let out = c.output().map_err(crate::fault)?;
            let cut = |b: &[u8]| { let t = String::from_utf8_lossy(b); if t.len() > 60000 { let end = (0..=60000).rev().find(|i| t.is_char_boundary(*i)).unwrap_or(0); t[..end].to_string() + "\n…" } else { t.into_owned() } };
            Ok(json!({"status":out.status.code(),"out":cut(&out.stdout),"err":cut(&out.stderr)}))
        }
        _ => Err(format!("There is no 'process.{name}'.")),
    }
}
