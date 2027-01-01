//! Reads lines of `drawing.svg <tab> picture.png <tab> size` and draws each of them, on all cores.
use std::io::Read;
use std::sync::atomic::{AtomicUsize, Ordering};
fn one(line: &str) -> Result<(), String> {
    let f: Vec<&str> = line.split('\t').collect(); let [from, to, size] = f[..] else { return Err(format!("not three parts: {line}")) };
    let size: u32 = size.parse().map_err(|_| "no size")?; let data = std::fs::read(from).map_err(|e| format!("{from}: {e}"))?;
    let tree = resvg::usvg::Tree::from_data(&data, &Default::default()).map_err(|e| format!("{from}: {e}"))?;
    // Small ones are drawn four times as large and then made smaller, which keeps thin edges even.
    let more = if size <= 64 { 4 } else { 2 }; let big = size * more; let scale = big as f32 / tree.size().width();
    let mut p = tiny_skia::Pixmap::new(big, big).ok_or("too large")?; resvg::render(&tree, tiny_skia::Transform::from_scale(scale, scale), &mut p.as_mut());
    let mut out = tiny_skia::Pixmap::new(size, size).ok_or("too large")?; let (src, n) = (p.data().to_vec(), (more * more) as u32);
    for y in 0..size { for x in 0..size { for c in 0..4 { let mut sum = 0u32; for j in 0..more { for i in 0..more { sum += src[(((y * more + j) * big + x * more + i) * 4 + c) as usize] as u32 } } out.data_mut()[((y * size + x) * 4 + c) as usize] = ((sum + n / 2) / n) as u8 } } }
    if let Some(d) = std::path::Path::new(to).parent() { std::fs::create_dir_all(d).map_err(|e| e.to_string())? }
    std::fs::write(to, out.encode_png().map_err(|e| e.to_string())?).map_err(|e| format!("{to}: {e}"))
}
fn main() {
    let mut text = String::new(); std::io::stdin().read_to_string(&mut text).unwrap(); let lines: Vec<&str> = text.lines().filter(|l| !l.is_empty()).collect();
    let (next, bad) = (AtomicUsize::new(0), AtomicUsize::new(0)); let cores = std::thread::available_parallelism().map(|n| n.get()).unwrap_or(4).saturating_sub(2).max(1);
    std::thread::scope(|s| for _ in 0..cores { s.spawn(|| while let Some(l) = lines.get(next.fetch_add(1, Ordering::Relaxed)) { if let Err(e) = one(l) { eprintln!("{e}"); bad.fetch_add(1, Ordering::Relaxed); } }); });
    std::process::exit(if bad.load(Ordering::Relaxed) > 0 { 1 } else { 0 })
}
