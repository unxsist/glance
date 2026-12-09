# Agent cockpit screens

Two deck pages turn a board into a cockpit for your OpenCode agents. Both read and drive a `CockpitStore` (see [opencode.md](opencode.md)). The code lives in `app/Sources/GlanceScreens/Cockpit/`.

Claude Code and Codex sessions join the same pages through hooks, and so does an OpenCode that reports through its plugin instead of its server ([agents.md](agents.md)). They can be approved and (Claude Code, OpenCode) answered from the board, but not replied to, stopped or opened on the Mac, so their panes show only the buttons that work. T3 Code's threads join them too, read from T3 itself and watch-only: a thread that waits for you says `approve in T3 Code` or `answer in T3 Code` ([t3.md](t3.md)).

| Page id | Screen | What it is |
|---|---|---|
| `cockpit` | `CockpitScreen` | Every session, plus session detail, permission and question prompts, quick replies and stop, all inside this one page |
| `launch` | `LauncherScreen` | Presets from `presets.json` as big tiles |

Horizontal swipes always belong to the deck, so everything below happens inside a page: tapping something opens a pane over the list, and BACK (or swiping down) closes it.

## Agents (`cockpit`)

![Overview](img/cockpit/cockpit.png)

- **Summary strip**: how many sessions are running, how many requests wait on you (pulsing), the spend rate in $/h and token throughput, each over its own sparkline.
- **Sessions**, most urgent first (needs you, then running, then recent): portrait, title, cost, a status chip, project and host, the run clock (or how long it has waited, or how long ago it was active), and what it is doing now. Subagents fold into their parent's row ("+1 sub"). Running rows have a scan light sweeping along their bottom edge and a live light on the portrait; rows that need you glow and pulse.
- **Host trouble** (unreachable, auth failed) sits in the footer as fine print in the warning colour.
- Three rows fit. **Swipe up or down** to scroll; a scrollbar and "4-6 OF 9" show where you are. **Tap a row** to open it.
- With no sessions it shows a standby panel and which hosts it is watching.

## Session detail

![Detail](img/cockpit/cockpit-detail.png)

Portrait, title, agent and model, status with the run clock, and the working directory; the current activity with its tool icon; the last lines of output in a terminal (with a blinking cursor while it runs); a throughput sparkline, cost and tokens.

- **REPLY** opens quick replies. When the session (or one of its subagents) needs you, this button becomes **ANSWER** and opens the request.
- **ON MAC** opens `opencode://session/<id>` on the Mac. It is there when the [Mac menu bar app](mac-app.md) runs the engine, which gives it an `openURL`; with `glanced` and the desktop app the engine has none, and the button is hidden.
- **STOP** is only enabled while it runs, and asks first. The confirm button sits on the opposite side of the sheet, so a double tap cannot stop a run.
- **SUBAGENTS** (top right, when there are any) opens the child session, or a list when there are several. A child shows **PARENT** there instead.

![Stop](img/cockpit/cockpit-stop.png)

## Permission prompt

![Permission](img/cockpit/cockpit-permission.png)

Who is asking (portrait, session, project, host, agent, how long it has waited) and exactly what: the action, a chip with the raw tool name, the resource wrapped over up to four lines, and the pattern an "always" would save. **ALLOW**, **ALWAYS** and **DENY** are 46 px tall. After a reply the next pending request takes its place; when none is left the prompt closes. A request answered elsewhere leaves by itself.

## Question prompt

The question, then its options as tiles, four per page (**MORE** or a vertical swipe pages through). Single choice: tap to pick, **SEND**. Multi-select fields (`PICK ANY`) toggle a check on each tile. Forms with several questions show one per page with **NEXT**; a single choice there moves on by itself. **SKIP** dismisses the question (the agent sees it declined).

![Multi-select](img/cockpit/cockpit-question-multi.png)

A question with no options needs typing, which the board cannot do: it offers **OPEN ON MAC** and **DISMISS**.

![Needs typing](img/cockpit/cockpit-question-typing.png)

## Quick replies

![Quick replies](img/cockpit/cockpit-replies.png)

The replies from `replies.json` (or the defaults), six keys per page. A tap sends with the reply's own delivery: steer the running agent, or, for replies marked `queue`, wait until the run ends (those keys say "AFTER RUN"). A **long press** sends it the other way. On an idle session any reply starts a new run. After sending you are back on the detail with a banner.

## Launcher (`launch`)

![Launcher](img/cockpit/launch.png)

Presets as tiles, four per page (swipe up or down for more): name, host (red when it is not connected), project, agent and model, and the first words of the prompt. Tapping a tile shows what it will do (host, directory, agent, model, the whole prompt) with **LAUNCH** and **CANCEL**, so a stray touch never starts an agent. While the session is created the tile runs a progress sweep. Then a sheet offers **OPEN IT** (the new session's detail) or **DONE**; a failure says why and offers **TRY AGAIN**. With no presets the page explains where to add them.

![Launched](img/cockpit/launch-done.png)

## For the engine

- `CockpitScreen(environment:)` and `LauncherScreen(environment:)` (or the `init(store:openURL:replies:)` / `init(store:openURL:presets:)` forms). Presets and replies are read from `~/.config/glance/` and re-read every 10 s.
- `CockpitScreen.showNextAttention() -> Bool` opens the oldest pending request over the list; call it after `deck.show("cockpit")` when the "needs you" marker is tapped. `showSession(_:)` and `showOverview()` are there too.
- Call `draw`, `handle` and `setPressed` on one serial queue. Control calls run in a background task; their result shows as a banner under the header (tap it to dismiss) and follow-ups (advance to the next request, open the new session) run on the next `draw`. While a call is in flight or a banner is up, `framesPerSecond` is above zero, so the engine keeps drawing until the result is shown even if the store does not change.
- `framesPerSecond`: overview 8 while a visible session runs (6 when one waits), detail 8 while running, prompts 4 to 6, otherwise 0.

## Budget

Measured with `glance-sim cost` and `glance-sim linkcost --fps 8 --attention 2`:

| Page | Full repaint | Animation |
|---|---|---|
| Overview (3 portraits) | 44.6 KB | 24.7 KB/s at 8 fps |
| Detail, running | 44.7 KB (45.2 with the subagent tile) | 10.2 KB/s |
| Permission | 33 KB | 9.8 KB/s |
| Launcher | about 35 KB | under 1 KB/s while launching |

## Gallery

`glance-sim list | grep -E '^(cockpit|launch)'` lists every state: `cockpit`, `cockpit-hosts`, `cockpit-scrolled`, `cockpit-empty`, `cockpit-detail`, `cockpit-detail-busy`, `-idle`, `-failed`, `-child`, `cockpit-stop`, `cockpit-permission`, `cockpit-question`, `-multi`, `-typing`, `cockpit-replies`, `cockpit-sent`, `launch`, `launch-empty`, `-confirm`, `-busy`, `-done`, `-error`. Contact sheets in the other themes: [amber](img/cockpit/sheet-amber.png), [matrix](img/cockpit/sheet-matrix.png).
