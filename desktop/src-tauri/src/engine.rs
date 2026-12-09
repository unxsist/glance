//! Finding the engine on this computer, and running the bundled one.
//!
//! An engine (`glanced`) writes its address and token to `control.json`
//! (docs/agent-api.md, "Connecting"). The app reads that file the way
//! `glancectl` does, checks that something answers there, and when nothing
//! does it starts the `glanced` that was bundled next to it. A build without
//! an engine reports `bundled: false` and the page offers an engine on
//! another computer or the sample instead.

use std::io::{Read, Write};
use std::net::{TcpStream, ToSocketAddrs};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::Mutex;
use std::time::{Duration, Instant};

use serde::{Deserialize, Serialize};
use tauri::{AppHandle, Manager, State};

/// The engine this app started, if any.
#[derive(Default)]
pub struct EngineHost {
    child: Mutex<Option<Child>>,
}

#[derive(Clone, Serialize, Deserialize)]
pub struct Address {
    url: String,
    token: String,
}

#[derive(Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct EngineInfo {
    os: &'static str,
    version: String,
    /// This build has an engine it can start.
    bundled: bool,
    /// An engine that answers now.
    running: Option<Address>,
    /// This app started it.
    managed: bool,
    problem: Option<String>,
    /// Where the engine this app starts writes its log.
    log: Option<String>,
}

impl EngineHost {
    fn managed(&self) -> bool {
        let mut child = self.child.lock().unwrap();
        match child.as_mut().map(|c| c.try_wait()) {
            Some(Ok(None)) => true,
            Some(_) => {
                // It exited (or cannot be asked): forget it.
                *child = None;
                false
            }
            None => false,
        }
    }

    /// Stops the engine this app started: asks it to stop (it saves and
    /// closes its boards cleanly on SIGTERM, or on Windows when its standard
    /// input closes), then insists.
    pub fn stop(&self) {
        let Some(mut child) = self.child.lock().unwrap().take() else {
            return;
        };
        #[cfg(windows)]
        {
            // `--stop-on-eof`: closing our end is the request.
            drop(child.stdin.take());
            let deadline = Instant::now() + Duration::from_secs(3);
            while Instant::now() < deadline {
                if matches!(child.try_wait(), Ok(Some(_))) {
                    return;
                }
                std::thread::sleep(Duration::from_millis(50));
            }
        }
        #[cfg(unix)]
        {
            // SAFETY: a plain signal to a child process this app spawned and has not reaped.
            unsafe { libc::kill(child.id() as libc::pid_t, libc::SIGTERM) };
            let deadline = Instant::now() + Duration::from_secs(3);
            while Instant::now() < deadline {
                if matches!(child.try_wait(), Ok(Some(_))) {
                    return;
                }
                std::thread::sleep(Duration::from_millis(50));
            }
        }
        let _ = child.kill();
        let _ = child.wait();
    }
}

fn os_name() -> &'static str {
    if cfg!(target_os = "macos") {
        "macos"
    } else if cfg!(target_os = "windows") {
        "windows"
    } else {
        "linux"
    }
}

fn home() -> Option<PathBuf> {
    std::env::var_os(if cfg!(windows) { "USERPROFILE" } else { "HOME" }).map(PathBuf::from)
}

/// Where the engine writes its address and token: `$GLANCE_CONTROL_CONFIG`,
/// else `~/.config/glance/control.json` (also on macOS), and on Windows
/// `%LOCALAPPDATA%\Glance\control.json`, as `glancectl` reads it.
fn control_config() -> Option<PathBuf> {
    match std::env::var_os("GLANCE_CONTROL_CONFIG") {
        Some(path) if !path.is_empty() => Some(PathBuf::from(path)),
        _ if cfg!(windows) => std::env::var_os("LOCALAPPDATA")
            .filter(|d| !d.is_empty())
            .map(|d| PathBuf::from(d).join("Glance").join("control.json")),
        _ => home().map(|h| h.join(".config").join("glance").join("control.json")),
    }
}

fn read_control(path: &Path) -> Option<Address> {
    let text = std::fs::read_to_string(path).ok()?;
    let address: Address = serde_json::from_str(&text).ok()?;
    (!address.url.is_empty() && !address.token.is_empty()).then_some(address)
}

