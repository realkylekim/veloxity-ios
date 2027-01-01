//! What programs in here may ask of the device around them: reading the words of a picture, the text of a PDF, or an
//! answer of the model that is loaded there anyway. They write one line to a socket, the app decides, and answers.
use crate::{event, fault, text, Answer};
use serde_json::{json, Value};
use std::collections::HashMap;
use std::io::{BufRead, BufReader, Read, Write};
use std::os::unix::net::{UnixListener, UnixStream};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Mutex;

const PLACE: &str = "/run/dot/host.sock";
static WAITING: Mutex<Option<HashMap<u64, UnixStream>>> = Mutex::new(None);
static NEXT: AtomicU64 = AtomicU64::new(1);

pub fn listen() {
    let _ = std::fs::remove_file(PLACE);
    let Ok(door) = UnixListener::bind(PLACE) else { return };
    *WAITING.lock().unwrap() = Some(HashMap::new());
    let _ = std::thread::Builder::new().stack_size(128 << 10).spawn(move || for guest in door.incoming().flatten() {
        let _ = std::thread::Builder::new().stack_size(128 << 10).spawn(move || {
            let _ = guest.set_read_timeout(Some(std::time::Duration::from_secs(5)));
            let Ok(mut out) = guest.try_clone() else { return };
            let mut line = String::new();
            if BufReader::new(guest.take(256 << 10)).read_line(&mut line).is_err() { return }
            let Ok(call) = serde_json::from_str::<Value>(&line) else { return };
            let mut all = WAITING.lock().unwrap();
            let all = all.get_or_insert_with(HashMap::new);
            // Nobody needs more at once, and the app answers one after the other.
            if all.len() >= 8 { let _ = writeln!(out, "{}", json!({"error":"Too many questions at once."})); return }
            let id = NEXT.fetch_add(1, Ordering::Relaxed);
            all.insert(id, out);
            event("host.request", json!({"id":id,"method":call["method"],"params":call["params"]}));
        });
    });
}
pub fn answer(name: &str, p: &Value) -> Answer {
    if name != "answer" { return Err(format!("There is no 'host.{name}'.")) }
    let id = p["id"].as_u64().ok_or("'id' is missing")?;
    let mut guest = WAITING.lock().unwrap().as_mut().and_then(|a| a.remove(&id)).ok_or("Nobody waits for this.")?;
    let line = match p["error"].as_str() { Some(e) => json!({"error":e}), None => json!({"result":p["result"]}) };
    writeln!(guest, "{line}").map_err(fault)?;
    Ok(json!(true))
}
/// `dot ocr picture.png`, `dot pdf paper.pdf`, `dot ask question`, with more to read on the standard input.
pub fn command(words: &[String]) -> Result<String, String> {
    let how = "dot ocr <picture> | dot pdf <file> | dot ask <question>, with text on the standard input if there is some";
    let (method, rest) = words.split_first().ok_or(how)?;
    let params = match method.as_str() {
        "ocr" | "pdf" => { let path = std::fs::canonicalize(rest.first().ok_or(how)?).map_err(fault)?; json!({"path":path}) }
        "ask" => {
            let mut more = String::new();
            if unsafe { libc::isatty(0) } == 0 { let _ = std::io::stdin().take(60_000).read_to_string(&mut more); }
            json!({"question":rest.join(" "),"text":more})
        }
        _ => return Err(how.into()),
    };
    let mut line = UnixStream::connect(PLACE).map_err(|_| "The app does not listen.".to_string())?;
    writeln!(line, "{}", json!({"method":method,"params":params})).map_err(fault)?;
    let mut back = String::new();
    BufReader::new(line).read_line(&mut back).map_err(fault)?;
    let back: Value = serde_json::from_str(&back).map_err(|_| "The app went away.".to_string())?;
    if let Some(e) = back["error"].as_str() { return Err(e.into()) }
    text(&back, "result").map(String::from).or(Ok(String::new()))
}
