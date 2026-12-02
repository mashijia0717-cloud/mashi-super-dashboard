import AppKit
import Testing
@testable import CPAQuotaBar

@Suite @MainActor struct MenuExtraMotionTests {
    private let display = CGRect(x: 0, y: 0, width: 800, height: 600)
    private let menuAgent = "com.apple.MenuBarAgent"

    private func row(_ key: String, x: CGFloat = 100, y: CGFloat = 0, width: CGFloat = 24,
                     pid: pid_t = 41, sourcePID: pid_t = 73, windowID: CGWindowID = 0,
                     bundle: String = "fixture.example", number: Int? = nil, kind: MenuExtraWindow.Kind = .item,
                     movable: Bool = true, shown: Bool = true) -> MenuExtraWindow {
        MenuExtraWindow(key: key, name: key, bundleID: bundle, pid: pid, windowID: windowID,
                        frame: CGRect(x: x, y: y, width: width, height: 22), movable: movable,
                        isOnScreen: shown, sourcePID: sourcePID, kind: kind, appKitWindowNumber: number)
    }

    private func window(_ id: CGWindowID, frame: CGRect, owner: pid_t = 41, level: CGWindowLevelKey = .statusWindow,
                        shown: Bool = true) -> [String: Any] {
        [kCGWindowNumber as String: id, kCGWindowOwnerPID as String: owner,
         kCGWindowBounds as String: frame.dictionaryRepresentation,
         kCGWindowLayer as String: Int(CGWindowLevelForKey(level)), kCGWindowIsOnscreen as String: shown]
    }

    @Test func hostedSiblingsShareWindowZeroAndResolveToTheirFreshFrames() throws {
        let old = row("first"), moved = row("first", x: 180), sibling = row("second")
        #expect(try MenuExtraMotion.resolve(old, in: [sibling, moved]) == moved)
        #expect(try MenuExtraMotion.resolve(sibling, in: [moved, sibling]) == sibling)
        #expect(throws: (any Error).self) { try MenuExtraMotion.resolve(old, in: [sibling]) }
        #expect(throws: (any Error).self) { try MenuExtraMotion.resolve(old, in: [old, moved]) }
    }

    @Test func reusedKeysCannotCrossHostSourceOrWindowIdentity() {
        let number = Int(UInt32.max) + 1
        let expected = row("icon", windowID: 25, number: number)
        let replacements = [row("icon", pid: 42, windowID: 25, number: number),
                            row("icon", sourcePID: 74, windowID: 25, number: number),
                            row("icon", windowID: 25, bundle: "other.example", number: number),
                            row("icon", windowID: 26, number: number), row("icon", windowID: 25),
                            row("icon", windowID: 25, number: number + 1)]
        for replacement in replacements {
            #expect(throws: (any Error).self) { try MenuExtraMotion.resolve(expected, in: [replacement]) }
        }
    }

    @Test func dividerMoveRequiresBothCallerOptInAndLocalOwnership() throws {
        let local = row("divider", sourcePID: getpid(), number: 90, kind: .divider, movable: false)
        let request = row("divider", sourcePID: getpid(), number: 90, kind: .divider)
        #expect(try MenuExtraMotion.resolve(request, in: [local], requireMovable: true) == local)
        #expect(try MenuExtraMotion.resolve(local, in: [local]) == local)
        #expect(throws: (any Error).self) { try MenuExtraMotion.resolve(local, in: [local], requireMovable: true) }
        let foreign = row("divider", sourcePID: getpid() + 1, kind: .divider)
        #expect(throws: (any Error).self) { try MenuExtraMotion.resolve(foreign, in: [foreign], requireMovable: true) }
        let fixed = row("fixed", sourcePID: getpid(), movable: false)
        let forged = row("fixed", sourcePID: getpid())
        #expect(throws: (any Error).self) { try MenuExtraMotion.resolve(forged, in: [fixed], requireMovable: true) }
    }