/// Whether an engine answers `GET /v1/health` at `url` (the one route that needs no token).
fn healthy(url: &str) -> bool {
    let Ok(parsed) = tauri::Url::parse(url) else {
        return false;
    };
    let (Some(host), Some(port)) = (parsed.host_str(), parsed.port_or_known_default()) else {
        return false;
    };
    // The engine binds 0.0.0.0 with --lan; it is reached on this computer either way.
    let host = if host == "0.0.0.0" { "127.0.0.1" } else { host };
    let Ok(mut addresses) = (host, port).to_socket_addrs() else {
        return false;
    };
    let Some(address) = addresses.next() else {
        return false;
    };
    let Ok(mut stream) = TcpStream::connect_timeout(&address, Duration::from_millis(500)) else {
        return false;
    };
    let _ = stream.set_read_timeout(Some(Duration::from_millis(1500)));
    let _ = stream.set_write_timeout(Some(Duration::from_millis(500)));
    let request =
        format!("GET /v1/health HTTP/1.1\r\nHost: {host}:{port}\r\nConnection: close\r\n\r\n");
    if stream.write_all(request.as_bytes()).is_err() {
        return false;
    }
    let mut reply = String::new();
    let _ = stream.take(4096).read_to_string(&mut reply);
    reply.starts_with("HTTP/1.1 200") && reply.contains("\"ok\"")
}

fn running() -> Option<Address> {
    let address = read_control(&control_config()?)?;
    healthy(&address.url).then_some(address)
}

/// The bundled engine: `$GLANCE_ENGINE_BIN` (development), else `glanced`
/// next to the app's own executable, where the bundle puts it.
fn engine_binary() -> Option<PathBuf> {
    if let Some(path) = std::env::var_os("GLANCE_ENGINE_BIN").filter(|p| !p.is_empty()) {
        let path = PathBuf::from(path);
        return path.is_file().then_some(path);
    }
    let name = if cfg!(windows) {
        "glanced.exe"
    } else {
        "glanced"
    };
    let path = std::env::current_exe().ok()?.parent()?.join(name);
    path.is_file().then_some(path)
}

/// The engine's log, next to the app's own logs.
fn log_file(app: &AppHandle) -> Option<PathBuf> {
    app.path()
        .app_log_dir()
        .ok()
        .map(|dir| dir.join("engine.log"))
}

fn info(app: &AppHandle, problem: Option<String>) -> EngineInfo {
    let running = running();
    EngineInfo {
        os: os_name(),
        version: app.package_info().version.to_string(),
        bundled: engine_binary().is_some(),
        managed: running.is_some() && app.state::<EngineHost>().managed(),
        running,
        problem,
        log: log_file(app).map(|p| p.to_string_lossy().into_owned()),
    }
}

#[tauri::command]
pub async fn engine_info(app: AppHandle) -> EngineInfo {
    tauri::async_runtime::spawn_blocking(move || info(&app, None))
        .await
        .expect("engine_info")
}

/// Starts the bundled engine unless one already answers, and waits until it does.
#[tauri::command]
pub async fn engine_start(app: AppHandle) -> Result<EngineInfo, String> {
    tauri::async_runtime::spawn_blocking(move || start(&app))
        .await
        .map_err(|e| e.to_string())?
}

/// Restarts the engine this app started, so it reads what changed on disk
/// (a machine just paired). An engine that runs on its own is not touched.
#[tauri::command]
pub async fn engine_restart(app: AppHandle) -> Result<EngineInfo, String> {
    tauri::async_runtime::spawn_blocking(move || {
        let host: State<EngineHost> = app.state();
        if !host.managed() {
            return Err("This engine was not started by the app; restart it where it runs.".into());
        }
        host.stop();
        let deadline = Instant::now() + Duration::from_secs(5);
        while running().is_some() && Instant::now() < deadline {
            std::thread::sleep(Duration::from_millis(100));
        }
        start(&app)
    })
    .await
    .map_err(|e| e.to_string())?
}

/// Spawns from the main thread. Linux ties "die with your parent" to the
/// thread that spawned, not to the process: started from a worker thread, the
/// engine would get its signal as soon as that thread was retired, seconds
/// later. The main thread lives as long as the app does.
fn spawn_on_main_thread(app: &AppHandle, mut command: Command) -> std::io::Result<Child> {
    let (done, result) = std::sync::mpsc::channel();
    app.run_on_main_thread(move || {
        let _ = done.send(command.spawn());
    })
    .map_err(|e| std::io::Error::other(e.to_string()))?;
    result
        .recv()
        .map_err(|e| std::io::Error::other(e.to_string()))?
}

