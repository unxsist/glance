import Foundation
#if os(Windows)
import GlanceCore
#endif

/// The plugin file Glance puts in OpenCode's `plugins` folder.
///
/// OpenCode loads every `.js` file there by itself, so installing is writing
/// this one file and removing is deleting it: `opencode.json` is never
/// touched. The plugin runs inside the OpenCode server (the background
/// service a plain `opencode` uses, or a `--standalone` one), listens to its
/// events and starts `glancectl hook opencode` for the ones Glance shows.
/// See `OpenCodeHook` for what happens to them.
public enum OpenCodePlugin {
    /// The file name under `plugins/`.
    public static let fileName = "glance.js"
    /// Marks the file as ours; only a file carrying it is replaced or removed.
    public static let marker = "glancectl hooks install opencode"
    /// The id the plugin gives itself inside OpenCode.
    public static let id = "glance"

    /// OpenCode events the plugin passes on. Streaming deltas and anything
    /// else stay inside OpenCode.
    public static let events = [
        "session.created", "session.renamed", "session.deleted", "session.archived",
        "session.inbox.enqueued", "session.execution.started", "session.execution.succeeded",
        "session.execution.failed", "session.execution.interrupted", "session.step.started",
        "session.tool.input.started", "session.tool.called", "session.tool.success", "session.tool.failed",
        "session.text.ended", "session.usage.updated", "session.retry.scheduled", "session.compaction.started",
        "permission.asked", "permission.replied", "form.created", "form.replied", "form.cancelled",
    ]

    /// OpenCode's config folder: `$OPENCODE_CONFIG_DIR`, else
    /// `$XDG_CONFIG_HOME/opencode`, else `~/.config/opencode` (also on macOS).
    public static func configDirectory(environment: [String: String]) -> String {
        if let dir = environment["OPENCODE_CONFIG_DIR"], !dir.isEmpty { return (dir as NSString).expandingTildeInPath }
        if let xdg = environment["XDG_CONFIG_HOME"], !xdg.isEmpty { return ((xdg as NSString).expandingTildeInPath as NSString).appendingPathComponent("opencode") }
        #if os(Windows)
        // OpenCode keeps `~/.config/opencode` on Windows too, in the profile.
        let home = WindowsFolders.profile(environment)
        return home + "\\.config\\opencode"
        #else
        let home = environment["HOME"] ?? NSHomeDirectory()
        return home + "/.config/opencode"
        #endif
    }

    /// Where the plugin file goes inside a config folder.
    public static func path(in configDirectory: String) -> String {
        ((configDirectory as NSString).appendingPathComponent("plugins") as NSString).appendingPathComponent(fileName)
    }

    /// Whether `text` is a plugin file this installer wrote.
    public static func isOurs(_ text: String) -> Bool {
        text.split(separator: "\n", maxSplits: 8, omittingEmptySubsequences: false).prefix(8).contains { $0.hasPrefix("//") && $0.contains(marker) }
    }

    /// The plugin's source with the path of `glancectl` filled in.
    public static func source(executable: String) -> String {
        let quoted = JSONValue.string(executable).serialized()
        let types = JSONValue.array(events.map { .string($0) }).serialized()
        return template.replacingOccurrences(of: "\"__GLANCECTL__\"", with: quoted).replacingOccurrences(of: "\"__EVENTS__\"", with: types)
    }

    static let template = #"""
        // Glance for OpenCode: shows this OpenCode server's sessions in the Glance app and on its boards.
        // Written by `glancectl hooks install opencode` (or Install in the Glance app).
        // Remove it with `glancectl hooks uninstall opencode`; edits here are lost on the next install.
        //
        // It listens to OpenCode's events and starts glancectl for the ones Glance shows. It answers
        // a permission request or a question only with what was tapped on a board; OpenCode's own
        // prompt stays up meanwhile and whichever answer comes first wins. With Glance not running
        // it does nothing. GLANCE_HOOK_DISABLE=1 in OpenCode's environment switches it off.
        import { spawn } from "node:child_process"

        const GLANCECTL = "__GLANCECTL__"
        const TYPES = "__EVENTS__"

