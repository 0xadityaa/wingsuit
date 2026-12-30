//! Finds, starts, watches and talks to `wingsuit daemon`. Nothing here depends on Tauri.
//!
//! The token never leaves this module: it is not in argv, not in an error and not sent to a webview.

use std::ffi::OsString;
use std::io::{ErrorKind, Read, Write};
use std::net::{Ipv4Addr, SocketAddr, TcpStream};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, MutexGuard};
use std::thread;
use std::time::{Duration, Instant};

use serde::Serialize;
use serde_json::Value;

pub const DEFAULT_PORT: u16 = 7833;
const CONNECT_TIMEOUT: Duration = Duration::from_secs(2);
const REQUEST_TIMEOUT: Duration = Duration::from_secs(10);
const PROBE_TIMEOUT: Duration = Duration::from_millis(800);
const START_TIMEOUT: Duration = Duration::from_secs(20);
/// The daemon pings every 5 seconds, so this much silence means the stream is dead.
const STREAM_IDLE: Duration = Duration::from_secs(20);
const MAX_BODY: u64 = 8 << 20;
const STDERR_TAIL: usize = 4096;

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|e| e.into_inner())
}

// ---- Binary ----

/// `PATH` plus the usual install folders. An app opened from Finder only inherits the system ones,
/// and the daemon needs `PATH` too, to find a planner such as `claude`.
pub fn search_path(path: Option<OsString>, home: &Path) -> Vec<PathBuf> {
    let mut dirs: Vec<PathBuf> = path
        .map(|p| std::env::split_paths(&p).collect())
        .unwrap_or_default();
    // A relative entry would depend on the folder the app was started in.
    dirs.retain(|d| d.is_absolute());
    for extra in [
        home.join(".local/bin"),
        PathBuf::from("/opt/homebrew/bin"),
        PathBuf::from("/usr/local/bin"),
    ] {
        if !dirs.contains(&extra) {
            dirs.push(extra);
        }
    }
    dirs
}

pub fn is_executable(path: &Path) -> bool {
    let Ok(meta) = path.metadata() else {
        return false;
    };
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        meta.is_file() && meta.permissions().mode() & 0o111 != 0
    }
    #[cfg(not(unix))]
    {
        meta.is_file()
    }
}

/// `WINGSUIT_BIN`, then a checkout's `dist/wingsuit`, then `PATH`. An explicit `WINGSUIT_BIN` is
/// returned even when it is missing, so a typo is reported instead of running another binary.
pub fn resolve_binary(
    explicit: Option<OsString>,
    bases: &[PathBuf],
    path: &[PathBuf],
) -> Option<PathBuf> {
    if let Some(bin) = explicit.filter(|b| !b.is_empty()) {
        return Some(std::path::absolute(&bin).unwrap_or_else(|_| bin.into()));
    }
    for base in bases {
        let near = base.join("../../dist/wingsuit");
        if is_executable(&near) {
            return Some(near.canonicalize().unwrap_or(near));
        }
        // `target/debug` and app bundles sit deeper. Accept only the root of a Wingsuit checkout.
        for dir in base.ancestors() {
            let bin = dir.join("dist/wingsuit");
            if dir.join("workspace.blood").is_file() && is_executable(&bin) {
                return Some(bin);
            }
        }
    }
    path.iter()
        .map(|d| d.join("wingsuit"))
        .find(|p| is_executable(p))
}

// ---- HTTP ----

/// Where a daemon answers. `generation` changes with every daemon, because each one numbers its
/// events from 1.
#[derive(Clone)]
pub struct Conn {
    pub port: u16,
    token: String,
    generation: u64,
}

fn open(port: u16, timeout: Duration) -> std::io::Result<TcpStream> {
    let addr = SocketAddr::from((Ipv4Addr::LOCALHOST, port));
    let stream = TcpStream::connect_timeout(&addr, timeout.min(CONNECT_TIMEOUT))?;
    stream.set_read_timeout(Some(timeout))?;
    stream.set_write_timeout(Some(timeout))?;
    Ok(stream)
}

