import Foundation
#if os(Windows)
import GlanceCore
#endif
import GlanceCockpit
import GlanceScreens

// glancectl home: Home Assistant keys for the deck (docs/deck.md). It
// talks to the Home Assistant instance you name and to deck.json; the
// engine picks the file up by itself.

let homeUsage = """
  home [status]                        the instance in deck.json, whether its token is accepted, the keys there are
  home connect URL                     ask for a long-lived access token (typed without echo; or --token-file FILE,
                                       --token-stdin), check it against URL and remember both
  home entities [FILTER]               the instance's entities and their state; FILTER is part of an id or a name
  home add ENTITY...                   add a key for each to the deck page Home (--page NAME); --no-check skips
                                       asking the instance whether they exist
"""

private var homeFolder: URL { CockpitConfig.standard().directory }
private var homeDeck: URL { homeFolder.appendingPathComponent("deck.json") }
private var homePlatform: String { currentDeskPlatform().name }

private func homeConnection() -> (url: String, token: String, reference: String) {
    do {
        guard let c = try HomeSetup.connection(deck: homeDeck) else {
            fail("no Home Assistant in \(homeDeck.path) yet. Start with: glancectl home connect http://homeassistant.local:8123")
        }
        guard !c.token.isEmpty else { fail("the token file named in deck.json (\(c.reference)) is missing or empty. Run glancectl home connect \(c.url) again.") }
        return c
    } catch {
        fail("\(error)")
    }
}

func homeCommand() {
    let sub = optionalPositional() ?? "status"
    switch sub {
    case "status":
        finishArgs()
        let c = homeConnection()
        say("Home Assistant   \(c.url)")
        say("Token            kept in \(c.reference)")
        do {
            try HomeSetup.check(url: c.url, token: c.token)
            say("                 accepted")
        } catch {
            say("                 \(error)")
        }
        let keys = HomeSetup.keys(deck: homeDeck)
        say(keys.isEmpty ? "No entity keys in the deck yet: glancectl home add ENTITY..." : "Keys in the deck: \(keys.joined(separator: ", "))")

    case "connect":
        let file = option("--token-file")
        let fromStdin = flag("--token-stdin")
        let given = positional("the address of Home Assistant, like http://homeassistant.local:8123")
        finishArgs()
        guard let url = HomeServer.normalized(given) else { fail("\(given) is not an address like http://homeassistant.local:8123") }
        // The token never comes from the command line: other programs can read that.
        var token: String
        if let file {
            guard let text = try? String(contentsOfFile: (file as NSString).expandingTildeInPath, encoding: .utf8) else { fail("cannot read \(file)") }
            token = text
        } else if fromStdin {
            token = readLine(strippingNewline: true) ?? ""
        } else if isatty(0) != 0 {
            say("In Home Assistant: your profile (bottom left), Security, Long-lived access tokens, Create token.")
            guard let typed = getpass("Paste the token (it is not shown): ") else { fail("no token") }
            token = String(cString: typed)
        } else {
            fail("no token: type it when asked, or use --token-file FILE or --token-stdin (it is never given as an argument)")
        }
        token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { fail("the token is empty") }
        do {
            try HomeSetup.check(url: url, token: token)
            let reference = try HomeSetup.storeToken(token, at: homeFolder.appendingPathComponent(HomeServer.tokenFileName))
            let created = try HomeSetup.connect(deck: homeDeck, url: url, tokenReference: reference, platform: homePlatform)
            say("Home Assistant at \(url) accepted the token.")
            say("The token is in \(homeFolder.appendingPathComponent(HomeServer.tokenFileName).path), readable by you only; deck.json names the file, not the token.")
            if created {
                say("\(homeDeck.path) did not exist: it now holds the built-in deck, for you to change. Its keys that run")
                say("commands ask once on the board before their first use, as every key from the file does.")
            }
            say("Next: glancectl home entities light     then: glancectl home add light.desk_lamp ...")
        } catch {
            fail("\(error)")
        }

    case "entities":
        let filter = optionalPositional()
        finishArgs()
        let c = homeConnection()
        do {
            let all = try HomeSetup.entities(url: c.url, token: c.token)
            let list = HomeSetup.matching(all, filter)
            guard !list.isEmpty else { fail("no entity matches \(filter ?? "") (\(all.count) in all)") }
            let have = Set(HomeSetup.keys(deck: homeDeck))
            let width = min(44, list.map(\.id.count).max() ?? 0)
            for e in list {
                let state = (e.state + (e.unit.map { " " + $0 } ?? "")).prefix(18)
                let id = e.id.padding(toLength: max(width, e.id.count), withPad: " ", startingAt: 0)
                say("\(have.contains(e.id) ? "*" : " ") \(id)  \(String(state).padding(toLength: 18, withPad: " ", startingAt: 0))  \(e.name ?? "")")
            }
            say("\(list.count) of \(all.count) entities" + (have.isEmpty ? "" : "; * has a key in the deck"))
        } catch {
            fail("\(error)")
        }

    case "add":
        let page = option("--page") ?? "Home"
        let unchecked = flag("--no-check")
        var ids: [String] = []
        while let id = optionalPositional() { ids.append(id.lowercased()) }
        finishArgs()
        guard !ids.isEmpty else { fail("add what? glancectl home add light.desk_lamp scene.movie ...") }
        var missing: [String] = []
        if !unchecked {
            let c = homeConnection()
            do {
                for id in ids where try HomeSetup.entity(id, url: c.url, token: c.token) == nil { missing.append(id) }
            } catch {
                fail("\(error)\nNothing was added. With --no-check the keys are added without asking the instance.")
            }
        }
        do {
            let wanted = ids.filter { !missing.contains($0) }
            let added = wanted.isEmpty ? [] : try HomeSetup.add(wanted, deck: homeDeck, page: page, platform: homePlatform)
            for id in added { say("added    \(id)   (\(HomeSetup.tapWords(id)))") }
            for id in wanted where !added.contains(id) { say("already  \(id)") }
            for id in missing { say("unknown  \(id): Home Assistant has no entity of that id") }
            if !added.isEmpty {
                say("The keys are on the deck page \(page): swipe up on the deck to reach it. Each new key asks once on the")
                say("board before its first use, showing the address and what it does.")
            }
            if !missing.isEmpty { exit(1) }
        } catch {
            fail("\(error)")
        }

    default:
        fail("unknown: home \(sub)\n\(homeUsage)")
    }
}
