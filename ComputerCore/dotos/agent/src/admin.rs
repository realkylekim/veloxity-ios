//! What needs the rights of the administrator. This is all there is: a fixed list of calls that check what they are given,
//! keep what was there before, and put it back when the new state does not work.
use crate::pack::{self, apk, told, valid};
use crate::system::{has, read};
use crate::{fault, list, text, Answer};
use serde_json::{json, Value};
use std::fs;
use std::io::Write;
use std::path::Path;
use std::process::{Command, Stdio};
use std::sync::Mutex;

type Tell<'a> = &'a dyn Fn(&str);
static LINE: Mutex<()> = Mutex::new(());
const UNDO: &str = "/var/lib/dot/undo";

fn now() -> u64 { std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0) }
fn run(program: &str, words: &[&str], input: Option<&str>) -> Result<String, String> {
    let mut c = Command::new(program); c.args(words).stdin(if input.is_some() { Stdio::piped() } else { Stdio::null() }).stdout(Stdio::piped()).stderr(Stdio::piped());
    let mut child = c.spawn().map_err(|e| format!("{program}: {e}"))?;
    if let (Some(t), Some(mut to)) = (input, child.stdin.take()) { let _ = to.write_all(t.as_bytes()); }
    let out = child.wait_with_output().map_err(fault)?;
    let said = String::from_utf8_lossy(&out.stdout).into_owned();
    if out.status.success() { Ok(said) } else { let e = String::from_utf8_lossy(&out.stderr).into_owned() + &said; Err(e.trim().chars().take(500).collect()) }
}
fn word(t: &str, more: &str) -> bool { !t.is_empty() && t.len() < 64 && !t.starts_with('-') && t.chars().all(|c| c.is_ascii_alphanumeric() || more.contains(c)) }

/// Files that are about to change, with what they will be. `None` takes the file away.
type Change = (String, Option<String>);
/// Does it, or only shows it. When `after` finds that it does not work, everything is as before.
fn change(label: &str, p: &Value, files: Vec<Change>, after: impl Fn() -> Result<(), String>) -> Answer {
    let shown: Vec<Value> = files.iter().filter(|(f, n)| Some(read(f)) != *n || !Path::new(f).exists()).map(|(f, n)| json!({"path":f,"before":read(f),"after":n})).collect();
    if p["preview"] == true { return Ok(json!({"preview":shown})) }
    let id = stamp();
    let old: Vec<(String, Option<String>)> = files.iter().map(|(f, _)| (f.clone(), fs::read_to_string(f).ok())).collect();
    let back = || { for (f, was) in &old { match was { Some(t) => { let _ = fs::write(f, t); } None => { let _ = fs::remove_file(f); } } } };
    for (f, new) in &files {
        let done = match new { Some(t) => { if let Some(d) = Path::new(f).parent() { let _ = fs::create_dir_all(d); } if Path::new(f).exists() { crate::files::replace(Path::new(f), t.as_bytes()) } else { fs::write(f, t).map_err(fault) } } None => fs::remove_file(f).or_else(|e| if e.kind() == std::io::ErrorKind::NotFound { Ok(()) } else { Err(e) }).map_err(fault) };
        if let Err(e) = done { back(); return Err(e) }
    }
    if let Err(e) = after() { back(); let _ = after(); return Err(format!("{e} Everything is as it was before.")) }
    keep(&id, label, json!(old.iter().map(|(f, t)| json!({"path":f,"text":t})).collect::<Vec<_>>()), Value::Null);
    Ok(json!({"undo":id}))
}
fn keep(id: &str, label: &str, files: Value, packages: Value) {
    use std::os::unix::fs::PermissionsExt; let _ = fs::create_dir_all(UNDO); let _ = fs::set_permissions(UNDO, fs::Permissions::from_mode(0o700));
    let _ = fs::write(format!("{UNDO}/{id}.json"), json!({"id":id,"label":label,"at":now(),"files":files,"packages":packages}).to_string());
    if let Ok(mut f) = fs::OpenOptions::new().create(true).append(true).open("/var/lib/dot/changes.log") { let _ = writeln!(f, "{} {label}", now()); }
    // The last fifty are enough.
    let mut all: Vec<_> = fs::read_dir(UNDO).into_iter().flatten().flatten().map(|e| e.path()).collect(); all.sort();
    for f in all.iter().take(all.len().saturating_sub(50)) { let _ = fs::remove_file(f); }
}
fn undo(name: &str, p: &Value, tell: Tell) -> Answer {
    let load = |f: &Path| fs::read(f).ok().and_then(|d| serde_json::from_slice::<Value>(&d).ok());
    match name {
        "list" => { let mut all: Vec<Value> = fs::read_dir(UNDO).into_iter().flatten().flatten().filter_map(|e| load(&e.path())).map(|v| json!({"id":v["id"],"label":v["label"],"at":v["at"],"packages":!v["packages"].is_null()})).collect(); all.sort_by_key(|v| std::cmp::Reverse(v["id"].as_str().unwrap_or("").to_string())); Ok(json!(all)) }
        "apply" => {
            let id = text(p, "id")?; if !word(id, "-") { return Err("There is no such change.".into()) }
            let v = load(Path::new(&format!("{UNDO}/{id}.json"))).ok_or("There is no such change.")?;
            if let Some(was) = v["packages"].as_object() { packages_back(was, tell)? }
            for f in v["files"].as_array().into_iter().flatten() { let path = f["path"].as_str().unwrap_or(""); match f["text"].as_str() { Some(t) => fs::write(path, t).map_err(fault)?, None => { let _ = fs::remove_file(path); } } }
            settle(); let _ = fs::remove_file(format!("{UNDO}/{id}.json"));
            Ok(json!(true))
        }
        _ => Err(format!("There is no 'undo.{name}'.")),
    }
}
/// Brings what runs in line with the files.
fn settle() {
    if let Ok(name) = fs::read_to_string("/etc/hostname") { let _ = run("hostname", &[name.trim()], None); }
    if let Ok(chosen) = fs::read("/etc/dot/resolv.conf") { let _ = fs::write("/etc/resolv.conf", chosen); }
}

