//! The IPC contract with the web views. Anything that waits runs off the main thread.

use std::io::Read;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::{mpsc, Arc};
use std::thread;
use std::time::{Duration, Instant};

use serde::Serialize;
use serde_json::{json, Value};
use tauri::{AppHandle, Emitter, LogicalSize, Manager, PhysicalPosition, State};

use crate::daemon::{self, checked_id, Daemon, DaemonStatus, Target};

type Shared<'a> = State<'a, Arc<Daemon>>;

const HUD_WIDTH: f64 = 600.0;
const CLI_TIMEOUT: Duration = Duration::from_secs(120);
const CLI_OUTPUT: u64 = 8 << 20;

async fn blocking<T: Send + 'static>(
    work: impl FnOnce() -> Result<T, String> + Send + 'static,
) -> Result<T, String> {
    tauri::async_runtime::spawn_blocking(work)
        .await
        .map_err(|e| e.to_string())?
}

pub fn wingsuit_bin(home: &Path) -> Option<PathBuf> {
    let exe = std::env::current_exe().ok();
    let bases: Vec<PathBuf> = [
        exe.and_then(|e| e.parent().map(Path::to_path_buf)),
        std::env::current_dir().ok(),
    ]
    .into_iter()
    .flatten()
    .collect();
    let path = daemon::search_path(std::env::var_os("PATH"), home);
    daemon::resolve_binary(std::env::var_os("WINGSUIT_BIN"), &bases, &path)
}

// ---- Daemon ----

#[tauri::command]
pub async fn daemon_status(daemon: Shared<'_>) -> Result<DaemonStatus, String> {
    let daemon = daemon.inner().clone();
    blocking(move || Ok(daemon.status())).await
}

#[tauri::command]
pub async fn daemon_start(
    handle: AppHandle,
    daemon: Shared<'_>,
    cdp_port: Option<u16>,
    app: Option<String>,
) -> Result<DaemonStatus, String> {
    let daemon = daemon.inner().clone();
    let target = Target::new(cdp_port, app)?;
    blocking(move || start_daemon(&handle, &daemon, target)).await
}

pub fn start_daemon(
    handle: &AppHandle,
    daemon: &Daemon,
    target: Target,
) -> Result<DaemonStatus, String> {
    let result = daemon.start(wingsuit_bin(daemon.home()), target);
    let status = result.as_ref().map_or_else(|_| daemon.status(), Clone::clone);
    let _ = handle.emit("wingsuit://daemon-status", status);
    result
}

#[tauri::command]
pub async fn daemon_stop(handle: AppHandle, daemon: Shared<'_>) -> Result<(), String> {
    let daemon = daemon.inner().clone();
    blocking(move || {
        let result = daemon.stop();
        let _ = handle.emit("wingsuit://daemon-status", daemon.status());
        result
    })
    .await
}

// ---- Runs ----

#[derive(Serialize)]
pub struct RunStarted {
    run_id: String,
    status: String,
}

#[tauri::command]
pub async fn run_start(
    daemon: Shared<'_>,
    task: String,
    mode: String,
    dry_run: bool,
    guide: bool,
) -> Result<RunStarted, String> {
    let body = run_body(&task, &mode, dry_run, guide)?;
    let daemon = daemon.inner().clone();
    blocking(move || {
        let reply = daemon.api("POST", "/v1/runs", Some(&body))?;
        let text = |key: &str| reply[key].as_str().unwrap_or_default().to_string();
        Ok(RunStarted {
            run_id: text("run_id"),
            status: text("status"),
        })
    })
    .await
}

fn run_body(task: &str, mode: &str, dry_run: bool, guide: bool) -> Result<Value, String> {
    if task.trim().is_empty() {
        return Err("write a task first".into());
    }
    if !matches!(mode, "act" | "guide" | "dry-run") {
        return Err("mode must be act, guide or dry-run".into());
    }
    Ok(json!({"task": task, "mode": mode, "dry_run": dry_run, "guide": guide}))
}

