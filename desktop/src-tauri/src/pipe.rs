//! The socket to the engine, carried for the page.
//!
//! The engine refuses a WebSocket that names another site as its Origin, and
//! a webview's rules for plain `ws://` differ per system. So the page never
//! opens the socket itself: it asks for one here, and text and binary
//! messages travel over a Tauri channel. All protocol knowledge stays in the
//! page (`src/engine`); this is a pipe.

use std::collections::HashMap;
use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::Mutex;
use std::time::Duration;

use futures_util::{SinkExt, StreamExt};
use tauri::ipc::{Channel, InvokeResponseBody};
use tauri::{AppHandle, Manager, State};
use tokio::sync::mpsc;
use tokio_tungstenite::tungstenite::Message;

enum Outgoing {
    Text(String),
    Close,
}

#[derive(Default)]
pub struct Sockets {
    next: AtomicU32,
    open: Mutex<HashMap<u32, mpsc::UnboundedSender<Outgoing>>>,
}

fn event(events: &Channel<InvokeResponseBody>, value: serde_json::Value) {
    let _ = events.send(InvokeResponseBody::Json(value.to_string()));
}

/// Opens a socket to `url` (`ws://host:port/studio/socket`). Returns at once
/// with its id; `open`, `text` and `close` events and raw binary messages
/// follow on `events`. A socket that cannot be opened closes with code 0.
#[tauri::command]
pub fn socket_open(
    app: AppHandle,
    sockets: State<'_, Sockets>,
    url: String,
    events: Channel<InvokeResponseBody>,
) -> Result<u32, String> {
    if !(url.starts_with("ws://") || url.starts_with("wss://")) {
        return Err("not a socket address".into());
    }
    let id = sockets.next.fetch_add(1, Ordering::Relaxed) + 1;
    let (sender, receiver) = mpsc::unbounded_channel();
    sockets.open.lock().unwrap().insert(id, sender);
    tauri::async_runtime::spawn(async move {
        let (code, reason) = carry(&url, &events, receiver).await;
        app.state::<Sockets>().open.lock().unwrap().remove(&id);
        event(
            &events,
            serde_json::json!({ "type": "close", "code": code, "reason": reason }),
        );
    });
    Ok(id)
}

#[tauri::command]
pub fn socket_send(sockets: State<'_, Sockets>, id: u32, text: String) {
    if let Some(sender) = sockets.open.lock().unwrap().get(&id) {
        let _ = sender.send(Outgoing::Text(text));
    }
}

#[tauri::command]
pub fn socket_close(sockets: State<'_, Sockets>, id: u32) {
    if let Some(sender) = sockets.open.lock().unwrap().remove(&id) {
        let _ = sender.send(Outgoing::Close);
    }
}

/// Runs one connection until either side ends it; returns the close code and reason.
async fn carry(
    url: &str,
    events: &Channel<InvokeResponseBody>,
    mut outgoing: mpsc::UnboundedReceiver<Outgoing>,
) -> (u16, String) {
    let connecting = tokio::time::timeout(
        Duration::from_secs(5),
        tokio_tungstenite::connect_async(url),
    )
    .await;
    let stream = match connecting {
        Ok(Ok((stream, _response))) => stream,
        Ok(Err(error)) => return (0, error.to_string()),
        Err(_) => return (0, "no answer".into()),
    };
    event(events, serde_json::json!({ "type": "open" }));
    let (mut write, mut read) = stream.split();
    loop {
        tokio::select! {
            out = outgoing.recv() => match out {
                Some(Outgoing::Text(text)) => {
                    if let Err(error) = write.send(Message::Text(text.into())).await {
                        return (1006, error.to_string());
                    }
                }
                Some(Outgoing::Close) | None => {
                    let _ = write.close().await;
                    return (1000, String::new());
                }
            },
            message = read.next() => match message {
                Some(Ok(Message::Text(text))) => event(events, serde_json::json!({ "type": "text", "data": text.as_str() })),
                Some(Ok(Message::Binary(bytes))) => {
                    let _ = events.send(InvokeResponseBody::Raw(bytes.to_vec()));
                }
                Some(Ok(Message::Close(frame))) => {
                    return match frame {
                        Some(frame) => (u16::from(frame.code), frame.reason.to_string()),
                        None => (1005, String::new()),
                    };
                }
                Some(Ok(_)) => {}
                Some(Err(error)) => return (1006, error.to_string()),
                None => return (1006, String::new()),
            },
        }
    }
}
