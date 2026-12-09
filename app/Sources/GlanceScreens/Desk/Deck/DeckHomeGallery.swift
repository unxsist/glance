import Foundation
import GlanceCore

/// Sample Home Assistant keys for the gallery: an invented home. Nothing
/// here asks anything of anyone; each key is given the state a real
/// answer would have put it in, through the same code that reads answers.
extension DeskSamples {
    static let homeServer = #""homeAssistant": { "url": "http://homeassistant.local:8123", "token": "${file:~/.config/glance/ha-token}" }"#

    /// What `glancectl home add` writes: one line per key.
    static let homeJSON = """
    { \(homeServer),
      "pages": [ { "name": "Home", "columns": 3, "rows": 2, "keys": [
        { "entity": "light.desk_lamp" },
        { "entity": "light.ceiling" },
        { "entity": "scene.movie" },
        { "entity": "sensor.office_temperature" },
        { "entity": "media_player.living_room" },
        { "entity": "switch.printer_plug" }
      ] } ] }
    """

    static let homeStates: [(state: String, attributes: [String: Any])] = [
        ("on", ["friendly_name": "Desk lamp", "brightness": 180]),
        ("off", ["friendly_name": "Ceiling"]),
        ("2026-12-08T19:02:11+00:00", ["friendly_name": "Movie"]),
        ("21.4", ["friendly_name": "Office", "unit_of_measurement": "°C", "device_class": "temperature"]),
        ("playing", ["friendly_name": "Living room", "media_title": "Teal Ring"]),
        ("unavailable", ["friendly_name": "Printer plug"]),
    ]

    /// Every kind of entity a key knows, on the usual grid.
    static let homeKindsJSON = """
    { \(homeServer),
      "pages": [ { "name": "Home", "keys": [
        { "entity": "cover.office_blinds" },
        { "entity": "cover.garage_door" },
        { "entity": "climate.living_room" },
        { "entity": "lock.front_door" },
        { "entity": "alarm_control_panel.house" },
        { "entity": "binary_sensor.back_door" },
        { "entity": "binary_sensor.hall_motion" },
        { "entity": "binary_sensor.sink_leak" },
        { "entity": "sensor.power" },
        { "entity": "fan.bedroom" },
        { "entity": "media_player.tv" },
        { "entity": "person.sam" }
      ] } ] }
    """

    static let homeKindsStates: [(state: String, attributes: [String: Any])] = [
        ("open", ["friendly_name": "Blinds", "current_position": 40, "device_class": "blind"]),
        ("closed", ["friendly_name": "Garage", "device_class": "garage"]),
        ("heat", ["friendly_name": "Living room", "current_temperature": 20.5, "temperature": 21.0, "hvac_action": "heating"]),
        ("locked", ["friendly_name": "Front door"]),
        ("armed_home", ["friendly_name": "House"]),
        ("on", ["friendly_name": "Back door", "device_class": "door"]),
        ("off", ["friendly_name": "Hall", "device_class": "motion"]),
        ("on", ["friendly_name": "Sink", "device_class": "moisture"]),
        ("1240.6", ["friendly_name": "Power", "unit_of_measurement": "W", "device_class": "power"]),
        ("on", ["friendly_name": "Bedroom fan", "percentage": 50]),
        ("paused", ["friendly_name": "TV", "device_class": "tv"]),
        ("home", ["friendly_name": "Sam"]),
    ]

    /// A deck of entity keys with each key in the state an answer gives it.
    /// `unapproved` slots still wait for their first press on the board.
    static func homeDeck(
        _ json: String, _ states: [(state: String, attributes: [String: Any])], unapproved: Set<Int> = [],
        setup: (DeckScreen, [DeckKey], (Int) -> String) -> Void = { _, _, _ in }
    ) -> Screen {
        let doc = (try? DeckParser.parse(Data(json.utf8))) ?? DeckDocument(pages: [])
        let keys = doc.pages.first?.keys.compactMap { $0 } ?? []
        let approved = Set(keys.enumerated().filter { !unapproved.contains($0.offset) }.map(\.element.fingerprint))
        let screen = DeckScreen(services: services(approvals: approved), fixed: doc, now: { simStart })
        screen.stage()
        func id(_ slot: Int) -> String { DeckScreen.keyID(page: 0, slot: slot, keys[slot]) }
        for (slot, key) in keys.enumerated() where slot < states.count && !unapproved.contains(slot) {
            guard let entity = key.entity else { continue }
            screen.runtime.preset(id(slot), DeckKeyStatus(reading: HomeAssistant.reading(entity, state: states[slot].state, attributes: states[slot].attributes)))
        }
        setup(screen, keys, id)
        return screen
    }

    static var homeEntries: [Gallery.Entry] {
        [
            Gallery.Entry("deck-home", "Deck, Home Assistant keys: two lights, a scene, a sensor, a player and a switch out of reach") {
                homeDeck(homeJSON, homeStates)
            },
            Gallery.Entry("deck-home-kinds", "Deck, Home Assistant keys of every other kind: covers, climate, lock, alarm, sensors, fan, TV, person") {
                homeDeck(homeKindsJSON, homeKindsStates)
            },
            Gallery.Entry("deck-home-trouble", "Deck, Home Assistant keys in trouble: wrong token, no reply, an entity that is gone, a key not yet allowed") {
                homeDeck(homeJSON, homeStates, unapproved: [1]) { screen, keys, id in
                    func answer(_ slot: Int, status: Int?, error: String? = nil) {
                        guard let entity = keys[slot].entity else { return }
                        let previous = screen.runtime.status(id(slot)).reading
                        screen.runtime.preset(id(slot), DeckKeyStatus(reading: HomeAssistant.reading(entity, status: status, body: "", error: error, previous: previous)))
                    }
                    // The lamp and the sensor keep what they showed; the instance stopped answering.
                    answer(0, status: nil, error: "timed out")
                    answer(3, status: nil, error: "timed out")
                    answer(2, status: 401)
                    answer(4, status: 404)
                }
            },
            Gallery.Entry("deck-home-approve", "Deck, first press of a Home Assistant key: where the token goes and what the key does") {
                homeDeck(homeJSON, homeStates, unapproved: [0]) { screen, keys, _ in
                    screen.stage(sheet: .approve(keys[0], id: "", action: keys[0].action, side: 0))
                }
            },
            Gallery.Entry("deck-home-hold", "Deck, a lock key was only tapped: it acts on a hold") {
                homeDeck(homeKindsJSON, homeKindsStates) { screen, _, _ in
                    screen.stage(banner: ("Long-press Front door to run it", .accent, "more"))
                }
            },
        ]
    }
}