fn head(conn: &Conn, method: &str, path: &str) -> String {
    format!(
        "{method} {path} HTTP/1.1\r\nHost: 127.0.0.1:{}\r\nX-Wingsuit-Token: {}\r\nConnection: close\r\n",
        conn.port, conn.token
    )
}

fn header_end(buf: &[u8]) -> Option<usize> {
    buf.windows(4).position(|w| w == b"\r\n\r\n").map(|i| i + 4)
}

fn status_code(head: &str) -> Option<u16> {
    let mut parts = head.lines().next()?.split(' ');
    if !parts.next()?.starts_with("HTTP/1.") {
        return None;
    }
    parts.next()?.parse().ok()
}

/// One request on one connection; the daemon always closes afterwards.
pub fn request(
    conn: &Conn,
    method: &str,
    path: &str,
    body: Option<&Value>,
    timeout: Duration,
) -> Result<(u16, String), String> {
    let unreachable = |e: std::io::Error| format!("cannot reach the wingsuit daemon: {e}");
    let mut stream = open(conn.port, timeout).map_err(unreachable)?;
    let mut text = head(conn, method, path);
    if let Some(body) = body {
        let body = body.to_string();
        text += &format!(
            "Content-Type: application/json\r\nContent-Length: {}\r\n\r\n{body}",
            body.len()
        );
    } else {
        text += "\r\n";
    }
    stream.write_all(text.as_bytes()).map_err(unreachable)?;
    let mut raw = Vec::new();
    stream
        .take(MAX_BODY)
        .read_to_end(&mut raw)
        .map_err(unreachable)?;

    let bad = || "the wingsuit daemon sent an invalid reply".to_string();
    let end = header_end(&raw).ok_or_else(bad)?;
    let head = String::from_utf8_lossy(&raw[..end]);
    let code = status_code(&head).ok_or_else(bad)?;
    let mut body = &raw[end..];
    let length = head.lines().skip(1).find_map(|l| {
        let (name, value) = l.split_once(':')?;
        name.eq_ignore_ascii_case("content-length")
            .then(|| value.trim().parse::<usize>().ok())?
    });
    if let Some(n) = length {
        body = body.get(..n).ok_or_else(bad)?;
    }
    Ok((code, String::from_utf8_lossy(body).into_owned()))
}

/// Send a request and decode its JSON. Every status outside 2xx is an error.
pub fn call(
    conn: &Conn,
    method: &str,
    path: &str,
    body: Option<&Value>,
    timeout: Duration,
) -> Result<Value, String> {
    let (code, text) = request(conn, method, path, body, timeout)?;
    let value: Value = serde_json::from_str(&text).unwrap_or(Value::Null);
    if (200..300).contains(&code) {
        if value.is_null() {
            return Err("the wingsuit daemon sent an invalid reply".into());
        }
        return Ok(value);
    }
    let reason = value["error"].as_str().unwrap_or("request refused");
    Err(format!("wingsuit daemon: {reason} ({code})"))
}

/// Run and approval IDs go into a URL path, so allow only what the daemon generates.
pub fn checked_id(id: &str) -> Result<&str, String> {
    let ok = (1..=64).contains(&id.len())
        && id
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_');
    ok.then_some(id).ok_or_else(|| "invalid id".to_string())
}

// ---- Server-sent events ----

#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct DaemonEvent {
    pub seq: u64,
    pub data: Value,
}

/// Incremental: bytes may be cut anywhere, including inside a UTF-8 character.
#[derive(Default)]
pub struct SseParser {
    line: Vec<u8>,
    id: Option<u64>,
    data: Option<String>,
}