// Packages

fn versions() -> Value { json!({"world":read("/etc/apk/world"),"installed":apk(&["list", "--installed"]).unwrap_or_default().lines().filter_map(|l| l.split_whitespace().next()).collect::<Vec<_>>()}) }
fn packages_back(was: &serde_json::Map<String, Value>, tell: Tell) -> Result<(), String> {
    let now = read("/etc/apk/world");
    fs::write("/etc/apk/world", was["world"].as_str().unwrap_or(&now)).map_err(fault)?;
    // First what was there by its exact version, as far as it can still be had, then the plain list.
    let exact: Vec<String> = was["installed"].as_array().into_iter().flatten().filter_map(|v| v.as_str()).filter_map(|f| { let (rest, r) = f.rsplit_once("-r")?; let (n, v) = rest.rsplit_once('-')?; Some(format!("{n}={v}-r{r}")) }).collect();
    let mut words = vec!["add", "--no-interactive"]; words.extend(exact.iter().map(String::as_str));
    let whole = told(&words, tell);
    let world = was["world"].as_str().unwrap_or(&now); fs::write("/etc/apk/world", world).map_err(fault)?;
    let plain = told(&["add", "--no-interactive"], tell);
    if let (Err(_), Err(e)) = (&whole, &plain) { let _ = fs::write("/etc/apk/world", now); return Err(e.clone()) }
    Ok(())
}
fn package(name: &str, p: &Value, tell: Tell) -> Answer {
    let names = list(p, "names");
    if names.iter().any(|n| !valid(n)) { return Err("That is not a name of a package.".into()) }
    let was = versions();
    let mut words: Vec<&str> = match name {
        "refresh" => { told(&["update"], tell)?; return Ok(json!(true)) }
        "add" => vec!["add"], "remove" => vec!["del"], "upgrade" => vec!["upgrade"],
        // Everything that was damaged is put in again.
        "repair" => { let _ = fs::remove_file("/lib/apk/db/lock"); told(&["fix", "--no-interactive"], tell)?; return Ok(json!(apk(&["audit", "--system"]).unwrap_or_default().lines().take(100).collect::<Vec<_>>())) }
        "clean" => { let before = size("/var/cache/apk"); let _ = apk(&["cache", "clean"]); return Ok(json!({"freed":before.saturating_sub(size("/var/cache/apk"))})) }
        "pin" => { let n = text(p, "name")?; if !valid(n) { return Err("That is not a name of a package.".into()) } let l = apk(&["list", "--installed", n])?; let full = l.split_whitespace().next().and_then(|f| f.strip_prefix(&format!("{n}-"))).ok_or("It is not installed.")?.to_string(); apk(&["add", "--no-interactive", &if p["on"] == false { n.to_string() } else { format!("{n}={full}") }])?; keep(&stamp(), &format!("Pin {n}"), json!([]), was); return Ok(json!(true)) }
        "repositories" => {
            let all = p["addresses"].as_array().ok_or("'addresses' is missing")?;
            let mut lines = String::new();
            for a in all { let t = a["address"].as_str().unwrap_or(""); if !(t.starts_with("https://") || t.starts_with("/home/dot/") || t.starts_with("http://")) || t.contains(char::is_whitespace) { return Err(format!("'{t}' is not an address.")) } if a["on"] == false { lines += "#" } lines += t; lines.push('\n') }
            return change("Package sources", p, vec![("/etc/apk/repositories".into(), Some(lines))], || apk(&["update"]).map(|_| ()))
        }
        // From a file the person brought. Unsigned ones only when that was said.
        "import" => {
            let f = crate::files::place(text(p, "path")?); let f = f.to_str().unwrap_or("").to_string();
            if !f.ends_with(".apk") || !Path::new(&f).is_file() { return Err("That is not a package file.".into()) }
            let mut w = vec!["add", "--no-interactive"]; if p["unsigned"] == true { w.push("--allow-untrusted") } if p["offline"] == true { w.push("--no-network") } w.push(&f);
            let said = match told(&w, tell) { Ok(s) => s, Err(e) => { if let Some(w) = was.as_object() { let _ = packages_back(w, tell); } return Err(e) } }; keep(&stamp(), "Import a package", json!([]), was); return Ok(json!({"steps":pack::steps(&said)}))
        }
        _ => return Err(format!("There is no 'package.{name}'.")),
    };
    if names.is_empty() && name != "upgrade" { return Err("'names' is missing".into()) }
    words.push("--no-interactive"); if p["offline"] == true { words.push("--no-network") }
    words.extend(names.iter().map(String::as_str));
    if ["add", "upgrade"].contains(&name) && p["offline"] != true && pack::stale() { let _ = told(&["update"], tell); }
    let id = stamp();
    match told(&words, tell) {
        Ok(said) => { keep(&id, &format!("{} {}", if name == "add" { "Install" } else if name == "remove" { "Remove" } else { "Update" }, names.join(" ")), json!([]), was); Ok(json!({"steps":pack::steps(&said),"undo":id})) }
        // Half an installation is worse than none.
        Err(e) => { if let Some(w) = was.as_object() { let _ = packages_back(w, tell); } Err(e) }
    }
}
/// Never the same twice, and in the order of time.
fn stamp() -> String { std::thread::sleep(std::time::Duration::from_millis(1)); std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_millis()).unwrap_or(0).to_string() }
fn size(dir: &str) -> u64 { fs::read_dir(dir).into_iter().flatten().flatten().filter_map(|e| e.metadata().ok()).map(|m| m.len()).sum() }

