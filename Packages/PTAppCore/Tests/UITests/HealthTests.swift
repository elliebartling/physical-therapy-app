import XCTest
import SwiftData
import DataKit
import SessionKit
@testable import UI

/// Stands in for Apple Health.
private actor FakeWorkoutStore: WorkoutStore {
    nonisolated let isAvailable: Bool
    private let grantsAccess: Bool
    private let failure: (any Error)?
    private(set) var samples: [WorkoutSample] = []

    init(isAvailable: Bool = true, grantsAccess: Bool = true, failure: (any Error)? = nil) {
        self.isAvailable = isAvailable
        self.grantsAccess = grantsAccess
        self.failure = failure
    }

    func requestAccess() async throws -> Bool { grantsAccess }
    func save(_ sample: WorkoutSample) async throws {
        if let failure { throw failure }
        samples.append(sample)
    }
}

private struct NotAllowed: LocalizedError {
    var errorDescription: String? { "Not authorized" }
}

@MainActor
final class HealthTests: XCTestCase {
    private var container: ModelContainer!
    private var sessionRepo: SessionRepository!

    override func setUp() async throws {
        container = try ModelContainerFactory.inMemory()
        sessionRepo = SessionRepository(context: container.mainContext)
    }

    override func tearDown() async throws {
        sessionRepo = nil; container = nil
    }

    private func recorder(_ store: FakeWorkoutStore, enabled: Bool, kind: HealthWorkoutKind = .recovery,
                          defaults: UserDefaults? = nil) -> HealthRecorder {
        HealthRecorder(store: store, preferences: { HealthPreferences(isEnabled: enabled, kind: kind) },
                       defaults: defaults ?? freshDefaults())
    }

    private func knee() -> Routine {
        Routine(name: "Knee", exercises: [
            Exercise(name: "Bridges", target: .repsSets(reps: 10, sets: 3), restSeconds: 30, side: .both, order: 0),
            Exercise(name: "Wall sit", target: .timeSets(seconds: 30, sets: 3), restSeconds: 30, side: .both, order: 1),
        ])
    }

    // MARK: Guided sessions

    func test_finishedSession_isSavedAsTheChosenWorkoutKind() async throws {
        let store = FakeWorkoutStore()
        let routine = Routine(name: "T", exercises: [
            Exercise(name: "Plank", target: .timeSets(seconds: 1, sets: 1), restSeconds: 0, side: .both, order: 0)
        ])
        let vm = SessionViewModel(routine: routine, sessionRepo: sessionRepo, clock: TestClock(),
                                  audio: nil, haptics: nil, health: recorder(store, enabled: true, kind: .pilates))
        await vm.run()
        await vm.healthSave?.value

        let samples = await store.samples
        XCTAssertEqual(samples.count, 1)
        XCTAssertEqual(samples.first?.kind, .pilates)
        XCTAssertEqual(samples.first?.wasLoggedLater, false)
    }

    func test_healthTurnedOff_savesNothing() async throws {
        let store = FakeWorkoutStore()
        let routine = Routine(name: "T", exercises: [
            Exercise(name: "Plank", target: .timeSets(seconds: 1, sets: 1), restSeconds: 0, side: .both, order: 0)
        ])
        let vm = SessionViewModel(routine: routine, sessionRepo: sessionRepo, clock: TestClock(),
                                  audio: nil, haptics: nil, health: recorder(store, enabled: false))
        await vm.run()
        await vm.healthSave?.value

        let samples = await store.samples
        XCTAssertTrue(samples.isEmpty)
        XCTAssertEqual(try sessionRepo.fetchAll().count, 1, "the session itself is still saved in Mend")
    }

    func test_endingBeforeAnyExercise_savesNothingToHealth() async throws {
        let store = FakeWorkoutStore()
        let vm = SessionViewModel(routine: knee(), sessionRepo: sessionRepo, clock: TestClock(),
                                  audio: nil, haptics: nil, health: recorder(store, enabled: true))
        vm.endEarly()
        await vm.healthSave?.value

        let samples = await store.samples
        XCTAssertTrue(samples.isEmpty)
    }