impl SseParser {
    pub fn feed(&mut self, bytes: &[u8]) -> Vec<DaemonEvent> {
        let mut out = Vec::new();
        for &b in bytes {
            if b != b'\n' {
                self.line.push(b);
                continue;
            }
            let raw = std::mem::take(&mut self.line);
            let line = String::from_utf8_lossy(&raw);
            let line = line.strip_suffix('\r').unwrap_or(&line);
            if line.is_empty() {
                if let (Some(seq), Some(data)) = (self.id.take(), self.data.take()) {
                    let data = serde_json::from_str(&data).unwrap_or(Value::String(data));
                    out.push(DaemonEvent { seq, data });
                }
                continue;
            }
            // A line that starts with ':' is a ping; its field name is empty.
            let (field, value) = line.split_once(':').unwrap_or((line, ""));
            let value = value.strip_prefix(' ').unwrap_or(value);
            match field {
                "id" => self.id = value.parse().ok(),
                "data" => match &mut self.data {
                    Some(data) => {
                        data.push('\n');
                        data.push_str(value);
                    }
                    None => self.data = Some(value.to_string()),
                },
                _ => {}
            }
        }
        out
    }
}

// ---- Supervisor ----

#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct DaemonStatus {
    pub connected: bool,
    pub url: String,
    pub version: String,
    pub running: bool,
    pub stopped: bool,
    pub active_run_id: String,
    pub pid: Option<u32>,
    /// `desktop`, `cdp:PORT`, `app:NAME`, `external` (started outside this app) or `offline`.
    pub mode: String,
}

#[derive(Clone, Debug, PartialEq)]
pub enum Target {
    Desktop,
    Cdp(u16),
    App(String),
}

impl Target {
    pub fn new(cdp_port: Option<u16>, app: Option<String>) -> Result<Self, String> {
        let app = app.map(|a| a.trim().to_string()).filter(|a| !a.is_empty());
        match (cdp_port, app) {
            (Some(_), Some(_)) => Err("choose a browser port or an app, not both".into()),
            (Some(0), None) => Err("invalid browser port".into()),
            (Some(port), None) => Ok(Self::Cdp(port)),
            (None, Some(app)) => Ok(Self::App(app)),
            (None, None) => Ok(Self::Desktop),
        }
    }

    fn mode(&self) -> String {
        match self {
            Self::Desktop => "desktop".into(),
            Self::Cdp(port) => format!("cdp:{port}"),
            Self::App(app) => format!("app:{app}"),
        }
    }

    pub fn args(&self, port: u16) -> Vec<String> {
        let mut args = vec!["daemon".into(), "--port".into(), port.to_string()];
        match self {
            Self::Desktop => {}
            Self::Cdp(p) => args.extend(["--cdp".into(), p.to_string()]),
            // One argument, so a name that starts with "--" cannot become another option.
            Self::App(app) => args.push(format!("--app={app}")),
        }
        args
    }
}

pub enum Signal {
    Event(DaemonEvent),
    Status(DaemonStatus),
}

#[derive(Default)]
struct Inner {
    child: Option<Child>,
    conn: Option<Conn>,
    generation: u64,
    mode: String,
}

impl Inner {
    fn connect(&mut self, port: u16, token: String, mode: String) {
        self.generation += 1;
        self.mode = mode;
        self.conn = Some(Conn {
            port,
            token,
            generation: self.generation,
        });
    }
    fn disconnect(&mut self) {
        self.conn = None;
        self.mode.clear();
    }
    /// Collect a daemon that exited on its own.
    fn reap(&mut self) {
        if let Some(child) = &mut self.child {
            if !matches!(child.try_wait(), Ok(None)) {
                self.child = None;
                self.disconnect();
            }
        }
    }
}

pub struct Daemon {
    home: PathBuf,
    port: u16,
    /// Held only for moments, never across I/O.
    inner: Mutex<Inner>,
    /// Serializes start and stop.
    lifecycle: Mutex<()>,
    closing: AtomicBool,
}

impl Daemon {
    pub fn new(home: PathBuf, port: u16) -> Self {
        Self {
            home,
            port,
            inner: Mutex::default(),
            lifecycle: Mutex::new(()),
            closing: AtomicBool::new(false),
        }
    }

    pub fn home(&self) -> &Path {
        &self.home
    }

    fn token_path(&self) -> PathBuf {
        self.home.join(".wingsuit/daemon.token")
    }