#[tauri::command]
pub async fn run_stop(daemon: Shared<'_>, run_id: String) -> Result<Value, String> {
    let path = format!("/v1/runs/{}/stop", checked_id(&run_id)?);
    let daemon = daemon.inner().clone();
    blocking(move || daemon.api("POST", &path, Some(&json!({})))).await
}

#[tauri::command]
pub async fn run_get(daemon: Shared<'_>, run_id: String) -> Result<Value, String> {
    let path = format!("/v1/runs/{}", checked_id(&run_id)?);
    let daemon = daemon.inner().clone();
    blocking(move || daemon.api("GET", &path, None)).await
}

#[tauri::command]
pub async fn approval_reply(
    daemon: Shared<'_>,
    approval_id: String,
    allow: bool,
) -> Result<Value, String> {
    let path = format!("/v1/approvals/{}", checked_id(&approval_id)?);
    let daemon = daemon.inner().clone();
    blocking(move || daemon.api("POST", &path, Some(&json!({ "allow": allow })))).await
}

pub fn stop_active_run(daemon: &Daemon) -> Result<(), String> {
    let id = daemon.status().active_run_id;
    if id.is_empty() {
        return Ok(());
    }
    let path = format!("/v1/runs/{}/stop", checked_id(&id)?);
    daemon.api("POST", &path, Some(&json!({}))).map(drop)
}

// ---- Command line ----

#[derive(Debug, Serialize)]
pub struct CliResult {
    ok: bool,
    stdout: String,
    stderr: String,
    code: i32,
}

/// The only commands a web view may run. None of them carries out a task.
pub fn check_cli(subcommand: &str, args: &[String]) -> Result<(), String> {
    let verbs: &[&str] = match subcommand {
        "apps" | "config" | "doctor" | "privacy" | "point" => return Ok(()),
        "workflow" => &["list", "show", "delete", "export", "import"],
        "recipes" => &["list", "delete"],
        "audit" => &["show", "verify"],
        _ => return Err("this command is not allowed".into()),
    };
    match args.first() {
        Some(verb) if verbs.contains(&verb.as_str()) => Ok(()),
        _ => Err(format!("`{subcommand}` allows only: {}", verbs.join(", "))),
    }
}

#[tauri::command]
pub async fn cli_query(
    daemon: Shared<'_>,
    subcommand: String,
    args: Vec<String>,
) -> Result<CliResult, String> {
    check_cli(&subcommand, &args)?;
    let home = daemon.home().to_path_buf();
    blocking(move || {
        let bin = wingsuit_bin(&home)
            .filter(|b| daemon::is_executable(b))
            .ok_or("cannot find the wingsuit program. Install it, or set WINGSUIT_BIN")?;
        let mut command = Command::new(bin);
        command.arg(&subcommand).args(&args).current_dir(&home);
        if let Ok(path) =
            std::env::join_paths(daemon::search_path(std::env::var_os("PATH"), &home))
        {
            command.env("PATH", path);
        }
        capture(command, CLI_TIMEOUT)
    })
    .await
}

fn capture(mut command: Command, timeout: Duration) -> Result<CliResult, String> {
    fn collect(pipe: Option<impl Read + Send + 'static>) -> mpsc::Receiver<Vec<u8>> {
        let (tx, rx) = mpsc::channel();
        thread::spawn(move || {
            let mut out = Vec::new();
            if let Some(pipe) = pipe {
                let _ = pipe.take(CLI_OUTPUT).read_to_end(&mut out);
            }
            let _ = tx.send(out);
        });
        rx
    }
    let mut child = command
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .map_err(|e| format!("cannot start wingsuit: {e}"))?;
    let stdout = collect(child.stdout.take());
    let stderr = collect(child.stderr.take());
    let deadline = Instant::now() + timeout;
    let status = loop {
        if let Some(status) = child.try_wait().map_err(|e| e.to_string())? {
            break status;
        }
        if Instant::now() >= deadline {
            let _ = child.kill();
            let _ = child.wait();
            return Err("wingsuit took too long to answer".into());
        }
        thread::sleep(Duration::from_millis(10));
    };
    let text = |rx: mpsc::Receiver<Vec<u8>>| {
        let bytes = rx.recv_timeout(Duration::from_secs(2)).unwrap_or_default();
        String::from_utf8_lossy(&bytes).into_owned()
    };
    Ok(CliResult {
        ok: status.success(),
        stdout: text(stdout),
        stderr: text(stderr),
        code: status.code().unwrap_or(-1),
    })
}

