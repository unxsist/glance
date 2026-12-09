# Claude Code, Codex, OpenCode and other agents in the cockpit

The cockpit follows OpenCode through its server (see [opencode.md](opencode.md)). It reads T3 Code's threads from T3 itself, with nothing to install (see [t3.md](t3.md)). Claude Code and Codex have no such server. Instead they run **hooks**: small commands they start at each step of their work. `glancectl hook claude|codex` is that command. It reports each step to the running engine, and for permission requests it can wait for a tap on the board. Any other agent or script can do the same through `glancectl agent` or the HTTP API.

OpenCode can report this way too, through a small **plugin** that runs `glancectl hook opencode`. That covers a plain `opencode` in a terminal wherever it runs, also where the cockpit has no way to its server (see [OpenCode](#opencode-through-its-plugin-checked-with-245)).

Hook sessions share the store with OpenCode sessions, so they show up on every page that reads the cockpit: overview, detail, radar, burn, pulse, clock and the attention marker. When agents are mixed, a small plate under each portrait names the agent (`CLAUDE`, `CODEX`, `OPENCODE`). With only OpenCode sessions the plate is hidden and the pages look as before.

| | |
|---|---|
| ![Mixed agents](img/agents/cockpit-agents.png) | ![Codex permission](img/agents/cockpit-agents-permission-codex.png) |
| ![Claude Code session](img/agents/cockpit-agents-claude.png) | ![Waiting in the terminal](img/agents/cockpit-agents-terminal.png) |
| ![OpenCode session from its plugin](img/agents/cockpit-agents-opencode.png) | ![OpenCode permission](img/agents/cockpit-agents-permission-opencode.png) |

## What each agent can do from the board

| | OpenCode (server) | OpenCode (plugin) | Claude Code | Codex |
|---|---|---|---|---|
| Sessions, status, current tool, project, model | yes | yes | yes | yes |
| Title | yes | yes (OpenCode's own title) | yes (its own AI title, else the first prompt) | first prompt |
| Spend | dollars and tokens | dollars and tokens (OpenCode's own running totals) | tokens while it runs, dollars once it ends (Claude Code writes its total to the transcript only at the end) | tokens only (Codex reports no price) |
| Allow / deny a permission | yes | yes | yes | yes, within 20 s |
| "Always" | yes | when OpenCode offers a pattern to remember | when Claude Code itself offers an allow rule | no |
| Answer a question | yes | yes, when every question has choices | yes (`AskUserQuestion`) | no (hooks cannot answer) |
| Reply, quick replies, stop, launch | yes | no | no | no |
| Open on the Mac | yes | no | no | no |

For Claude Code and Codex the rows with "no" are protocol limits, not missing work. A hook can report and can answer a permission request while it runs. It cannot type into the agent, interrupt it, start a session or bring its terminal forward. For the OpenCode plugin they are a choice: OpenCode's plugin interface could send a prompt or stop a run, but a report only travels from the agent to Glance, and Glance has no way to send a command back to a reporter. Sessions the cockpit follows over OpenCode's server have all of it. The board therefore shows only what a session supports. For a hook session the detail page has **Back** and, when something waits, **Answer**. When nothing can be done from the board, the bar says **Watch only**. When the agent waits for an answer that the board cannot give, the bar says **In terminal**, and the row says `waiting: approve in terminal`.

### Claude Code (checked with 2.1.337)

Claude Code shows its permission dialog in the terminal and runs the `PermissionRequest` hook at the same time. Whichever answers first wins:

- **Tap on the board.** The dialog closes and the tool runs, or is refused with "The user denied this on Glance."
- **Answer in the terminal.** The tool's next hook takes the request off the board.
- **Press Esc.** Claude Code kills the hook. The request goes away and the run shows as interrupted.

The board offers the request for up to 10 minutes, as long as the dialog is likely to be up. For `AskUserQuestion`, the question appears on the board as a question, and the options you tap become Claude Code's answers.

**Always** appears only when Claude Code suggests an allow rule, such as `Bash(npm test:*)`. The prompt shows that rule, and tapping **Always** adds that rule and nothing else. Claude Code's other suggestions, such as adding a directory or switching mode, are never applied from the board.

`claude -p` and other headless runs that nobody watches are left alone. Claude Code settles their permissions itself.

### Codex (checked with 0.174.0)

Codex runs the `PermissionRequest` hook **before** it shows its own approval prompt. The prompt appears only if the hook makes no decision. So the board gets a short window: 20 seconds, with a countdown on the prompt. While the window is open, Codex shows *Waiting for Glance: tap the board, or answer here in 20 s*. If nobody taps in time, the hook steps aside and Codex asks in the terminal as usual. The row then says `waiting: approve in terminal`.

Codex hooks can only allow or deny. There is no "always", and questions cannot be answered from a hook. A hook allow also works in `codex exec`, which otherwise rejects every approval.

### OpenCode through its plugin (checked with 2.4.5)

**You normally do not need this.** Glance finds OpenCode 2 by itself through its background service ([opencode.md](opencode.md)), and that path does everything below and more (reply, stop, launch). The plugin is a fallback for a server Glance cannot reach, it has no row in the Mac app's Agent hooks panel, and it is installed from the command line only: `glancectl hooks install opencode`. When both see a session, the server's copy is shown.

OpenCode has no command hooks. It loads every `.js` file in the `plugins` folder of its configuration, and a plugin there can listen to everything the server does. Glance's plugin is one such file, `glance.js`. It runs inside the OpenCode server: the background service that a plain `opencode` uses, a `--standalone` one, or `opencode serve`. For each event worth showing it starts `glancectl hook opencode` with the event on stdin. All decisions about what to show are in glancectl; the plugin only passes events on.

For a permission request or a question, OpenCode shows its own dialog in the terminal and the plugin keeps one `glancectl` waiting for the board. Whichever answers first wins:

- **Tap on the board.** The plugin gives the answer to OpenCode (`once`, `always` or `reject`), the dialog closes and the run goes on.
- **Answer in the terminal.** OpenCode says so, and the plugin stops the waiting glancectl, which takes the request off the board.

The board offers a request for up to 10 minutes. **Always** appears when OpenCode offers a pattern to remember, such as `npm run *`. The prompt shows the pattern, and OpenCode saves exactly that. A question from the question tool appears on the board as a question, and the options you tap go back as its answers. SKIP on the board cancels the question in OpenCode. A question with a field to type into shows as `waiting`, to be answered in the terminal.

Spend comes from OpenCode's own count: dollars and tokens, as running totals for the session. The title is the one OpenCode gives the session.

**With the server path at the same time.** On the Mac, the cockpit usually follows the local OpenCode server already (see [opencode.md](opencode.md)), and then the same session would arrive twice. The server copy can do more (reply, stop, open), so it wins: when a report comes in for a session that a connected OpenCode server already shows, the engine answers `elsewhere` and drops its own copy. Every session shows once. The plugin is what makes sessions appear that the server path does not reach: OpenCode on another machine reporting to this engine (`GLANCE_HOST`, `GLANCE_TOKEN`), a server that is not registered in `service.json`, or an engine that runs with `--cockpit none`.

Limits:
- No reply, quick replies, stop, launch or open on the Mac for a session that only the plugin reports (see the table above).
- The plugin starts one `glancectl` per event it passes on (about 6 ms each, one at a time, and OpenCode does not wait for them). A run with one tool call is about ten events. Text is passed on once per finished block, not while it streams.
- Checked with OpenCode 2.4.5, against a local stub model. A newer OpenCode that renames events shows less, or nothing, until the plugin follows; it does not get in OpenCode's way.

## Install and remove

```sh
glancectl hooks install claude      # shows the exact change, then asks
glancectl hooks install codex
glancectl hooks install opencode
glancectl hooks status
glancectl hooks uninstall claude
glancectl hooks uninstall codex
glancectl hooks uninstall opencode
```

Every command prints a diff of each file it would change and asks before writing. `--dry-run` only shows the diff. `--yes` applies it without asking (and is required when there is no terminal). Running a command again changes nothing. Each file that is changed keeps its permissions and gets a copy of the previous version next to it, named `<file>.glance-backup` (not for OpenCode's plugin file, which is wholly Glance's). Writes are atomic.

Options:
- `--settings FILE` installs into another Claude Code settings file (default `$CLAUDE_CONFIG_DIR/settings.json`, else `~/.claude/settings.json`). For a project, use `.claude/settings.local.json`.
- `--codex-home DIR` uses another Codex home (default `$CODEX_HOME`, else `~/.codex`).
- `--opencode-config DIR` uses another OpenCode configuration folder (default `$OPENCODE_CONFIG_DIR`, else `$XDG_CONFIG_HOME/opencode`, else `~/.config/opencode`). For a project, use its `.opencode` folder.
- `--command PATH` sets the glancectl to call. The default is the glancectl you ran.
- `--no-trust` (Codex) skips the trust entries, so Codex asks you to review the hooks under `/hooks`.

**Claude Code: what changes.** In `settings.json`, every event below gets one more entry under `hooks`. Each entry is its own group with no matcher, and runs `<glancectl> hook claude`. Existing hooks and other keys stay as they were. The file is rewritten in Claude Code's own two-space format.

| Event | Runs |
|---|---|
| SessionStart, UserPromptSubmit, PreToolUse, PostToolUse, PostToolUseFailure, Notification, Stop, StopFailure, PreCompact | `async: true`, in the background, never delays the agent |
| PermissionRequest | waits, `timeout: 660` |
| SessionEnd | waits, `timeout: 2` |

**Codex: what changes.** In `hooks.json` (created if missing), each of these events gets one more group running `<glancectl> hook codex`:
- in the background: SessionStart, UserPromptSubmit, PreToolUse, PostToolUse, Stop, Interrupt, PreCompact, PostModelRequest
- waiting:
  - PermissionRequest, with `timeout: 30` and the status message
  - SessionEnd, with `timeout: 2`

Codex runs only hooks you trust. So `config.toml` gets one `[hooks.state."<hooks.json path>:<event>:<group>:<handler>"]` table per hook, holding the `trusted_hash` that Codex computes for it. The tables follow a comment line, `# Glance (glancectl hooks install codex)`. Nothing else in `config.toml` changes. If your `config.toml` already defines `hooks` inline, the installer stops and asks you to use `--no-trust`.

**OpenCode: what changes.** One file is written: `plugins/glance.js` in OpenCode's configuration folder (the `plugins` folder is created if missing). It holds the path of glancectl and the list of events it passes on, and its first lines say what it is and how to remove it. `opencode.json` is not touched, and neither is anything else of OpenCode's: OpenCode finds the file by itself. (`opencode plugin list` does not name it; in 2.4.5 it says "No plugins found" for a file in that folder.) If a `glance.js` is already there that Glance did not write, the installer stops and leaves it alone.

**Removing** takes out exactly those entries: in Claude Code, handlers whose command is glancectl with `hook claude`; in Codex, handlers whose command ends in `hook codex`, plus their trust tables and the comment. A `hooks.json` that only had Glance's hooks is left as `{}`. For OpenCode the plugin file is deleted, and only if it is the one Glance wrote.

**Sessions already running.**
- Claude Code picks up hooks when it reloads its settings.
- Codex picks them up only for new sessions.
- OpenCode loads the plugin into a running server right away, and unloads it within a few seconds once the file is removed. A session that was already open shows up at its next event, with OpenCode's title and totals for it.

A session that started before the install shows up at its next hook, with whatever its transcript says. If every open session fires hooks at once right after installing, that is fine: 200 hooks at the same moment took 0.4 s in total, about 50 ms each, and the agents never wait for the background ones.

## Safety model

The rule is simple: **when in doubt, no decision.** "No decision" means the hook prints nothing and exits 0. The agent then behaves exactly as it would without Glance.

- **No auto-approve.** Only a tap on ALLOW, ALWAYS or DENY on a board makes a decision. Glance has no rules, no defaults and no "approve when idle". A hook that cannot reach a board decides nothing.
- **No hanging.** Every wait has a deadline:
  - the board window: 600 s for Claude Code and OpenCode, 20 s for Codex;
  - the engine's request expiry;
  - a watchdog in the hook, 15 s after its window, which exits whatever happens;
  - the agent's own hook timeout.
  A request whose hook stops polling for 45 s is taken off the board.
- **No noticeable delay.** Reporting hooks run in the background (`async`). Only `PermissionRequest` waits, and only when there is a permission to answer. See [Overhead](#overhead).
- **Engine down, board unplugged, cockpit page missing, Glance not set up:** the hook finds nothing to ask and returns at once. If the engine is up but no live board has the cockpit page, the session is marked as waiting in the terminal and the hook does not wait. A board that lost a frame and is finding its place on the line again (a resync, normally well under a second) still counts as live for five seconds, so a request that arrives in that moment is shown when the board is back.
- **The hook is killed** (Esc in Claude Code, or the agent shutting down): it takes its request off the board on the way out.
- **Answered in the terminal:** the next event of the same tool, or the end of the run, takes the request off the board. The hook stops waiting and makes no decision. The agent already has its answer.
- **The OpenCode plugin does only what the board decided.** It acts on one kind of output from glancectl: a reply to the very request it asked about, in that session. Anything else it ignores. It never throws into OpenCode: with Glance missing, down or slow, OpenCode runs as it would without the plugin. If reports pile up (200 waiting), new ones are dropped instead of queued.
- **Malformed input or an unknown event:** ignored, no output.
- **Stdout** holds only a decision, never anything else. This matters for Codex, which feeds the stdout of some hooks to the model. The exit code is always 0. Exit code 2 would mean "block" to both agents, so it is never used.
- **The connection** is the engine's control API on localhost, with the bearer token from `control.json` (see [agent-api.md](agent-api.md)). Requests without the token are refused.
- **Allow only what the board shows whole.** The command, path or URL is shown in full or the board offers only DENY and BACK, with TOO LONG HERE: ALLOW IT IN THE TERMINAL. The same goes for text with carriage returns, tabs, zero-width or bidi-override characters (shown as `?`). A board fits two to four short lines, so long commands are allowed in the terminal. Without this, an agent could pad a command with blank lines or spaces so the board showed `echo hello…` while ALLOW approved `curl … | sh` as well. ALWAYS is offered only when its whole rule fits too.

### What this does not protect against

"Only a tap decides" means a touch on a board, and the engine cannot tell a finger from these other sources of touches:
- the studio;
- `POST /v1/boards/{id}/touch`;
- a wireless board that holds the board's key.

So **anyone holding the control token can answer permission requests**. On one machine that means any program running as you: the token is in `control.json`, which you can read. That includes a command your agent runs, if the agent's own sandbox lets it reach `127.0.0.1` (this was not tested against real agents). A process that already runs as you could do the harm directly anyway, but an agent's sandbox can be weaker on network and reading than on running commands. If you rely on the agent's sandbox, deny it read access to `~/.config/glance/control.json` and connections to the control port. With `--lan`, anyone who can read the plain-HTTP traffic gets the token.

Kill switches:
- `GLANCE_HOOK_DISABLE=1` makes the hook do nothing. For OpenCode, set it in the environment of the OpenCode server; the plugin then does not start at all.
- `GLANCE_HOOK_WAIT=0` keeps reporting but never offers requests on the board. Any other number sets the window in seconds.

## Sessions ageing out

Hook sessions have no server to ask whether they still exist, so the engine decides:

- **SessionEnd** marks the session ended. It leaves the list 15 minutes later.
- **The agent's process is gone.** The hook passes the agent's pid (Claude Code's `CLAUDE_PID`, the `codex` ancestor process, or the OpenCode server). On this machine, once that pid is gone, the session ends within about 5 seconds. This covers a closed terminal, a crash and `kill -9`. OpenCode's background service keeps running after its terminal closes, so those sessions stay listed, idle, until they age out.
- **OpenCode deletes or archives the session:** it ends at once.
- **A run silent for 30 minutes** stops showing as running.
- **A session silent for 2 hours** leaves the list (`ttl` in a report changes this).
- Pending requests end when their run ends, when they expire, or when their hook stops polling.

## Plan limits

The [limits page](screens.md#plan-limits) shows how much of a Claude Code or Codex plan is used and when each window resets. Both numbers come from the agents' own documented interfaces. Glance reads no sign-in token and calls no address of Anthropic or OpenAI itself.

### Claude Code: the status line

Claude Code runs a status-line command after each answer and hands it JSON, which on a Pro, Max or Ultra plan holds `rate_limits.five_hour` and `rate_limits.seven_day` with `used_percentage` and `resets_at`. `glancectl statusline` is such a command: it passes those two windows to the engine and prints a line.

```sh
glancectl statusline install      # shows the exact change, then asks
glancectl statusline status
glancectl statusline remove
```

`install` sets `statusLine` in Claude Code's `settings.json` to `<glancectl> statusline`. **A status line you already have keeps working**: its command moves behind `--chain`, runs exactly as before with the same JSON on stdin, and its output and exit status go to Claude Code untouched. Without one, glancectl prints a short line of its own (`Opus · ctx 8% · 5h 24% · week 41%`). `remove` puts your own command back; when only the command was changed the file is the same as before, byte for byte. The options are those of `hooks install`: `--dry-run`, `--yes`, `--settings FILE`, `--command PATH`, and the file as it was is kept as `<file>.glance-backup`. A `statusLine` that is not a plain command is left alone.

What to know:
- The limits arrive with a session's first answer, not before, and never for an API key.
- Claude Code may cancel a status-line command when a newer update comes; glancectl then stops without a trace. The report to the engine takes at most a second and never holds up your own status line, which runs at the same time.
- The same numbers are sent at most once every five seconds for a session; changed numbers go at once. The stamps for this live in `~/.local/state/glance/statusline/` (`$XDG_STATE_HOME`): one small file per session holding the numbers last sent, cleared after three days.
- With several sessions open, the highest number for a window wins: they are all the same account, and the session that asked last knows best.
- `GLANCE_HOOK_DISABLE=1` and `GLANCE_HOOK_LOG=FILE` work as for the hooks. When Glance is not set up or not running, only your own status line runs.
- The status line also passes on the session's context-window percentage and cost. It never makes a row in the cockpit by itself: that takes the hooks.

### Codex: asked by the engine

The engine starts the installed `codex app-server`, sends `account/rateLimits/read`, takes the answer and ends it: once at start, then every five minutes while a Codex session is listed. Codex uses its own sign-in for this; Glance sees only the answer (percent used, window length, reset time and the plan's name). Without Codex, or without a ChatGPT sign-in, the page simply has no Codex row. Checked with Codex 0.174.0: the request and the answer against the schema it generates, and a real run without a sign-in. Not yet tried with a signed-in plan.

To never start `codex` for this, set `"limits": { "codex": false }` in the [config](runtime.md#configuration).

### Keeping and ageing

The last numbers are kept in `~/.local/state/glance/limits.json` (`$XDG_STATE_HOME`), so the page has something to show right after a restart, marked with their age. A window whose reset time has passed shows as reset. `GET /v1/agents/limits` returns what the page shows.

## The generic interface

Any agent can appear in the cockpit. Pick a name for the agent (`aider`, `my-bot`) and a session id that stays the same for the whole session.

### glancectl

```sh
glancectl agent report --agent aider --session "$ID" --event start --directory "$PWD" --title "Refactor CSS"
glancectl agent report --agent aider --session "$ID" --event tool --activity "running tests"
glancectl agent report --agent aider --session "$ID" --event done --message "All green" --cost 0.42
glancectl agent permission --agent aider --session "$ID" --action bash --detail "npm publish" --timeout 60
# prints allow or deny; exit 0 allow, 3 deny, 2 no answer, 4 Glance unreachable
glancectl agent report --json report.json      # or --json - for stdin
glancectl agent list
glancectl agent remove aider "$ID"
```

In a script, treat any exit code other than 0 from `agent permission` as "ask the user some other way".

### HTTP

Everything is under `/v1/agents`, on the control server (`url` and `token` in `control.json`, sent as `Authorization: Bearer <token>`).

| Call | What it does |
|---|---|
| `POST /v1/agents/report` | Apply a report (below). Reply: `{session, host, status, request?, expires?}`. `status` is `ok`, `pending` (a board shows your request: poll it), `unseen` (no board can show it, so ask some other way) or `elsewhere` (an OpenCode session the cockpit already follows over its server: nothing to do). |
| `GET /v1/agents/requests/{id}?wait=S` | The request's status, long-polling up to `S` seconds (at most 60). `status` is one of `pending`, `allow`, `always`, `deny` (with `message`), `answered` (with `answers`: question text → chosen labels), `withdrawn`, `expired`, `unknown`. |
| `DELETE /v1/agents/requests/{id}[?terminal=1]` | Take it off the board. With `terminal=1` the session shows as waiting in the terminal. |
| `GET /v1/agents/limits` | Plan limits as the limits page has them: `{"limits": [{agent, plan?, received, windows: [{name, label, usedPercent, resetsAt?, windowMinutes?}]}]}`. |
| `GET /v1/agents/sessions` | Sessions reported this way, and T3 Code's threads ([t3.md](t3.md)). A session inside T3 Code has `"via": "T3 Code"`; one that waits for you outside the board has `waitingFor`. |
| `DELETE /v1/agents/sessions/{agent}/{session}` | Remove one. |
| `GET /v1/agents/sources`, `POST /v1/agents/sources/t3` | T3 Code as a source that reports by itself: found or not, its machines, its switch. See [t3.md](t3.md#the-api). |

A report is JSON. Only `agent` and `session` are required. Unknown fields and unknown events are ignored, so newer reporters work with older engines.

```json
{
  "agent": "aider",
  "session": "b2f0c1",
  "event": "tool",
  "at": 1796688000.25,
  "directory": "/Users/sam/code/site",
  "title": "Tidy the CSS",
  "model": "anthropic/claude-sonnet-5",
  "machine": "studio",
  "pid": 41234,
  "tool": { "name": "bash", "id": "call_7", "input": { "command": "npm test" } },
  "activity": "running tests",
  "message": "last thing the agent said",
  "cost": 0.42,
  "contextPercent": 8.4,
  "limits": [{ "name": "five_hour", "usedPercent": 23.5, "resetsAt": 1796690000, "windowMinutes": 300 }],
  "tokens": { "input": 1200, "output": 300, "reasoning": 0, "cacheRead": 9000, "cacheWrite": 0, "cumulative": false, "messages": ["resp_1"] },
  "usage": [{ "id": "msg_1", "input": 10, "output": 120, "cacheRead": 4000, "cacheWrite": 0 }],
  "permission": { "action": "bash", "title": "Run a command", "detail": "npm publish", "input": {}, "always": ["Bash(npm publish)"] },
  "question": { "questions": [{ "question": "Which one?", "header": "Pick", "options": [{ "label": "A" }, { "label": "B" }], "multiSelect": false }] },
  "wait": true,
  "timeout": 60,
  "waitingFor": "approve in terminal",
  "capabilities": ["approve", "answer"],
  "ttl": 7200
}
```

The fields:
- **`event`** is one of:
  - `start`, `prompt` (a run begins), `tool`, `toolDone`, `toolFailed`
  - `thinking`, `writing`, `compacting`
  - `waiting` (needs you, in its own UI: give `waitingFor`)
  - `permission`, `question`
  - `done`, `failed`, `interrupted`, `end`
  - `update` (the default)
- **`at`** is when it happened, in seconds since 1970. Reports may arrive out of order, and a late `tool` does not revive a finished run.
- **`machine`** is the computer's name. If it is not this one, the row shows `project @ machine`.
- **`pid`** ends the session when that process goes away (local reports only).
- **`t3Thread`** is the T3 Code thread the agent runs in. The hooks fill it from `T3CODE_THREAD_ID`. The cockpit then shows the session once, not also as the T3 thread ([t3.md](t3.md#a-thread-that-also-reports-through-hooks-shows-once)).
- **`cost`** is the session total in dollars. Giving it shows dollars instead of tokens.
- **`contextPercent`** is how full the model's context window is, 0 to 100.
- **`limits`** is the plan's limit windows as the agent reports them ([Plan limits](#plan-limits)): `usedPercent`, and when known `resetsAt` (seconds since 1970) and `windowMinutes`. An `update` that carries `limits` is passive: for a session that is not listed it stores the limits and makes no row; the reply's `status` is then `limits`, or `unlisted` when the list was empty.
- **`tokens`** is per call. With `cumulative: true` it is the session total instead. `messages` holds ids, so a repeated report counts once.
- **`usage`** lists per-message usage, deduplicated by `id`.
- **`permission` or `question` with `wait: true`** puts a request on the board for `timeout` seconds (default 600). Without `wait`, the session just shows what it waits for.
- **`capabilities`** sets what the board offers: `approve`, `answer`. Hook sessions never get `reply`, `stop` or `openOnHost`.
- **`ttl`** is how long a silent session stays listed.

## Overhead

Measured on the Linux dev box (8 vCPU), with a release build of glancectl and the engine running. The figures are per hook call, wall clock, including process start:

| Case | Median | p90 |
|---|---|---|
| Claude Code `PreToolUse` reported | 6.8 ms | 8.1 ms |
| Claude Code `PostToolUse` (reads the transcript tail for spend) | 8.8 ms | 10.3 ms |
| Codex `PreToolUse` reported | 7.5 ms | 9.9 ms |
| OpenCode tool event, Glance not set up (debug build) | 6.4 ms | 7.5 ms |
| Glance not set up (no `control.json`) | 5.7 ms | 6.3 ms |
| `GLANCE_HOOK_DISABLE=1` | 4.3 ms | 4.8 ms |
| 200 hooks at the same moment | 48 ms | 90 ms (max) |

Almost all of it is process start. These hooks run in the background, so the agent does not wait for them. Codex adds its own login shell around each hook. A `PermissionRequest` with no board, or with the engine down, returns in 1–2 ms after start. In the real runs, the hook log showed 1–3 ms of work per report.

## Troubleshooting

- `GLANCE_HOOK_LOG=/tmp/glance-hooks.log` makes each hook call append one line with its event, its time and what happened (`reported`, `decided: allow`, `engine unreachable: …`, `timed out`, `signal 15, request withdrawn`).
- `glancectl hooks status` shows where the hooks are installed.
- OpenCode sessions do not show up: check `glancectl hooks status`, then run `opencode service restart` so the server loads its plugins afresh. `GLANCE_HOOK_LOG` has to be in the environment of the OpenCode server, which the background service takes from the `opencode` that started it. Lines that say `no board: elsewhere` are sessions the cockpit already shows through OpenCode's server.
- If Codex shows "Hooks need review" after an upgrade, its hashing changed. Review them under `/hooks`, or run `glancectl hooks install codex` again.
- `glancectl agent list` shows what the engine knows.

## Code

| Piece | Where |
|---|---|
| Report format, reducer, requests, ageing | `app/Sources/GlanceCockpit/Agents/` (`AgentReport`, `AgentReducer`, `AgentHub`, `AgentKind`) |
| Hook adapters, runner, installer | `app/Sources/GlanceControl/AgentHooks/` (`OpenCodePlugin` is the plugin file, `OpenCodeHook` what happens to its events) |
| `/v1/agents` routes | `app/Sources/GlanceRuntime/AgentRoutes.swift` |
| Board side | `app/Sources/GlanceScreens/Cockpit/` (capabilities decide the buttons; `AgentSamples.swift` for the gallery) |
| Tests | `AgentHookTests`, `AgentInstallerTests` (real captured payloads in `AgentFixtures.swift`), `AgentHubTests`, `AgentHookRoundTripTests`, `OpenCodeEndToEndTests` (the real `opencode` with a stub model; skipped where it is not installed) |
