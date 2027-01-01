//! SSH and SFTP for the app. The interface is `include/VXShell.h`.
use russh::client::{self, DisconnectReason, Handle, KeyboardInteractiveAuthResponse};
use russh::keys::{decode_secret_key, ssh_key, HashAlg, PrivateKeyWithHashAlg, PublicKeyOrCertificate};
use russh::{ChannelMsg, ChannelWriteHalf, Disconnect, Sig};
use russh_sftp::client::SftpSession;
use std::collections::HashMap;
use std::ffi::{c_char, c_int, c_void, CStr, CString};
use std::os::fd::IntoRawFd;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{Duration, Instant};
use tokio::io::{AsyncReadExt, AsyncSeekExt, AsyncWriteExt};
use tokio::runtime::Runtime;

type Trusts = extern "C" fn(*mut c_void, *const c_char, *const c_char) -> c_int;
type Gone = extern "C" fn(*mut c_void, *const c_char);
type Came = extern "C" fn(*mut c_void, c_int, *const u8, usize);
type Ended = extern "C" fn(*mut c_void, c_int);
type Moved = extern "C" fn(*mut c_void, u64, u64) -> c_int;

/// What the caller handed over to be given back in calls. The caller sees to it that it may be used from any thread.
#[derive(Clone, Copy)]
struct Context(*mut c_void);
unsafe impl Send for Context {}
unsafe impl Sync for Context {}

fn runtime() -> &'static Runtime {
    static SHARED: OnceLock<Runtime> = OnceLock::new();
    SHARED.get_or_init(|| tokio::runtime::Builder::new_multi_thread().worker_threads(2).thread_name("computer.ssh").enable_all().build().expect("runtime"))
}
unsafe fn text(from: *const c_char) -> String {
    if from.is_null() { String::new() } else { CStr::from_ptr(from).to_string_lossy().into_owned() }
}
unsafe fn tell(why: *mut *mut c_char, text: impl std::fmt::Display) {
    if !why.is_null() { let mut n = 0; *why = bytes(text.to_string(), &mut n) }
}

struct Door { context: Context, trusts: Trusts, gone: Gone, refused: Arc<AtomicBool>, open: Arc<AtomicBool> }
impl Door {
    fn leave(&self, text: &str) {
        if self.open.swap(false, Ordering::SeqCst) {
            let text = CString::new(text.replace('\0', " ")).unwrap_or_default();
            (self.gone)(self.context.0, text.as_ptr());
        }
    }
}
impl client::Handler for Door {
    type Error = russh::Error;
    async fn check_server_key(&mut self, key: &PublicKeyOrCertificate) -> Result<bool, Self::Error> {
        let (kind, print) = match key {
            PublicKeyOrCertificate::PublicKey { key, .. } => (key.algorithm().to_string(), key.fingerprint(HashAlg::Sha256).to_string()),
            PublicKeyOrCertificate::Certificate(one) => (one.algorithm().to_string(), one.public_key().fingerprint(HashAlg::Sha256).to_string()),
        };
        let (kind, print) = (CString::new(kind).unwrap_or_default(), CString::new(print).unwrap_or_default());
        // A person may be asked, which can take a while.
        let (trusts, context) = (self.trusts, self.context);
        let fine = tokio::task::spawn_blocking(move || { let context = context; trusts(context.0, kind.as_ptr(), print.as_ptr()) != 0 }).await.unwrap_or(false);
        if !fine { self.refused.store(true, Ordering::SeqCst) }
        Ok(fine)
    }
    async fn disconnected(&mut self, reason: DisconnectReason<Self::Error>) -> Result<(), Self::Error> {
        match reason {
            DisconnectReason::ReceivedDisconnect(info) => { self.leave(&info.message); Ok(()) }
            DisconnectReason::Error(error) => { self.leave(&error.to_string()); Err(error) }
        }
    }
}

