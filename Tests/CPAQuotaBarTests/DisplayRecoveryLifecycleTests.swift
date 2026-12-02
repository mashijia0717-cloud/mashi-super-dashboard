import AppKit
import CoreGraphics
import RustDeskDisplayTopology
import Testing
@testable import CPAQuotaBar

@MainActor
private final class RecoveryRecorder {
    var calls: [[String]] = []
    var blocked: CheckedContinuation<DisplayConsolePaths.ExecResult, Never>?
    var blockNext = true
    var fail = false
    var deadlocked = false
    var active = 0
    var maximumActive = 0
    var delays: [Int] = []
    var responder: (([String]) -> DisplayConsolePaths.ExecResult)?
    func run(_ path: String, _ args: [String]) async -> DisplayConsolePaths.ExecResult {
        calls.append([path] + args)
        active += 1; maximumActive = max(maximumActive, active)
        defer { active -= 1 }
        if blockNext {
            blockNext = false
            return await withCheckedContinuation { blocked = $0 }
        }
        if let responder {
            return responder([path] + args)
        }
        return .init(code: fail ? 1 : 0, output: fail ? "display unavailable" : "no-owned-state")
    }
    func release() { blocked?.resume(returning: .init(code: 0, output: "no-owned-state")); blocked = nil }
    func controller() -> DisplaySafetyRecoveryController {
        .init(helper: { $0 }, command: { [self] in await run($0, $1) }, wait: { [self] in delays.append($0) }, deadlockCheck: { [self] in deadlocked })
    }
}

@MainActor private func eventually(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<2000 { if condition() { return true }; await Task.yield() }
    return condition()
}

@Test @MainActor func recoveryBurstNeverOverlapsAnUncancelledOldHelper() async {
    let log = RecoveryRecorder(), controller = log.controller()
    controller.requestRecovery()
    #expect(await eventually { log.blocked != nil })
    for _ in 0..<100 { controller.requestRecovery() }
    #expect(log.calls.count == 1)
    log.release()
    #expect(await eventually { log.calls.count == 3 && log.active == 0 })
    #expect(log.maximumActive == 1)
    #expect(log.calls.map { $0.last! } == ["--recover-orphan", "--recover-orphan", "safety-recover"])
    controller.stop()
}

@Test @MainActor func screenSleepInvalidatesTheOldCompletionAndWakeStartsFresh() async {
    let log = RecoveryRecorder(), controller = log.controller()
    controller.requestRecovery()
    #expect(await eventually { log.blocked != nil })
    controller.noteSleep()
    for _ in 0..<50 { controller.requestRecovery() }
    log.release()
    for _ in 0..<30 { await Task.yield() }
    #expect(log.calls.count == 1)
    controller.noteWake()
    #expect(await eventually { log.calls.count == 3 && log.active == 0 })
    #expect(log.calls.last == ["DisplayManager", "reconcile", "--layout-only"])
    #expect(log.maximumActive == 1)
    controller.stop()
}

@Test @MainActor func ordinaryLaunchRestoresSavedLayoutAndAdoptionDoesNot() async {
    let log = RecoveryRecorder()
    log.blockNext = false
    let controller = log.controller()
    controller.start(adoptingExisting: false)
    #expect(await eventually { log.calls.count == 2 && log.active == 0 })
    #expect(log.calls == [["ScreenBlank", "--recover-orphan"], ["DisplayManager", "reconcile", "--layout-only"]])
    controller.stop()

    log.calls.removeAll()
    controller.start(adoptingExisting: true)
    for _ in 0..<30 { await Task.yield() }
    #expect(log.calls.isEmpty)
    controller.stop()
}

@Test @MainActor func wakeRestoreSurvivesAnInFlightSafetyCheckAndLaterModeEvents() async {
    let log = RecoveryRecorder(), controller = log.controller()
    controller.requestRecovery()
    #expect(await eventually { log.blocked != nil })
    controller.noteWake()
    controller.requestRecovery()
    log.release()
    #expect(await eventually { log.calls.count == 3 && log.active == 0 })
    #expect(log.calls.last == ["DisplayManager", "reconcile", "--layout-only"])
    controller.requestRecovery()
    #expect(await eventually { log.calls.count == 5 && log.active == 0 })
    #expect(log.calls.last == ["DisplayManager", "safety-recover"])
    #expect(log.maximumActive == 1)
    controller.stop()
}

@Test @MainActor func failedRecoveryStopsAfterFourAttemptsAndNewEventCanRetry() async {
    let log = RecoveryRecorder(); log.blockNext = false; log.fail = true
    let controller = log.controller()
    controller.requestRecovery()
    #expect(await eventually { log.calls.count == 4 && log.active == 0 })
    for _ in 0..<30 { await Task.yield() }
    #expect(log.calls.count == 4)
    #expect(log.delays == [250, 250, 750, 2000])
    log.fail = false; controller.requestRecovery()
    #expect(await eventually { log.calls.count == 6 })
    #expect(log.calls.last?.last == "safety-recover")
    controller.stop()
}

