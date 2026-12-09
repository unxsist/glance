//! What the page asks of this computer beyond the engine: showing a file or
//! folder in the file manager, choosing a folder, and starting Glance when
//! the user logs in.
//!
//! Starting at login is a file or a registry value of the user's own, the
//! way each system expects it: an autostart entry on Linux
//! (`~/.config/autostart`), a launch agent on macOS (`~/Library/LaunchAgents`)
//! and a `Run` value on Windows. Glance then starts with `--hidden`, in the
//! tray.

// Windows keeps its login start in the registry; the file helpers serve the others.
#![cfg_attr(windows, allow(dead_code))]

use std::path::{Path, PathBuf};

use tauri::AppHandle;
use tauri_plugin_opener::OpenerExt;

/// The flag a login start carries: the window stays closed, the tray shows.
pub const HIDDEN: &str = "--hidden";

fn home() -> Option<PathBuf> {
    std::env::var_os(if cfg!(windows) { "USERPROFILE" } else { "HOME" })
        .filter(|h| !h.is_empty())
        .map(PathBuf::from)
}

/// `~` and `~/…` against the home folder; anything else as given.
fn expand(path: &str) -> Option<PathBuf> {
    if path == "~" {
        return home();
    }
    if let Some(rest) = path.strip_prefix("~/").or_else(|| path.strip_prefix("~\\")) {
        return home().map(|h| h.join(rest));
    }
    Some(PathBuf::from(path))
}

/// Shows a file or folder in the file manager: a folder is opened, a file is
/// shown selected in its folder. Only paths that exist, and never something
/// that would run (an app bundle is shown, not opened).
#[tauri::command]
pub fn reveal_path(app: AppHandle, path: String) -> Result<(), String> {
    let full = expand(path.trim()).ok_or("no home folder")?;
    if !full.is_absolute() {
        return Err(format!("{path} is not a full path"));
    }
    let full = full
        .canonicalize()
        .map_err(|_| format!("{path} does not exist"))?;
    let opener = app.opener();
    if full.is_dir() && full.extension().is_none() {
        opener
            .open_path(full.to_string_lossy(), None::<&str>)
            .map_err(|e| e.to_string())
    } else {
        opener.reveal_item_in_dir(&full).map_err(|e| e.to_string())
    }
}

/// Asks for a folder with the system's own picker, starting at `start` when
/// it is one; None when the user cancels.
#[tauri::command]
pub async fn choose_folder(
    app: AppHandle,
    title: String,
    start: Option<String>,
) -> Result<Option<String>, String> {
    use tauri::Manager;
    use tauri_plugin_dialog::DialogExt;
    let mut dialog = app.dialog().file().set_title(title);
    if let Some(dir) = start.and_then(|s| expand(s.trim())).filter(|p| p.is_dir()) {
        dialog = dialog.set_directory(dir);
    }
    if let Some(main) = app.get_webview_window("main") {
        dialog = dialog.set_parent(&main);
    }
    let picked = tauri::async_runtime::spawn_blocking(move || dialog.blocking_pick_folder())
        .await
        .map_err(|e| e.to_string())?;
    Ok(picked
        .and_then(|p| p.into_path().ok())
        .map(|p| p.to_string_lossy().into_owned()))
}

/// The program a login start runs: the AppImage itself when Glance runs as
/// one (its own executable is inside a mount that goes away), else this one.
fn program() -> Result<PathBuf, String> {
    if let Some(image) = std::env::var_os("APPIMAGE").filter(|p| !p.is_empty()) {
        return Ok(PathBuf::from(image));
    }
    std::env::current_exe().map_err(|e| format!("cannot tell where Glance is: {e}"))
}

/// One argument of an autostart entry's `Exec` line, quoted as the desktop
/// entry specification asks.
fn desktop_quote(arg: &str) -> String {
    let mut out = String::from("\"");
    for c in arg.chars() {
        if matches!(c, '"' | '`' | '$' | '\\') {
            out.push('\\');
        }
        out.push(c);
    }
    out.push('"');
    out
}