    fn conn(&self) -> Option<Conn> {
        let mut inner = lock(&self.inner);
        inner.reap();
        inner.conn.clone()
    }

    pub fn status(&self) -> DaemonStatus {
        let conn = self.conn();
        let health = conn
            .as_ref()
            .and_then(|c| call(c, "GET", "/v1/health", None, CONNECT_TIMEOUT).ok());
        let inner = lock(&self.inner);
        let health = health.unwrap_or(Value::Null);
        let text = |key: &str| health[key].as_str().unwrap_or_default().to_string();
        let flag = |key: &str| health[key].as_bool().unwrap_or(false);
        DaemonStatus {
            connected: flag("ok"),
            url: format!("http://127.0.0.1:{}", self.port),
            version: text("version"),
            running: flag("running"),
            stopped: flag("stopped"),
            active_run_id: text("active_run_id"),
            pid: inner.child.as_ref().map(Child::id),
            mode: if inner.mode.is_empty() {
                "offline".into()
            } else {
                inner.mode.clone()
            },
        }
    }

    pub fn api(&self, method: &str, path: &str, body: Option<&Value>) -> Result<Value, String> {
        let conn = self.conn().ok_or("the wingsuit daemon is not running")?;
        call(&conn, method, path, body, REQUEST_TIMEOUT)
    }

    /// The saved token, if it belongs to whatever is listening on our port.
    fn find_running(&self) -> Option<String> {
        let token = read_token(&self.token_path()).ok()?;
        let conn = Conn {
            port: self.port,
            token,
            generation: 0,
        };
        call(&conn, "GET", "/v1/health", None, CONNECT_TIMEOUT).ok()?;
        Some(conn.token)
    }

    /// Start a daemon for `target`. Does nothing if ours already serves it, and joins one that was
    /// started in a terminal instead of fighting it for the port.
    pub fn start(&self, bin: Option<PathBuf>, target: Target) -> Result<DaemonStatus, String> {
        let _turn = lock(&self.lifecycle);
        let (ours, mode) = {
            let mut inner = lock(&self.inner);
            inner.reap();
            (inner.child.is_some(), inner.mode.clone())
        };
        if ours {
            let status = self.status();
            if status.connected && mode == target.mode() {
                return Ok(status);
            }
            if status.running {
                return Err("a task is running. Stop it before you change what Wingsuit controls".into());
            }
            self.end_child();
        }
        if open(self.port, PROBE_TIMEOUT).is_ok() {
            let Some(token) = self.find_running() else {
                return Err(format!("another program is using port {}", self.port));
            };
            if target != Target::Desktop {
                return Err("a daemon started outside this app is running. Stop it there first".into());
            }
            let joined = lock(&self.inner)
                .conn
                .as_ref()
                .is_some_and(|c| c.token == token);
            if !joined {
                lock(&self.inner).connect(self.port, token, "external".into());
            }
            return Ok(self.status());
        }

        let bin = bin
            .filter(|b| is_executable(b))
            .ok_or("cannot find the wingsuit program. Install it, or set WINGSUIT_BIN")?;
        let mut command = Command::new(&bin);
        command
            .args(target.args(self.port))
            .env("HOME", &self.home)
            .current_dir(&self.home)
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::piped());
        if let Ok(path) = std::env::join_paths(search_path(std::env::var_os("PATH"), &self.home)) {
            command.env("PATH", path);
        }
        let tail = Arc::new(Mutex::new(Vec::new()));
        {
            let mut inner = lock(&self.inner);
            // Checked under the lock that `shutdown` takes, so no child can outlive the app.
            if self.closing.load(Ordering::SeqCst) {
                return Err("Wingsuit is quitting".into());
            }
            inner.disconnect();
            let mut child = command
                .spawn()
                .map_err(|e| format!("cannot start {}: {e}", bin.display()))?;
            if let Some(stderr) = child.stderr.take() {
                keep_tail(stderr, tail.clone());
            }
            inner.child = Some(child);
        }