@Test @MainActor func stopDoesNotLetOldCompletionLaunchAnotherCommand() async {
    let log = RecoveryRecorder(), controller = log.controller()
    controller.requestRecovery()
    #expect(await eventually { log.blocked != nil })
    controller.stop(); controller.requestRecovery(); log.release()
    for _ in 0..<30 { await Task.yield() }
    #expect(log.calls.count == 1)
}

@Test @MainActor func openLidHeadlessUnplugBreaksScreenSleepDeadlockAndForwardsRemovalID() async {
    let log = RecoveryRecorder(); log.blockNext = false; log.deadlocked = true
    let controller = log.controller()
    controller.requestRecovery(removedExternal: 3)
    controller.noteScreenSleep()
    #expect(await eventually { log.calls.count == 2 && log.active == 0 })
    #expect(log.calls[0] == ["ScreenBlank", "--recover-orphan", "--observed-removal"])
    #expect(log.calls[1] == ["DisplayManager", "safety-recover", "--observed-removal", "3"])
    controller.stop()
}

@MainActor private func makeTopology(_ rows: [RDDisplay]) -> RDTopology {
    var topology = RDTopologyCreate(true)
    for row in rows { _ = RDTopologyAdd(&topology, row) }
    return topology
}

@MainActor private func makeDisplay(
    id: UInt32,
    vendor: UInt32 = 0x05E3,
    model: UInt32 = 0,
    serial: UInt32 = 1010101,
    flags: UInt32 = RD_ONLINE | RD_ACTIVE,
    width: UInt32 = 1920,
    height: UInt32 = 1080,
    hz: Double = 165
) -> RDDisplay {
    RDDisplay(
        id: id,
        vendor: vendor,
        model: model,
        serial: serial,
        flags: flags,
        mirror: 0,
        width: width,
        height: height,
        pixelWidth: width,
        pixelHeight: height,
        x: 0,
        y: 0,
        boundWidth: Double(width),
        boundHeight: Double(height),
        refreshRate: hz
    )
}

@Test @MainActor func physicalDisplayNotificationsTrackExternalAwakeningWithoutFalsePositives() {
    let builtin = makeDisplay(id: 1, vendor: 1552, serial: 77, flags: RD_BUILTIN | RD_ONLINE | RD_ACTIVE, width: 1728, height: 1117, hz: 120)
    var current = makeTopology([builtin])
    var emitted: [Bool] = []
    weak var weakNotifier: PhysicalDisplayNotifications?
    let notifier = PhysicalDisplayNotifications(
        snapshot: { current },
        watchSystem: false,
        emit: { emitted.append(weakNotifier?.lastExternalAwakened ?? false) }
    )
    weakNotifier = notifier

    // 1. Offline -> online active external marks awakened
    current = makeTopology([builtin, makeDisplay(id: 2)])
    notifier.receive(RDEventDisplayCallback, display: 2, flags: .addFlag)
    #expect(emitted == [true])

    // 2. Mode/refresh change on an already-awake external does not re-mark awakened
    current = makeTopology([builtin, makeDisplay(id: 2, width: 1280, height: 720, hz: 60)])
    notifier.receive(RDEventScreenParameters)
    #expect(emitted == [true, false])

    // 3. Virtual display activation (Ferry / RustDesk) does not mark physical external awakened
    let ferry = makeDisplay(id: 9, vendor: 0x1111, serial: 0x6d737472, width: 1920, height: 1080, hz: 60)
    let rustdesk = makeDisplay(id: 10, vendor: 0x5244, model: 0x4150, serial: 1, width: 1920, height: 1080, hz: 60)
    current = makeTopology([builtin, makeDisplay(id: 2, width: 1280, height: 720, hz: 60), ferry, rustdesk])
    notifier.receive(RDEventDisplayCallback, display: 9, flags: .addFlag)
    #expect(notifier.lastExternalAwakened == false)

    // 4. 1x1 link training -> full resolution active marks awakened
    var training = makeTopology([builtin, makeDisplay(id: 3, width: 1, height: 1, hz: 60)])
    let trainingNotifier = PhysicalDisplayNotifications(snapshot: { training }, watchSystem: false, emit: {})
    #expect(trainingNotifier.lastExternalAwakened == false)
    training = makeTopology([builtin, makeDisplay(id: 3, width: 1920, height: 1080, hz: 165)])
    trainingNotifier.receive(RDEventDisplayCallback, display: 3, flags: .enabledFlag)
    #expect(trainingNotifier.lastExternalAwakened == true)

    // 5. Sleeping -> awake external marks awakened
    var sleepTopo = makeTopology([builtin, makeDisplay(id: 4, flags: RD_ONLINE | RD_ACTIVE | RD_ASLEEP)])
    let sleepNotifier = PhysicalDisplayNotifications(snapshot: { sleepTopo }, watchSystem: false, emit: {})
    sleepTopo = makeTopology([builtin, makeDisplay(id: 4, flags: RD_ONLINE | RD_ACTIVE)])
    sleepNotifier.receive(RDEventDisplayCallback, display: 4, flags: .enabledFlag)
    #expect(sleepNotifier.lastExternalAwakened == true)
}