    func test_healthSave_afterEndingEarly_doesNotTouchTheSessionOnceItsStoreIsGone() async throws {
        let store = FakeWorkoutStore()
        var local: ModelContainer? = try ModelContainerFactory.inMemory()
        let repo = SessionRepository(context: try XCTUnwrap(local).mainContext)
        let routine = Routine(name: "T", exercises: [
            Exercise(name: "Bridges", target: .repsSets(reps: 10, sets: 1), restSeconds: 0, side: .both, order: 0),
            Exercise(name: "Clams", target: .repsSets(reps: 10, sets: 1), restSeconds: 0, side: .both, order: 1),
        ])
        let vm = SessionViewModel(routine: routine, sessionRepo: repo, clock: TestClock(),
                                  audio: nil, haptics: nil, health: recorder(store, enabled: true))
        let run = Task { await vm.run() }
        defer { run.cancel() }
        try await Task.sleep(nanoseconds: 50_000_000)
        await vm.completeCurrentSet()   // Bridges done; the session waits on Clams
        try await Task.sleep(nanoseconds: 50_000_000)

        vm.endEarly()
        local = nil   // the store goes away before the Health save gets to run
        await vm.healthSave?.value

        let samples = await store.samples
        XCTAssertEqual(samples.count, 1)
    }

    // MARK: Logged sessions