// ---- Windows ----

#[tauri::command]
pub fn toggle_hud(handle: AppHandle) -> Result<(), String> {
    let hud = handle.get_webview_window("hud").ok_or("no command bar")?;
    let result = if hud.is_visible().unwrap_or(false) {
        hud.hide()
    } else {
        place_hud(&handle, &hud);
        hud.show().and_then(|_| hud.set_focus())
    };
    result.map_err(|e| e.to_string())
}

/// Centered near the top of the display that holds the pointer.
fn place_hud(handle: &AppHandle, hud: &tauri::WebviewWindow) {
    let monitor = handle
        .cursor_position()
        .ok()
        .and_then(|p| handle.monitor_from_point(p.x, p.y).ok().flatten())
        .or_else(|| handle.primary_monitor().ok().flatten());
    let (Some(monitor), Ok(size)) = (monitor, hud.outer_size()) else {
        return;
    };
    let (origin, area) = (monitor.position(), monitor.size());
    let x = origin.x + (area.width as i32 - size.width as i32) / 2;
    let y = origin.y + area.height as i32 / 5;
    let _ = hud.set_position(PhysicalPosition::new(x, y));
}

#[tauri::command]
pub fn hide_hud(handle: AppHandle) -> Result<(), String> {
    let hud = handle.get_webview_window("hud").ok_or("no command bar")?;
    hud.hide().map_err(|e| e.to_string())
}

#[tauri::command]
pub fn open_control_center(handle: AppHandle) -> Result<(), String> {
    let main = handle.get_webview_window("main").ok_or("no main window")?;
    let _ = main.unminimize();
    main.show()
        .and_then(|_| main.set_focus())
        .map_err(|e| e.to_string())
}

#[tauri::command]
pub fn set_hud_height(handle: AppHandle, height: f64) -> Result<(), String> {
    let hud = handle.get_webview_window("hud").ok_or("no command bar")?;
    let size = LogicalSize::new(HUD_WIDTH, hud_height(height)?);
    hud.set_size(size).map_err(|e| e.to_string())
}

fn hud_height(height: f64) -> Result<f64, String> {
    if !height.is_finite() {
        return Err("invalid height".into());
    }
    Ok(height.clamp(48.0, 900.0))
}

// ---- System ----

pub fn settings_url(pane: &str) -> Result<String, String> {
    let anchor = match pane {
        "accessibility" => "Privacy_Accessibility",
        "screen-recording" => "Privacy_ScreenCapture",
        "input-monitoring" => "Privacy_ListenEvent",
        "microphone" => "Privacy_Microphone",
        _ => return Err("unknown settings pane".into()),
    };
    Ok(format!(
        "x-apple.systempreferences:com.apple.preference.security?{anchor}"
    ))
}

#[tauri::command]
pub async fn open_macos_settings(pane: String) -> Result<(), String> {
    let url = settings_url(&pane)?;
    if !cfg!(target_os = "macos") {
        return Err("these settings exist only on macOS".into());
    }
    blocking(move || {
        let status = Command::new("/usr/bin/open")
            .arg(url)
            .status()
            .map_err(|e| e.to_string())?;
        status
            .success()
            .then_some(())
            .ok_or_else(|| "cannot open System Settings".into())
    })
    .await
}

#[derive(Serialize)]
pub struct AppInfo {
    version: String,
    wingsuit_bin: Option<String>,
    binary_exists: bool,
    os: String,
    arch: String,
}

