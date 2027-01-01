//! Pictures: those of the programs in the dock, folders a person gave a colour, a sign or a label, and what the device around
//! this system draws for it (`look`, `style` and `thumb` ask it over the same socket as `dot ocr`).
use crate::draw::{Letters, Look};
use serde_json::{json, Value};
use std::collections::HashMap;
use std::io::{BufRead, BufReader, Read, Write};
use std::path::{Path, PathBuf};
use tiny_skia::{FilterQuality, Pixmap, PixmapPaint, Transform};

type Word<T> = Result<T, String>;
fn fault(e: impl std::fmt::Display) -> String { e.to_string() }
const OWN: &str = "/home/dot/.dot/icons";
/// Where every program looks for pictures by their name.
const FOLDERS: &str = "/home/dot/.local/share/icons/Dot/256x256/places";

/// The pictures of programs, each read once. One the app has made for a program it did not know comes before ours.
#[derive(Default)]
pub struct Icons(HashMap<(String, u32), Option<Pixmap>>, Option<std::time::SystemTime>);
impl Icons {
    /// The app may have made new ones.
    pub fn forget(&mut self) { self.0.clear() }
    /// Whether the app has sent others since the last time.
    pub fn news(&mut self) -> bool { let now = std::fs::metadata(format!("{OWN}/.manifest")).and_then(|m| m.modified()).ok(); let new = now != self.1; if new { self.1 = now; self.0.clear() } new }
    /// Lays it on so that its tile fills the square. Says whether there was one.
    pub fn put(&mut self, p: &mut Pixmap, id: &str, name: &str, x: f32, y: f32, s: f32) -> bool {
        // The tile takes 448 of 512, the rest is its shadow.
        let whole = s * 512.0 / 448.0; let size = [32u32, 48, 64, 96, 128, 256].into_iter().find(|v| *v as f32 >= whole).unwrap_or(256);
        let one = self.0.entry((format!("{id}/{name}"), size)).or_insert_with(|| {
            let read = |f: String| Pixmap::decode_png(&std::fs::read(f).ok()?).ok(); let safe = |n: &str| !n.is_empty() && !n.contains('/');
            Some(id).filter(|n| safe(n)).and_then(|n| read(format!("{OWN}/{n}.png"))).or_else(|| [name, id].into_iter().filter(|n| safe(n)).find_map(|n| read(format!("/usr/share/icons/Dot/{size}x{size}/apps/{n}.png"))))
        });
        let Some(one) = one else { return false }; let share = whole / one.width() as f32; let edge = (whole - s) / 2.0;
        p.draw_pixmap(0, 0, one.as_ref(), &PixmapPaint { quality: if share == 1.0 { FilterQuality::Nearest } else { FilterQuality::Bicubic }, ..Default::default() }, Transform::from_scale(share, share).post_translate((x - edge).round(), (y - edge).round()), None); true
    }
}