    @Test func beforeMeansQuartzLeftIncludingGapsAndNegativeDisplayOrigins() {
        let secondary = CGRect(x: -800, y: -120, width: 800, height: 600)
        let left = row("left", x: -360, y: -120), right = row("right", x: -324, y: -120)
        let hidden = row("hidden", x: -342, y: -120, shown: false)
        let rows = [right, row("otherScreen"), hidden, left]
        #expect(MenuExtraMotion.placed(left, beside: right, before: true, in: rows, display: secondary))
        #expect(MenuExtraMotion.placed(right, beside: left, before: false, in: rows, display: secondary))
        #expect(!MenuExtraMotion.placed(left, beside: right, before: false, in: rows, display: secondary))
        #expect(!MenuExtraMotion.placed(right, beside: left, before: true, in: rows, display: secondary))
    }

    @Test func interveningOverlappingOrIdenticalItemsCannotVerifyAPlacement() {
        let left = row("left"), right = row("right", x: 170), middle = row("middle", x: 135)
        let rows = [middle, right, left]
        #expect(!MenuExtraMotion.placed(left, beside: right, before: true, in: rows, display: display))
        #expect(!MenuExtraMotion.placed(right, beside: left, before: false, in: rows, display: display))
        let overlap = row("overlap", x: 112)
        #expect(!MenuExtraMotion.placed(left, beside: overlap, before: true, in: [left, overlap], display: display))
        #expect(!MenuExtraMotion.placed(left, beside: left, before: true, in: rows, display: display))
    }

