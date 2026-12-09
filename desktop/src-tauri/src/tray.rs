//! The tray icon.
//!
//! Its menu is the same on every system: what needs you, every board with
//! its pages, Open and Quit. The page keeps it up to date (`tray_update`)
//! and carries out what is picked (`tray-action` events).
//!
//! On macOS and Windows a click on the icon opens the drawn popover instead
//! (`tray.html` in a small borderless window at the icon); the menu is then
//! the right-click menu. Linux delivers no click on a tray icon and Wayland
//! lets no app place its own window, so there the menu is the tray.

use std::sync::Mutex;

use serde::Deserialize;
use tauri::image::Image;
use tauri::menu::{CheckMenuItem, Menu, MenuEvent, MenuItem, PredefinedMenuItem, Submenu};
use tauri::tray::{TrayIcon, TrayIconBuilder};
use tauri::{AppHandle, Emitter, Manager, Rect, State, Wry};

pub const POPOVER: &str = "tray";

#[derive(Clone, Default, Deserialize)]
pub struct Summary {
    headline: String,
    waiting: u32,
    #[serde(rename = "needsYou")]
    needs_you: Vec<Need>,
    boards: Vec<Board>,
}

#[derive(Clone, Deserialize)]
struct Need {
    title: String,
    detail: String,
}

#[derive(Clone, Deserialize)]
struct Board {
    id: String,
    name: String,
    line: String,
    page: Option<String>,
    pages: Vec<Page>,
}

#[derive(Clone, Deserialize)]
struct Page {
    id: String,
    name: String,
}

#[derive(Default)]
pub struct TrayState {
    icon: Mutex<Option<TrayIcon>>,
    popover_visible: Mutex<bool>,
    /// The popover's height as its page last measured it, in logical pixels (0: not yet).
    #[cfg_attr(target_os = "linux", allow(dead_code))]
    popover_height: Mutex<f64>,
    /// The icon the popover last opened at, to keep it there when it grows or shrinks.
    #[cfg_attr(target_os = "linux", allow(dead_code))]
    popover_icon: Mutex<Option<Rect>>,
}

/// Menu text is drawn by the system in one line: keep it to a readable length.
fn short(text: &str, limit: usize) -> String {
    let flat: String = text
        .chars()
        .map(|c| if c.is_control() { ' ' } else { c })
        .collect();
    if flat.chars().count() <= limit {
        flat
    } else {
        format!(
            "{}…",
            flat.chars().take(limit - 1).collect::<String>().trim_end()
        )
    }
}

fn menu(app: &AppHandle, summary: &Summary) -> tauri::Result<Menu<Wry>> {
    let menu = Menu::new(app)?;
    let headline = if summary.headline.is_empty() {
        "Glance"
    } else {
        &summary.headline
    };
    menu.append(&MenuItem::with_id(
        app,
        "headline",
        short(headline, 60),
        false,
        None::<&str>,
    )?)?;
    if !summary.needs_you.is_empty() {
        menu.append(&PredefinedMenuItem::separator(app)?)?;
        for (index, need) in summary.needs_you.iter().enumerate() {
            let text = format!("{} ({})", short(&need.title, 44), short(&need.detail, 44));
            menu.append(&MenuItem::with_id(
                app,
                format!("needs:{index}"),
                text,
                true,
                None::<&str>,
            )?)?;
        }
    }
    if !summary.boards.is_empty() {
        menu.append(&PredefinedMenuItem::separator(app)?)?;
        for board in &summary.boards {
            let title = format!("{} · {}", short(&board.name, 30), short(&board.line, 50));
            let pages = Submenu::with_id(app, format!("board:{}", board.id), title, true)?;
            for page in &board.pages {
                let checked = board.page.as_deref() == Some(page.id.as_str());
                let id = format!("page:{}:{}", board.id, page.id);
                pages.append(&CheckMenuItem::with_id(
                    app,
                    id,
                    short(&page.name, 40),
                    true,
                    checked,
                    None::<&str>,
                )?)?;
            }
            menu.append(&pages)?;
        }
    }
    menu.append(&PredefinedMenuItem::separator(app)?)?;
    menu.append(&MenuItem::with_id(
        app,
        "open",
        "Open Glance",
        true,
        None::<&str>,
    )?)?;
    menu.append(&MenuItem::with_id(
        app,
        "quit",
        "Quit Glance",
        true,
        None::<&str>,
    )?)?;
    Ok(menu)
}

