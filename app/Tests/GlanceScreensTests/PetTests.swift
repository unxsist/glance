import Foundation
import GlanceCore
import XCTest

@testable import GlanceCockpit
@testable import GlanceScreens

// Every test here runs on made-up sessions and settings kept in memory:
// nothing reads the real configuration or any agent's state.

private let start = PetSamples.start
private let utc = PetSamples.utc

private func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

private func state(_ sessions: [CockpitSession]) -> CockpitState {
    var state = CockpitState(now: start)
    for s in sessions { state.sessions[s.ref] = s }
    return state
}

private func mood(_ sessions: [CockpitSession], after seconds: TimeInterval = 0, night: Bool = false, memory: PetMemory = PetMemory()) -> PetMood {
    PetMood.evaluate(state(sessions), now: at(seconds), night: night, memory: memory, timeZone: utc)
}

private func running(_ make: ((inout CockpitSession) -> Void) -> CockpitSession, tool: String? = "edit", _ summary: String = "Sources/App/Main.swift") -> CockpitSession {
    make { PetSamples.run(&$0, since: at(-60), tool: tool, summary) }
}

private func webhooks(_ fill: (inout CockpitSession) -> Void) -> CockpitSession { PetSamples.webhooks(fill) }
private func images(_ fill: (inout CockpitSession) -> Void) -> CockpitSession { PetSamples.images(fill) }
private func wishlist(_ fill: (inout CockpitSession) -> Void) -> CockpitSession { PetSamples.wishlist(fill) }

private func done(_ make: ((inout CockpitSession) -> Void) -> CockpitSession, ago: TimeInterval) -> CockpitSession {
    make {
        PetSamples.run(&$0, since: at(-ago - 120))
        PetSamples.end(&$0, .succeeded, at: at(-ago))
    }
}

private func asking(_ command: String = "swift test", ago: TimeInterval, id: String = "perm-1") -> CockpitSession {
    webhooks {
        PetSamples.run(&$0, since: at(-300), tool: "shell", command)
        PetSamples.ask(&$0, id: id, command: command, at: at(-ago))
    }
}

// MARK: The mood table

final class PetMoodTests: XCTestCase {
    func testSleepsWithNoAgentsAfterTenQuietMinutesAndAtNight() {
        XCTAssertEqual(mood([]).state, .sleep)
        XCTAssertEqual(mood([]).line, "asleep. no agents yet.")

        let quiet = [done(webhooks, ago: 0)]
        XCTAssertEqual(mood(quiet, after: 599).state, .idle)
        let asleep = mood(quiet, after: 600)
        XCTAssertEqual(asleep.state, .sleep)
        XCTAssertEqual(asleep.line, "asleep. quiet since 12:28")

        let night = mood(quiet, after: 60, night: true)
        XCTAssertEqual(night.state, .sleep)
        XCTAssertEqual(night.line, "asleep for the night. quiet since 12:28")
    }

    func testAnAgentKeepsItUpAtNight() {
        XCTAssertEqual(mood([running(webhooks)], night: true).state, .busy)
        XCTAssertEqual(mood([asking(ago: 5)], night: true).state, .attention)
    }

    func testIdleWhenSessionsExistAndNoneRuns() {
        let m = mood([done(webhooks, ago: 180), done(images, ago: 400)], after: 20)
        XCTAssertEqual(m.state, .idle)
        XCTAssertEqual(m.line, "quiet since 12:25. last: Webhook retries on the job queue")
        XCTAssertNil(m.target)
    }

    func testBusyGrowsWithTheNumberOfRunningSessions() {
        let one = mood([running(webhooks)])
        XCTAssertEqual(one.state, .busy)
        XCTAssertEqual(one.intensity, 0)
        XCTAssertEqual(one.counters.running, 1)
        XCTAssertEqual(mood([running(webhooks), running(images)]).intensity, 1)
        let three = mood([running(webhooks), running(images), running(wishlist)])
        XCTAssertEqual(three.intensity, 2)
        XCTAssertEqual(three.counters.running, 3)
        // A done session beside them changes nothing.
        XCTAssertEqual(mood([running(webhooks), done(images, ago: 100)]).intensity, 0)
    }

    func testTheLineSaysWhatTheAgentDoes() {
        XCTAssertEqual(mood([running(webhooks, tool: "edit", "app/Sources/GlanceRuntime/Engine.swift")]).line, "claude is editing Engine.swift")
        XCTAssertEqual(mood([running(images, tool: "shell", "npm test")]).line, "codex is running npm test")
        XCTAssertEqual(mood([running(wishlist, tool: "read", "README.md")]).line, "opencode is reading README.md")
        XCTAssertEqual(mood([running(webhooks, tool: "grep", "TODO in Sources")]).line, "claude is searching TODO in Sources")
        XCTAssertEqual(mood([running(webhooks, tool: "task", "explore")]).line, "claude is starting a subagent")
        XCTAssertEqual(mood([running(webhooks, tool: "deploy_preview", "")]).line, "claude is using deploy_preview")
        XCTAssertEqual(mood([webhooks { PetSamples.run(&$0, since: at(-5), phase: .thinking) }]).line, "claude is thinking")
        XCTAssertEqual(mood([webhooks { PetSamples.run(&$0, since: at(-5), phase: .compacting) }]).line, "claude is compacting its context")
    }

