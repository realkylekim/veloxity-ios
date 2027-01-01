//! Everything that is drawn. It is drawn once and kept by the X server; a still desktop costs nothing.
use ab_glyph::{Font, FontVec, PxScale, ScaleFont};
use tiny_skia::{Color, FillRule, GradientStop, LinearGradient, Paint, Path, PathBuilder, Pixmap, Point, Rect, SpreadMode, Stroke, Transform};

#[derive(Clone, Copy, PartialEq)]
pub struct Look { pub dark: bool, pub touch: bool }
fn rgb(v: u32, a: f32) -> Color { Color::from_rgba((v >> 16 & 255) as f32 / 255.0, (v >> 8 & 255) as f32 / 255.0, (v & 255) as f32 / 255.0, a).unwrap() }
impl Look {
    fn pick(self, dark: u32, light: u32) -> Color { rgb(if self.dark { dark } else { light }, 1.0) }
    pub fn ground(self) -> Color { self.pick(0x161616, 0xE9E7E3) }
    pub fn face(self) -> Color { self.pick(0x242425, 0xFBFAF8) }
    pub fn line(self) -> Color { self.pick(0x3A3A3B, 0xD6D3CD) }
    pub fn ink(self) -> Color { self.pick(0xF1EFEB, 0x1D1C1A) }
    pub fn faint(self) -> Color { self.pick(0x9C9994, 0x75716B) }
    pub fn accent(self) -> Color { rgb(0xE5673A, 1.0) }
    pub fn bar(self) -> u16 { if self.touch { 40 } else { 30 } }
    pub fn head(self) -> u16 { if self.touch { 46 } else { 34 } }
    pub fn dock(self) -> u16 { if self.touch { 76 } else { 60 } }
    pub fn tile(self) -> f32 { if self.touch { 54.0 } else { 42.0 } }
}
pub fn fill(p: &mut Pixmap, path: &Path, c: Color) { let mut paint = Paint::default(); paint.set_color(c); paint.anti_alias = true; p.fill_path(path, &paint, FillRule::Winding, Transform::identity(), None); }
pub fn line(p: &mut Pixmap, path: &Path, c: Color, width: f32) { let mut paint = Paint::default(); paint.set_color(c); paint.anti_alias = true; p.stroke_path(path, &paint, &Stroke { width, line_cap: tiny_skia::LineCap::Round, line_join: tiny_skia::LineJoin::Round, ..Default::default() }, Transform::identity(), None); }
pub fn path(f: impl FnOnce(&mut PathBuilder)) -> Path { let mut b = PathBuilder::new(); f(&mut b); b.finish().unwrap_or_else(|| PathBuilder::from_rect(Rect::from_xywh(0.0, 0.0, 0.1, 0.1).unwrap())) }
/// Corners that begin to turn early, the way the app's own surfaces do.
pub fn round(x: f32, y: f32, w: f32, h: f32, r: f32) -> Path { within(x, y, w, h, r, 0.0) }
/// The same outline `d` further in. It turns where the outer one turns, so that lines side by side never cross.
pub fn within(x: f32, y: f32, w: f32, h: f32, r: f32, d: f32) -> Path {
    let r = r.min(w / 2.0).min(h / 2.0); let e = ((r * 1.28).min(w / 2.0).min(h / 2.0) - d).max(0.0); let k = (r * 0.18 - d * 0.18).max(0.0); let (x, y, w, h) = (x + d, y + d, w - d * 2.0, h - d * 2.0);
    path(|b| {
        b.move_to(x + w / 2.0, y); b.line_to(x + w - e, y); b.cubic_to(x + w - k, y, x + w, y + k, x + w, y + e);
        b.line_to(x + w, y + h - e); b.cubic_to(x + w, y + h - k, x + w - k, y + h, x + w - e, y + h);
        b.line_to(x + e, y + h); b.cubic_to(x + k, y + h, x, y + h - k, x, y + h - e);
        b.line_to(x, y + e); b.cubic_to(x, y + k, x + k, y, x + e, y); b.close()
    })
}
/// The three petals of Veloxity. `size` is their height, and they grow from the point at the bottom.
pub fn petals(p: &mut Pixmap, x: f32, y: f32, size: f32, colors: [Color; 3]) {
    for (turn, long, c) in [(-42.0f32, 0.86, colors[0]), (0.0, 1.0, colors[1]), (42.0, 0.98, colors[2])] {
        let (h, w) = (size * long, size * 0.2);
        let leaf = path(|b| { b.move_to(0.0, 0.0); b.cubic_to(-w * 0.55, -h * 0.35, -w, -h * 0.55, -w, -h + w); b.cubic_to(-w, -h + w * 0.42, -w * 0.55, -h, 0.0, -h); b.cubic_to(w * 0.55, -h, w, -h + w * 0.42, w, -h + w); b.cubic_to(w, -h * 0.55, w * 0.55, -h * 0.35, 0.0, 0.0); b.close() });
        let mut paint = Paint::default(); paint.set_color(c); paint.anti_alias = true;
        p.fill_path(&leaf, &paint, FillRule::Winding, Transform::from_rotate(turn).post_translate(x, y), None);
    }
}
pub fn wallpaper(w: u16, h: u16, look: Look) -> Pixmap {
    let mut p = Pixmap::new(w as u32, h as u32).unwrap(); p.fill(look.ground());
    let (wf, hf) = (w as f32, h as f32);
    let shade = LinearGradient::new(Point::from_xy(0.0, 0.0), Point::from_xy(wf * 0.4, hf), if look.dark { vec![GradientStop::new(0.0, rgb(0x1E1D1D, 1.0)), GradientStop::new(1.0, rgb(0x121212, 1.0))] } else { vec![GradientStop::new(0.0, rgb(0xF2F0EC, 1.0)), GradientStop::new(1.0, rgb(0xDFDBD4, 1.0))] }, SpreadMode::Pad, Transform::identity());
    if let Some(shader) = shade { let paint = Paint { shader, ..Default::default() }; p.fill_rect(Rect::from_xywh(0.0, 0.0, wf, hf).unwrap(), &paint, Transform::identity(), None); }
    // Large, low and off the middle: there to be recognised, not to be read behind windows.
    let size = hf.max(wf * 0.62) * 0.92;
    let c = if look.dark { [rgb(0x3A231B, 0.75), rgb(0x57301F, 0.7), rgb(0x8A4426, 0.72)] } else { [rgb(0xE8CDBF, 0.75), rgb(0xE9B79E, 0.7), rgb(0xE79670, 0.72)] };
    petals(&mut p, wf * 0.64, hf * 1.06, size, c);
    p
}