    func test_loggedSession_isSavedAsEnteredByThePerson_sizedToWhatWasDone() async throws {
        let store = FakeWorkoutStore()
        let calendar = Calendar.current
        let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 11, hour: 15))!
        let yesterday = calendar.date(byAdding: .day, value: -1, to: now)!
        let vm = LogSessionViewModel(routine: knee(), sessionRepo: sessionRepo, date: yesterday, now: now,
                                     health: recorder(store, enabled: true, kind: .flexibility))
        vm.items[1].isDone = false   // only bridges: 3×10 at 3s a rep + 2 rests of 30s = 150s → 3 min

        XCTAssertTrue(vm.save())
        await vm.healthSave?.value

        let samples = await store.samples
        let sample = try XCTUnwrap(samples.first)
        XCTAssertEqual(sample.kind, .flexibility)
        XCTAssertTrue(sample.wasLoggedLater)
        XCTAssertTrue(calendar.isDate(sample.end, inSameDayAs: yesterday))
        XCTAssertEqual(sample.end.timeIntervalSince(sample.start), 180, accuracy: 0.001)
    }

    func test_loggingToday_neverEndsInTheFuture() async throws {
        let store = FakeWorkoutStore()
        let now = Date.now
        let vm = LogSessionViewModel(routine: knee(), sessionRepo: sessionRepo, date: now, now: now,
                                     health: recorder(store, enabled: true))
        XCTAssertTrue(vm.save())
        await vm.healthSave?.value

        let samples = await store.samples
        let sample = try XCTUnwrap(samples.first)
        XCTAssertLessThanOrEqual(sample.end, now)
    }

    // MARK: Settings

    private func freshDefaults() -> UserDefaults {
        let name = "HealthTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    // MARK: Saving a past session

    func test_timing_guidedKeepsItsRealTimes_loggedIsEstimated_andCoveredIsLeftOut() throws {
        let routine = knee()
        let byID = Dictionary(uniqueKeysWithValues: routine.exercises.map { ($0.id, $0) })
        let bridges = routine.orderedExercises[0], wallSit = routine.orderedExercises[1]
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        func done(_ exercise: Exercise, at date: Date, coveredBy: String? = nil) -> ExerciseRecord {
            let record = ExerciseRecord(exerciseID: exercise.id, status: .completed, startedAt: date, completedAt: date)
            record.coveredBy = coveredBy
            return record
        }

        let guided = SessionRecord(routineID: routine.id, startedAt: start, completedAt: start.addingTimeInterval(1_320),
                                   exerciseRecords: [done(bridges, at: start.addingTimeInterval(600))])
        XCTAssertEqual(HealthWorkoutTiming.of(guided, exercises: byID),
                       HealthWorkoutTiming(start: start, end: start.addingTimeInterval(1_320), wasLoggedLater: false))

        let endedEarly = SessionRecord(routineID: routine.id, startedAt: start,
                                       exerciseRecords: [done(bridges, at: start.addingTimeInterval(400))])
        XCTAssertEqual(HealthWorkoutTiming.of(endedEarly, exercises: byID)?.end, start.addingTimeInterval(400),
                       "ends with the last exercise done")

        // Bridges: 3 × 10 reps at 3 s, plus two 30 s rests = 2.5 min, so 3.
        let logged = SessionRecord(routineID: routine.id, startedAt: start, completedAt: start,
                                   exerciseRecords: [done(bridges, at: start), done(wallSit, at: start, coveredBy: "YOGA")])
        XCTAssertEqual(HealthWorkoutTiming.of(logged, exercises: byID),
                       HealthWorkoutTiming(start: start.addingTimeInterval(-180), end: start, wasLoggedLater: true))

        let allCovered = SessionRecord(routineID: routine.id, startedAt: start, completedAt: start,
                                       exerciseRecords: [done(wallSit, at: start, coveredBy: "YOGA")])
        XCTAssertNil(HealthWorkoutTiming.of(allCovered, exercises: byID), "that workout is already in Health")
    }

    func test_aPastSession_canBeSavedToHealth_andRemembersIt() async throws {
        let routineRepo = RoutineRepository(context: container.mainContext)
        let routine = knee()
        try routineRepo.save(routine)
        let start = Date.now.addingTimeInterval(-86_400)
        let record = SessionRecord(routineID: routine.id, startedAt: start, completedAt: start.addingTimeInterval(900),
                                   exerciseRecords: [ExerciseRecord(exerciseID: routine.orderedExercises[0].id,
                                                                    status: .completed, startedAt: start,
                                                                    completedAt: start.addingTimeInterval(900))])
        try sessionRepo.insert(record)
        let store = FakeWorkoutStore()
        let vm = ProgressViewModel(routineRepo: routineRepo, sessionRepo: sessionRepo, defaults: freshDefaults(),
                                   otherWorkouts: nil, health: recorder(store, enabled: true, kind: .yoga))
        vm.refresh()
        XCTAssertNil(vm.session(id: record.id)?.savedToHealthAt)
        XCTAssertNotNil(vm.session(id: record.id)?.healthWorkout)

        let result = await vm.saveToHealth(sessionID: record.id)

        XCTAssertEqual(result, .saved)
        let samples = await store.samples
        XCTAssertEqual(samples, [WorkoutSample(kind: .yoga, start: start, end: start.addingTimeInterval(900),
                                               wasLoggedLater: false)])
        XCTAssertNotNil(vm.session(id: record.id)?.savedToHealthAt)
        XCTAssertNotNil(try sessionRepo.fetchAll().first?.savedToHealthAt, "kept across launches")
    }

    func test_savingAPastSession_withHealthOff_orFailing_saysSo() async throws {
        let routineRepo = RoutineRepository(context: container.mainContext)
        let routine = knee()
        try routineRepo.save(routine)
        let start = Date.now.addingTimeInterval(-3_600)
        let record = SessionRecord(routineID: routine.id, startedAt: start, completedAt: start.addingTimeInterval(600),
                                   exerciseRecords: [ExerciseRecord(exerciseID: routine.orderedExercises[0].id,
                                                                    status: .completed, startedAt: start)])
        try sessionRepo.insert(record)
        func progress(_ health: HealthRecorder) -> ProgressViewModel {
            let vm = ProgressViewModel(routineRepo: routineRepo, sessionRepo: sessionRepo, defaults: freshDefaults(),
                                       otherWorkouts: nil, health: health)
            vm.refresh()
            return vm
        }

        let off = await progress(recorder(FakeWorkoutStore(), enabled: false)).saveToHealth(sessionID: record.id)
        XCTAssertEqual(off, .off)
        let failed = await progress(recorder(FakeWorkoutStore(failure: NotAllowed()), enabled: true))
            .saveToHealth(sessionID: record.id)
        XCTAssertEqual(failed, .failed("Not authorized"))
        XCTAssertNil(try sessionRepo.fetchAll().first?.savedToHealthAt)
    }

    // MARK: Permission

    func test_eachPermissionRequest_asksForEverythingTurnedOn() {
        let none = HealthPreferences()
        XCTAssertTrue(HealthAuthorization.asks(sharing: true, reading: false, preferences: none) == (true, false))
        XCTAssertTrue(HealthAuthorization.asks(sharing: false, reading: true, preferences: none) == (false, true))

        let saving = HealthPreferences(isEnabled: true)
        XCTAssertTrue(HealthAuthorization.asks(sharing: false, reading: true, preferences: saving) == (true, true),
                      "turning on other workouts keeps asking to save")
        let reading = HealthPreferences(readsWorkouts: true)
        XCTAssertTrue(HealthAuthorization.asks(sharing: true, reading: false, preferences: reading) == (true, true),
                      "turning on saving keeps asking to read")
    }

    // MARK: How the last save went

    func test_aSavedSession_showsInSettingsAsLastSaved() async throws {
        let defaults = freshDefaults()
        let routine = Routine(name: "T", exercises: [
            Exercise(name: "Plank", target: .timeSets(seconds: 1, sets: 1), restSeconds: 0, side: .both, order: 0)
        ])
        let vm = SessionViewModel(routine: routine, sessionRepo: sessionRepo, clock: TestClock(), audio: nil,
                                  haptics: nil, health: recorder(FakeWorkoutStore(), enabled: true, defaults: defaults))
        await vm.run()
        await vm.healthSave?.value

        let settings = SettingsViewModel(workoutStore: FakeWorkoutStore(), defaults: defaults)
        let last = try XCTUnwrap(settings.lastHealthSave)
        XCTAssertEqual(last.outcome, .saved)
        XCTAssertTrue(last.summary().hasPrefix("Last saved today at "), last.summary())
    }

    func test_aFailedSave_saysWhyInSettings_andTheNextSaveClearsIt() async throws {
        let defaults = freshDefaults()
        let failing = recorder(FakeWorkoutStore(failure: NotAllowed()), enabled: true, defaults: defaults)
        let end = Date.now
        await failing.record(start: end.addingTimeInterval(-600), end: end, wasLoggedLater: false)

        let failed = try XCTUnwrap(HealthSaveStatus.load(from: defaults))
        XCTAssertEqual(failed.outcome, .failed("Not authorized"))
        XCTAssertTrue(failed.summary().hasSuffix("didn't save to Health: Not authorized"), failed.summary())

        let working = recorder(FakeWorkoutStore(), enabled: true, defaults: defaults)
        await working.record(start: end.addingTimeInterval(-300), end: end.addingTimeInterval(60), wasLoggedLater: false)
        XCTAssertEqual(HealthSaveStatus.load(from: defaults)?.outcome, .saved)
    }

    func test_withHealthOff_nothingIsNoted() async {
        let defaults = freshDefaults()
        let end = Date.now
        await recorder(FakeWorkoutStore(), enabled: false, defaults: defaults)
            .record(start: end.addingTimeInterval(-600), end: end, wasLoggedLater: false)
        XCTAssertNil(HealthSaveStatus.load(from: defaults))
    }

    func test_lastSaveSummary_namesTheDay() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 15))!
        func status(daysAgo: Int) -> HealthSaveStatus {
            HealthSaveStatus(date: now.addingTimeInterval(Double(-daysAgo) * 86_400 - 3_600), outcome: .saved)
        }
        XCTAssertTrue(status(daysAgo: 0).summary(now: now, calendar: calendar).hasPrefix("Last saved today at"))
        XCTAssertTrue(status(daysAgo: 1).summary(now: now, calendar: calendar).hasPrefix("Last saved yesterday at"))
        XCTAssertTrue(status(daysAgo: 5).summary(now: now, calendar: calendar).hasPrefix("Last saved on "))
    }

    func test_health_isOffUntilTurnedOn() {
        let settings = SettingsViewModel(workoutStore: FakeWorkoutStore(), defaults: freshDefaults())
        XCTAssertFalse(settings.healthEnabled)
        XCTAssertEqual(settings.healthKind, .recovery)
    }

    func test_turningOn_withPermission_isRemembered() async {
        let defaults = freshDefaults()
        let settings = SettingsViewModel(workoutStore: FakeWorkoutStore(), defaults: defaults)

        await settings.setHealthEnabled(true)
        settings.healthKind = .coreTraining

        XCTAssertTrue(settings.healthEnabled)
        XCTAssertNil(settings.healthMessage)
        XCTAssertEqual(HealthPreferences.load(from: defaults), HealthPreferences(isEnabled: true, kind: .coreTraining))
    }

    func test_turningOn_withoutPermission_staysOffAndExplains() async {
        let defaults = freshDefaults()
        let settings = SettingsViewModel(workoutStore: FakeWorkoutStore(grantsAccess: false), defaults: defaults)

        await settings.setHealthEnabled(true)

        XCTAssertFalse(settings.healthEnabled)
        XCTAssertNotNil(settings.healthMessage)
        XCTAssertFalse(HealthPreferences.load(from: defaults).isEnabled)
    }

    func test_turningOn_whereHealthIsUnavailable_staysOffAndExplains() async {
        let settings = SettingsViewModel(workoutStore: FakeWorkoutStore(isAvailable: false), defaults: freshDefaults())

        await settings.setHealthEnabled(true)

        XCTAssertFalse(settings.healthEnabled)
        XCTAssertNotNil(settings.healthMessage)
    }
}