/// The Linux autostart entry.
pub fn desktop_entry(program: &Path) -> String {
    format!(
        "[Desktop Entry]\nType=Application\nName=Glance\nComment=Desk screens for your computer and your coding agents\nExec={} {HIDDEN}\nTerminal=false\nX-GNOME-Autostart-enabled=true\n",
        desktop_quote(&program.to_string_lossy())
    )
}

fn xml_escape(text: &str) -> String {
    text.replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
        .replace('"', "&quot;")
}

/// The macOS launch agent.
pub fn launch_agent(label: &str, program: &Path) -> String {
    format!(
        r#"<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>{}</string>
  <key>ProgramArguments</key>
  <array>
    <string>{}</string>
    <string>{HIDDEN}</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>ProcessType</key>
  <string>Interactive</string>
</dict>
</plist>
"#,
        xml_escape(label),
        xml_escape(&program.to_string_lossy())
    )
}

/// The file that makes Glance start at login, on Linux and macOS.
fn login_file(identifier: &str) -> Option<PathBuf> {
    if cfg!(target_os = "macos") {
        return home().map(|h| {
            h.join("Library")
                .join("LaunchAgents")
                .join(format!("{identifier}.plist"))
        });
    }
    let config = std::env::var_os("XDG_CONFIG_HOME")
        .filter(|d| !d.is_empty())
        .map(PathBuf::from)
        .or_else(|| home().map(|h| h.join(".config")))?;
    Some(
        config
            .join("autostart")
            .join(format!("{identifier}.desktop")),
    )
}

/// Writes `content` to `path` (its folder made when missing), or removes the file for None.
pub fn put(path: &Path, content: Option<&str>) -> Result<(), String> {
    match content {
        Some(text) => {
            if let Some(dir) = path.parent() {
                std::fs::create_dir_all(dir)
                    .map_err(|e| format!("cannot make {}: {e}", dir.display()))?;
            }
            std::fs::write(path, text).map_err(|e| format!("cannot write {}: {e}", path.display()))
        }
        None => match std::fs::remove_file(path) {
            Ok(()) => Ok(()),
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(()),
            Err(e) => Err(format!("cannot remove {}: {e}", path.display())),
        },
    }
}

/// Whether an autostart entry or launch agent at `path` starts Glance.
pub fn file_says_on(path: &Path) -> bool {
    std::fs::read_to_string(path)
        .map(|text| !text.lines().any(|l| l.trim() == "Hidden=true"))
        .unwrap_or(false)
}

#[cfg(windows)]
mod run_key {
    use std::os::windows::process::CommandExt;
    use std::process::Command;

    const KEY: &str = r"HKCU\Software\Microsoft\Windows\CurrentVersion\Run";
    const NAME: &str = "Glance";

    fn reg(args: &[&str]) -> std::io::Result<std::process::Output> {
        Command::new("reg")
            .args(args)
            .creation_flags(0x0800_0000) // CREATE_NO_WINDOW
            .output()
    }

    pub fn get() -> Result<bool, String> {
        reg(&["query", KEY, "/v", NAME])
            .map(|o| o.status.success())
            .map_err(|e| e.to_string())
    }

    pub fn set(on: bool, program: &str) -> Result<(), String> {
        let value = format!("\"{program}\" {}", super::HIDDEN);
        let out = if on {
            reg(&["add", KEY, "/v", NAME, "/t", "REG_SZ", "/d", &value, "/f"])
        } else if get()? {
            reg(&["delete", KEY, "/v", NAME, "/f"])
        } else {
            return Ok(());
        }
        .map_err(|e| e.to_string())?;
        if out.status.success() {
            Ok(())
        } else {
            Err(String::from_utf8_lossy(&out.stderr).trim().to_string())
        }
    }
}

/// Whether Glance starts when the user logs in.
#[tauri::command]
pub fn login_item_state(app: AppHandle) -> Result<bool, String> {
    #[cfg(windows)]
    {
        let _ = app;
        run_key::get()
    }
    #[cfg(not(windows))]
    {
        let path = login_file(&app.config().identifier).ok_or("no home folder")?;
        Ok(file_says_on(&path))
    }
}

