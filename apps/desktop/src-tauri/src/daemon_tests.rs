use super::*;
use serde_json::json;
use std::net::TcpListener;
use std::sync::mpsc;

/// Serve one canned reply per connection and hand back each raw request.
fn mock(replies: Vec<String>) -> (Conn, mpsc::Receiver<String>) {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = listener.local_addr().unwrap().port();
    let (tx, rx) = mpsc::channel();
    thread::spawn(move || {
        for reply in replies {
            let (mut stream, _) = listener.accept().unwrap();
            let mut raw = Vec::new();
            let mut buf = [0u8; 1024];
            loop {
                let n = stream.read(&mut buf).unwrap();
                raw.extend_from_slice(&buf[..n]);
                let text = String::from_utf8_lossy(&raw).into_owned();
                let done = header_end(&raw).is_some_and(|end| {
                    let length = text
                        .lines()
                        .find_map(|l| l.strip_prefix("Content-Length: "))
                        .map_or(0, |v| v.parse::<usize>().unwrap());
                    raw.len() >= end + length
                });
                if done || n == 0 {
                    tx.send(text).unwrap();
                    break;
                }
            }
            stream.write_all(reply.as_bytes()).unwrap();
        }
    });
    let conn = Conn {
        port,
        token: "s3cret".into(),
        generation: 1,
    };
    (conn, rx)
}

fn reply(status: &str, body: &str) -> String {
    format!(
        "HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
        body.len()
    )
}