    func testAttentionEscalatesAtThirtySecondsAndTwoMinutes() {
        let session = asking(ago: 0)
        XCTAssertEqual(mood([session], after: 0).intensity, 0)
        XCTAssertEqual(mood([session], after: 29).intensity, 0)
        XCTAssertEqual(mood([session], after: 30).intensity, 1)
        XCTAssertEqual(mood([session], after: 119).intensity, 1)
        XCTAssertEqual(mood([session], after: 120).intensity, 2)
        let m = mood([session], after: 500)
        XCTAssertEqual(m.state, .attention)
        XCTAssertEqual(m.line, "waiting on you: claude wants to run command: swift test")
        XCTAssertEqual(m.counters.needsYou, 1)
        guard case .request(.permission(let p)) = m.target else { return XCTFail("a tap should open the request") }
        XCTAssertEqual(p.id, "perm-1")
    }

    func testTheLongestWaitingRequestWinsTheLineAndTheTap() {
        let late = asking("git push", ago: 10, id: "late")
        let early = images {
            PetSamples.run(&$0, since: at(-400), tool: "shell", "rm -rf build")
            PetSamples.ask(&$0, id: "early", command: "rm -rf build", at: at(-90))
        }
        let m = mood([late, early])
        XCTAssertEqual(m.line, "waiting on you: codex wants to run command: rm -rf build")
        XCTAssertEqual(m.intensity, 1, "the wait is counted from the oldest request")
        XCTAssertEqual(m.counters.needsYou, 2)
        guard case .request(let item) = m.target else { return XCTFail("no target") }
        XCTAssertEqual(item.id, "early")
    }

    func testAQuestionAndAWaitInTheTerminalAlsoWantAttention() {
        let question = webhooks {
            PetSamples.run(&$0, since: at(-60))
            $0.questions = [PendingQuestion(id: "q1", session: $0.ref, title: "Questions",
                                            fields: [FormField(key: "q0", type: "select", title: "Runner", description: "Which test runner should I use?")], askedAt: at(-4))]
        }
        XCTAssertEqual(mood([question]).line, "waiting on you: claude asks: Which test runner should I use?")

        let terminal = images {
            $0.waitingFor = "approve in terminal"
            $0.updatedAt = at(-45)
        }
        let m = mood([terminal])
        XCTAssertEqual(m.state, .attention)
        XCTAssertEqual(m.intensity, 1)
        XCTAssertEqual(m.line, "waiting on you: codex in its terminal: approve in terminal")
        XCTAssertEqual(m.target, .session(PetSamples.codex), "the board cannot answer it, so the tap shows the session")
        // A request the board can answer comes before a wait in a terminal.
        XCTAssertEqual(mood([terminal, question]).line, "waiting on you: claude asks: Which test runner should I use?")
    }

    func testCelebratesAFinishedRunForEightSeconds() {
        let session = webhooks {
            PetSamples.run(&$0, since: at(-720))
            PetSamples.end(&$0, .succeeded, at: start)
        }
        let m = mood([session], after: 2)
        XCTAssertEqual(m.state, .celebrate)
        XCTAssertEqual(m.line, "claude finished in 12m: Webhook retries on the job queue")
        XCTAssertEqual(mood([session], after: 7.9).state, .celebrate)
        XCTAssertEqual(mood([session], after: 8).state, .idle)
        // An interrupted run is no reason.
        XCTAssertEqual(mood([webhooks { PetSamples.end(&$0, .interrupted, at: start) }], after: 2).state, .idle)
    }

    func testReelsFromAFailedRunForEightSecondsAndWhileASessionRetries() {
        let failed = images {
            PetSamples.run(&$0, since: at(-60))
            PetSamples.end(&$0, .failed, at: start, error: "docker build exited with code 1\nsee the log")
        }
        let m = mood([failed], after: 1)
        XCTAssertEqual(m.state, .dizzy)
        XCTAssertEqual(m.intensity, 1)
        XCTAssertEqual(m.line, "codex failed: docker build exited with code 1")
        XCTAssertEqual(mood([failed], after: 8).state, .idle)

        let retrying = webhooks {
            PetSamples.run(&$0, since: at(-60))
            $0.retry = RetryInfo(attempt: 2, message: "the provider is overloaded", at: nil)
        }
        let r = mood([retrying], after: 300)
        XCTAssertEqual(r.state, .dizzy, "for as long as it retries")
        XCTAssertEqual(r.intensity, 0)
        XCTAssertEqual(r.line, "claude retries (#2): the provider is overloaded")
    }