pub struct Letters(Vec<FontVec>);
impl Letters {
    /// Inter first, then whatever is there for the scripts it does not know.
    pub fn load() -> Self {
        let mut all: Vec<std::path::PathBuf> = vec![]; let mut open = vec![std::path::PathBuf::from("/usr/share/fonts")];
        while let Some(d) = open.pop() { for e in std::fs::read_dir(d).into_iter().flatten().flatten() { let p = e.path(); if p.is_dir() { open.push(p) } else if p.extension().is_some_and(|x| x == "ttf" || x == "otf" || x == "ttc") { all.push(p) } } }
        let rank = |p: &std::path::PathBuf| { let n = p.file_name().map(|n| n.to_string_lossy().to_lowercase()).unwrap_or_default(); if n.contains("italic") || n.contains("mono") { 9 } else if n.starts_with("intervariable") || n == "inter-medium.otf" || n == "inter-medium.ttf" { 0 } else if n.starts_with("inter-regular") || n == "inter.ttc" { 1 } else if n.contains("cjk") || n.contains("han") || n.contains("wqy") || n.contains("droidsansfallback") { 2 } else { 5 } };
        all.sort_by_key(|p| (rank(p), p.clone()));
        let mut fonts = vec![]; let mut had = [false; 3];
        for p in all { let r = rank(&p); if r > 2 || (r < 2 && had[0]) || had[r] { continue } if let Ok(f) = std::fs::read(&p).map_err(|_| ()).and_then(|d| FontVec::try_from_vec_and_index(d, 0).map_err(|_| ())) { fonts.push(f); had[r.min(2)] = true; if r < 2 { had[0] = true } } }
        Self(fonts)
    }
    fn font(&self, c: char) -> Option<&FontVec> { self.0.iter().find(|f| f.glyph_id(c).0 != 0).or(self.0.first()) }
    pub fn wide(&self, t: &str, size: f32) -> f32 { t.chars().filter_map(|c| { let f = self.font(c)?.as_scaled(PxScale::from(size * 1.2)); Some(f.h_advance(f.glyph_id(c))) }).sum() }
    /// `y` is the middle of the line. What does not fit ends in an ellipsis.
    pub fn put(&self, p: &mut Pixmap, t: &str, x: f32, y: f32, size: f32, most: f32, c: Color) {
        let mut text = t.to_string();
        if self.wide(t, size) > most { while !text.is_empty() && self.wide(&(text.clone() + "…"), size) > most { text.pop(); } text = text.trim_end().to_string() + "…"; }
        let (w, h) = (p.width() as i32, p.height() as i32); let ink = c.to_color_u8(); let mut x = x;
        for c in text.chars() {
            let Some(font) = self.font(c) else { continue }; let f = font.as_scaled(PxScale::from(size * 1.2));
            let id = f.glyph_id(c); let base = y + size * 0.365;
            if let Some(o) = f.outline_glyph(id.with_scale_and_position(PxScale::from(size * 1.2), ab_glyph::point(x, base))) {
                let b = o.px_bounds(); let data = p.data_mut();
                o.draw(|dx, dy, a| { let (px, py) = (b.min.x as i32 + dx as i32, b.min.y as i32 + dy as i32); if px < 0 || py < 0 || px >= w || py >= h { return }
                    let i = (py * w + px) as usize * 4; let a = a.min(1.0) * ink.alpha() as f32 / 255.0;
                    for (k, v) in [ink.red(), ink.green(), ink.blue(), 255].into_iter().enumerate() { data[i + k] = (data[i + k] as f32 * (1.0 - a) + v as f32 * a) as u8 } });
            }
            x += f.h_advance(id);
        }
    }
}