pub struct VXShell {
    session: Handle<Door>,
    files: tokio::sync::Mutex<Option<Arc<SftpSession>>>,
    runs: Arc<Mutex<HashMap<u64, Arc<ChannelWriteHalf<client::Msg>>>>>,
    next: AtomicU64,
    open: Arc<AtomicBool>,
}

#[repr(C)]
pub struct VXShellOptions { host: *const c_char, user: *const c_char, password: *const c_char, key: *const c_char, passphrase: *const c_char, port: u16, seconds: u32 }

async fn sign_in(session: &mut Handle<Door>, user: &str, password: &str, key: &str, passphrase: &str) -> Result<(), String> {
    let fail = |error: russh::Error| error.to_string();
    if !key.is_empty() {
        let pair = decode_secret_key(key, if passphrase.is_empty() { None } else { Some(passphrase) }).map_err(|error| format!("key: {error}"))?;
        let hash = if pair.algorithm().is_rsa() { session.best_supported_rsa_hash().await.map_err(fail)?.flatten().or(Some(HashAlg::Sha256)) } else { None };
        if session.authenticate_publickey(user, PrivateKeyWithHashAlg::new(Arc::new(pair), hash)).await.map_err(fail)?.success() { return Ok(()) }
    }
    if !password.is_empty() {
        if session.authenticate_password(user, password).await.map_err(fail)?.success() { return Ok(()) }
        // Some servers, macOS among them, only ask for the password in a dialogue.
        let mut step = session.authenticate_keyboard_interactive_start(user, None::<String>).await.map_err(fail)?;
        for _ in 0..4 {
            step = match step {
                KeyboardInteractiveAuthResponse::Success => return Ok(()),
                KeyboardInteractiveAuthResponse::Failure { .. } => break,
                KeyboardInteractiveAuthResponse::InfoRequest { prompts, .. } => {
                    let answers = prompts.iter().map(|one| if one.echo { user.to_string() } else { password.to_string() }).collect();
                    session.authenticate_keyboard_interactive_respond(answers).await.map_err(fail)?
                }
            };
        }
    } else if key.is_empty() && session.authenticate_none(user).await.map_err(fail)?.success() { return Ok(()) }
    Err("auth".into())
}

/// # Safety
/// All functions here follow the rules in `VXShell.h`.
#[no_mangle]
pub unsafe extern "C" fn VXShellOpen(options: *const VXShellOptions, context: *mut c_void, trusts: Trusts, gone: Gone, why: *mut *mut c_char) -> *mut VXShell {
    let o = &*options;
    let (host, user, password, key, passphrase) = (text(o.host), text(o.user), text(o.password), text(o.key), text(o.passphrase));
    let (port, wait) = (o.port, Duration::from_secs(o.seconds.max(3) as u64));
    let (refused, open) = (Arc::new(AtomicBool::new(false)), Arc::new(AtomicBool::new(false)));
    let door = Door { context: Context(context), trusts, gone, refused: refused.clone(), open: open.clone() };
    let mut config = client::Config::default();
    config.keepalive_interval = Some(Duration::from_secs(25));
    config.keepalive_max = 3;
    let config = Arc::new(config);
    let result = runtime().block_on(async move {
        let stream = tokio::time::timeout(wait, tokio::net::TcpStream::connect((host.as_str(), port))).await
            .map_err(|_| "timeout".to_string())?.map_err(|error| format!("reach: {error}"))?;
        let _ = stream.set_nodelay(true);
        // No limit on the time here: a person may be reading the fingerprint.
        let mut session = client::connect_stream(config, stream, door).await
            .map_err(|error| if refused.load(Ordering::SeqCst) { "trust".to_string() } else { error.to_string() })?;
        tokio::time::timeout(wait * 2, sign_in(&mut session, &user, &password, &key, &passphrase)).await.map_err(|_| "timeout".to_string())??;
        Ok::<_, String>(session)
    });
    match result {
        Ok(session) => {
            open.store(true, Ordering::SeqCst);
            Box::into_raw(Box::new(VXShell { session, files: Default::default(), runs: Default::default(), next: AtomicU64::new(1), open }))
        }
        Err(error) => { tell(why, error); std::ptr::null_mut() }
    }
}
#[no_mangle]
pub unsafe extern "C" fn VXShellClose(shell: *mut VXShell) {
    if shell.is_null() { return }
    let shell = Box::from_raw(shell);
    // Closing from here is no news to the caller.
    shell.open.store(false, Ordering::SeqCst);
    runtime().block_on(async move {
        let _ = tokio::time::timeout(Duration::from_secs(2), shell.session.disconnect(Disconnect::ByApplication, "", "")).await;
        drop(shell);
    });
}
#[no_mangle]
pub unsafe extern "C" fn VXShellPing(shell: *mut VXShell) -> f64 {
    let shell = &*shell;
    let start = Instant::now();
    match runtime().block_on(async { tokio::time::timeout(Duration::from_secs(10), shell.session.send_ping()).await }) {
        Ok(Ok(())) => start.elapsed().as_secs_f64() * 1000.0,
        _ => -1.0,
    }
}

