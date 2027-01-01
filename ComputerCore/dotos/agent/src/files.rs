//! Files of the person of this system. The kernel decides what may be read and written, not this program.
use crate::{fault, text, Answer, HOME};
use serde_json::{json, Value};
use std::fs;
use std::io::{Read, Seek, SeekFrom, Write};
use std::os::unix::fs::{MetadataExt, PermissionsExt};
use std::path::{Path, PathBuf};

pub fn place(p: &str) -> PathBuf {
    if p == "~" { return HOME.into() }
    if let Some(rest) = p.strip_prefix("~/") { return Path::new(HOME).join(rest) }
    if p.starts_with('/') { p.into() } else { Path::new(HOME).join(p) }
}
fn about(path: &Path) -> Answer {
    let m = fs::symlink_metadata(path).map_err(fault)?;
    let kind = if m.is_dir() { "folder" } else if m.file_type().is_symlink() { "link" } else if m.is_file() { "file" } else { "other" };
    Ok(json!({"path":path,"name":path.file_name().map(|n| n.to_string_lossy()),"kind":kind,"size":m.len(),"changed":m.mtime(),"mode":format!("{:o}", m.permissions().mode() & 0o7777),"owner":m.uid(),"group":m.gid()}))
}
/// Written next to it first, so a file is either the old one or the new one.
pub fn replace(path: &Path, data: &[u8]) -> Result<(), String> {
    let near = path.with_file_name(format!(".{}.{}", path.file_name().ok_or("That is not a file.")?.to_string_lossy(), std::process::id()));
    let old = fs::metadata(path).ok();
    let done = (|| { let mut f = fs::File::create(&near)?; f.write_all(data)?; f.sync_all()?; if let Some(m) = &old { fs::set_permissions(&near, m.permissions())?; let _ = std::os::unix::fs::chown(&near, Some(m.uid()), Some(m.gid())); } fs::rename(&near, path) })();
    if done.is_err() { let _ = fs::remove_file(&near); }
    done.map_err(fault)
}
fn search(root: &Path, name: &str, inside: &str, most: usize) -> Vec<Value> {
    let (name, inside) = (name.to_lowercase(), inside.to_lowercase());
    let (mut found, mut open, mut seen) = (vec![], std::collections::VecDeque::from([root.to_path_buf()]), 0);
    while let Some(dir) = open.pop_front() {
        for e in fs::read_dir(dir).into_iter().flatten().flatten() {
            seen += 1;
            if found.len() >= most || seen > 60000 { return found }
            let (path, Ok(kind)) = (e.path(), e.file_type()) else { continue };
            let own = e.file_name().to_string_lossy().to_lowercase();
            if kind.is_dir() { if !["node_modules", ".git", "proc", "sys", "dev", "__pycache__"].contains(&own.as_str()) { open.push_back(path.clone()) } }
            if !name.is_empty() && !own.contains(&name) { continue }
            if inside.is_empty() { if let Ok(v) = about(&path) { found.push(v) } continue }
            if !kind.is_file() || e.metadata().map(|m| m.len() > 2 << 20).unwrap_or(true) { continue }
            let Ok(data) = fs::read(&path) else { continue };
            if data.iter().take(1000).any(|b| *b == 0) { continue }
            for (n, line) in String::from_utf8_lossy(&data).lines().enumerate().filter(|(_, l)| l.to_lowercase().contains(&inside)).take(5) {
                found.push(json!({"path":path,"line":n + 1,"text":line.trim().chars().take(240).collect::<String>()}));
            }
        }
    }
    found
}

pub fn answer(name: &str, p: &Value) -> Answer {
    if name == "search" { return Ok(json!(search(&place(p["folder"].as_str().unwrap_or("~")), p["name"].as_str().unwrap_or(""), p["text"].as_str().unwrap_or(""), p["most"].as_u64().unwrap_or(60).min(500) as usize))) }
    let path = place(text(p, "path")?);
    match name {
        "list" => {
            let mut all: Vec<Value> = fs::read_dir(&path).map_err(fault)?.flatten().filter_map(|e| about(&e.path()).ok()).collect();
            all.sort_by_key(|v| (v["kind"] != "folder", v["name"].as_str().unwrap_or("").to_lowercase()));
            Ok(json!(all))
        }
        "about" => about(&path),
        "read" => {
            let mut f = fs::File::open(&path).map_err(fault)?;
            f.seek(SeekFrom::Start(p["from"].as_u64().unwrap_or(0))).map_err(fault)?;
            let mut data = vec![]; f.take(p["most"].as_u64().unwrap_or(200_000).min(1 << 20)).read_to_end(&mut data).map_err(fault)?;
            if data.contains(&0) { return Err("It is not a text file.".into()) }
            Ok(json!({"text":String::from_utf8_lossy(&data),"size":fs::metadata(&path).map(|m| m.len()).unwrap_or(0)}))
        }
        "write" => {
            let new = p["text"].as_str().ok_or("'text' is missing")?;
            if let Some(d) = path.parent() { fs::create_dir_all(d).map_err(fault)? }
            if p["append"] == true { fs::OpenOptions::new().append(true).create(true).open(&path).and_then(|mut f| f.write_all(new.as_bytes())).map_err(fault)? } else { replace(&path, new.as_bytes())? }
            about(&path)
        }
        "folder" => { fs::create_dir_all(&path).map_err(fault)?; about(&path) }
        "move" => { let to = place(text(p, "to")?); if to.exists() { return Err("There is already something with that name.".into()) } fs::rename(&path, &to).map_err(fault)?; about(&to) }
        "copy" => { let to = place(text(p, "to")?); if to.exists() { return Err("There is already something with that name.".into()) } let s = std::process::Command::new("cp").arg("-a").arg(&path).arg(&to).status().map_err(fault)?; if s.success() { about(&to) } else { Err("It could not be copied.".into()) } }
        "remove" => {
            let m = fs::symlink_metadata(&path).map_err(fault)?;
            if path == Path::new(HOME) || path.components().count() < 3 { return Err("This folder belongs to the system.".into()) }
            (if m.is_dir() { fs::remove_dir_all(&path) } else { fs::remove_file(&path) }).map_err(fault)?;
            Ok(json!(true))
        }
        "mode" => { let mode = u32::from_str_radix(text(p, "mode")?, 8).ok().filter(|m| *m <= 0o1777).ok_or("The mode is a number such as 644.")?; fs::set_permissions(&path, fs::Permissions::from_mode(mode)).map_err(fault)?; about(&path) }
        _ => Err(format!("There is no 'file.{name}'.")),
    }
}