@Test @MainActor func removalSurvivesAnOldSnapshotAndResamplesWithoutAnotherNotification() async throws {
    let builtin = makeDisplay(id: 1, vendor: 1552, flags: RD_BUILTIN | RD_ONLINE | RD_ACTIVE)
    let external = makeDisplay(id: 3)
    var current = makeTopology([builtin, external])
    var reports = 0
    let notifier = PhysicalDisplayNotifications(snapshot: { current }, watchSystem: false, emit: { reports += 1 })
    defer { notifier.stop() }
    notifier.receive(RDEventDisplayCallback, display: 3, flags: .removeFlag)
    #expect(notifier.lastRemovedExternalID == 3)
    notifier.clearRemovedExternalIfRecovered(3)
    #expect(notifier.lastRemovedExternalID == 3)
    notifier.receive(RDEventScreenParameters)
    #expect(notifier.lastRemovedExternalID == 3)
    let reportsBeforeSettlement = reports
    current = makeTopology([builtin])
    for _ in 0..<100 where reports == reportsBeforeSettlement { try await Task.sleep(for: .milliseconds(10)) }
    #expect(reports > reportsBeforeSettlement)
    #expect(notifier.lastRemovedExternalID == 3)
    notifier.clearRemovedExternalIfRecovered(3)
    #expect(notifier.lastRemovedExternalID == 0)
    notifier.receive(RDEventScreenParameters)
    #expect(notifier.lastRemovedExternalID == 0)
}

@Test @MainActor func onlyTheReturningPhysicalDisplayCancelsItsUnplug() {
    let external = makeDisplay(id: 3)
    let remote = makeDisplay(id: 10, vendor: 0x5244, model: 0x4150, serial: 1)
    var current = makeTopology([external])
    let notifier = PhysicalDisplayNotifications(snapshot: { current }, watchSystem: false, emit: {})
    defer { notifier.stop() }
    notifier.receive(RDEventDisplayCallback, display: 3, flags: .removeFlag)
    notifier.noteSleep()
    current = makeTopology([external, remote])
    notifier.receive(RDEventDisplayCallback, display: 10, flags: .addFlag)
    #expect(notifier.lastRemovedExternalID == 3)
    #expect(!notifier.lastExternalAwakened)
    notifier.receive(RDEventDisplayCallback, display: 3, flags: .addFlag)
    #expect(notifier.lastRemovedExternalID == 0)
    #expect(notifier.lastExternalAwakened)
    current = makeTopology([remote])
    notifier.receive(RDEventDisplayCallback, display: 10, flags: .addFlag)
    #expect(notifier.lastRemovedExternalID == 3)
    #expect(!notifier.lastExternalAwakened)
}

@Test @MainActor func replugDuringAnInFlightRemovalDiscardsTheOldRecoveryRequest() async {
    let log = RecoveryRecorder(), controller = log.controller()
    controller.handlePhysicalTopologyEvent(removedExternal: 3)
    #expect(await eventually { log.blocked != nil })
    controller.handlePhysicalTopologyEvent(restoreSavedLayout: true)
    log.release()
    #expect(await eventually { log.calls.count == 3 && log.active == 0 })
    #expect(log.calls == [["ScreenBlank", "--recover-orphan", "--observed-removal"],
                          ["ScreenBlank", "--recover-orphan"], ["DisplayManager", "reconcile", "--layout-only"]])
    controller.stop()
}

@Test @MainActor func externalAwakeningAndAsleepWakeRetriesRestoreSavedLayout() async {
    let log = RecoveryRecorder()
    log.blockNext = false
    let controller = log.controller()
    controller.handlePhysicalTopologyEvent(restoreSavedLayout: true)
    #expect(await eventually { log.calls.count == 2 && log.active == 0 })
    #expect(log.calls == [["ScreenBlank", "--recover-orphan"], ["DisplayManager", "reconcile", "--layout-only"]])
    controller.stop()

    let retryLog = RecoveryRecorder()
    retryLog.blockNext = false
    var attempt = 0
    retryLog.responder = { call in
        guard call.first == "DisplayManager" else {
            return .init(code: 0, output: #"{"ok":true}"#)
        }
        attempt += 1
        if attempt == 1 { return .init(code: 0, output: #"{"ok":true,"skipped":"asleep-or-unknown"}"#) }
        if attempt == 2 { return .init(code: 0, output: #"{"ok":true,"skipped":"asleep"}"#) }
        return .init(code: 0, output: #"{"ok":true,"preset":"双屏扩展"}"#)
    }
    let retryController = retryLog.controller()
    retryController.noteWake()
    #expect(await eventually { attempt == 3 && retryLog.active == 0 })
    #expect(retryLog.calls.filter { $0.first == "DisplayManager" } == Array(repeating: ["DisplayManager", "reconcile", "--layout-only"], count: 3))
    #expect(retryLog.delays == [250, 250, 750])
    retryController.stop()
}