// Services

fn services() -> Value {
    let on = read_dir("/etc/runlevels/default");
    let up = read_dir("/run/openrc/started");
    json!(read_dir("/etc/init.d").into_iter().filter(|n| !["functions.sh"].contains(&n.as_str())).map(|n| {
        let about = read(&format!("/etc/init.d/{n}")).lines().find_map(|l| l.trim().strip_prefix("description=").map(|d| d.trim_matches(|c| c == '"' || c == '\'').to_string()));
        json!({"name":n,"about":about,"running":up.contains(&n),"boot":on.contains(&n)})
    }).collect::<Vec<_>>())
}
fn read_dir(d: &str) -> Vec<String> { let mut all: Vec<String> = fs::read_dir(d).into_iter().flatten().flatten().map(|e| e.file_name().to_string_lossy().into_owned()).collect(); all.sort(); all }
fn service(name: &str, p: &Value) -> Answer {
    if name == "list" { return Ok(services()) }
    let n = text(p, "name")?; if !word(n, "-_.") || !Path::new("/etc/init.d").join(n).exists() { return Err("There is no such service.".into()) }
    // OpenRC wants to know that the system is up before it does anything.
    let _ = fs::create_dir_all("/run/openrc"); if !Path::new("/run/openrc/softlevel").exists() { let _ = fs::write("/run/openrc/softlevel", "default"); }
    match name {
        "start" | "stop" | "restart" => { run("rc-service", &[n, name], None)?; }
        "enable" => { run("rc-update", &["add", n, "default"], None)?; }
        "disable" => { run("rc-update", &["del", n, "default"], None)?; }
        _ => return Err(format!("There is no 'service.{name}'.")),
    }
    Ok(services().as_array().and_then(|a| a.iter().find(|s| s["name"] == n).cloned()).unwrap_or(Value::Null))
}

