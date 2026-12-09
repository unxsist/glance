//! The Rust side of the Glance desktop app.
//!
//! The page (TypeScript, in `../src`) draws everything. This side does what a
//! page cannot: find and start the engine (`engine`), carry the socket to it
//! (`pipe`), own the tray icon and its popover window (`tray`), show files in
//! the file manager and start at login (`system`), take the display for the
//! screen mirror where the window cannot (`capture`), and keep the app alive
//! in the tray when its window is closed.

mod capture;
mod engine;
mod pipe;
mod system;
mod tray;

use tauri::{AppHandle, Emitter, Manager, RunEvent, WindowEvent};
use tauri_plugin_opener::OpenerExt;

/// Brings the main window up, optionally at a view (`boards`, `agents`).
pub(crate) fn show_main_window(app: &AppHandle, view: Option<&str>) {
    if let Some(window) = app.get_webview_window("main") {
        let _ = window.unminimize();
        let _ = window.show();
        let _ = window.set_focus();
        if let Some(view) = view {
            let _ = window.emit(
                "tray-action",
                serde_json::json!({ "kind": "open", "view": view }),
            );
        }
    }
}

#[tauri::command]
fn show_main(app: AppHandle, view: String) {
    tray::hide_popover(&app);
    show_main_window(&app, Some(&view));
}

#[tauri::command]
fn hide_popover(app: AppHandle) {
    tray::hide_popover(&app);
}

#[tauri::command]
fn quit_app(app: AppHandle) {
    app.exit(0);
}

/// Opens a web address in the user's browser. Only http and https: the page
/// shows text from agents, and none of it may become a way to launch things.
#[tauri::command]
fn open_external(app: AppHandle, url: String) -> Result<(), String> {
    if !(url.starts_with("https://") || url.starts_with("http://")) {
        return Err("only web addresses can be opened".into());
    }
    app.opener()
        .open_url(url, None::<&str>)
        .map_err(|e| e.to_string())
}

#[cfg_attr(mobile, tauri::mobile_entry_point)]
/// `kill`, a logout or Ctrl-C ends the app the same way Quit does, so the
/// engine it started stops with it instead of being left behind.
#[cfg(unix)]
fn quit_on_signal(app: AppHandle) {
    use tokio::signal::unix::{signal, SignalKind};
    tauri::async_runtime::spawn(async move {
        let (Ok(mut term), Ok(mut int)) = (
            signal(SignalKind::terminate()),
            signal(SignalKind::interrupt()),
        ) else {
            return;
        };
        tokio::select! {
            _ = term.recv() => {}
            _ = int.recv() => {}
        }
        app.exit(0);
    });
}

pub fn run() {
    let app = tauri::Builder::default()
        // Starting Glance again shows the window of the one that runs: with
        // the window closed to the tray, that is how most people get it back.
        .plugin(tauri_plugin_single_instance::init(|app, _args, _cwd| {
            show_main_window(app, None);
        }))
        .plugin(tauri_plugin_opener::init())
        .plugin(tauri_plugin_dialog::init())
        .manage(engine::EngineHost::default())
        .manage(pipe::Sockets::default())
        .manage(tray::TrayState::default())
        .invoke_handler(tauri::generate_handler![
            engine::engine_info,
            engine::engine_start,
            engine::engine_restart,
            pipe::socket_open,
            pipe::socket_send,
            pipe::socket_close,
            tray::tray_update,
            tray::popover_state,
            tray::size_popover,
            show_main,
            hide_popover,
            quit_app,
            open_external,
            system::reveal_path,
            system::choose_folder,
            capture::capture_display,
            system::login_item_state,
            system::login_item_set,
        ])
        .setup(|app| {
            let tray = tray::create(app.handle());
            if let Err(error) = &tray {
                // No tray (a Linux desktop without one): the window still works.
                eprintln!("glance: no tray icon: {error}");
            }
            if let Some(main) = app.get_webview_window("main") {
                #[cfg(target_os = "linux")]
                system::allow_screen_sharing(&main);
                // Started at login: in the tray only, when there is one.
                if tray.is_ok() && std::env::args().any(|a| a == system::HIDDEN) {
                    let _ = main.hide();
                }
            }
            #[cfg(unix)]
            quit_on_signal(app.handle().clone());
            Ok(())
        })
        .on_window_event(|window, event| match event {
            // Closing the window keeps Glance in the tray; Quit is in the tray menu.
            WindowEvent::CloseRequested { api, .. } if window.label() == "main" => {
                api.prevent_close();
                let _ = window.hide();
            }
            WindowEvent::Focused(false) if window.label() == tray::POPOVER => {
                tray::hide_popover(window.app_handle());
            }
            _ => {}
        })
        .build(tauri::generate_context!())
        .expect("the Glance window could not be created");

    app.run(|app, event| match event {
        RunEvent::Exit => {
            // The engine this app started stops with it; one that was already
            // running is left alone.
            app.state::<engine::EngineHost>().stop();
        }
        #[cfg(target_os = "macos")]
        RunEvent::Reopen { .. } => show_main_window(app, None),
        _ => {}
    });
}
