import Foundation

/// The deck a board shows before the user writes `deck.json`: media and
/// volume, the microphone, a terminal and a browser, jumps to the other
/// pages, and a few live values. Written as the same JSON a user writes;
/// copies are in `docs/deck/` as starting points (a test keeps them equal).
public enum DeckDefaults {
    public static func json(for platform: String) -> String {
        switch platform {
        case "macos": return mac
        case "windows": return windows
        default: return linux
        }
    }

    public static func document(for platform: String) -> DeckDocument {
        // The built-in decks are tested to parse; a failure here is a bug.
        (try? DeckParser.parse(Data(json(for: platform).utf8))) ?? DeckDocument(pages: [])
    }

    static let desk = """
          { "label": "Prev", "icon": "previous", "media": "previous" },
          { "label": "Play", "icon": "play", "iconLit": "pause", "media": "play-pause", "state": "playing" },
          { "label": "Next", "icon": "next", "media": "next" },
          { "label": "Playing", "icon": "music", "tone": "accent2", "page": "playing" },
          { "label": "Vol -", "icon": "volume", "media": "volume-down" },
          { "label": "Vol +", "icon": "volume", "media": "volume-up" },
          { "label": "Mute", "icon": "volume", "iconLit": "mute", "tone": "danger", "media": "mute",
            "state": { "probe": "muted", "show": true } },
          { "label": "Mic", "icon": "mic", "iconLit": "mic-off", "tone": "danger", "media": "mic-mute", "state": "mic-muted" },
          { "label": "Terminal", "icon": "shell", "app": "terminal" },
          { "label": "Browser", "icon": "browser", "app": "browser" },
          { "label": "Agents", "icon": "agent", "tone": "accent2", "page": "cockpit" },
    """

    static let linux = """
    {
      "columns": 4,
      "rows": 3,
      "pages": [
        { "name": "Desk", "keys": [
    \(desk)
          { "label": "Lock", "icon": "lock", "tone": "warn", "run": "loginctl lock-session", "confirm": "hold" }
        ] },
        { "name": "System", "keys": [
          { "label": "Load", "icon": "cpu", "state": { "run": "cut -d' ' -f1 /proc/loadavg", "show": true, "interval": 5 } },
          { "label": "Free /", "icon": "disk", "state": { "run": "df -h --output=avail / | tail -1", "show": true, "interval": 60 } },
          { "label": "Uptime", "icon": "clock", "state": { "run": "awk '{ d=int($1/86400); h=int($1%86400/3600); if (d) printf \\"%dd %dh\\", d, h; else printf \\"%dh %dm\\", h, int($1%3600/60) }' /proc/uptime", "show": true, "interval": 60 } },
          { "label": "IP", "icon": "network", "state": { "run": "ip -4 -o route get 1.1.1.1 | sed -n 's/.* src \\\\([0-9.]*\\\\).*/\\\\1/p'", "show": true, "interval": 30 } },
          { "label": "Clock", "icon": "clock", "page": "clock" },
          { "label": "Focus", "icon": "timer", "tone": "ok", "page": "focus" },
          { "label": "Vitals", "icon": "memory", "page": "vitals" },
          { "label": "Launch", "icon": "launch", "tone": "accent2", "page": "launch" },
          { "label": "Files", "icon": "folder", "open": "~" },
          { "label": "Bright +", "icon": "brightness", "run": "brightnessctl set +10%" },
          { "label": "Bright -", "icon": "brightness", "run": "brightnessctl set 10%-" },
          { "label": "Deck", "icon": "settings", "tone": "dim", "open": "~/.config/glance" }
        ] }
      ]
    }
    """

    static let mac = """
    {
      "columns": 4,
      "rows": 3,
      "pages": [
        { "name": "Desk", "keys": [
    \(desk)
          { "label": "Lock", "icon": "lock", "tone": "warn", "keys": "ctrl+cmd+q", "confirm": "hold" }
        ] },
        { "name": "System", "keys": [
          { "label": "Load", "icon": "cpu", "state": { "run": "sysctl -n vm.loadavg | awk '{print $2}'", "show": true, "interval": 5 } },
          { "label": "Free /", "icon": "disk", "state": { "run": "df -h / | awk 'NR==2 {print $4}'", "show": true, "interval": 60 } },
          { "label": "Uptime", "icon": "clock", "state": { "run": "s=$(( $(date +%s) - $(sysctl -n kern.boottime | sed 's/.*sec = \\\\([0-9]*\\\\).*/\\\\1/') )); d=$((s/86400)); h=$((s%86400/3600)); if [ $d -gt 0 ]; then echo \\"${d}d ${h}h\\"; else echo \\"${h}h $((s%3600/60))m\\"; fi", "show": true, "interval": 60 } },
          { "label": "IP", "icon": "network", "state": { "run": "ipconfig getifaddr en0 || ipconfig getifaddr en1", "show": true, "interval": 30 } },
          { "label": "Clock", "icon": "clock", "page": "clock" },
          { "label": "Focus", "icon": "timer", "tone": "ok", "page": "focus" },
          { "label": "Vitals", "icon": "memory", "page": "vitals" },
          { "label": "Launch", "icon": "launch", "tone": "accent2", "page": "launch" },
          { "label": "Finder", "icon": "folder", "open": "~" },
          { "label": "Sleep", "icon": "monitor", "tone": "dim", "run": "pmset displaysleepnow", "confirm": "hold" },
          { "label": "Shot", "icon": "camera", "keys": "cmd+shift+4" },
          { "label": "Deck", "icon": "settings", "tone": "dim", "open": "~/.config/glance" }
        ] }
      ]
    }
    """

    /// Windows has no load average: `load` shows how busy the processors are.
    static let windows = """
    {
      "columns": 4,
      "rows": 3,
      "pages": [
        { "name": "Desk", "keys": [
    \(desk)
          { "label": "Lock", "icon": "lock", "tone": "warn", "run": "rundll32.exe user32.dll,LockWorkStation", "confirm": "hold" }
        ] },
        { "name": "System", "keys": [
          { "label": "CPU", "icon": "cpu", "state": { "probe": "load", "show": true, "interval": 5 } },
          { "label": "Free C:", "icon": "disk", "state": { "probe": "disk-free", "show": true, "interval": 60 } },
          { "label": "Uptime", "icon": "clock", "state": { "probe": "uptime", "show": true, "interval": 60 } },
          { "label": "IP", "icon": "network", "state": { "probe": "ip", "show": true, "interval": 30 } },
          { "label": "Clock", "icon": "clock", "page": "clock" },
          { "label": "Focus", "icon": "timer", "tone": "ok", "page": "focus" },
          { "label": "Vitals", "icon": "memory", "page": "vitals" },
          { "label": "Launch", "icon": "launch", "tone": "accent2", "page": "launch" },
          { "label": "Files", "icon": "folder", "open": "%USERPROFILE%" },
          { "label": "Bright +", "icon": "brightness", "media": "brightness-up" },
          { "label": "Bright -", "icon": "brightness", "media": "brightness-down" },
          { "label": "Deck", "icon": "settings", "tone": "dim", "open": "%LOCALAPPDATA%\\\\Glance" }
        ] }
      ]
    }
    """
}