// Settings

pub fn language() -> String { read("/etc/profile.d/dot-language.sh").lines().find_map(|l| l.strip_prefix("export LANG=")).map(|t| t.to_string()).unwrap_or("C.UTF-8".into()) }
fn environment() -> Vec<(String, String)> { read("/etc/profile.d/dot-env.sh").lines().filter_map(|l| { let (k, v) = l.strip_prefix("export ")?.split_once('=')?; Some((k.into(), v.trim_matches('\'').replace("'\\''", "'"))) }).collect() }
pub fn settings() -> Answer {
    let users: Vec<Value> = read("/etc/passwd").lines().filter_map(|l| { let f: Vec<&str> = l.split(':').collect(); let id: u32 = f.get(2)?.parse().ok()?; (id == 0 || (1000..60000).contains(&id)).then(|| json!({"name":f[0],"id":id,"home":f.get(5),"shell":f.get(6)})) }).collect();
    let groups: Vec<Value> = read("/etc/group").lines().filter_map(|l| { let f: Vec<&str> = l.split(':').collect(); Some(json!({"name":f.first()?,"members":f.get(3)?.split(',').filter(|m| !m.is_empty()).collect::<Vec<_>>()})) }).collect();
    let ssh = read("/etc/ssh/sshd_config.d/dot.conf");
    Ok(json!({"hostname":read("/etc/hostname").trim(),"timezone":read("/etc/timezone").trim(),"language":language(),"environment":environment().into_iter().map(|(k, v)| json!({"name":k,"value":v})).collect::<Vec<_>>(),
        "dns":read("/etc/dot/resolv.conf").lines().filter_map(|l| l.strip_prefix("nameserver ").map(String::from)).collect::<Vec<_>>(),"dns_now":read("/etc/resolv.conf").lines().filter_map(|l| l.strip_prefix("nameserver ").map(String::from)).collect::<Vec<_>>(),
        "hosts":read("/etc/hosts"),"proxy":environment().into_iter().find(|(k, _)| k == "https_proxy").map(|(_, v)| v),"administrator":admins(),"users":users,"groups":groups,
        "ssh_port":ssh.lines().find_map(|l| l.strip_prefix("Port ")).unwrap_or("2222"),"cron":cron(),"theme":read("/home/dot/.dot/preferences/theme").trim(),"zones":Path::new("/usr/share/zoneinfo").exists()}))
}
/// "ask" is not possible without a terminal, so it is either the few commands of the system or everything.
fn admins() -> bool { read("/etc/doas.d/dot.conf").contains("permit nopass keepenv dot as root\n") }
fn cron() -> Vec<Value> { read("/etc/crontabs/dot").lines().filter(|l| !l.starts_with('#')).filter_map(|l| { let f: Vec<&str> = l.splitn(6, char::is_whitespace).collect(); (f.len() == 6).then(|| json!({"when":f[..5].join(" "),"command":f[5]})) }).collect() }
fn quote(t: &str) -> String { format!("'{}'", t.replace('\'', "'\\''")) }