fn temp_dir(name: &str) -> PathBuf {
    let dir = std::env::temp_dir().join(format!("wingsuit-desktop-{}-{name}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    dir.canonicalize().unwrap()
}

#[cfg(unix)]
fn write_mode(path: &Path, text: &str, mode: u32) {
    use std::os::unix::fs::PermissionsExt;
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    std::fs::write(path, text).unwrap();
    std::fs::set_permissions(path, std::fs::Permissions::from_mode(mode)).unwrap();
}

#[test]
fn get_sends_host_and_token() {
    let (conn, seen) = mock(vec![reply("200 OK", r#"{"ok":true}"#)]);
    let value = call(&conn, "GET", "/v1/health", None, REQUEST_TIMEOUT).unwrap();
    assert_eq!(value, json!({"ok": true}));
    let raw = seen.recv().unwrap();
    assert!(raw.starts_with("GET /v1/health HTTP/1.1\r\n"));
    assert!(raw.contains(&format!("\r\nHost: 127.0.0.1:{}\r\n", conn.port)));
    assert!(raw.contains("\r\nX-Wingsuit-Token: s3cret\r\n"));
    assert!(!raw.contains("Content-Type") && !raw.contains("Origin"));
}

#[test]
fn post_sends_json_with_its_length_in_bytes() {
    let (conn, seen) = mock(vec![reply("202 Accepted", r#"{"run_id":"r1","status":"running"}"#)]);
    let body = json!({"task": "café"});
    let value = call(&conn, "POST", "/v1/runs", Some(&body), REQUEST_TIMEOUT).unwrap();
    assert_eq!(value["run_id"], "r1");
    let raw = seen.recv().unwrap();
    assert!(raw.contains("\r\nContent-Type: application/json\r\n"));
    assert!(raw.contains("\r\nContent-Length: 16\r\n"), "{raw}");
    assert!(raw.contains("\r\nX-Wingsuit-Token: s3cret\r\n"));
    assert!(raw.ends_with("\r\n\r\n{\"task\":\"café\"}"));
}

#[test]
fn refused_cut_and_invalid_replies_are_errors() {
    let (conn, _seen) = mock(vec![
        reply("409 Conflict", r#"{"error":"not available"}"#),
        "HTTP/1.1 200 OK\r\nContent-Length: 50\r\n\r\n{\"ok\":true}".into(),
        "SSH-2.0-OpenSSH\r\n\r\n".into(),
    ]);
    let get = || call(&conn, "GET", "/v1/health", None, REQUEST_TIMEOUT).unwrap_err();
    assert_eq!(get(), "wingsuit daemon: not available (409)");
    assert!(get().contains("invalid reply"));
    assert!(get().contains("invalid reply"));
}

#[test]
fn ids_cannot_change_the_path() {
    assert_eq!(checked_id("r12"), Ok("r12"));
    for id in ["", "../health", "r1/stop", "r1 HTTP/1.1\r\nX: y", "r1?x", &"a".repeat(65)] {
        assert!(checked_id(id).is_err(), "{id}");
    }
}

#[test]
fn sse_survives_any_split() {
    let text = ": ping\n\nid: 7\ndata: {\"type\":\"note\",\"text\":\"café\"}\n\nid: 8\r\ndata: [1,\r\ndata: 2]\r\n\r\nid: 9\ndata: {\"cut\"";
    let expected = vec![
        DaemonEvent { seq: 7, data: json!({"type": "note", "text": "café"}) },
        DaemonEvent { seq: 8, data: json!([1, 2]) },
    ];
    for size in [1, 2, 7, 4096] {
        let mut parser = SseParser::default();
        let events: Vec<_> = text.as_bytes().chunks(size).flat_map(|c| parser.feed(c)).collect();
        assert_eq!(events, expected, "chunks of {size}");
    }
}

#[test]
fn stream_reconnects_with_the_last_event_id_and_drops_repeats() {
    let stream = |frames: &str| format!("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n\r\n{frames}");
    let health = || reply("200 OK", r#"{"ok":true,"version":"0.2.0","running":false,"stopped":false,"active_run_id":""}"#);
    let (conn, seen) = mock(vec![
        stream("id: 4\ndata: {\"a\":1}\n\nid: 5\ndata: {\"a\":2}\n\n"),
        health(),
        stream("id: 5\ndata: {\"a\":2}\n\nid: 6\ndata: {\"a\":3}\n\n"),
        health(),
    ]);
    let daemon = Daemon::new(PathBuf::from("/nonexistent"), conn.port);
    lock(&daemon.inner).conn = Some(conn.clone());

    let events = Mutex::new(Vec::new());
    let sink = |signal| match signal {
        Signal::Event(e) => lock(&events).push(e.seq),
        Signal::Status(s) => assert!(s.connected),
    };
    let mut last = 0;
    daemon.read_stream(&conn, &mut last, &sink).unwrap();
    daemon.read_stream(&conn, &mut last, &sink).unwrap();
    assert_eq!((last, lock(&events).clone()), (6, vec![4, 5, 6]));

    let requests: Vec<String> = seen.try_iter().collect();
    assert!(requests[0].starts_with("GET /v1/events HTTP/1.1\r\n"));
    assert!(requests[0].contains("\r\nLast-Event-ID: 0\r\n"));
    assert!(requests[0].contains("\r\nX-Wingsuit-Token: s3cret\r\n"));
    assert!(requests[2].contains("\r\nLast-Event-ID: 5\r\n"));
}

#[test]
fn argv_holds_the_target_and_never_a_token() {
    let args = |cdp, app: Option<&str>| Target::new(cdp, app.map(String::from)).map(|t| t.args(7833));
    assert_eq!(args(None, Some(" ")).unwrap(), ["daemon", "--port", "7833"]);
    assert_eq!(args(Some(9222), None).unwrap(), ["daemon", "--port", "7833", "--cdp", "9222"]);
    assert_eq!(args(None, Some("--token")).unwrap(), ["daemon", "--port", "7833", "--app=--token"]);
    assert!(args(Some(9222), Some("Safari")).is_err());
    assert!(args(Some(0), None).is_err());
}

#[cfg(unix)]
#[test]
fn token_must_be_private_and_safe_in_a_header() {
    let dir = temp_dir("token");
    let path = dir.join("daemon.token");
    write_mode(&path, "abc123\n", 0o600);
    assert_eq!(read_token(&path).unwrap(), "abc123");
    write_mode(&path, "abc123", 0o644);
    assert!(read_token(&path).is_err());
    write_mode(&path, "abc\r\nX: y", 0o600);
    assert!(read_token(&path).is_err());
    write_mode(&path, "abc123", 0o600);
    let link = dir.join("link");
    std::os::unix::fs::symlink(&path, &link).unwrap();
    assert!(read_token(&link).is_err());
    std::fs::remove_dir_all(dir).unwrap();
}

#[cfg(unix)]
#[test]
fn binary_is_resolved_in_order() {
    let root = temp_dir("resolve");
    let desktop = root.join("apps/desktop");
    let deep = desktop.join("src-tauri/target/debug");
    let bin_dir = root.join("bin");
    std::fs::create_dir_all(&deep).unwrap();
    write_mode(&bin_dir.join("wingsuit"), "", 0o755);
    let path = [bin_dir.clone()];
    let find = |base: &PathBuf| resolve_binary(None, &[base.clone()], &path);

    let in_path = Some(bin_dir.join("wingsuit"));
    assert_eq!(find(&desktop), in_path);
    let built = root.join("dist/wingsuit");
    write_mode(&built, "", 0o644);
    assert_eq!(find(&desktop), in_path, "not executable");
    write_mode(&built, "", 0o755);
    assert_eq!(find(&desktop), Some(built.clone()), "../../dist");
    assert_eq!(find(&deep), in_path, "not a checkout");
    write_mode(&root.join("workspace.blood"), "", 0o644);
    assert_eq!(find(&deep), Some(built));

    let missing = Some(OsString::from("/missing/wingsuit"));
    assert_eq!(resolve_binary(missing, &[desktop], &path), Some("/missing/wingsuit".into()));
    assert_eq!(resolve_binary(None, &[], &[]), None);
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn search_path_adds_install_folders_and_drops_relative_ones() {
    let dirs = search_path(Some("/usr/bin:.:/usr/local/bin".into()), Path::new("/home/x"));
    let expected = ["/usr/bin", "/usr/local/bin", "/home/x/.local/bin", "/opt/homebrew/bin"];
    assert_eq!(dirs, expected.map(PathBuf::from));
}

#[cfg(unix)]
#[test]
fn a_daemon_that_dies_while_starting_is_reaped_and_reported() {
    let home = temp_dir("dies");
    let bin = home.join("wingsuit");
    write_mode(&bin, "#!/bin/sh\necho \"no model: $*\" >&2\nexit 2\n", 0o755);
    let port = TcpListener::bind("127.0.0.1:0").unwrap().local_addr().unwrap().port();
    let daemon = Daemon::new(home.clone(), port);
    let error = daemon.start(Some(bin.clone()), Target::Desktop).unwrap_err();
    assert!(error.contains(&format!("no model: daemon --port {port}")), "{error}");
    let status = daemon.status();
    assert_eq!((status.connected, status.pid, status.mode.as_str()), (false, None, "offline"));

    daemon.shutdown();
    let error = daemon.start(Some(bin), Target::Desktop).unwrap_err();
    assert!(error.contains("quitting"));
    std::fs::remove_dir_all(home).unwrap();
}

#[cfg(unix)]
#[test]
fn a_running_daemon_is_joined_but_never_stopped() {
    let health = r#"{"ok":true,"version":"0.2.0","running":false,"stopped":false,"active_run_id":""}"#;
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = listener.local_addr().unwrap().port();
    thread::spawn(move || {
        for stream in listener.incoming() {
            let mut stream = stream.unwrap();
            let mut buf = [0u8; 1024];
            let n = stream.read(&mut buf).unwrap_or(0);
            let ok = String::from_utf8_lossy(&buf[..n]).contains("X-Wingsuit-Token: outside\r\n");
            let text = if ok { reply("200 OK", health) } else { reply("401 Unauthorized", "{}") };
            let _ = stream.write_all(text.as_bytes());
        }
    });
    let home = temp_dir("external");
    let daemon = Daemon::new(home.clone(), port);
    let error = daemon.start(None, Target::Desktop).unwrap_err();
    assert!(error.contains("another program"), "{error}");

    write_mode(&daemon.token_path(), "outside", 0o600);
    let status = daemon.start(None, Target::Desktop).unwrap();
    assert_eq!((status.connected, status.pid, status.mode.as_str()), (true, None, "external"));
    assert!(daemon.start(None, Target::Cdp(9222)).is_err());
    assert!(daemon.stop().is_err());
    assert!(daemon.status().connected);
    std::fs::remove_dir_all(home).unwrap();
}

/// The real binary, on a spare port with a throwaway home. It starts no run, so it never touches
/// the screen. `WINGSUIT_BIN=.../dist/wingsuit cargo test -- --ignored`
#[cfg(unix)]
#[test]
#[ignore = "needs a built wingsuit in WINGSUIT_BIN"]
fn supervises_the_real_daemon() {
    let bin = PathBuf::from(std::env::var_os("WINGSUIT_BIN").expect("WINGSUIT_BIN"));
    let home = temp_dir("real");
    let port = TcpListener::bind("127.0.0.1:0").unwrap().local_addr().unwrap().port();
    let daemon = Arc::new(Daemon::new(home.clone(), port));
    let (tx, rx) = mpsc::channel();
    let events = daemon.clone();
    let reader = thread::spawn(move || {
        events.forward_events(|s| {
            if let Signal::Status(s) = s {
                let _ = tx.send(s);
            }
        })
    });

    let first = daemon.start(Some(bin.clone()), Target::Desktop).unwrap();
    assert!(first.connected && first.pid.is_some() && first.mode == "desktop");
    let token = read_token(&daemon.token_path()).unwrap();
    let ps = Command::new("/bin/ps")
        .args(["-o", "command=", "-p", &first.pid.unwrap().to_string()])
        .output()
        .unwrap();
    let argv = String::from_utf8_lossy(&ps.stdout).into_owned();
    assert!(argv.contains("daemon --port") && !argv.contains(&token), "{argv}");
    // The stream opened: the reader reports status only after a 200 or a lost stream.
    assert!(rx.recv_timeout(Duration::from_secs(5)).unwrap().connected);

    let again = daemon.start(Some(bin.clone()), Target::Desktop).unwrap();
    assert_eq!(again.pid, first.pid, "start is idempotent");
    assert!(daemon.api("GET", "/v1/runs/r9", None).unwrap_err().contains("404"));
    assert!(daemon.api("POST", "/v1/approvals/a9", Some(&json!({"allow": false}))).is_err());

    let moved = daemon.start(Some(bin), Target::Cdp(9)).unwrap();
    assert!(moved.connected && moved.pid != first.pid && moved.mode == "cdp:9");
    assert_ne!(read_token(&daemon.token_path()).unwrap(), token);

    daemon.stop().unwrap();
    assert!(!daemon.status().connected && open(port, PROBE_TIMEOUT).is_err());
    daemon.shutdown();
    reader.join().unwrap();
    std::fs::remove_dir_all(home).unwrap();
}