#[tauri::command]
pub fn app_info(handle: AppHandle, daemon: Shared<'_>) -> AppInfo {
    let bin = wingsuit_bin(daemon.home());
    AppInfo {
        version: handle.package_info().version.to_string(),
        binary_exists: bin.as_deref().is_some_and(daemon::is_executable),
        wingsuit_bin: bin.map(|b| b.display().to_string()),
        os: std::env::consts::OS.into(),
        arch: std::env::consts::ARCH.into(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn cli(subcommand: &str, args: &[&str]) -> bool {
        let args: Vec<String> = args.iter().map(|a| a.to_string()).collect();
        check_cli(subcommand, &args).is_ok()
    }

    #[test]
    fn cli_allows_only_the_listed_commands() {
        for sub in ["apps", "config", "doctor", "privacy", "point"] {
            assert!(cli(sub, &[]), "{sub}");
        }
        for sub in [
            "run", "bash", "sh", "daemon", "eval", "chat", "listen", "live", "mcp", "bench",
            "body-server", "daytona", "", " apps", "Apps", "--help", "apps;sh", "/bin/sh",
        ] {
            assert!(!cli(sub, &["list"]), "{sub}");
        }
    }

    #[test]
    fn cli_checks_the_first_argument_of_grouped_commands() {
        for verb in ["list", "show", "delete", "export", "import"] {
            assert!(cli("workflow", &[verb, "x"]), "{verb}");
        }
        assert!(cli("recipes", &["list"]) && cli("recipes", &["delete", "1"]));
        assert!(cli("audit", &["show"]) && cli("audit", &["verify"]));

        assert!(!cli("workflow", &["run", "x"]));
        assert!(!cli("workflow", &["save", "x"]));
        assert!(!cli("workflow", &["--dry-run", "run", "x"]));
        assert!(!cli("workflow", &["--", "run"]));
        assert!(!cli("recipes", &["clear"]));
        assert!(!cli("audit", &["purge"]));
        for sub in ["workflow", "recipes", "audit"] {
            assert!(!cli(sub, &[]), "{sub}");
        }
    }

    #[test]
    fn settings_open_only_known_panes() {
        let base = "x-apple.systempreferences:com.apple.preference.security?";
        for (pane, anchor) in [
            ("accessibility", "Privacy_Accessibility"),
            ("screen-recording", "Privacy_ScreenCapture"),
            ("input-monitoring", "Privacy_ListenEvent"),
            ("microphone", "Privacy_Microphone"),
        ] {
            assert_eq!(settings_url(pane).unwrap(), format!("{base}{anchor}"));
        }
        for pane in ["", "camera", "Accessibility", "https://example.com", "microphone&x"] {
            assert!(settings_url(pane).is_err(), "{pane}");
        }
    }

    #[test]
    fn run_body_matches_the_daemon() {
        let body = run_body("say \"hi\"\n", "dry-run", true, false).unwrap();
        assert_eq!(
            body,
            json!({"task": "say \"hi\"\n", "mode": "dry-run", "dry_run": true, "guide": false})
        );
        assert!(run_body("  ", "act", false, false).is_err());
        assert!(run_body("x", "point", false, false).is_err());
    }

    #[test]
    fn hud_height_is_bounded() {
        assert_eq!(hud_height(200.0), Ok(200.0));
        assert_eq!(hud_height(1e9), Ok(900.0));
        assert_eq!(hud_height(-1.0), Ok(48.0));
        assert!(hud_height(f64::NAN).is_err());
    }

    #[cfg(unix)]
    #[test]
    fn capture_passes_arguments_literally_and_enforces_the_timeout() {
        let mut echo = Command::new("/bin/echo");
        echo.arg("$(id); `id` && x");
        let out = capture(echo, Duration::from_secs(5)).unwrap();
        assert_eq!((out.ok, out.code), (true, 0));
        assert_eq!(out.stdout, "$(id); `id` && x\n");

        let mut sleep = Command::new("/bin/sleep");
        sleep.arg("30");
        let started = Instant::now();
        assert!(capture(sleep, Duration::from_millis(100)).is_err());
        assert!(started.elapsed() < Duration::from_secs(5));
    }
}