/// Starts Glance at login, or stops doing so.
#[tauri::command]
pub fn login_item_set(app: AppHandle, on: bool) -> Result<(), String> {
    let program = program()?;
    #[cfg(windows)]
    {
        let _ = app;
        run_key::set(on, &program.to_string_lossy())
    }
    #[cfg(not(windows))]
    {
        let identifier = &app.config().identifier;
        let path = login_file(identifier).ok_or("no home folder")?;
        let content = if cfg!(target_os = "macos") {
            launch_agent(identifier, &program)
        } else {
            desktop_entry(&program)
        };
        put(&path, on.then_some(content.as_str()))
    }
}

/// Lets the main window's page share a screen or a window (`getDisplayMedia`)
/// on Linux: WebKitGTK keeps media capture off unless the app turns it on,
/// and asks the app for every capture request. Only screen and window
/// sharing is allowed; camera and microphone requests are refused. The
/// system's own picker (the desktop portal) then asks the user what to share.
#[cfg(target_os = "linux")]
pub fn allow_screen_sharing(window: &tauri::WebviewWindow) {
    let _ = window.with_webview(|webview| {
        use webkit2gtk::glib::object::Cast;
        use webkit2gtk::glib::translate::ToGlibPtr;
        use webkit2gtk::{
            PermissionRequestExt, SettingsExt, UserMediaPermissionRequest, WebViewExt,
        };
        let view = webview.inner();
        if let Some(settings) = WebViewExt::settings(&view) {
            settings.set_enable_media_stream(true);
        }
        view.connect_permission_request(|_, request| {
            let Some(media) = request.downcast_ref::<UserMediaPermissionRequest>() else {
                return false;
            };
            // SAFETY: a plain getter on the request WebKitGTK handed us.
            let display = unsafe {
                webkit2gtk::ffi::webkit_user_media_permission_is_for_display_device(
                    media.to_glib_none().0,
                ) != 0
            };
            if display {
                request.allow();
            } else {
                request.deny();
            }
            true
        });
    });
}

#[cfg(test)]
mod tests {
    use super::*;

    fn temp(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("glance-system-{}-{name}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        dir
    }

    #[test]
    fn the_autostart_entry_quotes_the_program() {
        let entry = desktop_entry(Path::new("/opt/Glance $1/glance"));
        assert!(
            entry.contains("Exec=\"/opt/Glance \\$1/glance\" --hidden\n"),
            "{entry}"
        );
        assert!(entry.starts_with("[Desktop Entry]\nType=Application\nName=Glance\n"));
    }

    #[test]
    fn the_launch_agent_escapes_the_program() {
        let plist = launch_agent(
            "io.example.glance",
            Path::new("/Applications/A&B.app/Contents/MacOS/glance"),
        );
        assert!(plist.contains("<string>io.example.glance</string>"));
        assert!(plist.contains("<string>/Applications/A&amp;B.app/Contents/MacOS/glance</string>"));
        assert!(plist.contains("<string>--hidden</string>"));
        assert!(plist.contains("<key>RunAtLoad</key>\n  <true/>"));
    }

    #[test]
    fn a_login_file_is_written_and_removed() {
        let dir = temp("login");
        let path = dir.join("autostart").join("glance.desktop");
        assert!(!file_says_on(&path));
        put(&path, Some(&desktop_entry(Path::new("/usr/bin/glance")))).unwrap();
        assert!(file_says_on(&path));
        // An entry the desktop turned off counts as off.
        std::fs::write(&path, "[Desktop Entry]\nHidden=true\n").unwrap();
        assert!(!file_says_on(&path));
        put(&path, None).unwrap();
        assert!(!path.exists());
        // Removing what is not there is fine.
        put(&path, None).unwrap();
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn paths_expand_from_home() {
        let home = home().unwrap();
        assert_eq!(expand("~").unwrap(), home);
        assert_eq!(expand("~/x/y").unwrap(), home.join("x/y"));
        assert_eq!(expand("/etc").unwrap(), PathBuf::from("/etc"));
    }
}