fn entry(folder: &Path) -> HashMap<String, String> { std::fs::read_to_string(folder.join(".directory")).unwrap_or_default().lines().filter_map(|l| l.split_once('=')).map(|(k, v)| (k.trim().into(), v.trim().into())).collect() }
/// Draws a folder: `hue` and `sign` are names from /usr/share/dot/folders, the label is written on its front.
fn draw(hue: &str, sign: &str, label: &str, size: u32) -> Word<Pixmap> {
    if !hue.chars().all(|c| c.is_ascii_lowercase()) { return Err("There is no such colour.".into()) }
    let mut svg = std::fs::read_to_string(format!("/usr/share/dot/folders/{hue}-large.svg")).map_err(|_| "There is no such colour.")?;
    if !sign.is_empty() {
        let all: Value = serde_json::from_str(&std::fs::read_to_string("/usr/share/dot/folders/signs.json").map_err(fault)?).map_err(fault)?;
        let one = all[sign].as_str().ok_or("There is no such sign.")?; let (y, scale) = if label.is_empty() { (304.0, 1.5) } else { (268.0, 1.1) };
        let paint = |c: &str, a: &str| one.replace("@C", c).replace("@A", a);
        svg = svg.replace("</svg>", &format!("<g transform=\"translate(256 {}) scale({scale})\">{}</g><g transform=\"translate(256 {y}) scale({scale})\">{}</g></svg>", y + 4.0, paint("#000000", "0.22"), paint("#FFFFFF", "0.95")));
    }
    let t = resvg::usvg::Tree::from_data(svg.as_bytes(), &Default::default()).map_err(fault)?; let mut p = Pixmap::new(size, size).ok_or("too large")?;
    let s = size as f32 / 512.0; resvg::render(&t, Transform::from_scale(s, s), &mut p.as_mut());
    if !label.is_empty() {
        let l = Letters::load(); let high = 56.0 * s; let most = 380.0 * s; let wide = l.wide(label, high).min(most); let y = if sign.is_empty() { 304.0 } else { 376.0 } * s;
        l.put(&mut p, label, 256.0 * s - wide / 2.0, y, high, most + 1.0, tiny_skia::Color::WHITE);
    }
    Ok(p)
}
/// `dot-shell folder <path> <hue> <sign> <label>`: `-` stands for none. With no hue it gets back the look it was born with.
pub fn folder(words: &[String]) -> Word<()> {
    let get = |i: usize| words.get(i).map(|w| w.trim()).filter(|w| *w != "-").unwrap_or(""); let path = std::fs::canonicalize(get(0)).map_err(fault)?; if !path.is_dir() { return Err("This is not a folder.".into()) }
    let (hue, sign, label) = (get(1), get(2), get(3).chars().filter(|c| !c.is_control()).take(24).collect::<String>()); let file = path.join(".directory"); let old = entry(&path);
    // A picture of ours that nobody uses any more goes; anything else in the file stays as it is.
    let at = |n: &str| PathBuf::from(format!("{FOLDERS}/{n}.png")); if let Some(n) = old.get("Icon").filter(|n| n.starts_with("dot-folder-") && !n.contains('/')) { let _ = std::fs::remove_file(at(n)); }
    let mut kept: Vec<String> = std::fs::read_to_string(&file).unwrap_or_default().lines().filter(|l| !["Icon=", "X-Dot-Hue=", "X-Dot-Sign=", "X-Dot-Label="].iter().any(|k| l.starts_with(k))).map(String::from).collect();
    if hue.is_empty() { kept.retain(|l| !l.trim().is_empty()); return if kept.len() <= 1 { let _ = std::fs::remove_file(&file); touch(&path) } else { std::fs::write(&file, kept.join("\n") + "\n").map_err(fault) } }
    std::fs::create_dir_all(FOLDERS).map_err(fault)?;
    let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_millis()).unwrap_or(0); let name = format!("dot-folder-{hue}-{}-{now}", if sign.is_empty() { "plain" } else { sign });
    std::fs::write(at(&name), draw(hue, sign, &label, 256)?.encode_png().map_err(fault)?).map_err(fault)?;
    if !kept.iter().any(|l| l.trim() == "[Desktop Entry]") { kept.insert(0, "[Desktop Entry]".into()) } let line = kept.iter().position(|l| l.trim() == "[Desktop Entry]").unwrap_or(0) + 1;
    for l in [format!("X-Dot-Label={label}"), format!("X-Dot-Sign={sign}"), format!("X-Dot-Hue={hue}"), format!("Icon={name}")] { kept.insert(line, l) }
    std::fs::write(&file, kept.join("\n") + "\n").map_err(fault)?; touch(&path)
}
/// File managers look at a folder again when it has changed.
fn touch(path: &Path) -> Word<()> {
    let now = |p: &Path| std::fs::File::open(p).and_then(|f| f.set_times(std::fs::FileTimes::new().set_modified(std::time::SystemTime::now()))); if let Some(p) = path.parent() { let _ = now(p); } now(path).map_err(fault)
}
/// `dot-shell folders <path>`: the folders in it that do not look like the others, one JSON object per line.
pub fn folders(path: &str) {
    for e in std::fs::read_dir(path).into_iter().flatten().flatten().filter(|e| e.path().join(".directory").is_file()).take(200) {
        let t = entry(&e.path()); let get = |k: &str| t.get(k).cloned().unwrap_or_default(); let icon = get("Icon"); let png = Some(&icon).filter(|n| n.starts_with("dot-folder-") && !n.contains('/')).and_then(|n| std::fs::read(format!("{FOLDERS}/{n}.png")).ok()).filter(|d| d.len() < 400_000).map(|d| crate::programs::base64(&d));
        println!("{}", json!({"name":e.file_name().to_string_lossy(),"icon":if png.is_some() { "" } else { icon.as_str() },"png":png,"hue":get("X-Dot-Hue"),"sign":get("X-Dot-Sign"),"label":get("X-Dot-Label")}))
    }
}
/// Folders with a purpose of their own look like it from the start. One that somebody has changed is left alone.
pub fn known() {
    let config = Path::new("/home/dot/.config"); let first = |to: &str, text: String| { let f = config.join(to); if !f.exists() && !text.is_empty() { let _ = std::fs::create_dir_all(f.parent().unwrap()).and_then(|_| std::fs::write(f, text)); } };
    for f in ["libfm/libfm.conf", "pcmanfm/default/pcmanfm.conf"] { first(f, std::fs::read_to_string(format!("/usr/share/dot/xdg/{f}")).unwrap_or_default()) }
    first("user-dirs.dirs", [("DESKTOP", "Desktop"), ("DOWNLOAD", "Downloads"), ("DOCUMENTS", "Documents"), ("PICTURES", "Pictures"), ("MUSIC", "Music"), ("VIDEOS", "Videos"), ("PUBLICSHARE", "Public"), ("TEMPLATES", "Templates")].iter().map(|(k, n)| format!("XDG_{k}_DIR=\"$HOME/{n}\"\n")).collect());
    for (name, icon) in [("Projects", "folder-projects"), ("Workspace", "folder-workspace"), ("Shared", "folder-publicshare"), ("Artifacts", "folder-artifacts")] {
        let dir = Path::new("/home/dot").join(name); let file = dir.join(".directory"); if dir.is_dir() && !file.exists() { let _ = std::fs::write(file, format!("[Desktop Entry]\nIcon={icon}\n")); }
    }
}