// MARK: Commands

fn number(signal: &Sig) -> c_int {
    match signal { Sig::HUP => 1, Sig::INT => 2, Sig::QUIT => 3, Sig::ILL => 4, Sig::ABRT => 6, Sig::FPE => 8, Sig::KILL => 9, Sig::USR1 => 10, Sig::SEGV => 11, Sig::PIPE => 13, Sig::ALRM => 14, Sig::TERM => 15, _ => 0 }
}
#[no_mangle]
pub unsafe extern "C" fn VXShellRun(shell: *mut VXShell, command: *const c_char, rows: u32, columns: u32, context: *mut c_void, came: Came, ended: Ended, why: *mut *mut c_char) -> u64 {
    let shell = &*shell;
    let command = text(command);
    let started = runtime().block_on(async {
        let work = async {
            let channel = shell.session.channel_open_session().await?;
            if rows > 0 { channel.request_pty(false, "xterm-256color", columns, rows, 0, 0, &[]).await? }
            if command.is_empty() { channel.request_shell(true).await? } else { channel.exec(true, command).await? }
            Ok::<_, russh::Error>(channel)
        };
        tokio::time::timeout(Duration::from_secs(20), work).await
    });
    let channel = match started {
        Ok(Ok(channel)) => channel,
        Ok(Err(error)) => { tell(why, error); return 0 }
        Err(_) => { tell(why, "timeout"); return 0 }
    };
    let id = shell.next.fetch_add(1, Ordering::SeqCst);
    let (mut reader, writer) = channel.split();
    let runs = shell.runs.clone();
    runs.lock().unwrap().insert(id, Arc::new(writer));
    let context = Context(context);
    runtime().spawn(async move {
        let context = context;
        let mut status = -1;
        while let Some(message) = reader.wait().await {
            match message {
                ChannelMsg::Data { data } => came(context.0, 1, data.as_ptr(), data.len()),
                ChannelMsg::ExtendedData { data, .. } => came(context.0, 2, data.as_ptr(), data.len()),
                ChannelMsg::ExitStatus { exit_status } => status = exit_status as c_int,
                ChannelMsg::ExitSignal { signal_name, .. } => status = 128 + number(&signal_name),
                ChannelMsg::Failure => { status = 126; break }
                ChannelMsg::Close => break,
                _ => {}
            }
        }
        runs.lock().unwrap().remove(&id);
        ended(context.0, status);
    });
    id
}
unsafe fn with_run<F: std::future::Future<Output = Result<(), russh::Error>>>(shell: *mut VXShell, run: u64, work: impl FnOnce(Arc<ChannelWriteHalf<client::Msg>>) -> F) -> c_int {
    let Some(writer) = (*shell).runs.lock().unwrap().get(&run).cloned() else { return -1 };
    match runtime().block_on(async { tokio::time::timeout(Duration::from_secs(15), work(writer)).await }) { Ok(Ok(())) => 0, _ => -1 }
}
#[no_mangle]
pub unsafe extern "C" fn VXShellWrite(shell: *mut VXShell, run: u64, bytes: *const u8, count: usize) -> c_int {
    let data = std::slice::from_raw_parts(bytes, count).to_vec();
    with_run(shell, run, |one| async move { one.data_bytes(data).await })
}
#[no_mangle]
pub unsafe extern "C" fn VXShellFinish(shell: *mut VXShell, run: u64) -> c_int { with_run(shell, run, |one| async move { one.eof().await }) }
#[no_mangle]
pub unsafe extern "C" fn VXShellResize(shell: *mut VXShell, run: u64, rows: u32, columns: u32) -> c_int {
    with_run(shell, run, |one| async move { one.window_change(columns, rows, 0, 0).await })
}
#[no_mangle]
pub unsafe extern "C" fn VXShellSignal(shell: *mut VXShell, run: u64, signal: *const c_char) -> c_int {
    let signal = match text(signal).as_str() { "INT" => Sig::INT, "KILL" => Sig::KILL, "HUP" => Sig::HUP, _ => Sig::TERM };
    with_run(shell, run, |one| async move { one.signal(signal).await })
}
#[no_mangle]
pub unsafe extern "C" fn VXShellStop(shell: *mut VXShell, run: u64) { with_run(shell, run, |one| async move { one.close().await }); }