    func testThanksForAQuickAnswerAnAnswerOnItsPageAndATap() {
        let work = [running(webhooks)]
        let quick = PetMemory(lastAnswer: PetAnswer(at: start, took: 4))
        XCTAssertEqual(mood(work, after: 1, memory: quick).state, .heart)
        XCTAssertEqual(mood(work, after: 1, memory: quick).line, "answered in 4s. thanks.")
        XCTAssertEqual(mood(work, after: 3, memory: quick).state, .busy, "three seconds of thanks")

        let slowElsewhere = PetMemory(lastAnswer: PetAnswer(at: start, took: 11))
        XCTAssertEqual(mood(work, after: 1, memory: slowElsewhere).state, .busy)
        let slowHere = PetMemory(lastAnswer: PetAnswer(at: start, took: 95, here: true))
        XCTAssertEqual(mood(work, after: 1, memory: slowHere).state, .heart)

        let tapped = PetMemory(doneToday: 2, lastPet: start)
        let m = mood(work, after: 1, memory: tapped)
        XCTAssertEqual(m.state, .heart)
        XCTAssertEqual(m.line, "1 running. 2 done today.")
        XCTAssertEqual(mood([], after: 1, memory: tapped).line, "all quiet. 2 done today.")
        XCTAssertEqual(mood(work, after: 3.5, memory: tapped).state, .busy)
    }

    func testPriorityWhenSeveralApply() {
        let ask = asking(ago: 5)
        let failed = images {
            PetSamples.run(&$0, since: at(-60))
            PetSamples.end(&$0, .failed, at: at(-1), error: "boom")
        }
        let finished = wishlist {
            PetSamples.run(&$0, since: at(-60))
            PetSamples.end(&$0, .succeeded, at: at(-1))
        }
        let work = SessionRef(host: "claude", id: "another")
        let busy = PetSamples.session(work, "Another", in: "/tmp/x", created: at(-50)) { PetSamples.run(&$0, since: at(-50)) }
        let thanks = PetMemory(lastAnswer: PetAnswer(at: at(-1), took: 2), lastPet: at(-1))

        XCTAssertEqual(mood([ask, failed, finished, busy], memory: thanks).state, .attention)
        XCTAssertEqual(mood([failed, finished, busy], memory: thanks).state, .heart)
        XCTAssertEqual(mood([failed, finished, busy]).state, .dizzy)
        XCTAssertEqual(mood([finished, busy]).state, .celebrate)
        XCTAssertEqual(mood([busy, done(images, ago: 60)]).state, .busy)
        XCTAssertEqual(mood([done(images, ago: 60)]).state, .idle)
    }

    func testLongTextIsCutCleanly() {
        let long = "Rework the onboarding flow so that the first run explains hooks, the cockpit and the launcher, and add screenshots for every step"
        var session = done(webhooks, ago: 60)
        session.title = long
        let m = mood([session])
        XCTAssertLessThanOrEqual(m.line.count, PetMood.lineLimit)
        XCTAssertTrue(m.line.hasSuffix("…"))
        XCTAssertFalse(m.line.dropLast().hasSuffix(" "))
        XCTAssertFalse(m.line.dropLast().hasSuffix(","))
        XCTAssertTrue(long.contains(m.line.dropLast().split(separator: " ").last!), "it ends on a whole word")

        XCTAssertEqual(PetMood.cut("short", to: 20), "short")
        XCTAssertEqual(PetMood.cut("one two three four", to: 12), "one two…")
        XCTAssertEqual(PetMood.cut("alpha, beta gamma", to: 8), "alpha…")
        // One long word (a path) is cut where it must be.
        XCTAssertEqual(PetMood.cut("/a/very/long/path/without/spaces", to: 10), "/a/very/l…")
    }

    func testTextFromAgentsIsMadeSafeForOneLine() {
        XCTAssertEqual(PetMood.oneLine("first\nsecond"), "first")
        XCTAssertEqual(PetMood.oneLine("  a \t b\u{200B}c\u{202E}d  "), "a b c d")
        XCTAssertEqual(PetMood.fileName("app/Sources/Engine.swift"), "Engine.swift")
        XCTAssertEqual(PetMood.fileName("C:\\code\\orbit\\main.rs"), "main.rs")
        XCTAssertEqual(PetMood.fileName("a.swift, b.swift"), "a.swift, b.swift")
        let ask = asking("git push\u{1B}[2K origin\nrm -rf /", ago: 1)
        XCTAssertEqual(mood([ask]).line, "waiting on you: claude wants to run command: git push [2K origin")
    }
}

// MARK: Identity

