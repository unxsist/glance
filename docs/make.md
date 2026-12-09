# Make a page by describing it

Say what you want on the board in a sentence ("my open pull requests and whether their checks pass", "weather here for the next six hours", "a pomodoro timer, tap to start"). Glance has **your own coding agent** (Claude Code or Codex, already signed in on this computer) write it as an ordinary [widget](widgets.md), checks that it really runs and draws something sensible, shows it to you, and puts it on the board once you say so. You can then change it in words ("bigger text", "amber tone", "also show the branch name") or throw it away. It works the same on macOS, Linux and Windows.

| Being made, on the board | Ready, on the board | In the studio |
|---|---|---|
| <img src="img/make/board-making.png" width="320" alt="The board while a page is being made: the request, five steps with the current one lit, the agent's latest draft, progress"> | <img src="img/make/board-ready.png" width="320" alt="The board when the page is ready: a picture of it, what it does, Install and Discard"> | <img src="img/make/studio-ready.png" width="320" alt="The studio's Make a page panel with the page in three themes, what the code does, Install and Discard"> |

Pages it has made (more under [Results](#results)):

| | | |
|---|---|---|
| <img src="img/make/page-git.png" width="300" alt="Git branch and uncommitted files, made from one sentence"> | <img src="img/make/page-weather.png" width="300" alt="Weather in Amsterdam, made from one sentence"> | <img src="img/make/page-cube.png" width="300" alt="A rotating wireframe cube with the time, made from one sentence"> |

## Making one

**In the [desktop app](desktop-app.md):** open **Pages**, **Make a page**, describe the page, choose the agent and the board, and press **Make it**. While it works you see its steps and its latest draft; when it is ready, the page in all three themes, what the code does and the code itself, with **Install** and **Discard**. **Change** on a made page asks for a change. The [Mac menu bar app](mac-app.md) has the same in its **Make a page** tab.

**In the browser studio** (`glanced`): open **Make a page** in the right-hand column, describe the page, press **MAKE IT**. The selected board shows the "being made" page while the agent works; the panel shows the same steps, the agent's latest draft and what it is doing. When it is ready you see it in all three themes, what the code does, and the code itself; **INSTALL** puts it on the board, **DISCARD** throws it away. Under **MADE PAGES**, **CHANGE** asks for a change to a page made earlier.

**From a terminal:**

```sh
glancectl make "my open pull requests and whether their checks pass"
glancectl make "a calm clock with the week number" --agent codex --model gpt-6-luna
glancectl make change pull-requests "bigger text, and show the branch name"
glancectl make status            # jobs; `make status JOB` for one
glancectl make list              # pages made so far
glancectl make show JOB          # save its pictures and code
glancectl make approve JOB       # install one that is ready
```

`glancectl make` follows the job, prints what the agent does, and at the end shows what the page does and asks before installing it (`--yes` installs without asking unless something needs care; `--no-wait` just prints the job id). Ctrl-C cancels the run.

**On the board:** the "being made" page appears on every board (or the one you chose) while the agent works. Hold it to cancel. When the page is ready, **INSTALL** opens a sheet with what the code does and a second **INSTALL** on the other side, so a double tap cannot install; **DISCARD** throws it away. If it could not be made, the page says why in plain words, with **TRY AGAIN** and **DISMISS**.

## What happens

1. Glance makes a job folder (`~/.local/state/glance/make/jobs/<id>/`; on Windows `%LOCALAPPDATA%\Glance\State\make\jobs\<id>\`) holding the [brief](widget-brief.md) with the request and facts about this computer (operating system, time zone, which tools are installed and signed in, such as `gh`), the widget docs, the draw command reference, the TypeScript helper, the example widgets, and two commands: `./try` and `./preview`.
2. It starts your agent in that folder, headless, with the brief. The agent finds where the data comes from (`./try gh pr list ...` runs the real command and shows the real output), writes `widget.ts` (or `.py`, `.sh`) and a `manifest.json` (name, title, what it shows, where the data comes from, or `"feasible": false` with a reason), and runs `./preview`, which runs the widget exactly as a board does, saves a picture in each theme and lists problems. The brief tells it to open the pictures and fix what it sees: overlaps, clipped text, an empty page, an error.
3. Glance then **checks the widget itself**, in a copy, without trusting the agent's word (see [The check](#the-check)). If the check fails, the problems go back to the agent in the same session ("attempt 2 of 3: the page is empty...") and it tries again. After the last attempt, or when the time is up, the job fails with the reason.
4. When it passes, the page is **ready**: you see it, what it does, and the code. Nothing has run as a page yet.
5. **Install** writes it into your widget folder, where it becomes `widget:<name>` on every board and the board switches to it.

Progress is real: each step lights when the agent actually does it (reads the brief, runs `./try`, writes the widget, runs `./preview`), and the bar moves with them.

## Trust

Making a page runs two kinds of code you did not write: the agent itself, and the widget it writes. Glance keeps them apart.

**Nothing generated runs as a page until a person installs it.** While a job runs, the draft runs only inside `./preview` and Glance's check, both in a sandbox that can read and use the network but can write only to the job folder (bubblewrap on Linux, `sandbox-exec` on macOS, `glanced confine` on Windows; `glancectl make agents` says which, and [the table below](#the-sandbox-on-each-system) compares them). Inside that sandbox:

- Glance's own config folder and the control config are hidden (the control token, wireless keys and deck approvals), so a draft cannot call the control API to approve itself.
- On Linux it gets its own process namespace: nothing it starts outlives the run. It also cannot see `/run/user/<uid>` (the session D-Bus, through which `systemd-run --user` would run anything outside the sandbox, and the ssh and gpg agents) or the Docker and Podman sockets.
- `./try` and `./preview` are read-only, so a command run through `./try` cannot rewrite `./try` into something the agent may then run outside the sandbox.
- On macOS the profile also denies reading the hidden paths and running `launchctl`, `open` and `osascript`. Other programs can still ask launchd to start something outside the sandbox.
- On Windows the draft runs at low integrity, inside a job object, on a desktop of its own. Windows refuses its writes to anything of yours, it cannot read or change your other programs or reach their windows or the clipboard, and everything it starts ends with the run.

Because the desktop keyring is reached over D-Bus, tools that keep their sign-in there (for example `gh` when its token is in the keyring rather than in `hosts.yml`) cannot sign in under `./try` or during the check on Linux. The installed page is not affected.

**An installed page runs as you, unconfined,** like every widget: it can read, write and talk to the network with your rights. The sandbox protects you while you decide, not afterwards.

Installing is the approval. It is bound to the exact text you were shown (the check, the pictures, the summary and the SHA-256 are all of that text); the studio sends the hash it showed, and if the page changed since, installing is refused. A change ("bigger text") makes a new version that has to be installed again. Editing the file by hand afterwards is yours to do, like any widget.

**What you see before installing** is the same everywhere (studio, `glancectl`, the board's sheet): how often it runs, which programs it runs (`RUNS gh`), which hosts it talks to (`TALKS TO api.open-meteo.com`), which environment variables it reads, what it writes, and flags for anything that needs care: deleting files, `sudo`, `curl | sh`, `eval`, reading keys or credentials, sending data to a server (POST, PUT, DELETE), changing a repository (`git push`, `gh pr create`), stopping processes, changing containers, writing outside its own state. A page with such a flag cannot be installed from the board; in the studio you tick "I have read the code", with `glancectl` you pass `--accept-risks`. The summary comes from reading the code, so it is a guide, not a guarantee: read the code (one tap away) for anything you are unsure of.

**Who may start and install.** Every call needs the control token. Starting a job spends your agent account and installing runs code as you, so both are allowed only from this computer (and the board's own buttons) unless you set `"allowRemote": true` in `make.json`; settings can only be changed from this computer. One page is made at a time.

**What this does not protect against.** Say it plainly before you rely on it:

- **The agent itself is not inside Glance's sandbox.** It runs as you with its own confinement (Claude Code's restricted mode, Codex's workspace-write sandbox), which stops writes but not reads. An agent that is steered by what it reads (a pull request title, a web page, an API answer written to manipulate it) can read the control token like any program of yours and, if its own sandbox lets a process outlive the run, approve its own page through the API once it is ready. Codex in particular can run any command in its sandbox. Glance cannot tell such a request from yours. Check `made/<name>.json` ("approvedBy") if a page appears that you did not install, and do not leave a job sitting ready and unattended.
- **The summary is a reading of the code, not a proof.** Code written to hide what it does (building `eval` or a URL out of pieces) can come out with no flags. A page with no flags can be installed from the board, where you cannot read the code. Install from the board only pages you asked for and whose description matches; read the source in the studio for anything else.

**How the agent is confined.** It runs as you with your normal sign-in, from the job folder:

- **Claude Code** runs with `--restricted` (writes confined to the job folder; your own settings, hooks and MCP servers are not loaded), the tools Read, Write, Edit, Glob, Grep and Bash, with Bash allowed only for `./try ...` and `./preview` (`--permission-mode dontAsk` refuses everything else instead of asking), `--strict-mcp-config`, `--max-turns 60` and `--max-budget-usd` from the settings. Because `--restricted` skips your settings, Glance reads the `model` from your `~/.claude/settings.json` and passes it on, so it still uses your default model.
- **Codex** runs `codex exec` with its own workspace-write sandbox (writes only in the job folder, network allowed so it can look at APIs) and `approval_policy="never"`, so it never stops to ask. Your Codex config otherwise applies (model, provider). On Windows that is Codex's own Windows sandbox, and `./try` and `./preview` run their commands inside it rather than in a second one.
- `./try` runs each command in the same write-nothing sandbox as the check (Glance's secrets hidden, nothing left running), with a 30-second limit and the output cut to 120 lines. It is for looking: a command that would change something fails.
- Claude Code may not edit `./try` or `./preview` (`--disallowedTools "Edit(./try),Edit(./preview)"`, on Windows also `try.cmd` and `preview.cmd`): its Bash permission names those two files, so rewriting them would let it run anything.
- The cockpit hooks stand aside for these runs (`GLANCE_HOOK_DISABLE=1`), so a page being made does not show up as an agent session asking for permission.

**Paid runs** start only when you press MAKE IT, run `glancectl make`, or tap TRY AGAIN on the board, and every run can be cancelled (the studio's CANCEL, Ctrl-C, holding the board page). Claude Code reports what a run cost and Glance shows it; Codex reports tokens, which Glance shows instead. The limits are in `make.json`: attempts, minutes, and for Claude Code a dollar budget.

### The sandbox on each system

The same rules everywhere, built from what each system offers:

| | Linux | macOS | Windows |
|---|---|---|---|
| Built on | bubblewrap | `sandbox-exec` (Seatbelt) | `glanced confine`: your own account lowered to low integrity and stripped of its privileges, in a job object |
| Reads | everything you can read, except what is hidden | the same | the same |
| Writes | the job folder and a private `/tmp` | the job folder and the system's temporary folders | the job folder, a private temp folder, and the places Windows keeps for low-integrity programs (`AppData\LocalLow`, the registry's `AppDataLow`) |
| Hidden | Glance's config folder, the control config, `/run/user/<uid>`, the Docker and Podman sockets | Glance's config folder and the control config | `%LOCALAPPDATA%\Glance` (apart from the job folder inside it) and the control config |
| Network | yes | yes | yes |
| `./try` and `./preview` | mounted read-only | writing them is denied | kept at normal integrity, and the job folder refuses deleting them; a `try.exe` or `try.bat` a command leaves beside them is removed when it ends |
| What it starts | ends with the run (its own process namespace) | can outlive the run through launchd | ends with the run (the job object closes with it, and with the program that started it) |
| Your other programs | out of sight (its own process namespace) | visible, as to any program of yours | listed, but it cannot read or change them; it has a desktop of its own, so no keystrokes into your windows and no clipboard |
| Limits | Glance's time limits | Glance's time limits | Glance's time limits, plus 2 GB of memory, 64 processes and half the processor |
| Refused | nothing | `launchctl`, `open`, `osascript` | Git Bash's own programs (`sh`, `ls`, `grep`, `sed`) |

On Windows:

- The sandbox rests on marks Windows keeps on files and folders (integrity labels). Glance marks its own folder as unreadable from low integrity and the job folder as writable, and the marks stay after the run. Your own programs run at the normal (medium) level, so the marks change nothing for them. Setting them needs no administrator rights.
- Git Bash's own programs cannot run inside: they keep shared state open to every program of yours, which a low-integrity copy could create first. The brief tells the agent, and widgets made on Windows are TypeScript, JavaScript or Python. Windows programs (PowerShell, cmd, `curl.exe`, `node`, `gh`, `git`) run as usual.
- Claude Code runs `./try` through Git Bash, which runs the `try` script; PowerShell and cmd run `try.cmd`. Both put the command in the same sandbox.
- It is not an AppContainer: a program inside can still ask the few Windows services that serve low-integrity programs to act for it.

## The check

Glance runs the widget the way a board does, in a sandboxed copy, and fails it when:

- it crashes, prints nothing, prints something that is not draw commands, or takes too long for its first frame (with the last thing it said on stderr);
- the page is empty (almost no pixels differ from the bare background);
- a full repaint is over the 45 KB link budget, or animating costs over 30 KB/s;
- text runs off the screen, two pieces of text overlap, or text uses characters its font does not have (the big numeral fonts have digits only);
- a tap breaks it.

It warns (and tells the agent) about tiny text, touch targets under 44 px, a missing header, more than three custom colours, content under the "needs you" marker or the page dots, and a widget showing its error page. It renders the page in all three themes; those pictures are what you see before installing.

Run the same check on any widget yourself: `glanced widget-check FILE --out DIR` (exit 0 passed, 3 failed).

## Where made pages live

An installed page is an ordinary widget file in your widget folder (`~/.config/glance/widgets/<name>.ts`), and its first lines say where it came from:

```ts
// glance: interval=60 title="PRs"
// made: "my open pull requests and whether their checks pass"
// changed: "bigger text"
// made by Claude Code (sonnet) with glance make, 2026-12-08. History: made/pull-requests.json
```

Beside it, `made/<name>.json` keeps every request with who asked, which agent and model, how many attempts, how long, what it cost, who approved it and the hash of what was installed; `made/<name>.png` is its picture. The `made/` folder is a subfolder, so the widget manager ignores it. Edit, share or commit the widget like any other; `glancectl make change` and the studio's CHANGE give the agent the current file and the history.

## Settings

`make.json` next to the config (`~/.config/glance/make.json`):

| Key | Default | |
|---|---|---|
| `agent` | `auto` | `auto` (Claude Code if installed, else Codex), `claude` or `codex` |
| `model` | none | a model for every run; none means the agent's own default |
| `maxAttempts` | 3 | agent runs per page: the first and retries after a failed check (1 to 6) |
| `minutes` | 12 | the most one page may take, all attempts together |
| `budgetUSD` | 3 | Claude Code stops past this estimate for one page |
| `allowRemote` | false | let LAN clients with the token start and install pages |

Job folders are kept until a job is discarded, and finished jobs are forgotten an hour after they end or when the engine restarts. `GLANCE_MAKE_DIR` moves the job folders; `GLANCE_MAKE_TRACE=DIR` saves each agent's raw output there.

## API

For the apps and other clients; all under the control API with the bearer token.

| Method and path | Body or query | Reply |
|---|---|---|
| `GET /v1/make` | | `agents` (installed, version), `agent` (the one auto picks), `defaultModel`, `settings`, `canStart`, `sandbox`, `active`, `jobs`, `widgets` |
| `POST /v1/make` | `prompt`, `refine` (a made page's name), `agent`, `model`, `board` or `boards` (default: every board), `origin` | 202 and the job; 409 while another is being made; 403 from the LAN unless `allowRemote` |
| `GET /v1/make/jobs/{id}?wait=S&since=V&lines=N` | long-poll: returns when the job's `version` passes `since`, or after `wait` seconds (max 60) | the job: `status` (working, ready, installed, failed, declined, cancelled), `stage`, `stageLabel`, `progress` 0..1, `steps` [{label, state}], `activity` [{at, kind, text}], `attempt`, `elapsed`, `costUSD` or `tokens`, `drafts`, `check` (the report), `manifest`, `trust` (summary lines, flags, `sha256`), `name`, `page` |
| `GET /v1/make/jobs/{id}/picture?theme=neon\|amber\|matrix[&draft=1]` | | `image/png`: the checked page at 1x, or the agent's latest draft at 2x |
| `GET /v1/make/jobs/{id}/source` | | `{file, text, final, trust}` |
| `POST /v1/make/jobs/{id}/approve` | `sha256` (what you showed), `acceptRisks`, `by` | the job, now `installed`, with `page` |
| `POST /v1/make/jobs/{id}/cancel` | | the job |
| `POST /v1/make/jobs/{id}/discard` | | throws a ready page away or clears a finished job; deletes its folder |
| `GET /v1/make/widgets` | | made pages: `name`, `page`, `file`, `requests`, `history`, `title`, `summary` |
| `GET /v1/make/widgets/{name}` | | the same with `source`; `/picture` gives its PNG |
| `GET`, `PUT /v1/make/settings` | the keys above (`PUT` from this computer only) | the settings |

In Swift, `engine.maker` (`PageMaker`) offers the same: `start(MakeRequest)`, `cancel`, `approve`, `discard`, `job(id)`, `jobs`, `observe`, `madeWidgets()`, `picture`, `source`, `settings`, `agents`.

## Results

Requests and what came of them, with Claude Code 2.1.339 on `claude-haiku` and Codex 0.174.0 on `gpt-6-luna` (both the cheap end). Codex reports tokens, not dollars.

| Request | Agent | Time | Cost | Outcome |
|---|---|---|---|---|
| Git branch and uncommitted files | Claude | 30 s | $0.009 | ready, good |
| Weather in Amsterdam | Codex | 45 s | 154K/2K tokens | ready, good |
| Rotating wireframe cube with the time (`glancectl make --yes`) | Claude | 85 s | $0.015 | ready, good |
| My open GitHub pull requests and their checks | Codex | 148 s | 640K/6K tokens | ready, good |
| My open GitHub pull requests and their checks | Claude | 98 s | $0.022 | ready, good |
| Weather where I am | Claude | 123 s | $0.029 | ready, very good |
| Starfield | Codex | 72 s | | ready, sparse and dull |
| Pomodoro timer, tap to start and pause | Claude | 66 s | $0.015 | ready, touch works |
| Pomodoro timer, tap to start and pause | Codex | 96 s | | ready, touch works |
| My ING bank balance | Claude | 50 s | $0.007 | declined, clear reason |
| My ING bank balance | Codex | 43 s | | declined, clear reason |
| This computer at a glance (studio) | Claude | 178 s | $0.034 | ready, good |
| ... then "bigger text, and also show the uptime" | Claude | 108 s | $0.021 | ready, modest change |
| ... then amber and red thresholds (`glancectl make change`) | Codex | 88 s | 747K/4K tokens | ready, good |
| Earth with day and night | Codex | 134 s | | ready, crude |
| Next trains from Amsterdam Centraal | Claude | 160 s | $0.037 | ready, real data from a keyless API |
| Hacker News top 5 (studio) | Codex | 79 s | | ready, good |
| ... then comments, and amber over 500 points | Codex | 110 s | | ready, good |

A page typically takes one to three minutes; Claude on haiku costs one to four cents a page. A request that cannot be done honestly (a bank balance with no API) comes back declined, with the reason.