fn set(name: &str, p: &Value) -> Answer {
    match name {
        "hostname" => {
            let n = text(p, "name")?; if !word(n, "-") || n.ends_with('-') { return Err("A name has letters, digits and - only.".into()) }
            let hosts: String = format!("127.0.0.1\tlocalhost {n}\n::1\tlocalhost\n") + &read("/etc/hosts").lines().filter(|l| !l.starts_with("127.0.0.1") && !l.starts_with("::1")).map(|l| format!("{l}\n")).collect::<String>();
            change("Name of the computer", p, vec![("/etc/hostname".into(), Some(format!("{n}\n"))), ("/etc/hosts".into(), Some(hosts))], || { settle(); Ok(()) })
        }
        "timezone" => {
            let z = text(p, "zone")?; if !word(z, "/_+-") || z.contains("..") { return Err("That is not a time zone.".into()) }
            let file = format!("/usr/share/zoneinfo/{z}");
            let data = fs::read(&file).map_err(|_| "This time zone is not known here.")?;
            let done = change("Time zone", p, vec![("/etc/timezone".into(), Some(format!("{z}\n")))], || Ok(()))?;
            if p["preview"] != true { let _ = fs::remove_file("/etc/localtime"); fs::write("/etc/localtime", data).map_err(fault)?; }
            Ok(done)
        }
        "language" => { let l = text(p, "language")?; if !word(l, "_.-@") { return Err("That is not a language.".into()) } change("Language", p, vec![("/etc/profile.d/dot-language.sh".into(), Some(format!("export LANG={l}\nexport LC_ALL={l}\n")))], || Ok(())) }
        "environment" => {
            let n = text(p, "name")?; if !word(n, "_") || n.starts_with(|c: char| c.is_ascii_digit()) { return Err("A name has letters, digits and _ only.".into()) }
            if ["PATH", "HOME", "LD_PRELOAD", "LD_LIBRARY_PATH", "SHELL", "USER"].contains(&n) { return Err("The system needs this one as it is.".into()) }
            let mut all: Vec<_> = environment().into_iter().filter(|(k, _)| k != n).collect();
            if let Some(v) = p["value"].as_str() { if v.contains('\n') { return Err("One line only.".into()) } all.push((n.into(), v.into())) }
            all.sort(); change("Environment", p, vec![("/etc/profile.d/dot-env.sh".into(), Some(all.iter().map(|(k, v)| format!("export {k}={}\n", quote(v))).collect()))], || run("sh", &["-n", "/etc/profile.d/dot-env.sh"], None).map(|_| ()))
        }
        "dns" => {
            let all = list(p, "servers"); if let Some(bad) = all.iter().find(|a| a.parse::<std::net::IpAddr>().is_err()) { return Err(format!("'{bad}' is not an address.")) }
            let new = (!all.is_empty()).then(|| all.iter().map(|a| format!("nameserver {a}\n")).collect::<String>());
            let had = fs::read("/etc/resolv.conf").unwrap_or_default(); let check = !all.is_empty();
            let done = change("Name servers", p, vec![("/etc/dot/resolv.conf".into(), new)], || { settle(); if check { run("nslookup", &["dl-cdn.alpinelinux.org"], None).map(|_| ()).map_err(|_| "They do not answer.".into()) } else { Ok(()) } });
            if done.is_err() { let _ = fs::write("/etc/resolv.conf", had); }
            done
        }
        "hosts" => { let t = text(p, "text")?; for l in t.lines().map(|l| l.split('#').next().unwrap_or("").trim()).filter(|l| !l.is_empty()) { if l.split_whitespace().count() < 2 || l.split_whitespace().next().unwrap().parse::<std::net::IpAddr>().is_err() { return Err(format!("This line is not right: {l}")) } } change("Known hosts", p, vec![("/etc/hosts".into(), Some(t.trim_end().to_string() + "\n"))], || Ok(())) }
        "proxy" => {
            let t = p["address"].as_str().unwrap_or(""); if !t.is_empty() && (!(t.starts_with("http://") || t.starts_with("https://") || t.starts_with("socks5://")) || t.contains(char::is_whitespace)) { return Err("That is not an address.".into()) }
            let mut all: Vec<_> = environment().into_iter().filter(|(k, _)| !["http_proxy", "https_proxy", "no_proxy"].contains(&k.as_str())).collect();
            if !t.is_empty() { all.push(("http_proxy".into(), t.into())); all.push(("https_proxy".into(), t.into())); all.push(("no_proxy".into(), "localhost,127.0.0.1".into())) }
            change("Proxy", p, vec![("/etc/profile.d/dot-env.sh".into(), Some(all.iter().map(|(k, v)| format!("export {k}={}\n", quote(v))).collect()))], || Ok(()))
        }
        "administrator" => { let t = if p["on"] == true { "permit nopass keepenv dot as root\n" } else { FEW }; change("Administrator rights", p, vec![("/etc/doas.d/dot.conf".into(), Some(t.into()))], || run("doas", &["-C", "/etc/doas.d/dot.conf"], None).map(|_| ())) }
        "ssh" => {
            let port = p["port"].as_u64().unwrap_or(2222); if !(1024..65536).contains(&port) { return Err("A port between 1024 and 65535.".into()) }
            change("SSH", p, vec![("/etc/ssh/sshd_config.d/dot.conf".into(), Some(format!("HostKey /etc/ssh/ssh_host_ed25519_key\nPort {port}\nPermitRootLogin no\nPasswordAuthentication {}\nListenAddress {}\n", if p["password"] == true { "yes" } else { "no" }, if p["network"] == true { "0.0.0.0" } else { "127.0.0.1" })))], || { run("ssh-keygen", &["-A"], None)?; run("/usr/sbin/sshd", &["-t"], None).map(|_| ()) })
        }
        _ => Err(format!("There is no 'set.{name}'.")),
    }
}
/// The commands the person of the system may use without being the administrator.
const FEW: &str = "permit nopass dot as root cmd /usr/bin/dot-packages\npermit nopass dot as root cmd rc-service\n";