final class PetIdentityTests: XCTestCase {
    func testTheSameHostAlwaysHasTheSamePet() {
        let a = PetIdentity.derive(host: "studio")
        XCTAssertEqual(a, PetIdentity.derive(host: "studio"))
        XCTAssertEqual(a, PetIdentity.derive(host: "Studio.local"), "case and the domain do not matter")
        XCTAssertTrue(PetIdentity.names.contains(a.name))
        XCTAssertEqual(a.unit.count, 4)
        XCTAssertNotNil(UInt16(a.unit, radix: 16))
        XCTAssertFalse(a.name.lowercased().contains("studio"), "nothing of the host name is shown")
        XCTAssertFalse(PetIdentity.derive(host: "").name.isEmpty)
    }

    func testDifferentHostsSpreadOverTheNames() {
        let names = Set((0..<200).map { PetIdentity.derive(host: "host-\($0)").name })
        XCTAssertGreaterThan(names.count, PetIdentity.names.count / 2)
        XCTAssertEqual(Set(PetIdentity.names).count, PetIdentity.names.count)
    }

    func testLevelThresholds() {
        XCTAssertEqual(PetIdentity.level(tokens: 0), 1)
        XCTAssertEqual(PetIdentity.level(tokens: 99_999), 1)
        XCTAssertEqual(PetIdentity.level(tokens: 100_000), 2)
        XCTAssertEqual(PetIdentity.level(tokens: 299_999), 2)
        XCTAssertEqual(PetIdentity.level(tokens: 300_000), 3)
        XCTAssertEqual(PetIdentity.level(tokens: 600_000), 4)
        XCTAssertEqual(PetIdentity.level(tokens: 1_000_000), 5)
        XCTAssertEqual(PetIdentity.level(tokens: -5), 1)
        XCTAssertEqual(PetIdentity.threshold(level: 1), 0)
        XCTAssertEqual(PetIdentity.progress(tokens: 0), 0)
        XCTAssertEqual(PetIdentity.progress(tokens: 200_000), 0.5, accuracy: 0.001)
        XCTAssertLessThan(PetIdentity.progress(tokens: 299_999), 1)
    }
}

// MARK: Memory

final class PetTrackerTests: XCTestCase {
    func testCountsEachFinishedRunOnceAndStartsAgainAtMidnight() {
        let settings = MemoryPageSettings()
        let tracker = PetTracker(settings: settings, timeZone: utc)
        // What was already done when the pet first looked is not counted.
        tracker.observe(state([done(webhooks, ago: 500)]), now: start)
        XCTAssertEqual(tracker.memory(at: start).doneToday, 0)

        var session = running(images)
        tracker.observe(state([session]), now: at(1))
        PetSamples.end(&session, .succeeded, at: at(10))
        tracker.observe(state([session]), now: at(10))
        tracker.observe(state([session]), now: at(11))
        XCTAssertEqual(tracker.memory(at: at(11)).doneToday, 1)
        XCTAssertEqual(settings.integer("pet.done"), 1)

        // A failed run and a subagent's end do not count.
        PetSamples.run(&session, since: at(20))
        PetSamples.end(&session, .failed, at: at(30))
        var child = PetSamples.session(SessionRef(host: "codex", id: "child"), "Sub", in: "/srv/infra", created: at(20)) { $0.parentID = PetSamples.codex.id }
        PetSamples.end(&child, .succeeded, at: at(31))
        tracker.observe(state([session, child]), now: at(31))
        XCTAssertEqual(tracker.memory(at: at(31)).doneToday, 1)

        // 12:28 UTC plus twelve hours is tomorrow.
        XCTAssertEqual(tracker.memory(at: at(12 * 3600)).doneToday, 0)
        XCTAssertEqual(settings.integer("pet.done"), 0)
    }

    func testTheCountSurvivesARestartOnTheSameDay() {
        let settings = MemoryPageSettings(["pet.done": 4, "pet.day": PetTracker.day(of: start, in: utc), "pet.fed": 250_000, "pet.answered": 9])
        let tracker = PetTracker(settings: settings, timeZone: utc)
        XCTAssertEqual(tracker.memory(at: start).doneToday, 4)
        XCTAssertEqual(tracker.fed, 250_000)
        XCTAssertEqual(tracker.answered, 9)
        let yesterday = MemoryPageSettings(["pet.done": 4, "pet.day": PetTracker.day(of: at(-86_400), in: utc)])
        XCTAssertEqual(PetTracker(settings: yesterday, timeZone: utc).memory(at: start).doneToday, 0)
    }

    func testFeedsOnNewOutputTokensOnly() {
        let settings = MemoryPageSettings()
        let tracker = PetTracker(settings: settings, timeZone: utc)
        var session = running(webhooks)
        session.tokens.output = 5_000
        tracker.observe(state([session]), now: start)
        XCTAssertEqual(tracker.fed, 0, "tokens from before the pet looked are not counted again after a restart")
        session.tokens.output = 5_800
        session.tokens.reasoning = 200
        session.tokens.input = 90_000
        tracker.observe(state([session]), now: at(1))
        XCTAssertEqual(tracker.fed, 1_000)
        // A session that appears later counts from its first token.
        var fresh = running(images)
        fresh.tokens.output = 300
        tracker.observe(state([session, fresh]), now: at(2))
        XCTAssertEqual(tracker.fed, 1_300)
        // A total that goes down (a compacted session) takes nothing back.
        session.tokens.output = 100
        tracker.observe(state([session, fresh]), now: at(3))
        XCTAssertEqual(tracker.fed, 1_300)
        tracker.flush()
        XCTAssertEqual(settings.integer("pet.fed"), 1_300)
    }