        let deadline = Instant::now() + START_TIMEOUT;
        loop {
            {
                let mut inner = lock(&self.inner);
                inner.reap();
                if inner.child.is_none() {
                    drop(inner);
                    thread::sleep(Duration::from_millis(50)); // let the last lines arrive
                    let text = String::from_utf8_lossy(&lock(&tail)).trim().to_string();
                    return Err(format!("the wingsuit daemon stopped while starting. {text}"));
                }
            }
            // It writes the token before it listens, so a token that works is the new one.
            if open(self.port, PROBE_TIMEOUT).is_ok() {
                if let Some(token) = self.find_running() {
                    let mut inner = lock(&self.inner);
                    if inner.child.is_some() {
                        inner.connect(self.port, token, target.mode());
                        drop(inner);
                        return Ok(self.status());
                    }
                }
            }
            if Instant::now() >= deadline {
                self.end_child();
                return Err("the wingsuit daemon did not answer in time".into());
            }
            thread::sleep(Duration::from_millis(50));
        }
    }

    pub fn stop(&self) -> Result<(), String> {
        let _turn = lock(&self.lifecycle);
        let external = {
            let mut inner = lock(&self.inner);
            inner.reap();
            inner.child.is_none() && inner.conn.is_some()
        };
        if external {
            return Err("this daemon was started outside the app. Stop it where you started it".into());
        }
        self.end_child();
        Ok(())
    }

    /// End our child on quit. Does not wait for a `start` in progress, which notices by itself.
    pub fn shutdown(&self) {
        self.closing.store(true, Ordering::SeqCst);
        self.end_child();
    }

    pub fn is_closing(&self) -> bool {
        self.closing.load(Ordering::SeqCst)
    }

    /// Ask the active run to stop first, so a key or button is not left held down, then kill and
    /// reap. A daemon started outside the app is left alone.
    fn end_child(&self) {
        let (child, conn) = {
            let mut inner = lock(&self.inner);
            let Some(child) = inner.child.take() else {
                return;
            };
            let conn = inner.conn.clone();
            inner.disconnect();
            (child, conn)
        };
        if let Some(conn) = conn {
            stop_active_run(&conn);
        }
        let mut child = child;
        let _ = child.kill();
        let _ = child.wait();
    }

    /// After a lost stream: forget an external daemon that is gone, or follow it to its new token.
    fn recheck_external(&self, generation: u64) {
        let found = self.find_running();
        let mut inner = lock(&self.inner);
        let stale = inner.child.is_none()
            && inner
                .conn
                .as_ref()
                .is_some_and(|c| c.generation == generation && found.as_ref() != Some(&c.token));
        if stale {
            match found {
                Some(token) => inner.connect(self.port, token, "external".into()),
                None => inner.disconnect(),
            }
        }
    }

    /// Forward events until the app quits. Runs on its own thread.
    pub fn forward_events(&self, sink: impl Fn(Signal)) {
        let mut generation = 0;
        let mut last = 0;
        let mut delay = Duration::from_millis(250);
        while !self.is_closing() {
            let Some(conn) = self.conn() else {
                thread::sleep(Duration::from_millis(250));
                continue;
            };
            if conn.generation != generation {
                generation = conn.generation;
                last = 0;
                delay = Duration::from_millis(250);
            }
            let started = Instant::now();
            let _ = self.read_stream(&conn, &mut last, &sink);
            if self.is_closing() {
                return;
            }
            self.recheck_external(generation);
            sink(Signal::Status(self.status()));
            delay = if started.elapsed() > STREAM_IDLE {
                Duration::from_millis(250)
            } else {
                (delay * 2).min(Duration::from_secs(5))
            };
            thread::sleep(delay);
        }
    }

    fn read_stream(
        &self,
        conn: &Conn,
        last: &mut u64,
        sink: &impl Fn(Signal),
    ) -> std::io::Result<()> {
        let mut stream = open(conn.port, Duration::from_secs(1))?;
        let request = format!(
            "{}Accept: text/event-stream\r\nLast-Event-ID: {last}\r\n\r\n",
            head(conn, "GET", "/v1/events")
        );
        stream.write_all(request.as_bytes())?;
        let mut parser = SseParser::default();
        let mut header = Some(Vec::new());
        let mut heard = Instant::now();
        let mut buf = [0u8; 8192];
        loop {
            let current = lock(&self.inner)
                .conn
                .as_ref()
                .is_some_and(|c| c.generation == conn.generation);
            if self.is_closing() || !current {
                return Ok(());
            }
            let n = match stream.read(&mut buf) {
                Ok(0) => return Ok(()),
                Ok(n) => n,
                Err(e) if matches!(e.kind(), ErrorKind::WouldBlock | ErrorKind::TimedOut) => {
                    if heard.elapsed() > STREAM_IDLE {
                        return Err(e);
                    }
                    continue;
                }
                Err(e) if e.kind() == ErrorKind::Interrupted => continue,
                Err(e) => return Err(e),
            };
            heard = Instant::now();
            let mut rest = buf[..n].to_vec();
            if let Some(mut start) = header.take() {
                start.append(&mut rest);
                let Some(end) = header_end(&start) else {
                    if start.len() > 16384 {
                        return Err(ErrorKind::InvalidData.into());
                    }
                    header = Some(start);
                    continue;
                };
                if status_code(&String::from_utf8_lossy(&start[..end])) != Some(200) {
                    return Err(ErrorKind::InvalidData.into());
                }
                rest = start.split_off(end);
                sink(Signal::Status(self.status()));
            }
            for event in parser.feed(&rest) {
                if event.seq <= *last {
                    continue;
                }
                *last = event.seq;
                let kind = event.data["type"].as_str().unwrap_or_default();
                let changes_status = matches!(kind, "run.started" | "run.finished");
                sink(Signal::Event(event));
                if changes_status {
                    sink(Signal::Status(self.status()));
                }
            }
            if parser.line.len() as u64 > MAX_BODY {
                return Err(ErrorKind::InvalidData.into());
            }
        }
    }
}