    @Test func wideDividerMustReappearNarrowBeforeAnotherItemCanBeUsed() throws {
        let item = row("icon"), narrow = row("divider", x: 150, width: 14, kind: .divider)
        let wide = row("divider", x: -9836, width: 10000, kind: .divider)
        let hidden = row("divider", x: 150, width: 14, kind: .divider, shown: false)
        var seen = Set<String>()
        for rows in [[item, wide], [item], [item, hidden]] {
            #expect(throws: (any Error).self) {
                try MenuExtraMotion.validateReveal(rows, for: [item], on: [display], seenDividers: &seen)
            }
        }
        try MenuExtraMotion.validateReveal([item, narrow], for: [item, wide], on: [display], seenDividers: &seen)
        #expect(try MenuExtraMotion.resolve(wide, in: [narrow]) == narrow)
    }

    @Test func placementRejectsHiddenClippedEmptyAndOffBarFrames() {
        let anchor = row("anchor", x: 770)
        for invalid in [row("icon", x: -5), row("icon", x: 805), row("icon", y: 80), row("icon", width: 0),
                        row("icon", shown: false), row("icon", width: 200, kind: .divider)] {
            #expect(!MenuExtraMotion.placed(invalid, beside: anchor, before: true, in: [invalid, anchor], display: display))
            var seen = Set<String>()
            #expect(throws: (any Error).self) {
                try MenuExtraMotion.validateReveal([invalid], for: [invalid], on: [display], seenDividers: &seen)
            }
        }
    }

    @Test func positiveWindowIDRequiresItsExactVisibleStatusWindow() throws {
        let anchor = row("anchor", windowID: 71)
        let correct = window(71, frame: anchor.frame)
        let neighbor = window(72, frame: anchor.frame)
        let destination = try MenuExtraMotion.Destination(anchor, on: display, windows: [neighbor, correct], ownerBundleID: menuAgent)
        #expect(destination.id == 71 && destination.pid == anchor.pid && destination.frame == anchor.frame)
        for invalid in [neighbor, window(71, frame: anchor.frame, owner: 74), window(71, frame: anchor.frame, shown: false),
                        window(71, frame: anchor.frame.offsetBy(dx: 6, dy: 0)), window(71, frame: display, level: .mainMenuWindow)] {
            #expect(throws: (any Error).self) {
                try MenuExtraMotion.Destination(anchor, on: display, windows: [invalid], ownerBundleID: menuAgent)
            }
        }
    }

    @Test func hostedWindowRequiresOneMatchingMenuBarForItsOwnerAndDisplay() throws {
        let item = row("hosted"), bar = CGRect(x: 0, y: 0, width: display.width, height: 24)
        let correct = window(80, frame: bar, level: .mainMenuWindow)
        let otherScreen = window(81, frame: bar.offsetBy(dx: display.width, dy: 0), level: .mainMenuWindow)
        let otherOwner = window(82, frame: bar, owner: 42, level: .mainMenuWindow)
        let destination = try MenuExtraMotion.Destination(item, on: display, windows: [otherScreen, otherOwner, correct], ownerBundleID: menuAgent)
        #expect(destination.id == 80 && destination.pid == item.pid && destination.frame == bar)
        #expect(throws: (any Error).self) {
            try MenuExtraMotion.Destination(item, on: display, windows: [correct], ownerBundleID: item.bundleID)
        }
        for invalid in [[otherScreen, otherOwner], [correct, window(83, frame: bar, level: .mainMenuWindow)]] {
            #expect(throws: (any Error).self) {
                try MenuExtraMotion.Destination(item, on: display, windows: invalid, ownerBundleID: menuAgent)
            }
        }
    }

    @Test func pageRequiresAnEnabledAXHitInsideTheChosenNativeSlot() throws {
        let item = row("source"), point = CGPoint(x: 112, y: 11)
        let button = item.frame.insetBy(dx: 2, dy: 1)
        #expect(try MenuExtraMotion.hitRegion(for: item, at: point, actual: button, requireEnabled: true, enabled: true) == button)
        for enabled in [false, nil] as [Bool?] {
            #expect(throws: (any Error).self) {
                try MenuExtraMotion.hitRegion(for: item, at: point, actual: button, requireEnabled: true, enabled: enabled)
            }
        }
        #expect(throws: (any Error).self) {
            try MenuExtraMotion.hitRegion(for: item, at: point, actual: button.offsetBy(dx: 22, dy: 0), requireEnabled: true, enabled: true)
        }
    }

    @MainActor private final class PageFixture {
        static let screen = CGRect(x: 0, y: 0, width: 1600, height: 900)
        let original = CGPoint(x: 556.74609375, y: 622.7734375)
        var focus: MenuExtraMotion.PageFocus? = .init(windowNumber: 18, frontmostPID: 22, screenID: 3, display: screen)
        var point: CGPoint?
        var buttons = 0
        var hardware: UInt64 = 4
        var leftUps: UInt32 = 2
        var sessionUps: UInt32 = 3
        var sessionDown = false
        var acknowledgeUp = true
        var elapsed = 0
        var sent = [CGEvent]()
        var sentAt = [Int]()
        var restored = [CGPoint]()

        init() { point = original }

        func sample() -> MenuExtraMotion.PageInput {
            .init(focus: focus, point: point, buttons: buttons, hardwareActivity: hardware,
                  leftReleases: leftUps, sessionReleases: sessionUps, sessionLeftDown: sessionDown)
        }

        func receive(_ event: CGEvent) {
            sent.append(event)
            sentAt.append(elapsed)
            point = event.location
            if event.type == .leftMouseDown { sessionDown = true }
            if event.type == .leftMouseUp && acknowledgeUp { sessionDown = false; sessionUps &+= 1 }
        }

        func restore(_ position: CGPoint) -> CGError {
            restored.append(position)
            point = position
            return .success
        }
    }

    private func pageDrag(_ fixture: PageFixture, atStart: (() -> Void)? = nil,
                          duringWait: (() -> Void)? = nil, afterPost: ((CGEvent) -> Void)? = nil) async throws {
        let display = PageFixture.screen
        let records = [window(80, frame: CGRect(x: 0, y: 0, width: display.width, height: 32), level: .mainMenuWindow)]
        let source = try MenuExtraMotion.Destination(row("alpha", x: 1218, width: 36), on: display, windows: records, ownerBundleID: menuAgent)
        let target = try MenuExtraMotion.Destination(row("beta", x: 1168, width: 36), on: display, windows: records, ownerBundleID: menuAgent)
        let drag = try MenuExtraMotion.PageDrag(from: CGPoint(x: 1236, y: 15.5), to: CGPoint(x: 1170, y: 15.5), source: source, target: target)
        let initial = fixture.sample()
        atStart?()
        try await drag.deliver(from: initial, sample: fixture.sample, sleep: { milliseconds in
            fixture.elapsed += milliseconds
            duringWait?()
        }, post: { event in
            fixture.receive(event)
            afterPost?(event)
        }, restore: fixture.restore)
    }

    @Test func pageDragBuildsTheMeasuredCommandSequenceAndRestoresAfterRelease() async throws {
        let fixture = PageFixture()
        try await pageDrag(fixture)
        #expect(fixture.sent.map(\.type) == [.leftMouseDown] + Array(repeating: .leftMouseDragged, count: 8) + [.leftMouseUp])
        #expect(fixture.sentAt == [0, 70, 96, 122, 148, 174, 200, 226, 252, 278])
        #expect(fixture.sent.map { $0.location.x } == [1236, 1227.75, 1219.5, 1211.25, 1203, 1194.75, 1186.5, 1178.25, 1170, 1170])
        #expect(fixture.sent.allSatisfy { $0.flags == .maskCommand && $0.location.y == 15.5 })
        #expect(Set(fixture.sent.map { $0.getIntegerValueField(.mouseEventNumber) }).count == 1)
        #expect(fixture.sent.allSatisfy { $0.getIntegerValueField(.eventTargetUnixProcessID) == 41 &&
            $0.getIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent) == 80 })
        let down = try #require(fixture.sent.first.flatMap { NSEvent(cgEvent: $0) })
        #expect(MenuExtraMotion.isPageReorderEvent(down))
        #expect(fixture.restored == [fixture.original] && fixture.point == fixture.original)
    }

    @Test func pageWaitsForInitiatingLeftReleaseAndRejectsNewActivity() async throws {
        let fixture = PageFixture()
        fixture.buttons = 1
        fixture.sessionDown = true
        let ready = try await MenuExtraMotion.waitForPageRelease(sample: fixture.sample) { delay in
            fixture.elapsed += delay
            if fixture.elapsed == 30 { fixture.buttons = 0; fixture.sessionDown = false; fixture.leftUps &+= 1 }
        }
        #expect(ready.buttons == 0 && ready.leftReleases == 3 && fixture.elapsed >= 90)
        await #expect(throws: (any Error).self) {
            try await MenuExtraMotion.waitForPageRelease(sample: fixture.sample) { _ in fixture.hardware += 1 }
        }
        fixture.buttons = 2
        await #expect(throws: (any Error).self) { try await MenuExtraMotion.waitForPageRelease(sample: fixture.sample) { _ in } }
        #expect(fixture.sent.isEmpty)
    }

    @Test func pageRefusesToStartAfterFocusPointerOrButtonChanges() async {
        for scenario in ["focus", "button", "pointer", "screen"] {
            let fixture = PageFixture()
            await #expect(throws: (any Error).self) {
                try await pageDrag(fixture, atStart: {
                    switch scenario {
                    case "focus": fixture.focus = nil
                    case "button": fixture.buttons = 1
                    case "pointer": fixture.point = CGPoint(x: 701, y: 300)
                    default: fixture.focus = .init(windowNumber: 18, frontmostPID: 22, screenID: 4, display: PageFixture.screen)
                    }
                })
            }
            #expect(fixture.sent.isEmpty && fixture.restored.isEmpty)
        }
    }

    @Test func pageReleasesAtLivePointerAndYieldsToAnySupersedingInput() async {
        for scenario in ["pointer", "physicalRoundTrip", "button", "focus"] {
            let fixture = PageFixture()
            var interruptedAt: CGPoint?
            await #expect(throws: (any Error).self) {
                try await pageDrag(fixture, duringWait: {
                    guard fixture.sent.count == 2 else { return }
                    switch scenario {
                    case "pointer": fixture.point = CGPoint(x: 950, y: 340)
                    case "physicalRoundTrip": fixture.hardware += 1
                    case "button": fixture.buttons = 1
                    default: fixture.focus = nil
                    }
                    interruptedAt = fixture.point
                })
            }
            #expect(fixture.sent.map(\.type) == [.leftMouseDown, .leftMouseDragged, .leftMouseUp])
            #expect(fixture.sent.last?.location == interruptedAt && fixture.restored.isEmpty)
            #expect(fixture.sent.last?.getIntegerValueField(.mouseEventClickState) == 0)
        }
    }

    @Test func cancellingInFlightBalancesDownAndRestoresOnlyTheOwnedPoint() async {
        let fixture = PageFixture()
        let job = Task { @MainActor in
            try await pageDrag(fixture, duringWait: {
                if fixture.sent.count == 3 { withUnsafeCurrentTask { $0?.cancel() } }
            })
        }
        await #expect(throws: CancellationError.self) { try await job.value }
        #expect(fixture.sent.map(\.type) == [.leftMouseDown, .leftMouseDragged, .leftMouseDragged, .leftMouseUp])
        #expect(fixture.sent.last?.location == fixture.sent.dropLast().last?.location)
        #expect(fixture.restored == [fixture.original])
    }

    @Test func cancellationWhileAStepIsQueuedReleasesAtThePreviousOwnedPoint() async {
        let fixture = PageFixture()
        let job = Task { @MainActor in
            try await pageDrag(fixture, afterPost: { event in
                if event.type == .leftMouseDragged {
                    fixture.point = CGPoint(x: 1236, y: 15.5)
                    withUnsafeCurrentTask { $0?.cancel() }
                }
            })
        }
        await #expect(throws: CancellationError.self) { try await job.value }
        #expect(fixture.sent.map(\.type) == [.leftMouseDown, .leftMouseDragged, .leftMouseUp])
        #expect(fixture.sent.last?.location == CGPoint(x: 1236, y: 15.5))
        #expect(fixture.restored == [fixture.original])
    }

    @Test func restorationWaitsForMouseUpAndYieldsToLateHumanInput() async throws {
        for scenario in ["delayedAck", "releasedButtonOnly", "quietSession", "physicalRoundTrip", "pointer", "unacknowledged"] {
            let fixture = PageFixture()
            fixture.acknowledgeUp = false
            let latePointer = CGPoint(x: 625, y: 290)
            func perform() async throws {
                try await pageDrag(fixture, duringWait: {
                    guard fixture.sent.last?.type == .leftMouseUp else { return }
                    if scenario == "unacknowledged" { return }
                    fixture.sessionDown = false
                    if scenario != "releasedButtonOnly", scenario != "quietSession" { fixture.sessionUps &+= 1 }
                    if scenario == "physicalRoundTrip" { fixture.hardware += 1 }
                    if scenario == "pointer" { fixture.point = latePointer }
                }, afterPost: { _ in
                    if scenario == "quietSession" { fixture.sessionDown = false }
                })
            }
            if scenario == "unacknowledged" { await #expect(throws: (any Error).self) { try await perform() } }
            else { try await perform() }
            #expect(fixture.sent.filter { $0.type == .leftMouseUp }.count == 1)
            let shouldRestore = ["delayedAck", "releasedButtonOnly", "quietSession"].contains(scenario)
            #expect(fixture.restored == (shouldRestore ? [fixture.original] : []))
            if scenario == "quietSession" { #expect(fixture.elapsed >= 278 + 32) }
            if scenario == "pointer" { #expect(fixture.point == latePointer) }
        }
    }
}