fn picked(app: &AppHandle, event: MenuEvent) {
    let id = event.id().as_ref();
    if id == "open" {
        crate::show_main_window(app, None);
    } else if id == "quit" {
        app.exit(0);
    } else if id.starts_with("needs:") {
        crate::show_main_window(app, Some("agents"));
    } else if let Some((board, page)) = id
        .strip_prefix("page:")
        .and_then(|rest| rest.split_once(':'))
    {
        // The page holds the connection to the engine, so it does the switching.
        let _ = app.emit_to(
            "main",
            "tray-action",
            serde_json::json!({ "kind": "page", "board": board, "page": page }),
        );
    }
}

pub fn create(app: &AppHandle) -> tauri::Result<()> {
    let icon = Image::from_bytes(include_bytes!("../icons/tray.png"))?;
    let builder = TrayIconBuilder::with_id("glance")
        .icon(icon)
        .tooltip("Glance")
        .menu(&menu(app, &Summary::default())?)
        .show_menu_on_left_click(cfg!(target_os = "linux"))
        .on_menu_event(picked);
    #[cfg(not(target_os = "linux"))]
    let builder = builder.on_tray_icon_event(|tray, event| {
        use tauri::tray::{MouseButton, MouseButtonState, TrayIconEvent};
        if let TrayIconEvent::Click {
            button: MouseButton::Left,
            button_state: MouseButtonState::Up,
            rect,
            ..
        } = event
        {
            popover::toggle(tray.app_handle(), rect);
        }
    });
    let tray = builder.build(app)?;
    *app.state::<TrayState>().icon.lock().unwrap() = Some(tray);
    Ok(())
}

/// The page's picture of things changed: redraw the menu.
#[tauri::command]
pub fn tray_update(
    app: AppHandle,
    state: State<'_, TrayState>,
    summary: Summary,
) -> Result<(), String> {
    let guard = state.icon.lock().unwrap();
    let Some(tray) = guard.as_ref() else {
        return Ok(());
    };
    let menu = menu(&app, &summary).map_err(|e| e.to_string())?;
    tray.set_menu(Some(menu)).map_err(|e| e.to_string())?;
    let tooltip = if summary.headline.is_empty() {
        "Glance".to_string()
    } else {
        format!("Glance: {}", summary.headline)
    };
    let _ = tray.set_tooltip(Some(tooltip));
    // The menu bar has room for a number next to the icon; other systems show it in the tooltip.
    #[cfg(target_os = "macos")]
    let _ = tray.set_title(if summary.waiting > 0 {
        Some(summary.waiting.to_string())
    } else {
        None
    });
    #[cfg(not(target_os = "macos"))]
    let _ = summary.waiting;
    Ok(())
}

/// Whether the popover is showing: its page asks when it loads, in case it missed the event.
#[tauri::command]
pub fn popover_state(state: State<'_, TrayState>) -> bool {
    *state.popover_visible.lock().unwrap()
}

/// The popover's page measured itself: the window takes that height, as long
/// as it is sensible, and stays at its icon. Linux has a menu instead.
#[tauri::command]
pub fn size_popover(app: AppHandle, height: f64) {
    #[cfg(not(target_os = "linux"))]
    popover::resize(&app, height);
    #[cfg(target_os = "linux")]
    let _ = (app, height);
}

pub fn hide_popover(app: &AppHandle) {
    let state = app.state::<TrayState>();
    let mut visible = state.popover_visible.lock().unwrap();
    if !*visible {
        return;
    }
    *visible = false;
    if let Some(window) = app.get_webview_window(POPOVER) {
        let _ = window.hide();
        let _ = window.emit("popover-visible", false);
    }
}

