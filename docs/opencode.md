# OpenCode cockpit engine

`GlanceCockpit` turns one or more OpenCode 2 servers into a single live model (`CockpitStore`) that the cockpit screens render and control. It is pure Foundation and builds and tests on Linux. `glance-watch` is its terminal front end.

Written against OpenCode 2.4.5 (`opencode serve`).

An OpenCode that this engine cannot follow over its server (on another machine without pairing, or not registered in `service.json`) can report through a plugin instead, the way Claude Code and Codex do through hooks: see [agents.md](agents.md#opencode-through-its-plugin-245). A session that arrives both ways shows once, as the server copy described here.

## Layers

| Layer | File | What it does |
|---|---|---|
| REST client | `OpenCode/OpenCodeClient.swift` | Reads (sessions, active, messages, pending requests, commands) and every control call. Errors carry the server's `_tag` and message. |
| SSE parser | `Events/SSEParser.swift` | Incremental `text/event-stream` parser: any chunking, LF/CRLF/CR, comments, multi-line `data:`. |
| Event model | `Events/ServerEvent.swift` | Typed events with loose decoding. Unknown types, or known types with a payload that no longer fits, become `.other(type:)` and never break the stream. |
| Event stream | `Events/EventStream.swift` | `GET /api/event` over a `URLSession` data delegate (FoundationNetworking has no async bytes). Reconnects with backoff (0.5 s up to 15 s, 30 s after a 401), treats 40 s of silence as a dead connection (the server sends `: heartbeat` every 15 s), and calls `onOpen` on every `server.connected`. |
| Reducer | `Store/CockpitReducer.swift` | Pure `state + event -> state`, plus `resync(snapshot)` and `rebuild(from: messages)`. No clocks or I/O; tests drive it with recorded events. |
| Store | `Store/CockpitStore.swift` | Thread-safe state, coalesced change notification, the control API, and per-host backends. |
| Live backend | `Store/LiveBackend.swift` | One per server. On every (re)connect it resyncs over REST and holds back events that arrive meanwhile, then applies them on top of the snapshot. |
| Sample | `Sample/` | `SampleCockpit` and `CockpitStore.sample()`: deterministic fake hosts and sessions driven through the real reducer. |

## Using the store

```swift
let store = CockpitStore.live()            // local server + hosts.json
store.start()
let watch = store.observe { state in ... } // background queue, coalesced (50 ms)
for await state in store.updates() { ... } // or as an AsyncStream

let state = store.state
state.orderedSessions        // needs-you, then running, then recent
state.rootSessions           // top-level only; use state.rollup(s) for the row
state.attention              // pending permissions and questions, oldest first
state.attentionCount
state.costBurnPerHour        // 60 x 1 min, $/h; state.costPerHourNow for a headline
state.tokensPerSecond        // 60 x 2 s, all sessions; session.tokenRate per session

try await store.reply(to: permission, .once)          // .always, .reject
try await store.answer(question, choosing: ["vitest"])  // or answer(question, ["q0": "vitest"])
try await store.cancel(question)
try await store.send("run the tests", to: session.ref, delivery: .steer)  // or .queue
try await store.send(quickReply, to: session.ref)
try await store.interrupt(session.ref)
let ref = try await store.launch(preset)
try await store.runCommand("review", arguments: "branch", in: session.ref)
```

Control calls throw `CockpitError` (`.alreadyAnswered`, `.notFound`, `.hostOffline`, `.unauthorized`, `.rejected`, ...). `error.label` is short HUD text. Answered permissions and questions leave the state at once; one that turns out to be gone on the server is removed as well.

The store ticks once a second (`state.now` moves) so sparklines and run timers advance with no events.

### Session status

One status per session, from most urgent:

| Status | Meaning |
|---|---|
| `needsYou` | A permission request or question is pending. |
| `running` | The server reports it executing. Any streamed activity also counts. |
| `retrying` | Running, with `session.retry.scheduled` since the last step started. |
| `failed` | The last run ended in `session.execution.failed`. |
| `done` | The last run succeeded; the agent waits for more. |
| `idle` | Never ran, or was interrupted. |

When a run ends, its pending requests are dropped: nothing can answer them any more.

`activityLine` is the one-line "what now": `shell: npm test`, `thinking`, `writing`, `wants to run command: git push`, `asks: Which test runner?`, `retry #2: rate limited`, `failed: <message>`. Tool arguments are summarised by `ToolSummary` (paths relative to the project, first line of commands, 80 characters).

`textTail` is the last 1200 characters of the latest assistant text. `transcript` is up to 40 lines (user, text, reasoning, tool, tool done or failed, error, note) for a terminal-style view; streaming lines update in place.

### Sample data

```swift
let state = SampleCockpit.state(at: t)   // t seconds; 0 is the canonical screenshot
let store = CockpitStore.sample()        // control actions work on it
store.advanceSample(by: 0.5)             // or store.startSampleAnimation(speed: 1)
```

Four hosts (Studio and Buildbox live, Laptop unreachable, Pi with an expired token) and ten sessions in every status, a subagent, one pending permission (`git push`) and one question (chart library) at t = 0, a second permission arriving about 17 s in, an hour of cost history and live token throughput. Same seed and time give the same state. The epoch is 2026-12-07 14:30 UTC.

## Configuration files

All live in `~/.config/glance/` (or `$XDG_CONFIG_HOME/glance/`; on Windows `%LOCALAPPDATA%\Glance\`). Missing files mean defaults; a file may also be a bare JSON array instead of the wrapping object.

### hosts.json

Remote OpenCode servers. The local server is found through its registration file and is always host `local`.

```json
{
  "hosts": [
    { "id": "desk", "name": "Desk", "url": "http://192.0.2.20:49374", "password": "1799261011.N6Mm...", "expiresAt": "2027-01-06T19:03:45Z" },
    { "id": "studio", "url": "http://studio.local:49374", "password": "server password", "enabled": false }
  ]
}
```

- `id`: short and stable; defaults to the URL's host. Session refs and presets use it.
- `password`: the server password or a paired token (`token` is accepted as an alias). Both are sent as the HTTP Basic password with username `opencode`.
- `expiresAt`: when a paired token stops working (ISO 8601). Informational.
- `enabled`: `false` keeps the entry without connecting.

The file holds secrets; Glance writes it with mode 0600.

### Pairing another machine

1. On the remote machine, expose its server on the LAN: `opencode service set hostname 0.0.0.0`.
2. There, get a pairing code (valid 5 minutes, single use): `glance-watch pair-code`, or `POST /api/pair` with its password.
3. Here: `glance-watch pair http://<remote>:49374 <code> --id desk --name Desk`, or enter the address and the code in the [desktop app](desktop-app.md) under **Agents**, **Pair another machine**. This calls `GET /auth/connect/<code>` (no password needed), gets a token valid for 30 days and stores it in `hosts.json`. In code: `HostPairing.pair(url:code:id:name:)`.

### presets.json

One-touch agent launches.

```json
{
  "presets": [
    { "name": "Fix CI", "host": "desk", "directory": "/srv/app", "agent": "build",
      "model": "anthropic/claude-sonnet-5.5", "prompt": "CI is red on main. Find out why and fix it." },
    { "name": "Plan", "directory": "/Users/me/code/glance", "agent": "plan" }
  ]
}
```

- `name` (required), `directory` (required, absolute path on that host).
- `host`: host id, default `local`.
- `agent`, `model` (`provider/model`, or `{"id": ..., "providerID": ...}`): optional; the server default applies.
- `prompt`: optional first message; without it the session is created idle.
- `title`: session title, default the preset name.

### replies.json

Quick replies for one-touch prompts. Without the file these defaults apply: Continue, Run the tests, Commit it, Looks good, Explain, Undo that, Wrap up (queued).

```json
{
  "replies": [
    "continue",
    { "label": "Ship it", "text": "commit, push and open a draft PR", "delivery": "queue" }
  ]
}
```

A plain string is both label and text. `delivery` is `steer` (default: the running agent sees it at its next step) or `queue` (waits until the current run ends).

## glance-watch

```sh
glance-watch                                  # local server: live board + event log
glance-watch --url http://host:49374 --password PW status
glance-watch --all watch                      # local + hosts.json
glance-watch --sample watch                   # animated sample, no network
glance-watch --raw watch > events.jsonl       # raw payloads, for fixtures
glance-watch approve <session> <request|-> [once|always]
glance-watch deny <session> <request|->
glance-watch answer <session> <form|-> q0=vitest q1=MIT,Apache-2.0
glance-watch dismiss <session> <form|->
glance-watch prompt <session> text... [--queue]
glance-watch reply <session> "run the tests"
glance-watch interrupt <session>
glance-watch new --dir /abs/path [--agent build] [--model p/m] [--title T] [--prompt P]
glance-watch new --preset "Fix CI"
glance-watch command <session> review [args]
glance-watch commands <session>
glance-watch pair <url> <code> [--id ID] [--name NAME]
glance-watch pair-code
glance-watch hosts | presets | replies
```

Session, request and form arguments match any unique part of an id; `-` picks the session's first pending one.

## OpenCode 2.4.5 as observed

Wire format and behaviour seen on a real server, where it differs from or adds to the spec:

- The event stream sends only `data:` lines (no `event:` or `id:` fields) and `: heartbeat` comments every 15 s. The envelope is `{id, type, created?, location?, metadata?, durable?, data}`; `server.connected` has no `created`, and several session events (`session.renamed`, `session.execution.*`) have no `location`.
- Tool names: the shell tool is `shell` (not `bash`); also `read`, `subagent`, `question`. Permission actions use the tool name, so a session rule must say `shell`.
- `session.tool.called` does not repeat the tool name; it comes from `session.tool.input.started`, keyed by call id.
- Some models deliver a whole text block in `session.text.ended` with no deltas.
- `session.usage.updated` carries cumulative session totals; `session.step.ended` carries the step's tokens.
- Subagents are child sessions (`parentID`), created through `session.created`; `GET /api/session` lists children too.
- `POST /api/session` accepts `title` although the spec does not list it (the client renames afterwards if it is missing).
- `GET /api/permission/request` and `GET /api/form` are scoped to one location (default: the server's working directory). The resync uses the per-session endpoints for every running session instead.
- Answering an answered form is HTTP 409 `FormAlreadySettledError`; unknown ids are 404 with a `_tag`; a bad payload is 400 `InvalidRequestError`. `POST .../interrupt` returns `{"interrupted": false}` when nothing ran.
- Dismissing a question (`DELETE .../form/{id}`) fails the tool; the run then went on (curl test) or ended interrupted (glance-watch test).
- A queued prompt left when a run is interrupted stays in the inbox, undelivered.
- Paired tokens look like `<unix expiry>.<secret>` and work only as the Basic password with username `opencode` (not as a Bearer token).
- `opencode serve` does not write the registration file; only the shared background service does.

Also handled, from OpenCode's spec: `session.retry.scheduled`, `session.status`, `session.idle`, `session.compaction.*`, `session.tool.input.delta`, `session.moved`, `session.forked`, `session.archived`/`unarchived`/`deleted`, `session.agent.selected`, `session.model.selected`, the stream failure event `effect/http-api/stream/failure`.