fn user(name: &str, p: &Value) -> Answer {
    let n = text(p, "name")?; if !word(n, "-_") { return Err("A name has small letters, digits, - and _ only.".into()) }
    match name {
        "add" => { run("adduser", &["-D", "-s", "/bin/bash", n], None)?; run("sed", &["-i", &format!("s/^{n}:!:/{n}:*:/"), "/etc/shadow"], None)?; }
        "remove" => { if ["root", "dot"].contains(&n) { return Err("The system needs this one.".into()) } let mut w = vec![]; if p["home"] == true { w.push("--remove-home") } w.push(n); run("deluser", &w, None)?; }
        "password" => { let t = text(p, "password")?; if t.contains('\n') || t.contains(':') { return Err("It must not contain a colon.".into()) } run("chpasswd", &[], Some(&format!("{n}:{t}\n")))?; }
        "group" => { let g = text(p, "group")?; if !word(g, "-_") { return Err("There is no such group.".into()) } run(if p["on"] == false { "deluser" } else { "adduser" }, &[n, g], None)?; }
        _ => return Err(format!("There is no 'user.{name}'.")),
    }
    Ok(json!(true))
}
fn plan(name: &str, p: &Value) -> Answer {
    let file = "/etc/crontabs/dot".to_string(); let old = read(&file);
    let (when, command) = (text(p, "when")?, text(p, "command")?);
    let line = format!("{when} {command}\n");
    if command.contains('\n') || when.split(' ').count() != 5 || !when.chars().all(|c| c.is_ascii_digit() || "*/,- ".contains(c)) { return Err("The time has five parts: minute, hour, day, month, weekday.".into()) }
    let new = match name { "add" => if old.contains(&line) { old } else { old + &line }, "remove" => old.replacen(&line, "", 1), _ => return Err(format!("There is no 'cron.{name}'.")) };
    change("Schedule", p, vec![(file, Some(new))], || { let _ = run("pkill", &["-HUP", "crond"], None); Ok(()) })
}

pub fn answer(method: &str, p: &Value, tell: Tell) -> Answer {
    // One change after the other.
    let _held = LINE.lock().unwrap();
    let (area, name) = method.split_once('.').unwrap_or((method, ""));
    match area {
        "package" => package(name, p, tell), "service" => service(name, p), "set" => set(name, p), "user" => user(name, p), "cron" => plan(name, p), "undo" => undo(name, p, tell),
        "repair" => {
            tell("packages"); let bad = package("repair", p, tell)?; crate::system::ready();
            let _ = run("chown", &["-R", "dot:dot", crate::HOME], None);
            if has("fc-cache") { tell("fonts"); let _ = run("fc-cache", &["-f"], None); }
            Ok(json!({"differs":bad}))
        }
        _ => Err(format!("There is no '{method}'.")),
    }
}