    func testAnAnswerIsARequestThatLeavesWhileItsSessionCarriesOn() {
        let settings = MemoryPageSettings()
        let tracker = PetTracker(settings: settings, timeZone: utc)
        var session = asking(ago: 0)
        tracker.observe(state([session]), now: start)
        session.permissions = []
        tracker.observe(state([session]), now: at(6))
        let memory = tracker.memory(at: at(6))
        XCTAssertEqual(memory.lastAnswer, PetAnswer(at: at(6), took: 6, here: false))
        XCTAssertEqual(tracker.answered, 1)
        XCTAssertEqual(settings.integer("pet.answered"), 1)

        // Opened from the pet's page: marked as answered here.
        PetSamples.ask(&session, id: "perm-2", command: "make", at: at(10))
        tracker.observe(state([session]), now: at(10))
        tracker.opened("perm-2")
        session.permissions = []
        tracker.observe(state([session]), now: at(70))
        XCTAssertEqual(tracker.memory(at: at(70)).lastAnswer, PetAnswer(at: at(70), took: 60, here: true))
        XCTAssertEqual(tracker.answered, 2)
    }

    func testARequestThatRanOutOrWhoseRunEndedIsNotAnAnswer() {
        let tracker = PetTracker(settings: MemoryPageSettings(), timeZone: utc)
        var session = asking(ago: 0)
        tracker.observe(state([session]), now: start)
        // It moved to the agent's terminal.
        session.permissions = []
        session.waitingFor = "approve in terminal"
        tracker.observe(state([session]), now: at(20))
        XCTAssertNil(tracker.memory(at: at(20)).lastAnswer)

        var other = asking(ago: 0, id: "perm-9")
        tracker.observe(state([other]), now: at(30))
        other.permissions = []
        PetSamples.end(&other, .interrupted, at: at(40))
        tracker.observe(state([other]), now: at(40))
        XCTAssertNil(tracker.memory(at: at(40)).lastAnswer)
        XCTAssertEqual(tracker.answered, 0)
    }
}

// MARK: Animation

final class PetAnimationTests: XCTestCase {
    /// Every eighth of a second of every state's timeline, long enough to
    /// see each loop whole.
    private func poses(_ state: PetState, _ intensity: Int) -> [PetPose] {
        (0..<200).map { PetAnimation.pose(state, intensity: intensity, at: Double($0) / 8) }
    }

    func testEveryPoseIsAPaintedSprite() {
        var used = Set<String>()
        for state in PetState.allCases {
            for intensity in 0...2 {
                for pose in poses(state, intensity) {
                    used.insert(pose.sprite)
                    XCTAssertTrue(PetAnimation.sprites.contains(pose.sprite), "\(state) uses \(pose.sprite)")
                    for effect in pose.effects {
                        XCTAssertTrue(Assets.shared.hasImage(effect.art), "\(effect.art) is missing")
                        XCTAssertTrue((0...1).contains(effect.opacity))
                    }
                }
                for from in PetState.allCases {
                    for pose in PetAnimation.entrance(from: from, to: state, intensity: intensity) {
                        used.insert(pose.sprite)
                        XCTAssertTrue(PetAnimation.sprites.contains(pose.sprite))
                    }
                }
            }
        }
        XCTAssertEqual(used, Set(PetAnimation.sprites), "no sprite is painted for nothing")
        for sprite in PetAnimation.sprites {
            XCTAssertTrue(Assets.shared.hasImage("pet-\(sprite)"), "pet-\(sprite).qoi is missing")
        }
        for effect in PetAnimation.effects {
            XCTAssertTrue(Assets.shared.hasImage("pet-fx-\(effect)-16"))
        }
    }

    func testAllSpritesShareOneSizeSoFramesDoNotJump() {
        let sizes = Set(PetAnimation.sprites.map { name -> String in
            let image = Assets.shared.image("pet-\(name)")
            return "\(image.width)x\(image.height)"
        })
        XCTAssertEqual(sizes.count, 1, "\(sizes)")
    }

    func testTimelinesStepInEighthsOfASecond() {
        let all: [[PetAnimation.Key]] = [
            PetAnimation.idle, PetAnimation.work, PetAnimation.workFast, PetAnimation.multi, PetAnimation.stare, PetAnimation.knock,
            PetAnimation.wave, PetAnimation.celebrate, PetAnimation.reel, PetAnimation.sway, PetAnimation.thanks, PetAnimation.sleep,
        ]
        for keys in all {
            for key in keys {
                XCTAssertEqual((key.hold * 8).rounded(), key.hold * 8, "\(key.sprite) holds \(key.hold)")
            }
        }
        // A blink is one frame; the frames on both sides are the open visor.
        let idle = (0..<96).map { PetAnimation.pose(.idle, at: Double($0) / 8).sprite }
        XCTAssertEqual(idle[19], "idle")
        XCTAssertEqual(idle[20], "blink")
        XCTAssertEqual(idle[21], "idle")
    }

