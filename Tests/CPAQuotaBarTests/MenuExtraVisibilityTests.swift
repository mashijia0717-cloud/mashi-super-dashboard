import AppKit
import Testing
@testable import CPAQuotaBar

@MainActor
private final class FixtureVisibilityBackend: MenuExtraVisibilityBackend {
    var accessReady = true
    var stored = true
    var switchOn = true
    var processes: Set<pid_t> = [832]
    var processQueryFails = false
    var hosted = 1
    var visible = 1
    var agent: pid_t = 413
    var rejectBeforePress = false
    var didPress: ((Bool) -> Void)?
    var presses = [Bool]()
    var requests = 0
    var opens = 0
    var cleanups = 0
    var uiReads = 0
    var fileReads = 0
    var barReads = 0

    func requestAccess() { requests += 1 }
    func allowed(_ bundleID: String) throws -> Bool { fileReads += 1; return stored }
    func owners(_ bundleID: String) throws -> Set<pid_t> {
        if processQueryFails { throw MenuExtraVisibilityError.observation }
        return processes
    }
    func observe(_ owners: Set<pid_t>) throws -> MenuExtraBarReading {
        barReads += 1
        return MenuExtraBarReading(agent: agent, displays: [7], anchors: [91], hostedItems: hosted, visibleItems: visible)
    }
    func openSettings() async throws { opens += 1 }
    func finishSettings() { cleanups += 1 }
    func targetSwitch(_ bundleID: String) throws -> MenuExtraSettingsSwitch {
        uiReads += 1
        let before = switchOn
        return MenuExtraSettingsSwitch(isOn: before) { willPress in
            guard !self.rejectBeforePress, self.switchOn == before else { throw MenuExtraVisibilityError.settings }
            willPress()
            self.switchOn.toggle()
            self.presses.append(self.switchOn)
            if let didPress = self.didPress { didPress(self.switchOn) }
            else {
                self.stored = self.switchOn
                self.hosted = self.switchOn ? 1 : 0
                self.visible = self.hosted
            }
        }
    }
}

@Suite @MainActor struct MenuExtraVisibilityTests {
    private let id = "dev.example.fixture"

    @Test func startupAndQueriesArePassive() throws {
        let fake = FixtureVisibilityBackend()
        let controller = MenuExtraVisibility(backend: fake, attempts: 3, pause: {})
        #expect(controller.accessReady)
        #expect(try controller.isAllowed(bundleID: id))
        #expect(fake.opens == 0 && fake.uiReads == 0 && fake.requests == 0 && fake.presses.isEmpty)
        for blocked in ["", "invalid", "dev..fixture", "Com.Apple.controlcenter", "com.apple", "com.local.CPAQuotaBar"] {
            #expect(throws: MenuExtraVisibilityError.target) { try controller.isAllowed(bundleID: blocked) }
        }
        #expect(fake.fileReads == 1)
    }

    @Test func liveTransitionWaitsForBothTheFileAndTheBar() async throws {
        let fake = FixtureVisibilityBackend()
        var waits = 0
        fake.didPress = { _ in }
        let controller = MenuExtraVisibility(backend: fake, attempts: 6) {
            waits += 1
            if waits == 1 { fake.stored = false }
            if waits == 2 { fake.hosted = 0; fake.visible = 0 }
        }
        try await controller.setAllowed(false, bundleID: id)
        #expect(waits == 3 && fake.presses == [false] && fake.cleanups == 1)
        fake.didPress = nil
        try await controller.setAllowed(true, bundleID: id)
        #expect(fake.presses == [false, true] && fake.visible == 1 && fake.cleanups == 2)
    }

    @Test func offlineReleaseReadsBothControlsTwiceEvenIfAlreadyOn() async throws {
        let fake = FixtureVisibilityBackend()
        fake.processes = []
        fake.stored = false
        fake.switchOn = false
        let controller = MenuExtraVisibility(backend: fake, attempts: 3, pause: {})
        try await controller.setAllowed(true, bundleID: id)
        let reads = (fake.fileReads, fake.uiReads)
        try await controller.setAllowed(true, bundleID: id)
        #expect(fake.presses == [true] && fake.barReads == 0)
        #expect(fake.fileReads - reads.0 >= 2 && fake.uiReads - reads.1 >= 2)
    }