/// The signs of the programs. One stroke, one accent, on the same tile.
pub fn sign(p: &mut Pixmap, letters: &Letters, look: Look, kind: &str, name: &str, x: f32, y: f32, s: f32) {
    fill(p, &round(x, y, s, s, s * 0.27), if look.dark { rgb(0x323233, 1.0) } else { rgb(0xFFFFFF, 1.0) });
    line(p, &round(x + 0.5, y + 0.5, s - 1.0, s - 1.0, s * 0.27), look.line(), 1.0);
    let (ink, hot, w) = (look.ink(), look.accent(), (s * 0.062).max(1.6)); let at = |a: f32, b: f32| (x + s * a, y + s * b);
    let poly = |pts: &[(f32, f32)], shut: bool| path(|b| { for (i, (a, c)) in pts.iter().enumerate() { let (px, py) = at(*a, *c); if i == 0 { b.move_to(px, py) } else { b.line_to(px, py) } } if shut { b.close() } });
    match kind {
        "terminal" => { line(p, &poly(&[(0.29, 0.34), (0.45, 0.5), (0.29, 0.66)], false), hot, w); line(p, &poly(&[(0.52, 0.66), (0.72, 0.66)], false), ink, w) }
        "files" => { line(p, &poly(&[(0.25, 0.69), (0.25, 0.32), (0.42, 0.32), (0.49, 0.4), (0.75, 0.4), (0.75, 0.69)], true), ink, w); line(p, &poly(&[(0.25, 0.51), (0.75, 0.51)], false), hot, w) }
        "editor" => { for (k, end) in [0.7, 0.58, 0.64].iter().enumerate() { line(p, &poly(&[(0.3, 0.34 + 0.16 * k as f32), (*end, 0.34 + 0.16 * k as f32)], false), if k == 1 { hot } else { ink }, w) } }
        "monitor" => line(p, &poly(&[(0.24, 0.53), (0.37, 0.53), (0.45, 0.32), (0.56, 0.7), (0.63, 0.53), (0.76, 0.53)], false), hot, w),
        _ => { let t: String = name.chars().next().unwrap_or('?').to_uppercase().collect(); let size = s * 0.46; let wide = letters.wide(&t, size); letters.put(p, &t, x + (s - wide) / 2.0, y + s / 2.0, size, s, ink) }
    }
}