        // One per OpenCode server: OpenCode sets a plugin up once per open project, and every one
        // of them hears every event. It outlives a reload of this file, so a newer version of the
        // plugin may find an older one's state: each field is made if it is missing.
        const state = (globalThis[Symbol.for("glance.opencode.plugin")] ??= {})
        state.contexts ??= new Set()
        state.seen ??= new Set()
        state.tools ??= new Map()
        state.known ??= new Set()
        state.homes ??= new Map()
        state.waiting ??= new Map()
        state.queue ??= Promise.resolve()
        state.queued ??= 0

        function remember(set, value, limit) {
          set.add(value)
          if (set.size > limit) for (const old of set) { set.delete(old); if (set.size <= limit / 2) break }
        }

        function clip(value, depth = 0) {
          if (typeof value === "string") return value.length > 4000 ? value.slice(0, 4000) + "…" : value
          if (depth > 6 || value === null || typeof value !== "object") return value
          if (Array.isArray(value)) return value.slice(0, 50).map((item) => clip(item, depth + 1))
          const out = {}
          for (const key of Object.keys(value)) out[key] = clip(value[key], depth + 1)
          return out
        }

        // Runs `glancectl hook opencode` with the payload on stdin; resolves with its stdout.
        function start(payload, seconds) {
          let child
          const done = new Promise((resolve) => {
            let out = ""
            let finished = false
            const finish = () => {
              if (finished) return
              finished = true
              clearTimeout(timer)
              resolve(out)
            }
            const timer = setTimeout(() => {
              try { child?.kill() } catch {}
              finish()
            }, seconds * 1000)
            timer.unref?.()
            try {
              child = spawn(GLANCECTL, ["hook", "opencode"], { stdio: ["pipe", "pipe", "ignore"] })
              child.on("error", finish)
              child.on("close", finish)
              child.stdout.on("data", (chunk) => { if (out.length < 65536) out += chunk })
              child.stdin.on("error", () => {})
              child.stdin.end(JSON.stringify(payload))
            } catch {
              finish()
            }
          })
          return { child, done }
        }

        // Reports go out one at a time, in order. With Glance slow or away they are dropped
        // rather than piled up.
        function report(payload) {
          if (state.queued >= 200) return
          state.queued++
          state.queue = state.queue
            .then(() => start(payload, 10).done)
            .catch(() => {})
            .finally(() => { state.queued-- })
        }

        // A request the board may answer: glancectl stays until it is answered, withdrawn or
        // timed out, and prints what to do (nothing when nobody tapped).
        function ask(id, payload, expect) {
          if (state.waiting.has(id)) return
          state.waiting.set(id, null)
          state.queue = state.queue
            .then(() => {
              if (!state.waiting.has(id)) return
              const job = start(payload, 3700)
              state.waiting.set(id, job.child ?? null)
              job.done.then((out) => {
                if (state.waiting.get(id) === (job.child ?? null)) state.waiting.delete(id)
                return act(out, expect)
              }).catch(() => {})
            })
            .catch(() => {})
        }

        // Answered (here or in OpenCode): the waiting glancectl takes it off the board.
        function settle(id) {
          if (!state.waiting.has(id)) return
          const child = state.waiting.get(id)
          state.waiting.delete(id)
          try { child?.kill("SIGTERM") } catch {}
        }

        function within(promise, ms) {
          return Promise.race([promise, new Promise((resolve) => { const t = setTimeout(() => resolve(undefined), ms); t.unref?.() })])
        }

        // OpenCode scopes a plugin's calls to the project it was set up for: a call about a
        // session of another project fails ("not found"). So the session's own project goes
        // first, then every other open one. Resolves with { value }, or undefined when none could.
        async function through(sessionID, call) {
          const home = state.homes.get(sessionID)
          const all = [...state.contexts]
          const order = all.filter((ctx) => ctx.location?.directory === home).concat(all.filter((ctx) => ctx.location?.directory !== home))
          for (const ctx of order) {
            const result = await within(Promise.resolve().then(() => call(ctx)).then((value) => ({ value }), () => undefined), 5000)
            if (result) return result
          }
        }