fn stop_active_run(conn: &Conn) {
    let health = || call(conn, "GET", "/v1/health", None, PROBE_TIMEOUT).unwrap_or(Value::Null);
    let id = health()["active_run_id"].as_str().unwrap_or_default().to_string();
    if checked_id(&id).is_err() {
        return;
    }
    let path = format!("/v1/runs/{id}/stop");
    let _ = call(conn, "POST", &path, Some(&serde_json::json!({})), PROBE_TIMEOUT);
    let deadline = Instant::now() + Duration::from_millis(1500);
    while Instant::now() < deadline && health()["running"] == true {
        thread::sleep(Duration::from_millis(50));
    }
}

/// Refuses a token that another user could have read or replaced.
fn read_token(path: &Path) -> Result<String, String> {
    let meta = path.symlink_metadata().map_err(|e| e.to_string())?;
    if !meta.is_file() {
        return Err("the token is not a regular file".into());
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        if meta.permissions().mode() & 0o077 != 0 {
            return Err("the token file is open to other users".into());
        }
    }
    let token = std::fs::read_to_string(path).map_err(|e| e.to_string())?;
    let token = token.trim();
    // Graphic characters only: the token becomes a header.
    if token.is_empty() || !token.bytes().all(|b| b.is_ascii_graphic()) {
        return Err("the token is invalid".into());
    }
    Ok(token.to_string())
}

/// Drain a pipe so the child never blocks on it, and remember only the end.
fn keep_tail(mut pipe: impl Read + Send + 'static, tail: Arc<Mutex<Vec<u8>>>) {
    thread::spawn(move || {
        let mut buf = [0u8; 1024];
        while let Ok(n) = pipe.read(&mut buf) {
            if n == 0 {
                break;
            }
            let mut tail = lock(&tail);
            tail.extend_from_slice(&buf[..n]);
            let extra = tail.len().saturating_sub(STDERR_TAIL);
            tail.drain(..extra);
        }
    });
}

#[cfg(test)]
#[path = "daemon_tests.rs"]
mod tests;