    @Test func offlineReleaseRejectsOneSidedEvidenceAndUncertainExit() async {
        let fake = FixtureVisibilityBackend()
        fake.processes = []
        let controller = MenuExtraVisibility(backend: fake, attempts: 3, pause: {})
        fake.stored = false
        await #expect(throws: MenuExtraVisibilityError.unconfirmed) { try await controller.setAllowed(true, bundleID: id) }
        fake.stored = true
        fake.switchOn = false
        fake.didPress = { _ in fake.switchOn = false }
        await #expect(throws: MenuExtraVisibilityError.unconfirmed) { try await controller.setAllowed(true, bundleID: id) }
        #expect(fake.presses == [true])
        fake.switchOn = true
        fake.processQueryFails = true
        await #expect(throws: MenuExtraVisibilityError.unconfirmed) { try await controller.setAllowed(true, bundleID: id) }
        #expect(fake.presses == [true])
    }

    @Test func journalReleaseCanCorrectAnOffSwitchWhileTheFileStillSaysOn() async throws {
        let fake = FixtureVisibilityBackend()
        fake.processes = []
        fake.switchOn = false
        let controller = MenuExtraVisibility(backend: fake, attempts: 3, pause: {})
        try await controller.setAllowed(true, bundleID: id)
        #expect(fake.presses == [true] && fake.switchOn && fake.stored && fake.barReads == 0)
    }

    @Test func partiallyHiddenMultiItemOwnerDoesNotPass() async {
        let fake = FixtureVisibilityBackend()
        fake.hosted = 2
        fake.visible = 2
        fake.didPress = { allowed in
            fake.stored = allowed
            fake.hosted = allowed ? 2 : 1
            fake.visible = fake.hosted
        }
        let controller = MenuExtraVisibility(backend: fake, attempts: 3, pause: {})
        await #expect(throws: MenuExtraVisibilityError.unconfirmed) { try await controller.setAllowed(false, bundleID: id) }
        #expect(fake.presses == [false, true] && fake.visible == 2)
    }

    @Test func runningReleaseNeedsAVisibleItemEvenWithBothControlsOn() async {
        let fake = FixtureVisibilityBackend()
        fake.visible = 0
        let controller = MenuExtraVisibility(backend: fake, attempts: 3, pause: {})
        await #expect(throws: MenuExtraVisibilityError.unconfirmed) { try await controller.setAllowed(true, bundleID: id) }
        #expect(fake.presses.isEmpty)
    }

    @Test func hideRefusesAnAbsentOrUnobservedTarget() async {
        let fake = FixtureVisibilityBackend()
        fake.processes = []
        let controller = MenuExtraVisibility(backend: fake, attempts: 3, pause: {})
        await #expect(throws: MenuExtraVisibilityError.observation) { try await controller.setAllowed(false, bundleID: id) }
        fake.processes = [832]
        fake.visible = 0
        await #expect(throws: MenuExtraVisibilityError.observation) { try await controller.setAllowed(false, bundleID: id) }
        #expect(fake.presses.isEmpty)
    }

    @Test func hideThatLostItsProcessRestoresOnlyItsSwitch() async {
        let fake = FixtureVisibilityBackend()
        fake.didPress = { allowed in fake.stored = allowed; fake.processes = [] }
        let controller = MenuExtraVisibility(backend: fake, attempts: 3, pause: {})
        await #expect(throws: MenuExtraVisibilityError.unconfirmed) { try await controller.setAllowed(false, bundleID: id) }
        #expect(fake.presses == [false, true] && fake.stored && fake.cleanups == 1)
    }

    @Test func hideDoesNotAcceptAnOffscreenItemOrReplacementAgent() async {
        for agentChanged in [false, true] {
            let fake = FixtureVisibilityBackend()
            fake.didPress = { allowed in
                fake.stored = allowed
                fake.visible = allowed ? 1 : 0
                fake.hosted = agentChanged && !allowed ? 0 : 1
                if agentChanged { fake.agent = 414 }
            }
            let controller = MenuExtraVisibility(backend: fake, attempts: 3, pause: {})
            await #expect(throws: MenuExtraVisibilityError.unconfirmed) { try await controller.setAllowed(false, bundleID: id) }
            #expect(fake.presses == [false, true])
        }
    }

    @Test func preflightErrorsNeverTryACompensatingPress() async {
        let fake = FixtureVisibilityBackend()
        fake.rejectBeforePress = true
        let controller = MenuExtraVisibility(backend: fake, attempts: 2, pause: {})
        await #expect(throws: MenuExtraVisibilityError.settings) { try await controller.setAllowed(false, bundleID: id) }
        #expect(fake.opens == 1 && fake.cleanups == 1 && fake.presses.isEmpty)
    }

