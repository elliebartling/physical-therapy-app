import XCTest
import DataKit
@testable import SessionKit

@MainActor
final class SessionEngineCountdownTests: XCTestCase {
    private func events(_ exercises: [Exercise], transition: SessionTransition = .none,
                        sideSwitch: Int, countIn: Int) async throws -> [PhaseEvent] {
        let engine = SessionEngine(routine: Routine(name: "T", exercises: exercises), clock: TestClock(),
                                   transition: transition, sideSwitchSeconds: sideSwitch, countInSeconds: countIn)
        var events: [PhaseEvent] = []
        let collector = Task { for await e in engine.events { events.append(e) } }
        try await engine.start()
        try await Task.sleep(nanoseconds: 50_000_000)
        collector.cancel()
        return events
    }

    /// The events that time something, in order, without the bookkeeping around them.
    private func timed(_ events: [PhaseEvent]) -> [String] {
        events.compactMap { event in
            switch event {
            case .getReady(let seconds): "ready \(seconds)"
            case .switchSides(let side, let seconds): "switch to \(side.rawValue) \(seconds)"
            case .setStarted(_, _, let side): "hold \(side.rawValue)"
            case .rest(let seconds): "rest \(seconds)"
            case .transition(_, let seconds): "transition \(seconds.map(String.init) ?? "manual")"
            default: nil
            }
        }
    }

    func test_alternatingHold_pausesToSwitchSides_andCountsInOnlyWhenNothingCountedDown() async throws {
        let sidePlank = Exercise(name: "Side plank", target: .timeSets(seconds: 20, sets: 2),
                                 restSeconds: 30, side: .alternating, order: 0)

        let steps = timed(try await events([sidePlank], sideSwitch: 5, countIn: 3))

        XCTAssertEqual(steps, [
            "ready 3", "hold left", "switch to right 5", "hold right",
            "rest 30", "hold left", "switch to right 5", "hold right",
        ])
    }

    func test_aTimedTransition_countsDownToTheNextHold_soItGetsNoCountIn() async throws {
        let bridges = Exercise(name: "Bridges", target: .repsSets(reps: 10, sets: 1), restSeconds: 0,
                               side: .both, order: 0)
        let plank = Exercise(name: "Plank", target: .timeSets(seconds: 30, sets: 1), restSeconds: 0,
                             side: .both, order: 1)
        let engine = SessionEngine(routine: Routine(name: "T", exercises: [bridges, plank]), clock: TestClock(),
                                   transition: .timed(seconds: 10), countInSeconds: 3)
        var events: [PhaseEvent] = []
        let collector = Task { for await e in engine.events { events.append(e) } }
        let run = Task { try await engine.start() }
        try await Task.sleep(nanoseconds: 20_000_000)
        try await engine.completeCurrentSet()  // the bridges
        try await run.value
        try await Task.sleep(nanoseconds: 50_000_000)
        collector.cancel()

        XCTAssertEqual(timed(events), ["hold both", "transition 10", "hold both"],
                       "reps get no count-in, and the transition already counted down")
    }

    func test_withNoSideSwitchOrCountIn_holdsFollowStraightOn() async throws {
        let sidePlank = Exercise(name: "Side plank", target: .timeSets(seconds: 20, sets: 1),
                                 restSeconds: 0, side: .alternating, order: 0)
        let steps = timed(try await events([sidePlank], sideSwitch: 0, countIn: 0))
        XCTAssertEqual(steps, ["hold left", "hold right"])
    }

    func test_skippingTheCountIn_startsTheHold() async throws {
        let plank = Exercise(name: "Plank", target: .timeSets(seconds: 30, sets: 1), restSeconds: 0,
                             side: .both, order: 0)
        let clock = ManualClock()
        let engine = SessionEngine(routine: Routine(name: "T", exercises: [plank]), clock: clock, countInSeconds: 3)
        var events: [PhaseEvent] = []
        let collector = Task { for await e in engine.events { events.append(e) } }
        let run = Task { try await engine.start() }
        try await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertEqual(timed(events), ["ready 3"])

        try await engine.skipCurrentSet()
        try await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertEqual(timed(events), ["ready 3", "hold both"])

        clock.advance(by: 30)
        try await run.value
        collector.cancel()
    }
}
