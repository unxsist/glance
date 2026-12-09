import Foundation
#if os(Windows)
import GlanceCore
#endif
import GlanceControl

#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

// glancectl wifi: set boards up for Wi-Fi and see how they are doing
// (docs/wireless.md). Talks to the engine's /v1/wireless API.

let wifiUsage = """
  wifi [status]                        Wi-Fi state of every board, and of this host's listener
  wifi setup --ssid NAME [--hint ADDR]... [--open | --password-stdin]
                                       pair the board (on USB) with this host and give it the network;
                                       asks for the password (or $GLANCE_WIFI_PASSWORD) unless --open
  wifi forget                          the board forgets its network and pairing key; Wi-Fi off
  wifi unpair                          this host forgets the board's key (a lost board cannot connect)
"""

func wifiCommand() {
    let sub = optionalPositional() ?? "status"
    switch sub {
    case "status":
        finishArgs()
        printWifiStatus(call("GET", "/v1/wireless"))
    case "setup":
        guard let ssid = option("--ssid") else { fail("wifi setup needs --ssid NAME") }
        var hints: [String] = []
        while let h = option("--hint") { hints.append(h) }
        let open = flag("--open")
        let fromStdin = flag("--password-stdin")
        finishArgs()
        let password: String
        if open {
            password = ""
        } else if fromStdin {
            password = readLine(strippingNewline: true) ?? ""
        } else if let env = ProcessInfo.processInfo.environment["GLANCE_WIFI_PASSWORD"] {
            password = env
        } else if isatty(0) != 0, let p = getpass("Password for \(ssid): ") {
            password = String(cString: p)
        } else {
            fail("no password: use --password-stdin, $GLANCE_WIFI_PASSWORD, or --open for an open network")
        }
        let r = call("POST", "/v1/wireless/setup", withBoard([
            ("ssid", .string(ssid)), ("password", .string(password)),
            ("hints", hints.isEmpty ? nil : .array(hints.map { .string($0) })),
        ]), timeout: 15)
        print("paired; the board is joining \(r["ssid"]?.string ?? ssid)")
        print("unplug it from USB and power it anywhere on that network; `glancectl wifi` shows where it stands")
    case "forget":
        finishArgs()
        let r = call("POST", "/v1/wireless/forget", withBoard([]), timeout: 15)
        print("the board forgot its network (\(r["state"]?.string ?? "OFF"))")
    case "unpair":
        finishArgs()
        _ = call("POST", "/v1/wireless/unpair", withBoard([]))
        print("this host no longer accepts that board over Wi-Fi")
    default:
        fail("unknown wifi command \(sub)\n\n\(wifiUsage)")
    }
}

private func printWifiStatus(_ r: JSONValue) {
    let host = r["host"]
    if host?["running"]?.bool == true {
        print("host: listening on \(host?["bind"]?.string ?? "?"):\(host?["port"]?.int ?? 0), \(host?["pairedBoards"]?.array?.count ?? 0) paired board(s)")
    } else if let e = host?["error"]?.string {
        print("host: not listening: \(e)")
    } else {
        print("host: not listening (no board paired yet)")
    }
    for b in r["boards"]?.array ?? [] {
        let name = b["name"]?.string ?? "?"
        let id = b["id"]?.string ?? "?"
        var parts = ["link \(b["link"]?.string ?? "?")"]
        if b["firmwareSupportsWireless"]?.bool != true {
            parts.append(b["link"]?.string == "virtual" ? "no Wi-Fi" : "firmware has no Wi-Fi")
        } else if let st = b["status"] {
            parts.append(st["state"]?.string ?? "?")
            if let ssid = st["ssid"]?.string, !ssid.isEmpty { parts.append("network \(ssid)") }
            if let a = st["address"]?.string { parts.append("address \(a)") }
            if let rssi = st["rssi"]?.int { parts.append("\(rssi) dBm") }
            if let e = st["lastError"]?.string { parts.append("last error: \(e)") }
        }
        parts.append(b["pairedHere"]?.bool == true ? "paired here" : "not paired here")
        if b["keyMatches"]?.bool == false { parts.append("holds another host's key") }
        print("\(name) [\(id)]: " + parts.joined(separator: ", "))
    }
}