#[cfg(not(target_os = "linux"))]
mod popover {
    use super::{TrayState, POPOVER};
    use tauri::{
        AppHandle, Emitter, LogicalSize, Manager, PhysicalPosition, Rect, WebviewUrl,
        WebviewWindow, WebviewWindowBuilder,
    };

    /// The popover's size in the mock-up, in logical pixels; the page sets the
    /// height to what it shows, within these bounds.
    const WIDTH: f64 = 360.0;
    const HEIGHT: f64 = 480.0;
    const SHORTEST: f64 = 160.0;
    const TALLEST: f64 = 640.0;

    fn height(app: &AppHandle) -> f64 {
        let measured = *app.state::<TrayState>().popover_height.lock().unwrap();
        if measured > 0.0 {
            measured
        } else {
            HEIGHT
        }
    }

    /// Takes the height the page measured; resizes and re-places a showing popover.
    pub fn resize(app: &AppHandle, measured: f64) {
        if !measured.is_finite() {
            return;
        }
        let measured = measured.clamp(SHORTEST, TALLEST);
        {
            let state = app.state::<TrayState>();
            let mut current = state.popover_height.lock().unwrap();
            if (*current - measured).abs() < 0.5 {
                return;
            }
            *current = measured;
        }
        let Some(window) = app.get_webview_window(POPOVER) else {
            return;
        };
        let _ = window.set_size(LogicalSize::new(WIDTH, measured));
        let icon = *app.state::<TrayState>().popover_icon.lock().unwrap();
        if let Some(icon) = icon {
            if *app.state::<TrayState>().popover_visible.lock().unwrap() {
                place(app, &window, icon);
            }
        }
    }

    fn window(app: &AppHandle) -> tauri::Result<WebviewWindow> {
        if let Some(window) = app.get_webview_window(POPOVER) {
            return Ok(window);
        }
        // Made on the first click: most sessions never open it.
        WebviewWindowBuilder::new(app, POPOVER, WebviewUrl::App("tray.html".into()))
            .title("Glance")
            .inner_size(WIDTH, height(app))
            .resizable(false)
            .decorations(false)
            .skip_taskbar(true)
            .always_on_top(true)
            .visible(false)
            .build()
    }

    /// Shows the popover at the tray icon, or hides it when it is showing.
    pub fn toggle(app: &AppHandle, icon: Rect) {
        if *app.state::<TrayState>().popover_visible.lock().unwrap() {
            super::hide_popover(app);
            return;
        }
        let Ok(window) = window(app) else { return };
        *app.state::<TrayState>().popover_icon.lock().unwrap() = Some(icon);
        place(app, &window, icon);
        *app.state::<TrayState>().popover_visible.lock().unwrap() = true;
        let _ = window.show();
        let _ = window.set_focus();
        let _ = window.emit("popover-visible", true);
    }

    /// Below the icon where the bar is at the top of the screen, above it where
    /// it is at the bottom; always inside the screen the icon is on.
    fn place(app: &AppHandle, window: &WebviewWindow, icon: Rect) {
        let scale = window.scale_factor().unwrap_or(1.0);
        let (width, height) = (WIDTH * scale, height(app) * scale);
        let at = icon.position.to_physical::<f64>(scale);
        let size = icon.size.to_physical::<f64>(scale);
        let mut x = at.x + size.width / 2.0 - width / 2.0;
        let mut y = at.y + size.height + 6.0;
        if let Ok(Some(monitor)) = app.monitor_from_point(at.x, at.y) {
            let origin = monitor.position();
            let area = monitor.size();
            let (left, top) = (origin.x as f64, origin.y as f64);
            let (right, bottom) = (left + area.width as f64, top + area.height as f64);
            if at.y > top + area.height as f64 / 2.0 {
                y = at.y - height - 6.0;
            }
            x = x.clamp(left + 8.0, (right - width - 8.0).max(left + 8.0));
            y = y.clamp(top + 8.0, (bottom - height - 8.0).max(top + 8.0));
        }
        let _ = window.set_position(PhysicalPosition::new(x, y));
    }
}