fn plain(text: &str) -> Vec<u8> {
    let (mut out, mut bits, mut have) = (Vec::with_capacity(text.len() * 3 / 4), 0u32, 0);
    for c in text.bytes() { let v = match c { b'A'..=b'Z' => c - b'A', b'a'..=b'z' => c - b'a' + 26, b'0'..=b'9' => c - b'0' + 52, b'+' => 62, b'/' => 63, _ => continue }; bits = bits << 6 | v as u32; have += 6; if have >= 8 { have -= 8; out.push((bits >> have) as u8) } } out
}
fn ask(method: &str, params: Value, seconds: u64) -> Word<String> {
    let mut line = std::os::unix::net::UnixStream::connect("/run/dot/host.sock").map_err(|_| "The app does not listen.")?; line.set_read_timeout(Some(std::time::Duration::from_secs(seconds))).map_err(fault)?;
    writeln!(line, "{}", json!({"method":method,"params":params})).map_err(fault)?; let mut back = String::new(); BufReader::new(line).take(2 << 20).read_line(&mut back).map_err(fault)?;
    let back: Value = serde_json::from_str(&back).map_err(|_| "The app went away.")?; match back["error"].as_str() { Some(e) => Err(e.into()), None => Ok(back["result"].as_str().unwrap_or("").into()) }
}
/// `look <file>` shows it on the device, `style <folder>` lets the person choose how it looks, `thumb <in> <out> <size>` draws a small picture.
pub fn device(what: &str, words: &[String]) -> Word<()> {
    let path = std::fs::canonicalize(words.first().ok_or("Which one?")?).map_err(fault)?; let mut p = json!({"path":path});
    if what != "thumb" { return ask(what, p, 60).map(|_| ()) }
    let out = words.get(1).ok_or("Where to?")?; p["size"] = json!(words.get(2).and_then(|s| s.parse::<u32>().ok()).unwrap_or(128).clamp(32, 256));
    let d = plain(&ask("thumb", p, 40)?); if d.len() < 64 { return Err("There is no picture of it.".into()) } std::fs::write(out, d).map_err(fault)
}
/// The bright line and the shade of what floats: a dock or a launcher.
pub fn glass(p: &mut Pixmap, x: f32, y: f32, w: f32, h: f32, r: f32, look: Look) {
    use crate::draw::{fill, line, round, within}; let c = |r: u8, g: u8, b: u8, a: u8| tiny_skia::Color::from_rgba8(r, g, b, a);
    let body = round(x, y, w, h, r); fill(p, &body, if look.dark { c(0x2C, 0x2C, 0x2F, 0xE6) } else { c(0xFD, 0xFC, 0xFA, 0xE6) });
    // Each takes one whole row of dots.
    line(p, &within(x, y, w, h, r, 1.5), if look.dark { c(255, 255, 255, 0x1F) } else { c(255, 255, 255, 0xD0) }, 1.0);
    line(p, &within(x, y, w, h, r, 0.5), if look.dark { c(0, 0, 0, 0x70) } else { c(0, 0, 0, 0x20) }, 1.0);
}
#[cfg(test)]
mod tests { use super::*;
    #[test] fn there_and_back() { for d in [&b"a"[..], b"ab", b"abc", &[0, 255, 128, 7]] { assert_eq!(plain(&crate::programs::base64(d)), d) } }
}
