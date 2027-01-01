//! `dot-shell programs <language> <size>`: the programs with a window, one JSON object per line, each with its own picture.
use serde_json::json;
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use tiny_skia::{Pixmap, Transform};

pub fn base64(d: &[u8]) -> String {
    const T: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"; let mut s = String::with_capacity(d.len() * 4 / 3 + 4);
    for c in d.chunks(3) { let v = (c[0] as u32) << 16 | (*c.get(1).unwrap_or(&0) as u32) << 8 | *c.get(2).unwrap_or(&0) as u32; for i in 0..4 { s.push(if i <= c.len() { T[(v >> (18 - 6 * i) & 63) as usize] as char } else { '=' }) } } s
}
/// XPM, the oldest kind of picture that is still around: X11's own programs bring nothing else.
fn xpm(text: &str) -> Option<Pixmap> {
    let rows: Vec<&str> = text.split('"').skip(1).step_by(2).collect(); let n: Vec<usize> = rows.first()?.split_whitespace().take(4).filter_map(|v| v.parse().ok()).collect(); let [w, h, count, each] = n[..] else { return None };
    let mut table = HashMap::new();
    for r in rows.get(1..=count)? { let key = r.get(..each)?; let mut f = r.get(each..)?.split_whitespace(); f.by_ref().find(|k| *k == "c")?; let c = f.next()?; let v = c.strip_prefix('#').and_then(|x| { let s = x.len() / 3; let one = |i: usize| u32::from_str_radix(x.get(i * s..i * s + s)?, 16).ok().map(|v| if s == 1 { v * 17 } else { v >> (4 * (s - 2)) } as u8); Some([one(0)?, one(1)?, one(2)?, 255]) }).unwrap_or(match c.to_lowercase().as_str() { "none" => [0; 4], "white" => [255; 4], "black" => [0, 0, 0, 255], _ => [128, 128, 128, 255] }); table.insert(key, v); }
    let mut p = Pixmap::new(w as u32, h as u32)?;
    for y in 0..h { let r = rows.get(1 + count + y)?; for x in 0..w { let v = table.get(r.get(x * each..x * each + each)?)?; p.pixels_mut()[y * w + x] = tiny_skia::ColorU8::from_rgba(v[0], v[1], v[2], v[3]).premultiply() } } Some(p)
}
fn picture(file: &Path, size: u32) -> Option<Vec<u8>> {
    let d = std::fs::read(file).ok()?;
    let p = match file.extension()?.to_str()? { "png" => return if d.len() < 300_000 { Some(d) } else { None }, "xpm" => xpm(&String::from_utf8_lossy(&d))?,
        "svg" => { let t = resvg::usvg::Tree::from_data(&d, &Default::default()).ok()?; let s = size as f32 / t.size().width().max(t.size().height()); let mut p = Pixmap::new(size, size)?; resvg::render(&t, Transform::from_scale(s, s).post_translate((size as f32 - t.size().width() * s) / 2.0, (size as f32 - t.size().height() * s) / 2.0), &mut p.as_mut()); p } _ => return None };
    p.encode_png().ok()
}
/// Every picture by its name. The best one is a drawing without a size, then the largest up to four times what is needed.
fn index(size: u32) -> HashMap<String, (u32, PathBuf)> {
    let mut all = HashMap::new();
    let mut walk = |root: &str, rank: u32| { let mut open = vec![PathBuf::from(root)]; while let Some(dir) = open.pop() { for e in std::fs::read_dir(dir).into_iter().flatten().flatten() { let p = e.path(); let Ok(kind) = e.file_type() else { continue }; if kind.is_dir() { if !["cursors", "actions", "mimetypes", "emblems", "emotes", "ui"].contains(&e.file_name().to_string_lossy().as_ref()) { open.push(p) } continue }
        let (Some(name), Some(ext)) = (p.file_stem().map(|n| n.to_string_lossy().into_owned()), p.extension().and_then(|x| x.to_str())) else { continue }; let full = p.to_string_lossy(); let dots = full.split('/').find_map(|s| s.split('x').next().filter(|_| s.contains('x')).and_then(|n| n.parse::<u32>().ok())).unwrap_or(0);
        let good = match ext { "svg" => 900, "png" => if dots >= size { 800 - dots.min(700) / 4 } else { 200 + dots }, "xpm" => 100, _ => continue } * 10 + rank; if all.get(&name).is_none_or(|(g, _): &(u32, PathBuf)| *g < good) { all.insert(name, (good, p)); } } } };
    walk("/usr/share/pixmaps", 0); walk("/usr/share/icons/Adwaita", 1); for e in std::fs::read_dir("/usr/share/icons").into_iter().flatten().flatten() { let n = e.file_name(); if n != "Adwaita" && n != "hicolor" && n != "Dot" { walk(&e.path().to_string_lossy(), 2) } } walk("/usr/share/icons/hicolor", 3); walk("/home/dot/.local/share/icons", 4); all
}
pub fn list(language: &str, size: u32) {
    let short = language.split('_').next().unwrap_or(""); let pictures = index(size); let mut known = std::collections::HashSet::new();
    for dir in ["/home/dot/.local/share/applications", "/usr/local/share/applications", "/usr/share/applications"] { for e in std::fs::read_dir(dir).into_iter().flatten().flatten() {
        let path = e.path(); if path.extension().is_none_or(|x| x != "desktop") { continue } let id = path.file_stem().unwrap().to_string_lossy().into_owned(); let Ok(t) = std::fs::read_to_string(&path) else { continue };
        // The first file with a name counts, also when it only says that the program is not to be shown.
        if !known.insert(id.clone()) { continue } let t = t.split("\n[Desktop Action").next().unwrap_or("");
        let plain = |k: &str| t.lines().find_map(|l| l.strip_prefix(k)?.strip_prefix('=')).map(|v| v.trim().to_string()).unwrap_or_default(); let own = |k: &str| { let a = plain(&format!("{k}[{language}]")); if !a.is_empty() { return a } let b = plain(&format!("{k}[{short}]")); if b.is_empty() { plain(k) } else { b } };
        if plain("NoDisplay") == "true" || plain("Hidden") == "true" || plain("Exec").is_empty() || plain("Type") != "Application" && !plain("Type").is_empty() { continue }
        let name = plain("Icon"); let found = if name.starts_with('/') { Some((PathBuf::from(&name), false)) } else { let stem = name.trim_end_matches(".png").trim_end_matches(".svg").trim_end_matches(".xpm"); pictures.get(stem).map(|p| (p.1.clone(), false)).or_else(|| pictures.get(&format!("{stem}-symbolic")).map(|p| (p.1.clone(), true))) };
        let shape = found.as_ref().is_some_and(|f| f.1); let png = found.and_then(|f| picture(&f.0, size)).map(|d| base64(&d)); let exec = plain("Exec"); let first = exec.split_whitespace().find(|w| !w.contains('=') && *w != "env").unwrap_or("").trim_matches('"').rsplit('/').next().unwrap_or("").to_string();
        println!("{}", json!({"id":id,"name":own("Name"),"kind":own("GenericName"),"about":own("Comment"),"groups":plain("Categories").split(';').filter(|g| !g.is_empty()).collect::<Vec<_>>(),"class":plain("StartupWMClass"),"program":first,"icon":name,"types":plain("MimeType").split(';').filter(|t| !t.is_empty()).take(12).collect::<Vec<_>>(),"opens":!plain("MimeType").is_empty() || exec.contains("%f") || exec.contains("%F") || exec.contains("%u") || exec.contains("%U"),"shape":shape,"png":png}));
    } }
}
#[cfg(test)]
mod tests { use super::*;
    #[test] fn sixty_four() { assert_eq!(base64(b"a"), "YQ=="); assert_eq!(base64(b"ab"), "YWI="); assert_eq!(base64(b"abc"), "YWJj") }
    #[test] fn old_picture() { let p = xpm("x = {\"2 1 2 1\", \". c none\", \"# c #ff0000\", \".#\"};").unwrap(); assert_eq!(p.pixels()[0].alpha(), 0); assert_eq!(p.pixels()[1].red(), 255) }
}
