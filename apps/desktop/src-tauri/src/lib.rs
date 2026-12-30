//! Desktop shell over `wingsuit daemon`: windows, tray, global shortcut and the daemon's lifetime.

mod commands;
mod daemon;

use std::sync::Arc;
use std::thread;

use serde_json::json;
use tauri::menu::{Menu, MenuItem, PredefinedMenuItem};
use tauri::tray::TrayIconBuilder;
use tauri::{App, AppHandle, Emitter, Manager, RunEvent, WindowEvent};
use tauri_plugin_global_shortcut::{GlobalShortcutExt, ShortcutState};

use daemon::{Daemon, Signal, Target, DEFAULT_PORT};

const SHORTCUT: &str = "CmdOrCtrl+Alt+Space";

pub fn run() {
    let app = tauri::Builder::default()
        .plugin(
            tauri_plugin_global_shortcut::Builder::new()
                .with_handler(|app, _, event| {
                    if event.state() == ShortcutState::Pressed {
                        report(commands::toggle_hud(app.clone()));
                        let _ = app.emit("wingsuit://shortcut-toggle", json!({}));
                    }
                })
                .build(),
        )
        .invoke_handler(tauri::generate_handler![
            commands::daemon_status,
            commands::daemon_start,
            commands::daemon_stop,
            commands::run_start,
            commands::run_stop,
            commands::run_get,
            commands::approval_reply,
            commands::cli_query,
            commands::toggle_hud,
            commands::hide_hud,
            commands::open_control_center,
            commands::set_hud_height,
            commands::open_macos_settings,
            commands::app_info,
        ])
        .setup(setup)
        // Wingsuit lives in the menu bar: closing a window hides it, and Quit ends the app.
        .on_window_event(|window, event| {
            if let WindowEvent::CloseRequested { api, .. } = event {
                api.prevent_close();
                let _ = window.hide();
            }
        })
        .build(tauri::generate_context!())
        .expect("cannot start Wingsuit");

    app.run(|app, event| match event {
        RunEvent::Exit => app.state::<Arc<Daemon>>().shutdown(),
        #[cfg(target_os = "macos")]
        RunEvent::Reopen {
            has_visible_windows: false,
            ..
        } => report(commands::open_control_center(app.clone())),
        _ => {}
    });
}

fn report<T>(result: Result<T, String>) {
    if let Err(e) = result {
        eprintln!("wingsuit: {e}");
    }
}

fn setup(app: &mut App) -> Result<(), Box<dyn std::error::Error>> {
    let home = dirs::home_dir().ok_or("no home folder")?;
    let daemon = Arc::new(Daemon::new(home, DEFAULT_PORT));
    app.manage(daemon.clone());

    build_tray(app.handle())?;
    // Another program may own the shortcut. The tray still opens the command bar.
    if let Err(e) = app.global_shortcut().register(SHORTCUT) {
        eprintln!("wingsuit: cannot register {SHORTCUT}: {e}");
    }

    let handle = app.handle().clone();
    let events = daemon.clone();
    thread::spawn(move || {
        events.forward_events(|signal| {
            let _ = match signal {
                Signal::Event(event) => handle.emit("wingsuit://daemon-event", event),
                Signal::Status(status) => handle.emit("wingsuit://daemon-status", status),
            };
        })
    });
    // An idle desktop daemon touches neither the screen nor the keyboard.
    let handle = app.handle().clone();
    thread::spawn(move || report(commands::start_daemon(&handle, &daemon, Target::Desktop)));
    Ok(())
}

fn build_tray(app: &AppHandle) -> tauri::Result<()> {
    let item = |id: &str, text: &str| MenuItem::with_id(app, id, text, true, None::<&str>);
    let menu = Menu::with_items(
        app,
        &[
            &MenuItem::with_id(app, "hud", "Toggle Command Bar", true, Some(SHORTCUT))?,
            &item("open", "Open Control Center")?,
            &PredefinedMenuItem::separator(app)?,
            &item("workflows", "Workflows")?,
            &item("safety", "Safety & Privacy")?,
            &item("doctor", "Permissions & Doctor")?,
            &PredefinedMenuItem::separator(app)?,
            &item("stop", "Stop Active Run")?,
            &PredefinedMenuItem::separator(app)?,
            &item("quit", "Quit")?,
        ],
    )?;
    TrayIconBuilder::with_id("wingsuit")
        .icon_templated(tauri::include_image!("icons/tray-icon.png"))
        .tooltip("Wingsuit")
        .menu(&menu)
        .show_menu_on_left_click(true)
        .on_menu_event(|app, event| match event.id().as_ref() {
            "hud" => report(commands::toggle_hud(app.clone())),
            "open" => report(commands::open_control_center(app.clone())),
            tab @ ("workflows" | "safety" | "doctor") => {
                report(commands::open_control_center(app.clone()));
                let _ = app.emit("wingsuit://navigate", json!({ "tab": tab }));
            }
            "stop" => {
                let daemon = app.state::<Arc<Daemon>>().inner().clone();
                thread::spawn(move || report(commands::stop_active_run(&daemon)));
            }
            "quit" => app.exit(0),
            _ => {}
        })
        .build(app)?;
    Ok(())
}