    func testIdleChangesSeldomAndBusyTapsFasterWithTwoAgents() {
        func changes(_ state: PetState, _ intensity: Int, seconds: Int) -> Int {
            let frames = (0..<(seconds * 8)).map { PetAnimation.pose(state, intensity: intensity, at: Double($0) / 8) }
            return zip(frames, frames.dropFirst()).filter { $0 != $1 }.count
        }
        XCTAssertLessThanOrEqual(changes(.idle, 0, seconds: 12), 12, "idle moves about once a second at most")
        XCTAssertGreaterThan(changes(.busy, 1, seconds: 12), changes(.busy, 0, seconds: 12))
        XCTAssertLessThanOrEqual(changes(.sleep, 0, seconds: 12), 12)
    }

    func testAttentionKnocksThreeTimesThenRests() {
        let cycle = (0..<48).map { PetAnimation.pose(.attention, intensity: 1, at: Double($0) / 8) }
        let knocks = zip(cycle, cycle.dropFirst()).filter { !$0.flash && $1.flash }.count + (cycle[0].flash ? 1 : 0)
        XCTAssertEqual(knocks, 3)
        XCTAssertTrue(cycle.filter(\.flash).allSatisfy { $0.sprite == "knock-2" && !$0.effects.isEmpty })
        XCTAssertTrue(cycle[8...].allSatisfy { !$0.flash }, "five seconds of rest after the burst")
        // Waving: two seconds of it, then the knocks.
        let wave = (0..<56).map { PetAnimation.pose(.attention, intensity: 2, at: Double($0) / 8) }
        XCTAssertTrue(wave[..<16].allSatisfy { $0.sprite.hasPrefix("wave") })
        XCTAssertEqual(wave.filter(\.flash).count, 4)
        // At first it only looks, taps its wrist and points.
        XCTAssertTrue(poses(.attention, 0).allSatisfy { !$0.flash })
    }

    func testOneShotsEndAndHoldTheirLastPose() {
        XCTAssertEqual(PetAnimation.pose(.celebrate, at: 0).sprite, "crouch")
        XCTAssertEqual(PetAnimation.pose(.celebrate, at: 0.5).dy, -15)
        XCTAssertEqual(PetAnimation.pose(.celebrate, at: 30), PetPose(sprite: "idle"))
        XCTAssertEqual(PetAnimation.pose(.dizzy, intensity: 1, at: 30).sprite, "facepalm")
        XCTAssertTrue(PetAnimation.pose(.dizzy, intensity: 0, at: 30).sprite.hasPrefix("dizzy"))
        XCTAssertEqual(PetAnimation.pose(.heart, at: 0.5).effects.first?.art, "pet-fx-heart-16")
        XCTAssertTrue(PetAnimation.pose(.heart, at: 2.5).effects.isEmpty)
    }

    func testEntrances() {
        XCTAssertTrue(PetAnimation.entrance(from: .busy, to: .busy).isEmpty)
        XCTAssertEqual(PetAnimation.entrance(from: .sleep, to: .busy).map(\.sprite), ["blink", "blink"], "it wakes with the visor dark")
        XCTAssertEqual(PetAnimation.entrance(from: .busy, to: .attention).first?.sprite, "stare")
        XCTAssertEqual(PetAnimation.entrance(from: .busy, to: .attention).first?.effects.first?.art, "icon-needs-you-16")
        XCTAssertEqual(PetAnimation.entrance(from: .idle, to: .sleep).last?.sprite, "sleep-1")
        // After the entrance the state's own timeline starts at its beginning.
        let frames = PetAnimation.entrance(from: .idle, to: .busy)
        XCTAssertEqual(PetAnimation.pose(from: .idle, to: .busy, at: 0), frames[0])
        XCTAssertEqual(PetAnimation.pose(from: .idle, to: .busy, at: Double(frames.count) / 8), PetAnimation.pose(.busy, at: 0))
        XCTAssertEqual(PetAnimation.pose(from: nil, to: .busy, at: 0), PetAnimation.pose(.busy, at: 0))
    }
}

// MARK: The page

final class PetScreenTests: XCTestCase {
    private func context(_ time: Double = 1) -> RenderContext {
        RenderContext(time: time, date: at(time), theme: .neon)
    }

    private func draw(_ screen: Screen, _ time: Double = 1) -> Bitmap {
        let canvas = Canvas(width: Display.width, height: Display.height)
        screen.draw(canvas, context(time))
        return canvas.bitmap
    }