    @Test func cancellationAfterDispatchStillRestoresTheTarget() async {
        let fake = FixtureVisibilityBackend()
        fake.didPress = { allowed in
            fake.stored = allowed
            fake.hosted = allowed ? 1 : 0
            fake.visible = fake.hosted
            if !allowed { withUnsafeCurrentTask { $0?.cancel() } }
        }
        let controller = MenuExtraVisibility(backend: fake, attempts: 3, pause: {})
        let task = Task { try await controller.setAllowed(false, bundleID: id) }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(fake.presses == [false, true] && fake.stored && fake.cleanups == 1)
    }

    @Test func uncertainRestorationIsReportedToTheJournal() async {
        let fake = FixtureVisibilityBackend()
        fake.didPress = { _ in fake.stored = false }
        let controller = MenuExtraVisibility(backend: fake, attempts: 3, pause: {})
        await #expect(throws: MenuExtraVisibilityError.restoration) { try await controller.setAllowed(false, bundleID: id) }
        #expect(fake.presses == [false, true] && fake.cleanups == 1)
    }

    @Test func rowIdentityToleratesStalePeersAndRejectsTargetCollisions() throws {
        let names: [String: Set<String>] = [id: ["实例"], "old.app": [], "dev.other": ["Other"]]
        #expect(try MenuExtraNativeVisibility.rowIndex(for: id, names: names, labels: ["Unknown", "实例"]) == 1)
        #expect(throws: MenuExtraVisibilityError.ambiguous) {
            try MenuExtraNativeVisibility.rowIndex(for: id, names: names, labels: ["实例", "Other", "实例"])
        }
        #expect(throws: MenuExtraVisibilityError.ambiguous) {
            try MenuExtraNativeVisibility.rowIndex(for: id, names: [id: ["实例"], "dev.other": ["实例"]], labels: ["实例"])
        }
        #expect(throws: MenuExtraVisibilityError.target) {
            try MenuExtraNativeVisibility.rowIndex(for: id, names: names, labels: ["实例 Helper"])
        }
    }

    @Test func cleanupOnlyClosesAProvenNewWindow() {
        typealias Native = MenuExtraNativeVisibility
        #expect(Native.windowCleanup(for: 1, previous: [], current: [1], changedPane: false) == .close)
        #expect(Native.windowCleanup(for: 2, previous: [1], current: [1, 2], changedPane: false) == .close)
        #expect(Native.windowCleanup(for: 2, previous: [1], current: [2], changedPane: false) == .leave)
        #expect(Native.windowCleanup(for: 2, previous: [1], current: [1, 2, 3], changedPane: false) == .leave)
        #expect(Native.windowCleanup(for: 1, previous: [1], current: [1], changedPane: false) == .leave)
        #expect(Native.windowCleanup(for: 1, previous: [1], current: [1], changedPane: true) == .back)
        #expect(Native.windowCleanup(for: 1, previous: [1], current: [], changedPane: true) == .leave)
    }

    @Test func nativeRecordsRequireExactSourceAndTolerateUnknownUnrelatedRows() throws {
        let executable = URL(fileURLWithPath: "/Applications/Fixture.app/Contents/MacOS/Fixture")
        let owner = ["bundle": ["_0": id]], peer = ["bundle": ["_0": "dev.other"]]
        let source = ["adhocBinary": ["_0": ["relative": executable.absoluteString]]]
        func flag(_ rows: [Any]) throws -> Bool {
            let nested = try PropertyListSerialization.data(fromPropertyList: rows, format: .binary, options: 0)
            let data = try PropertyListSerialization.data(fromPropertyList: ["trackedApplications": nested], format: .binary, options: 0)
            return try MenuExtraTrackedApp.allowed(id, in: MenuExtraNativeVisibility.decode(data), executables: [executable])
        }
        func entry(_ location: Any, _ sources: [Any], _ allowed: Any) -> [String: Any] {
            ["location": location, "menuItemLocations": sources, "isAllowed": allowed]
        }
        let valid: [Any] = [owner, entry(owner, [source, owner], true)]
        #expect(try flag(valid + [["futureType": "gone"], ["obsolete": true]]))
        #expect(throws: MenuExtraVisibilityError.ambiguous) { try flag(valid + [peer, entry(peer, [source], true)]) }
        #expect(throws: MenuExtraVisibilityError.ambiguous) { try flag(valid + [peer, entry(owner, [], true)]) }
        #expect(throws: MenuExtraVisibilityError.ambiguous) { try flag(valid + valid) }
        #expect(throws: MenuExtraVisibilityError.ambiguous) { try flag([owner, entry(owner, [peer], true)]) }
        #expect(throws: MenuExtraVisibilityError.ambiguous) { try flag([owner, entry(owner, [source], 1)]) }
        #expect(throws: MenuExtraVisibilityError.unavailable) { try flag([owner]) }
    }
}