fn start(app: &AppHandle) -> Result<EngineInfo, String> {
    if running().is_some() {
        return Ok(info(app, None));
    }
    let host: State<EngineHost> = app.state();
    host.stop();
    let binary = engine_binary().ok_or("This build of Glance has no engine in it.")?;
    let log = log_file(app);
    let output = |log: &Option<PathBuf>| -> Stdio {
        log.as_ref()
            .and_then(|path| {
                std::fs::create_dir_all(path.parent()?).ok()?;
                std::fs::OpenOptions::new()
                    .create(true)
                    .append(true)
                    .open(path)
                    .ok()
            })
            .map(Stdio::from)
            .unwrap_or_else(Stdio::null)
    };

    let mut command = Command::new(&binary);
    command.arg("run").arg("--quiet");
    // For development and tests: `--virtual 2 --cockpit sample --no-serial`.
    if let Ok(extra) = std::env::var("GLANCE_ENGINE_ARGS") {
        command.args(extra.split_whitespace());
    }
    // The engine looks for its fonts and art next to itself; the bundle keeps
    // them with the app's resources, which is elsewhere on Linux.
    if std::env::var_os("GLANCE_ASSETS").is_none() {
        if let Ok(assets) = app.path().resource_dir().map(|dir| dir.join("Assets")) {
            if assets.join("fonts").is_dir() {
                command.env("GLANCE_ASSETS", assets);
            }
        }
    }
    // The firmware Flash offers: the images the web flasher serves, bundled.
    if std::env::var_os("GLANCE_FIRMWARE").is_none() {
        if let Ok(firmware) = app.path().resource_dir().map(|dir| dir.join("Firmware")) {
            if firmware.join("manifest.json").is_file() {
                command.env("GLANCE_FIRMWARE", firmware);
            }
        }
    }
    // The example widgets Pages offers to install.
    if std::env::var_os("GLANCE_WIDGETS").is_none() {
        if let Ok(widgets) = app.path().resource_dir().map(|dir| dir.join("Widgets")) {
            if widgets.join("examples").is_dir() {
                command.env("GLANCE_WIDGETS", widgets);
            }
        }
    }
    command
        .stdin(Stdio::null())
        .stdout(output(&log))
        .stderr(output(&log));
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        command.creation_flags(0x0800_0000); // CREATE_NO_WINDOW
        // No signals on Windows: the engine stops cleanly when this pipe
        // closes, which also happens if the app goes away without asking.
        command.arg("--stop-on-eof").stdin(Stdio::piped());
    }
    #[cfg(target_os = "linux")]
    {
        use std::os::unix::process::CommandExt;
        // If the app is killed outright, the engine it started goes too.
        // SAFETY: prctl is async-signal-safe and touches only the child being made.
        unsafe {
            command.pre_exec(|| {
                libc::prctl(libc::PR_SET_PDEATHSIG, libc::SIGTERM);
                Ok(())
            });
        }
    }
    let mut child = spawn_on_main_thread(app, command)
        .map_err(|e| format!("The engine could not be started: {e}."))?;

    let seen = |log: &Option<PathBuf>| -> String {
        let tail = log
            .as_ref()
            .and_then(|p| std::fs::read_to_string(p).ok())
            .unwrap_or_default();
        let last: Vec<&str> = tail.lines().rev().take(3).collect();
        if last.is_empty() {
            String::new()
        } else {
            format!(
                " It said: {}",
                last.into_iter().rev().collect::<Vec<_>>().join(" / ")
            )
        }
    };
    let deadline = Instant::now() + Duration::from_secs(20);
    loop {
        if let Ok(Some(status)) = child.try_wait() {
            return Err(format!(
                "The engine stopped as soon as it started ({status}).{}",
                seen(&log)
            ));
        }
        if running().is_some() {
            *host.child.lock().unwrap() = Some(child);
            return Ok(info(app, None));
        }
        if Instant::now() > deadline {
            let _ = child.kill();
            let _ = child.wait();
            return Err(format!(
                "The engine did not answer within 20 seconds.{}",
                seen(&log)
            ));
        }
        std::thread::sleep(Duration::from_millis(100));
    }
}