    /// Answers by doing nothing, like the cockpit's own answer to a hook.
    private final class Backend: CockpitBackend, @unchecked Sendable {
        let hostID = "claude"
        var replies: [PermissionDecision] = []
        func start(store: CockpitStore) {}
        func stop() {}
        func replyPermission(sessionID: String, requestID: String, decision: PermissionDecision) async throws { replies.append(decision) }
        func replyForm(sessionID: String, formID: String, answer: [String: JSONValue]) async throws {}
        func cancelForm(sessionID: String, formID: String) async throws {}
        func prompt(sessionID: String, text: String, delivery: PromptDelivery) async throws {}
        func interrupt(sessionID: String) async throws {}
        func createSession(directory: String, agent: String?, model: ModelRef?, title: String?) async throws -> String { "" }
        func runCommand(sessionID: String, name: String, arguments: String) async throws {}
        func commands(directory: String) async throws -> [CommandInfo] { [] }
    }

    func testGalleryHasEveryStateAndEachPaintsTheWholeScreen() {
        let ids = Set(PetSamples.entries.map(\.id))
        for id in ["pet", "pet-sleep", "pet-busy", "pet-attention", "pet-celebrate", "pet-dizzy", "pet-heart", "pet-card"] {
            XCTAssertTrue(ids.contains(id), id)
        }
        XCTAssertTrue(ScreensGallery.all.contains { $0.id == "pet" })
        XCTAssertNotNil(ScreenCatalog.factory("pet"))
        XCTAssertFalse(ScreenCatalog.defaultPageIDs.contains("pet"), "not a default page at first")
        for entry in PetSamples.entries where entry.id != "pet-day" {
            let bitmap = draw(entry.make())
            XCTAssertTrue(bitmap.pixels.allSatisfy { $0 & 0xFF == 0xFF }, "\(entry.id) leaves pixels unpainted")
        }
    }

    func testStatesShowAsTheirGalleryEntriesSay() {
        let expected: [String: PetState] = [
            "pet": .idle, "pet-sleep": .sleep, "pet-busy": .busy, "pet-busy-many": .busy, "pet-attention": .attention,
            "pet-attention-knock": .attention, "pet-attention-wave": .attention, "pet-celebrate": .celebrate, "pet-dizzy": .dizzy, "pet-heart": .heart,
        ]
        for entry in PetSamples.entries {
            guard let want = expected[entry.id], let screen = entry.make() as? PetScreen else { continue }
            _ = draw(screen)
            XCTAssertEqual(screen.mood?.state, want, entry.id)
            XCTAssertEqual(screen.framesPerSecond, want == .sleep ? 2 : 8, entry.id)
        }
    }

    func testOneTapLeadsToTheRequestAndAllowAnswersIt() async {
        let store = PetSamples.waiting(for: 45)
        let backend = Backend()
        store.addBackend(backend)
        let screen = PetSamples.screen(store)
        _ = draw(screen)
        XCTAssertFalse(screen.isShowingRequest)
        // Anywhere on the page: here, on the text line.
        XCTAssertTrue(screen.handle(.tap(Point(160, 205)), context()))
        XCTAssertTrue(screen.isAnswering)
        _ = draw(screen, 1.5)
        guard let prompt = screen.nav.top as? PermissionPane, let allow = prompt.hits["once"] else { return XCTFail("no permission prompt") }
        XCTAssertEqual(prompt.permission.detail, "git push origin v0.9.0")
        XCTAssertGreaterThanOrEqual(allow.h, 44)
        XCTAssertTrue(screen.handle(.tap(Point(allow.midX, allow.midY)), context(2)))
        await screen.nav.actions.settle()
        _ = draw(screen, 2.5)
        XCTAssertEqual(backend.replies, [.once])
        XCTAssertFalse(screen.isShowingRequest, "back on the pet")
        XCTAssertEqual(screen.mood?.state, .heart, "answered on its page: thanks, however long it took")
        XCTAssertEqual(screen.tracker.answered, PetSamples.settings().integer("pet.answered")! + 1)
        XCTAssertEqual(screen.mood?.counters.needsYou, 0)
    }

    func testAWaitInTheTerminalOpensTheSession() {
        let store = PetSamples.store([PetSamples.images {
            $0.waitingFor = "approve in terminal"
            $0.updatedAt = at(-20)
        }])
        let screen = PetSamples.screen(store)
        _ = draw(screen)
        XCTAssertTrue(screen.handle(.tap(Point(100, 100)), context()))
        XCTAssertTrue(screen.isShowingRequest)
        XCTAssertFalse(screen.isAnswering)
        XCTAssertEqual((screen.nav.top as? SessionDetailPane)?.ref, PetSamples.codex)
    }