#[no_mangle]
pub unsafe extern "C" fn VXShellTunnel(shell: *mut VXShell, host: *const c_char, port: u16, why: *mut *mut c_char) -> c_int {
    let (shell, host) = (&*shell, text(host));
    let result = runtime().block_on(async {
        let work = shell.session.channel_open_direct_tcpip(host, port as u32, "127.0.0.1", 0);
        let channel = tokio::time::timeout(Duration::from_secs(20), work).await.map_err(|_| "timeout".to_string())?.map_err(|error| error.to_string())?;
        let (mine, theirs) = tokio::net::UnixStream::pair().map_err(|error| error.to_string())?;
        let theirs = theirs.into_std().map_err(|error| error.to_string())?;
        theirs.set_nonblocking(false).map_err(|error| error.to_string())?;
        tokio::spawn(async move {
            let (mut far, mut near) = (channel.into_stream(), mine);
            let _ = tokio::io::copy_bidirectional(&mut far, &mut near).await;
        });
        Ok::<_, String>(theirs.into_raw_fd())
    });
    match result { Ok(fd) => fd, Err(error) => { tell(why, error); -1 } }
}

// MARK: Files

impl VXShell {
    async fn files(&self) -> Result<Arc<SftpSession>, String> {
        let mut held = self.files.lock().await;
        if let Some(one) = held.as_ref() { return Ok(one.clone()) }
        let work = async {
            let channel = self.session.channel_open_session().await.map_err(|error| error.to_string())?;
            channel.request_subsystem(true, "sftp").await.map_err(|error| error.to_string())?;
            SftpSession::new(channel.into_stream()).await.map_err(|error| error.to_string())
        };
        let made = Arc::new(tokio::time::timeout(Duration::from_secs(20), work).await.map_err(|_| "timeout".to_string())??);
        *held = Some(made.clone());
        Ok(made)
    }
}
fn line(name: &str, data: &russh_sftp::client::fs::Metadata) -> String {
    let kind = if data.is_dir() { 'd' } else if data.is_symlink() { 'l' } else if data.is_regular() { 'f' } else { 'o' };
    format!("{kind}\t{}\t{}\t{:o}\t{name}\0", data.size.unwrap_or(0), data.mtime.unwrap_or(0), data.permissions.unwrap_or(0) & 0o7777)
}
unsafe fn bytes(text: String, count: *mut usize) -> *mut c_char {
    // Memory of the C library, so that the app can free it without knowing the length.
    *count = text.len();
    let mut data = text.into_bytes();
    data.push(0);
    libc_copy(&data) as *mut c_char
}
extern "C" { fn malloc(size: usize) -> *mut c_void; fn free(what: *mut c_void); }
unsafe fn libc_copy(data: &[u8]) -> *mut c_void {
    let made = malloc(data.len());
    if !made.is_null() { std::ptr::copy_nonoverlapping(data.as_ptr(), made as *mut u8, data.len()) }
    made
}
unsafe fn done<T>(result: Result<T, String>, why: *mut *mut c_char) -> Option<T> {
    match result { Ok(value) => Some(value), Err(error) => { tell(why, error); None } }
}
macro_rules! sftp {
    ($shell:expr, $why:expr, $seconds:expr, |$files:ident| $work:expr) => {{
        let shell = &*$shell;
        done(runtime().block_on(async {
            let $files = shell.files().await?;
            tokio::time::timeout(Duration::from_secs($seconds), async { $work.await.map_err(|error| error.to_string()) }).await.map_err(|_| "timeout".to_string())?
        }), $why)
    }};
}
#[no_mangle]
pub unsafe extern "C" fn VXShellList(shell: *mut VXShell, path: *const c_char, count: *mut usize, why: *mut *mut c_char) -> *mut c_char {
    let path = text(path);
    match sftp!(shell, why, 40, |files| files.read_dir(path)) {
        Some(all) => bytes(all.map(|one| line(&String::from_utf8_lossy(one.file_name().as_bytes()), &one.metadata())).collect(), count),
        None => std::ptr::null_mut(),
    }
}
#[no_mangle]
pub unsafe extern "C" fn VXShellLook(shell: *mut VXShell, path: *const c_char, count: *mut usize, why: *mut *mut c_char) -> *mut c_char {
    let path = text(path);
    match sftp!(shell, why, 20, |files| files.metadata(path.clone())) { Some(data) => bytes(line(&path, &data), count), None => std::ptr::null_mut() }
}
#[no_mangle]
pub unsafe extern "C" fn VXShellPlace(shell: *mut VXShell, path: *const c_char, why: *mut *mut c_char) -> *mut c_char {
    let path = text(path);
    match sftp!(shell, why, 20, |files| files.canonicalize(path)) { Some(place) => { let mut n = 0; bytes(String::from_utf8_lossy(place.as_bytes()).into_owned(), &mut n) } None => std::ptr::null_mut() }
}
#[no_mangle]
pub unsafe extern "C" fn VXShellMakeFolder(shell: *mut VXShell, path: *const c_char, why: *mut *mut c_char) -> c_int {
    let path = text(path);
    if sftp!(shell, why, 20, |files| files.create_dir(path)).is_some() { 0 } else { -1 }
}
#[no_mangle]
pub unsafe extern "C" fn VXShellRename(shell: *mut VXShell, from: *const c_char, to: *const c_char, why: *mut *mut c_char) -> c_int {
    let (from, to) = (text(from), text(to));
    if sftp!(shell, why, 20, |files| files.rename(from, to)).is_some() { 0 } else { -1 }
}
#[no_mangle]
pub unsafe extern "C" fn VXShellRemove(shell: *mut VXShell, path: *const c_char, folder: c_int, why: *mut *mut c_char) -> c_int {
    let path = text(path);
    let gone = if folder != 0 { sftp!(shell, why, 20, |files| files.remove_dir(path)) } else { sftp!(shell, why, 20, |files| files.remove_file(path)) };
    if gone.is_some() { 0 } else { -1 }
}
const PIECE: usize = 128 * 1024;
#[no_mangle]
pub unsafe extern "C" fn VXShellFetch(shell: *mut VXShell, path: *const c_char, local: *const c_char, most: u64, context: *mut c_void, moved: Option<Moved>, why: *mut *mut c_char) -> c_int {
    let (shell, path, local) = (&*shell, text(path), text(local));
    let result = runtime().block_on(async {
        let files = shell.files().await?;
        let fail = |error: std::io::Error| error.to_string();
        let mut from = files.open(path).await.map_err(|error| error.to_string())?;
        let all = from.metadata().await.map(|data| data.size.unwrap_or(0)).unwrap_or(0);
        let mut into = tokio::fs::File::create(&local).await.map_err(fail)?;
        let (mut piece, mut done) = (vec![0u8; PIECE], 0u64);
        while done < most {
            let want = PIECE.min((most - done) as usize);
            let n = tokio::time::timeout(Duration::from_secs(60), from.read(&mut piece[..want])).await.map_err(|_| "timeout".to_string())?.map_err(fail)?;
            if n == 0 { break }
            into.write_all(&piece[..n]).await.map_err(fail)?;
            done += n as u64;
            if let Some(moved) = moved { if moved(context, done, all) == 0 { return Err("stopped".into()) } }
        }
        into.flush().await.map_err(fail)?;
        let _ = from.close().await;
        Ok(())
    });
    if done(result, why).is_some() { 0 } else { -1 }
}
#[no_mangle]
pub unsafe extern "C" fn VXShellSend(shell: *mut VXShell, local: *const c_char, path: *const c_char, context: *mut c_void, moved: Option<Moved>, why: *mut *mut c_char) -> c_int {
    let (shell, path, local) = (&*shell, text(path), text(local));
    let result = runtime().block_on(async {
        let files = shell.files().await?;
        let fail = |error: std::io::Error| error.to_string();
        let mut from = tokio::fs::File::open(&local).await.map_err(fail)?;
        let all = from.seek(std::io::SeekFrom::End(0)).await.map_err(fail)?;
        from.rewind().await.map_err(fail)?;
        let mut into = files.create(path.clone()).await.map_err(|error| error.to_string())?;
        let (mut piece, mut done) = (vec![0u8; PIECE], 0u64);
        loop {
            let n = from.read(&mut piece).await.map_err(fail)?;
            if n == 0 { break }
            tokio::time::timeout(Duration::from_secs(60), into.write_all(&piece[..n])).await.map_err(|_| "timeout".to_string())?.map_err(fail)?;
            done += n as u64;
            if let Some(moved) = moved { if moved(context, done, all) == 0 { return Err("stopped".into()) } }
        }
        into.flush().await.map_err(fail)?;
        into.close().await.map_err(fail)?;
        // Known to have arrived, not only to have been sent.
        let there = files.metadata(path).await.map_err(|error| error.to_string())?.size.unwrap_or(all);
        if there != all { return Err(format!("size {there} of {all}")) }
        Ok(())
    });
    if done(result, why).is_some() { 0 } else { -1 }
}

