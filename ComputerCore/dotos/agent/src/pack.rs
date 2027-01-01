//! Packages. Reading is for everybody; `admin` does the changes. Before each change the exact versions are written down,
//! and what was downloaded stays, so going back needs no network.
use crate::{fault, list, text, Answer};
use serde_json::{json, Value};
use std::io::{BufRead, BufReader};
use std::process::{Command, Stdio};

/// Bundles of what belongs together.
pub const BUNDLES: &[(&str, &[&str])] = &[
    ("development", &["build-base", "cmake", "gdb", "python3-dev", "nano", "shellcheck"]),
    ("data", &["py3-numpy", "py3-pandas", "py3-matplotlib", "gnuplot"]),
    ("office", &["poppler-utils", "pandoc", "ghostscript", "py3-openpyxl", "aspell"]),
    ("media", &["ffmpeg", "imagemagick", "sox", "exiftool"]),
    ("network", &["nmap", "bind-tools", "rsync", "socat", "lftp", "aria2"]),
    ("node", &["nodejs", "npm"]),
    ("ai", &["py3-numpy", "py3-scipy", "py3-scikit-learn"]),
];
pub fn valid(name: &str) -> bool { !name.is_empty() && !name.starts_with('-') && name.chars().all(|c| c.is_ascii_alphanumeric() || "+-._:=<>~@/".contains(c)) }
pub fn apk(words: &[&str]) -> Result<String, String> {
    let out = Command::new("/sbin/apk").args(words).stdin(Stdio::null()).output().map_err(fault)?;
    if out.status.success() { Ok(String::from_utf8_lossy(&out.stdout).into_owned()) } else { Err(wrong(&(String::from_utf8_lossy(&out.stderr) + String::from_utf8_lossy(&out.stdout)))) }
}
/// `apk` says much that does not matter. Its errors, and what stands below them, say what went wrong.
pub fn wrong(said: &str) -> String {
    let lines: Vec<&str> = said.lines().filter(|l| !l.starts_with('(') && !l.starts_with("OK:") && !l.starts_with("WARNING")).collect();
    let from = lines.iter().position(|l| l.contains("ERROR")).unwrap_or(lines.len().saturating_sub(4));
    lines[from.min(lines.len())..].join("\n").chars().take(700).collect()
}
pub fn told(words: &[&str], tell: &dyn Fn(&str)) -> Result<String, String> {
    let mut child = Command::new("/sbin/apk").args(words).stdin(Stdio::null()).stdout(Stdio::piped()).stderr(Stdio::piped()).spawn().map_err(fault)?;
    let err = child.stderr.take().unwrap();
    let other = std::thread::spawn(move || BufReader::new(err).lines().map_while(Result::ok).collect::<Vec<_>>().join("\n"));
    let mut all = String::new();
    for line in BufReader::new(child.stdout.take().unwrap()).lines().map_while(Result::ok) { tell(&line); all += &line; all.push('\n') }
    let said = other.join().unwrap_or_default();
    if child.wait().map_err(fault)?.success() { Ok(all) } else { Err(wrong(&(said + "\n" + &all))) }
}
/// "(1/3) Installing jq (1.8.1-r0)"
pub fn steps(said: &str) -> Vec<Value> {
    said.lines().filter_map(|l| { let (_, rest) = l.strip_prefix('(')?.split_once(") ")?; let mut w = rest.splitn(3, ' '); Some(json!({"does":w.next()?.to_lowercase(),"name":w.next()?,"version":w.next().unwrap_or("").trim_matches(|c| c == '(' || c == ')')})) }).collect()
}
fn query(words: &[&str]) -> Vec<Value> {
    let mut all = vec!["query", "--format", "json", "--fields", "name,version,description,installed-size,license,url"]; all.extend(words);
    apk(&all).ok().and_then(|t| serde_json::from_str::<Value>(&t).ok()).and_then(|v| v.as_array().cloned()).unwrap_or_default()
}
pub fn world() -> Vec<String> { crate::system::read("/etc/apk/world").split_whitespace().map(String::from).collect() }
/// The lists are a day old, or not there at all.
pub fn stale() -> bool {
    !std::fs::read_dir("/var/cache/apk").into_iter().flatten().flatten().any(|e| e.file_name().to_string_lossy().starts_with("APKINDEX") && e.metadata().and_then(|m| m.created().or(m.modified())).ok().and_then(|t| t.elapsed().ok()).is_none_or(|t| t.as_secs() < 86400))
}
pub fn reads(name: &str) -> bool { ["list", "search", "about", "plan", "updates", "repositories", "bundles", "needed"].contains(&name) }

pub fn read(name: &str, p: &Value) -> Answer {
    match name {
        "list" => {
            let own = world();
            let bare = |w: &String| w.split(['=', '<', '>', '~', '@']).next().unwrap_or("").to_string();
            let named: Vec<String> = own.iter().map(bare).collect();
            Ok(json!(query(&["--installed", "*"]).into_iter().map(|mut v| { let n = v["name"].as_str().unwrap_or("").to_string(); v["chosen"] = json!(named.contains(&n)); v["pinned"] = json!(own.iter().any(|w| bare(w) == n && w.contains('='))); v }).collect::<Vec<_>>()))
        }
        "search" => {
            let word = text(p, "text")?; if !valid(word) { return Err("A name has letters, digits and - . _ only.".into()) }
            let mut found = query(&["--available", &format!("*{word}*")]);
            found.sort_by_key(|v| { let n = v["name"].as_str().unwrap_or(""); (n != word, !n.starts_with(word), n.len()) });
            found.dedup_by_key(|v| v["name"].as_str().unwrap_or("").to_string()); found.truncate(60);
            Ok(json!(found))
        }
        "about" => { let n = text(p, "name")?; if !valid(n) { return Err("That is not a name of a package.".into()) } let v = query(&["--available", n]); v.into_iter().next().ok_or_else(|| "There is no such package.".into()) }
        "needed" => { let n = text(p, "name")?; if !valid(n) { return Err("That is not a name of a package.".into()) } Ok(json!(apk(&["info", "-r", n])?.lines().skip(1).filter(|l| !l.is_empty()).collect::<Vec<_>>())) }
        // Nothing is changed by this. It says what would be, or why it cannot be.
        "plan" => {
            let (add, remove) = (list(p, "add"), list(p, "remove"));
            if add.iter().chain(&remove).any(|n| !valid(n)) { return Err("That is not a name of a package.".into()) }
            let mut words = vec![if p["upgrade"] == true { "upgrade" } else if remove.is_empty() { "add" } else { "del" }, "--simulate", "--no-interactive"];
            words.extend(if remove.is_empty() { &add } else { &remove }.iter().map(String::as_str));
            Ok(json!({"steps":steps(&apk(&words)?)}))
        }
        "updates" => Ok(json!(steps(&apk(&["upgrade", "--simulate", "--no-interactive"])?))),
        "repositories" => Ok(json!(crate::system::read("/etc/apk/repositories").lines().filter(|l| !l.trim().is_empty()).map(|l| json!({"address":l.trim().trim_start_matches('#').trim(),"on":!l.trim().starts_with('#')})).collect::<Vec<_>>())),
        "bundles" => { let here: Vec<String> = query(&["--installed", "*"]).iter().filter_map(|v| v["name"].as_str().map(String::from)).collect(); Ok(json!(BUNDLES.iter().map(|(n, all)| json!({"name":n,"packages":all,"installed":all.iter().filter(|a| here.iter().any(|h| h == *a)).count() == all.len()})).collect::<Vec<_>>())) }
        _ => Err(format!("There is no 'package.{name}'.")),
    }
}