    func testATapWithNothingWaitingEarnsThanksAndALongPressShowsTheCard() {
        let screen = PetSamples.screen(PetSamples.working(1))
        _ = draw(screen)
        XCTAssertEqual(screen.mood?.state, .busy)
        XCTAssertTrue(screen.handle(.tap(Point(100, 100)), context(1)))
        _ = draw(screen, 1.125)
        XCTAssertEqual(screen.mood?.state, .heart)
        XCTAssertEqual(screen.mood?.line, "1 running. 3 done today.")
        _ = draw(screen, 4.5)
        XCTAssertEqual(screen.mood?.state, .busy)

        XCTAssertTrue(screen.handle(.longPress(Point(100, 100)), context(5)))
        XCTAssertTrue(screen.isShowingCard)
        let card = draw(screen, 5)
        XCTAssertTrue(screen.handle(.tap(Point(10, 10)), context(5.5)))
        XCTAssertFalse(screen.isShowingCard)
        XCTAssertNotEqual(card.pixels, draw(screen, 5.5).pixels)
        // Vertical swipes are not used; sideways ones belong to the deck.
        XCTAssertFalse(screen.handle(.swipe(.up, from: Point(100, 100)), context(6)))
    }

    func testTheRunningCounterOpensTheLeadingSession() {
        let screen = PetSamples.screen(PetSamples.working(3))
        _ = draw(screen)
        let row = PetPane.counters[1]
        XCTAssertGreaterThanOrEqual(row.h, 44)
        XCTAssertTrue(screen.handle(.tap(Point(row.midX, row.midY)), context()))
        XCTAssertNotNil(screen.nav.top as? SessionDetailPane)
    }

    func testAStateChangeStartsItsTimelineAfterAnEntrance() {
        let store = PetSamples.working(1)
        let screen = PetSamples.screen(store)
        let before = draw(screen, 1)
        store.update { state in
            guard var s = state.sessions[PetSamples.claude] else { return }
            PetSamples.ask(&s, command: "make release", at: at(1))
            state.sessions[PetSamples.claude] = s
        }
        let after = draw(screen, 1.125)
        XCTAssertEqual(screen.mood?.state, .attention)
        XCTAssertNotEqual(before.pixels, after.pixels)
        // Holding a finger on it makes it duck: the picture changes at once.
        let still = draw(screen, 2)
        screen.setPressed(PetPane.feet)
        XCTAssertNotEqual(still.pixels, draw(screen, 2).pixels)
    }

    func testCountsRunsThatFinishWhileAnotherPageIsShown() {
        let store = PetSamples.working(1)
        store.coalesceInterval = 0
        let screen = PetSamples.screen(store)
        let finished = expectation(description: "the store told the tracker")
        let watch = store.observe { state in
            if state.sessions[PetSamples.claude]?.outcome == .succeeded { finished.fulfill() }
        }
        store.update { state in
            guard var s = state.sessions[PetSamples.claude] else { return }
            PetSamples.end(&s, .succeeded, at: at(5))
            state.sessions[PetSamples.claude] = s
        }
        wait(for: [finished], timeout: 5)
        watch.cancel()
        // Never drawn in between, and still counted (observers run in turn
        // on one queue; ask again until this one has had its turn).
        let deadline = Date().addingTimeInterval(5)
        while screen.tracker.memory(at: at(6)).doneToday != 4, Date() < deadline { usleep(10_000) }
        XCTAssertEqual(screen.tracker.memory(at: at(6)).doneToday, 4)
    }

    func testNightWindowWrapsPastMidnight() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        let saved = PetServices.night
        defer { PetServices.night = saved }
        // `start` is 12:28 UTC.
        PetServices.night = (22 * 60, 7 * 60)
        XCTAssertFalse(PetServices.isNight(start, calendar: calendar))
        XCTAssertTrue(PetServices.isNight(at(10 * 3600), calendar: calendar))  // 22:28
        XCTAssertTrue(PetServices.isNight(at(17 * 3600), calendar: calendar))  // 05:28
        XCTAssertFalse(PetServices.isNight(at(19 * 3600), calendar: calendar))  // 07:28
        PetServices.night = (12 * 60, 13 * 60)
        XCTAssertTrue(PetServices.isNight(start, calendar: calendar))
        PetServices.night = (8 * 60, 8 * 60)
        XCTAssertFalse(PetServices.isNight(start, calendar: calendar), "equal start and end: no night")
    }

    func testTheScriptedDayWalksThroughItsStates() {
        let day = PetDay()
        var seen: [PetState] = []
        var answered = false
        // Two looks a second: enough to meet every state, and four times
        // quicker than drawing all of it.
        for frame in 0..<Int(PetDay.length * 2) {
            _ = draw(day, Double(frame) / 2)
            if day.pet.isAnswering { answered = true }
            if let state = day.pet.mood?.state, seen.last != state { seen.append(state) }
        }
        XCTAssertEqual(seen, [.idle, .busy, .attention, .heart, .busy, .celebrate, .busy, .celebrate, .idle, .sleep])
        XCTAssertTrue(answered, "the scripted tap opened the request")
    }
}