// MARK: Keys

#[no_mangle]
pub unsafe extern "C" fn VXShellMakeKey(comment: *const c_char, open: *mut *mut c_char) -> *mut c_char {
    let mut seed = [0u8; 32];
    extern "C" { fn arc4random_buf(into: *mut c_void, count: usize); }
    arc4random_buf(seed.as_mut_ptr() as *mut c_void, seed.len());
    let pair = ssh_key::private::Ed25519Keypair::from_seed(&seed);
    let Ok(key) = ssh_key::PrivateKey::new(ssh_key::private::KeypairData::from(pair), text(comment)) else { return std::ptr::null_mut() };
    let (Ok(private), Ok(public)) = (key.to_openssh(ssh_key::LineEnding::LF), key.public_key().to_openssh()) else { return std::ptr::null_mut() };
    let mut n = 0;
    *open = bytes(public, &mut n);
    bytes(private.to_string(), &mut n)
}
#[no_mangle]
pub unsafe extern "C" fn VXShellReadKey(key: *const c_char, passphrase: *const c_char) -> *mut c_char {
    let pass = text(passphrase);
    let Ok(key) = decode_secret_key(&text(key), if pass.is_empty() { None } else { Some(&pass) }) else { return std::ptr::null_mut() };
    let mut n = 0;
    key.public_key().to_openssh().map(|one| bytes(one, &mut n)).unwrap_or(std::ptr::null_mut())
}
#[no_mangle]
pub unsafe extern "C" fn VXShellDrop(text: *mut c_char) { if !text.is_null() { free(text as *mut c_void) } }