        // Does what glancectl printed, and only for the request it was asked about. A failure
        // means it was answered in OpenCode meanwhile: nothing left to do.
        async function act(text, expect) {
          let d
          try { d = JSON.parse(text) } catch { return }
          if (!d || typeof d !== "object" || d.sessionID !== expect.sessionID) return
          if (d.op === "permission.reply" && expect.requestID && d.requestID === expect.requestID && ["once", "always", "reject"].includes(d.decision)) {
            await through(d.sessionID, (ctx) => ctx.permission.reply({ sessionID: d.sessionID, requestID: d.requestID, decision: d.decision }))
          } else if (d.op === "form.reply" && expect.formID && d.formID === expect.formID && d.answer && typeof d.answer === "object") {
            await through(d.sessionID, (ctx) => ctx.session.form.reply({ sessionID: d.sessionID, formID: d.formID, answer: d.answer }))
          } else if (d.op === "form.cancel" && expect.formID && d.formID === expect.formID) {
            await through(d.sessionID, (ctx) => ctx.session.form.cancel({ sessionID: d.sessionID, formID: d.formID }))
          }
        }

        async function handle(server, event) {
          if (!event || typeof event.type !== "string" || typeof event.id !== "string") return
          if (state.seen.has(event.id)) return
          remember(state.seen, event.id, 4000)
          const type = event.type
          const data = event.data ?? {}

          if (type === "permission.replied") return settle(data.requestID)
          if (type === "form.replied" || type === "form.cancelled") return settle(data.id)
          const sessionID = data.sessionID ?? data.form?.sessionID
          if (typeof sessionID !== "string" || !sessionID) return

          const home = data.location?.directory ?? event.location?.directory
          if (typeof home === "string" && !state.homes.has(sessionID)) {
            state.homes.set(sessionID, home)
            if (state.homes.size > 2000) state.homes.delete(state.homes.keys().next().value)
          }

          // OpenCode names a tool only when its call starts.
          const call = sessionID + "/" + data.id
          if (type === "session.tool.input.started") {
            if (typeof data.name === "string") {
              state.tools.set(call, data.name)
              if (state.tools.size > 400) state.tools.delete(state.tools.keys().next().value)
            }
            return
          }

          if (!state.known.has(sessionID)) {
            remember(state.known, sessionID, 2000)
            if (type !== "session.created") {
              // A session that was there before the plugin: say what OpenCode knows about it.
              const info = (await through(sessionID, (ctx) => ctx.session.get({ sessionID })))?.value
              if (info && typeof info === "object") report({ hook_event_name: "session.seen", session: info, server })
            }
          }

          const payload = { hook_event_name: type, event, server }
          if (type.startsWith("session.tool.")) {
            payload.tool = state.tools.get(call)
            payload.event = clip(event)
            if (type !== "session.tool.called") state.tools.delete(call)
          } else if (type === "session.text.ended" && typeof data.text === "string" && data.text.length > 1500) {
            payload.event = { ...event, data: { ...data, text: data.text.slice(-1500) } }
          }

          if (type === "permission.asked" && typeof data.id === "string") {
            return ask(data.id, payload, { sessionID, requestID: data.id })
          }
          if (type === "form.created" && typeof data.form?.id === "string") {
            return ask(data.form.id, payload, { sessionID, formID: data.form.id })
          }
          report(payload)
        }

        export default {
          id: "glance",
          setup: async (ctx) => {
            if (process.env.GLANCE_HOOK_DISABLE === "1") return
            const server = { pid: process.pid, version: ctx.app?.version }
            const abort = new AbortController()
            state.contexts.add(ctx)
            ;(async () => {
              try {
                for await (const event of ctx.event.subscribe({ types: TYPES, signal: abort.signal })) {
                  if (abort.signal.aborted) break
                  try { await handle(server, event) } catch {}
                }
              } catch {
                // The stream ended (reload or shutdown).
              }
            })()
            return () => {
              abort.abort()
              state.contexts.delete(ctx)
              if (state.contexts.size > 0) return
              for (const id of [...state.waiting.keys()]) settle(id)
            }
          },
        }

        """#
}
