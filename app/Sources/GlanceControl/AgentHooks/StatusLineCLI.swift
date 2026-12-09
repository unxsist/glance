import Foundation

#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(Darwin)
import Darwin
#endif

extension AgentCLI {
    static let statusLineUsage = """
        Plan limits from Claude Code's status line (the limits page):

          statusline install [--dry-run] [--yes] [--settings FILE] [--command PATH]
                                     make glancectl Claude Code's status line (shows the change first);
                                     a status line you already have keeps running, chained behind it
          statusline remove [--dry-run] [--yes] [--settings FILE]
                                     take it out again and put your own status line back
          statusline status [--settings FILE]
          statusline [--chain COMMAND | --chain-base64 BASE64]
                                     the status line itself: Claude Code runs it with JSON on stdin;
                                     prints COMMAND's output unchanged, or one short line of its own
        """

    /// `glancectl statusline ...`.
    static func statusline(_ args: inout [String], connect: @escaping () throws -> ControlClient) -> Int32 {
        switch args.first {
        case "install", "remove", "uninstall":
            let sub = args.removeFirst() == "install" ? "install" : "remove"
            let dry = take(&args, flag: "--dry-run")
            let yes = take(&args, flag: "--yes") || take(&args, flag: "-y")
            let settings = take(&args, option: "--settings")
            let command = take(&args, option: "--command")
            if let extra = args.first { return fail("unknown argument \(extra)") }
            let exe = command ?? currentExecutable()
            if sub == "install", !isAbsolutePath(exe) { return fail("cannot tell where glancectl is; pass --command /absolute/path/to/glancectl") }
            let installer = StatusLineInstaller(executable: exe, target: settings)
            let change: HookInstaller.Change
            do {
                change = try installer.plan(remove: sub == "remove")
            } catch {
                return fail("\(error)")
            }
            guard change.changed else {
                print(sub == "install" ? "Claude Code: Glance's status line is already installed, nothing to change." : "Claude Code: no Glance status line found, nothing to change.")
                return 0
            }
            print(sub == "install" ? "Installing Glance's status line for Claude Code changes:" : "Removing Glance's status line for Claude Code changes:")
            print("\n--- \(change.path)\(change.before == nil ? " (new file)" : "")")
            print(HookInstaller.diff(change.before, change.after))
            print("")
            if dry {
                print("Dry run: nothing written.")
                return 0
            }
            if !yes {
                guard AgentCLI.stdinIsTerminal else { return fail("not a terminal: pass --yes to apply, or --dry-run to only look", code: 2) }
                FileHandle.standardOutput.write(Data("Apply? [y/N] ".utf8))
                let answer = readLine()?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
                guard answer == "y" || answer == "yes" else {
                    print("Nothing written.")
                    return 1
                }
            }
            do {
                try HookInstaller.apply([change])
            } catch {
                return fail("\(error)")
            }
            print(change.before == nil ? "Done." : "Done. A copy of the file as it was is next to it as .glance-backup.")
            if sub == "install" {
                print("Claude Code reloads its settings by itself. The limits arrive with a session's first answer, and only on a Pro, Max or Ultra plan.")
            }
            return 0
        case "status":
            args.removeFirst()
            let settings = take(&args, option: "--settings")
            let installer = StatusLineInstaller(executable: currentExecutable(), target: settings)
            do {
                switch try installer.state() {
                case .none: print("Claude Code: no status line (\(installer.target))")
                case .ours: print("Claude Code: Glance's status line is installed (\(installer.target))")
                case .chained(let own): print("Claude Code: Glance's status line is installed, with yours chained: \(own) (\(installer.target))")
                case .other(let own): print("Claude Code: a status line that is not Glance's: \(own) (\(installer.target))")
                }
                return 0
            } catch {
                return fail("\(error)")
            }
        case "help", "--help", "-h":
            print(statusLineUsage)
            return 0
        default:
            // `--chain-base64` is how the installer writes it on Windows.
            let chain = take(&args, option: "--chain")
                ?? take(&args, option: "--chain-base64").flatMap { Data(base64Encoded: $0) }.flatMap { String(data: $0, encoding: .utf8) }
            if let extra = args.first { return fail("unknown argument \(extra)\n\n" + statusLineUsage) }
            return StatusLine.main(chain: chain, connect: connect)
        }
    }
}
