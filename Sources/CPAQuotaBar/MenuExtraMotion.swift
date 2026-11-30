import AppKit
import ApplicationServices
import Darwin

@MainActor
final class MenuExtraMotion {
    private let catalog: MenuExtraCatalog
    private static var inProgress = false
    private static let pageEventTag = Int64.random(in: 1...Int64.max)

    init(catalog: MenuExtraCatalog) { self.catalog = catalog }

    func move(_ item: MenuExtraWindow, relativeTo target: MenuExtraWindow, before: Bool) async throws {
        try await reorder(item, relativeTo: target, before: before, fromPage: false)
    }

    func moveFromPage(_ item: MenuExtraWindow, relativeTo target: MenuExtraWindow, before: Bool) async throws {
        try await reorder(item, relativeTo: target, before: before, fromPage: true)
    }

    static func isPageReorderEvent(_ event: NSEvent) -> Bool {
        event.cgEvent?.getIntegerValueField(.eventSourceUserData) == pageEventTag
    }

    private func reorder(_ item: MenuExtraWindow, relativeTo target: MenuExtraWindow, before: Bool, fromPage: Bool) async throws {
        try begin(allowRelease: fromPage)
        defer { Self.inProgress = false }
        let page = fromPage ? try await Self.waitForPageRelease(sample: Self.pageInput, sleep: Self.sleep) : nil
        let rows = try await revealedLayout(for: [item, target])
        let source = try Self.resolve(item, in: rows, requireMovable: true)
        let anchor = try Self.resolve(target, in: rows)
        guard source.key != anchor.key else { throw MotionFailure.invalidTarget }
        let displays = Self.displayBounds
        let sourceDisplay = try Self.display(for: source, on: displays)
        guard try Self.display(for: anchor, on: displays) == sourceDisplay else { throw MotionFailure.invalidTarget }
        if let page {
            guard page.focus?.display == sourceDisplay else { throw MotionFailure.invalidTarget }
            try page.check(Self.pageInput(), at: page.point)
        }
        let windows = Self.windowList()
        let sourceWindow = try destination(for: source, on: sourceDisplay, windows: windows)
        let anchorWindow = try destination(for: anchor, on: sourceDisplay, windows: windows)
        let sourceHit = try hit(source, at: source.frame.center, requireEnabled: fromPage)
        let anchorHit = try hit(anchor, at: anchor.frame.center, requireEnabled: fromPage)
        if Self.placed(source, beside: anchor, before: before, in: rows, display: sourceDisplay) { return }
        let start = sourceHit.center
        let inset = min(fromPage ? 2 : 3, anchorHit.width / 4)
        let end = CGPoint(x: before ? anchorHit.minX + inset : anchorHit.maxX - inset, y: anchorHit.midY)
        _ = try hit(source, at: start, requireEnabled: fromPage)
        _ = try hit(anchor, at: end, requireEnabled: fromPage)
        if let page {
            guard CGPreflightPostEventAccess(), AXIsProcessTrusted() else { throw MotionFailure.access }
            let drag = try PageDrag(from: start, to: end, source: sourceWindow, target: anchorWindow)
            try await drag.deliver(from: page, sample: Self.pageInput, sleep: Self.sleep,
                                   post: { $0.post(tap: .cgSessionEventTap) }, restore: { CGWarpMouseCursorPosition($0) })
        } else {
            try await gesture(from: start, to: end, source: sourceWindow, target: anchorWindow, drag: true)
        }

        let deadline = ContinuousClock.now + .milliseconds(1000)
        var confirmed = false
        repeat {
            try await Task.sleep(for: .milliseconds(45))
            let current = catalog.snapshot()
            let moved = try Self.resolve(item, in: current)
            let other = try Self.resolve(target, in: current)
            let inPlace = Self.placed(moved, beside: other, before: before, in: current, display: sourceDisplay)
            if confirmed && inPlace { return }
            confirmed = inPlace
        } while ContinuousClock.now < deadline
        throw MotionFailure.order
    }

    func click(_ item: MenuExtraWindow) async throws {
        try begin()
        defer { Self.inProgress = false }
        let rows = try await revealedLayout(for: [item])
        let current = try Self.resolve(item, in: rows)
        guard !current.isDivider else { throw MotionFailure.invalidTarget }
        let screen = try Self.display(for: current, on: Self.displayBounds)
        let point = try hit(current, at: current.frame.center).center
        guard CGPreflightPostEventAccess(), Self.setWindowLocation != nil,
              let window = try? destination(for: current, on: screen, windows: Self.windowList()) else {
            guard catalog.press(current) else { throw MotionFailure.pressUnconfirmed }
            return
        }
        _ = try hit(current, at: point)
        try await gesture(from: point, to: point, source: window, target: window, drag: false)
    }

    private func begin(allowRelease: Bool = false) throws {
        try Task.checkCancellation()
        guard AXIsProcessTrusted() else { throw MotionFailure.access }
        guard !Self.inProgress, allowRelease || !Self.buttonHeld else { throw MotionFailure.busy }
        Self.inProgress = true
    }

    private static var buttonHeld: Bool {
        [CGMouseButton.left, .right, .center].contains { CGEventSource.buttonState(.hidSystemState, button: $0) }
    }

    private func revealedLayout(for needed: [MenuExtraWindow]) async throws -> [MenuExtraWindow] {
        let deadline = ContinuousClock.now + .milliseconds(550)
        var seenDividers = Set<String>()
        while true {
            try Task.checkCancellation()
            guard AXIsProcessTrusted() else { throw MotionFailure.access }
            let rows = catalog.snapshot()
            do {
                try Self.validateReveal(rows, for: needed, on: Self.displayBounds, seenDividers: &seenDividers)
                return rows
            } catch {
                if ContinuousClock.now >= deadline { throw error }
            }
            try await Task.sleep(for: .milliseconds(55))
        }
    }

    static func validateReveal(_ rows: [MenuExtraWindow], for requested: [MenuExtraWindow], on displays: [CGRect],
                               seenDividers: inout Set<String>) throws {
        let dividers = rows.filter(\.isDivider)
        seenDividers.formUnion(dividers.map(\.key))
        let exposed = dividers.filter { divider in displays.contains { visible(divider, on: $0) } }
        guard seenDividers.isSubset(of: exposed.map(\.key)) else { throw MotionFailure.hidden }
        for item in requested { _ = try display(for: resolve(item, in: rows), on: displays) }
    }

    static func resolve(_ expected: MenuExtraWindow, in rows: [MenuExtraWindow], requireMovable: Bool = false) throws -> MenuExtraWindow {
        let matches = rows.filter { $0.key == expected.key }
        guard matches.count == 1, let current = matches.first, current.pid > 0, current.sourcePID > 0, current.pid == expected.pid,
              current.sourcePID == expected.sourcePID, current.bundleID == expected.bundleID,
              current.windowID == expected.windowID, current.isDivider == expected.isDivider,
              expected.appKitWindowNumber == nil || current.appKitWindowNumber == expected.appKitWindowNumber
        else { throw MotionFailure.stale }
        if requireMovable {
            let allowed = current.isDivider ? current.sourcePID == getpid() : current.movable
            guard expected.movable && allowed else { throw MotionFailure.locked }
        }
        return current
    }

    static func placed(_ item: MenuExtraWindow, beside target: MenuExtraWindow, before: Bool,
                       in rows: [MenuExtraWindow], display: CGRect) -> Bool {
        let left = before ? item : target
        let right = before ? target : item
        guard left.key != right.key, visible(left, on: display), visible(right, on: display),
              left.frame.midX < right.frame.midX, left.frame.maxX <= right.frame.minX + 2,
              left.frame.minY < right.frame.maxY, right.frame.minY < left.frame.maxY else { return false }
        return !rows.contains {
            $0.key != left.key && $0.key != right.key && $0.isOnScreen && !$0.frame.isEmpty &&
                display.contains($0.frame.center) && $0.frame.minY < min(left.frame.maxY, right.frame.maxY) &&
                $0.frame.maxY > max(left.frame.minY, right.frame.minY) &&
                $0.frame.midX > left.frame.midX && $0.frame.midX < right.frame.midX
        }
    }

    private static func visible(_ item: MenuExtraWindow, on display: CGRect) -> Bool {
        let frame = item.frame
        return item.isOnScreen && !frame.isEmpty && frame.origin.x.isFinite && frame.origin.y.isFinite &&
            frame.width.isFinite && frame.height.isFinite && display.contains(frame) && frame.minY - display.minY < frame.height + 4 &&
            (!item.isDivider || frame.width < 160)
    }

    private static var displayBounds: [CGRect] {
        NSScreen.screens.compactMap { screen in
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            return CGDisplayBounds(id.uint32Value)
        }
    }

    private static func display(for row: MenuExtraWindow, on displays: [CGRect]) throws -> CGRect {
        guard let display = displays.first(where: { visible(row, on: $0) }) else { throw MotionFailure.hidden }
        return display
    }

    private func hit(_ row: MenuExtraWindow, at point: CGPoint, requireEnabled: Bool = false) throws -> CGRect {
        var element: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &element) == .success,
              let element else { throw MotionFailure.stale }
        var pid: pid_t = 0
        var rawPosition: CFTypeRef?
        var rawSize: CFTypeRef?
        var position = CGPoint.zero
        var size = CGSize.zero
        guard AXUIElementGetPid(element, &pid) == .success, pid == row.sourcePID,
              AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &rawPosition) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &rawSize) == .success,
              let rawPosition, CFGetTypeID(rawPosition) == AXValueGetTypeID(),
              let rawSize, CFGetTypeID(rawSize) == AXValueGetTypeID(),
              AXValueGetValue(rawPosition as! AXValue, .cgPoint, &position),
              AXValueGetValue(rawSize as! AXValue, .cgSize, &size) else { throw MotionFailure.stale }
        var enabled: Bool?
        if requireEnabled {
            var value: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, kAXEnabledAttribute as CFString, &value) == .success { enabled = value as? Bool }
        }
        return try Self.hitRegion(for: row, at: point, actual: CGRect(origin: position, size: size), requireEnabled: requireEnabled, enabled: enabled)
    }

    static func hitRegion(for row: MenuExtraWindow, at point: CGPoint, actual: CGRect, requireEnabled: Bool, enabled: Bool?) throws -> CGRect {
        let overlap = actual.intersection(row.frame)
        guard actual.width <= row.frame.width + 6, actual.height <= row.frame.height + 8,
              overlap.contains(point), overlap.contains(row.frame.center) else { throw MotionFailure.stale }
        guard !requireEnabled || enabled == true else { throw MotionFailure.disabled }
        return overlap
    }

    private static func windowList() -> [[String: Any]] {
        CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    }

    private func destination(for row: MenuExtraWindow, on display: CGRect, windows: [[String: Any]]) throws -> Destination {
        let owner = NSRunningApplication(processIdentifier: row.pid)?.bundleIdentifier
        return try Destination(row, on: display, windows: windows, ownerBundleID: owner)
    }

    struct Destination {
        let pid: pid_t
        let id: CGWindowID
        let frame: CGRect

        init(_ row: MenuExtraWindow, on display: CGRect, windows: [[String: Any]], ownerBundleID: String?) throws {
            let hosted = row.windowID == kCGNullWindowID
            guard row.pid > 0, !hosted || ownerBundleID == "com.apple.MenuBarAgent" else { throw MotionFailure.stale }
            let matches = windows.compactMap { record -> (CGWindowID, CGRect)? in
                guard record[kCGWindowOwnerPID as String] as? pid_t == row.pid,
                      let id = record[kCGWindowNumber as String] as? CGWindowID, id != 0,
                      let bounds = record[kCGWindowBounds as String] as? NSDictionary,
                      let frame = CGRect(dictionaryRepresentation: bounds), frame.contains(row.frame.center),
                      let layer = record[kCGWindowLayer as String] as? Int else { return nil }
                if hosted {
                    guard layer == Int(CGWindowLevelForKey(.mainMenuWindow)), abs(frame.width - display.width) < 4,
                          abs(frame.minX - display.minX) < 2, abs(frame.minY - display.minY) < 3,
                          frame.contains(row.frame) else { return nil }
                } else {
                    guard id == row.windowID, layer == Int(CGWindowLevelForKey(.statusWindow)),
                          record[kCGWindowIsOnscreen as String] as? Bool == true,
                          abs(frame.midX - row.frame.midX) < 3, abs(frame.width - row.frame.width) < 4,
                          abs(frame.midY - row.frame.midY) < 4, abs(frame.height - row.frame.height) < 8 else { return nil }
                }
                return (id, frame)
            }
            guard matches.count == 1, let match = matches.first else { throw MotionFailure.stale }
            pid = row.pid
            (id, frame) = match
        }
    }

    private typealias SetWindowLocation = @convention(c) (CGEvent, CGPoint) -> Void
    private static let setWindowLocation: SetWindowLocation? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGEventSetWindowLocation").map {
        unsafeBitCast($0, to: SetWindowLocation.self)
    }

    private func gesture(from start: CGPoint, to end: CGPoint, source: Destination, target: Destination, drag: Bool) async throws {
        try Task.checkCancellation()
        guard CGPreflightPostEventAccess() else { throw MotionFailure.access }
        guard !Self.buttonHeld else { throw MotionFailure.busy }
        guard let setLocal = Self.setWindowLocation else { throw MotionFailure.events }
        let number = Int.random(in: 1...Int(Int16.max))
        func event(_ type: NSEvent.EventType, at point: CGPoint, to destination: Destination, previous: CGPoint) throws -> CGEvent {
            let local = CGPoint(x: point.x - destination.frame.minX, y: point.y - destination.frame.minY)
            guard let quartz = NSEvent.mouseEvent(with: type, location: NSPoint(x: local.x, y: destination.frame.height - local.y),
                                                  modifierFlags: drag ? .command : [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: Int(destination.id), context: nil, eventNumber: number,
                                                  clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)?.cgEvent else { throw MotionFailure.events }
            quartz.location = point
            setLocal(quartz, local)
            quartz.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(destination.pid))
            quartz.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(destination.id))
            quartz.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(destination.id))
            quartz.setDoubleValueField(.mouseEventDeltaX, value: point.x - previous.x)
            quartz.setDoubleValueField(.mouseEventDeltaY, value: point.y - previous.y)
            return quartz
        }
        let down = try event(.leftMouseDown, at: start, to: source, previous: start)
        let release = try event(.leftMouseUp, at: start, to: source, previous: start)
        let up = try event(.leftMouseUp, at: end, to: source, previous: end)
        up.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(target.id))
        up.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(target.id))
        var previous = start
        var path: [CGEvent] = []
        if drag {
            for point in Self.dragPoints(from: start, to: end) {
                path.append(try event(.leftMouseDragged, at: point, to: source, previous: previous))
                previous = point
            }
        }
        var released = false
        defer { if !released { release.postToPid(source.pid) } }
        down.postToPid(source.pid)
        try await Task.sleep(for: .milliseconds(40))
        for step in path {
            guard !Self.buttonHeld else { throw MotionFailure.busy }
            step.timestamp = DispatchTime.now().uptimeNanoseconds
            step.postToPid(source.pid)
            try await Task.sleep(for: .milliseconds(20))
        }
        up.timestamp = DispatchTime.now().uptimeNanoseconds
        up.postToPid(source.pid)
        released = true
    }

    private static func dragPoints(from start: CGPoint, to end: CGPoint) -> [CGPoint] {
        (1...8).map { step in
            let fraction = CGFloat(step) / 8
            return CGPoint(x: start.x + (end.x - start.x) * fraction, y: start.y + (end.y - start.y) * fraction)
        }
    }
}

extension MenuExtraMotion {
    struct PageFocus: Equatable {
        let windowNumber: Int
        let frontmostPID: pid_t
        let screenID: CGDirectDisplayID
        let display: CGRect
    }

    struct PageInput {
        let focus: PageFocus?
        let point: CGPoint?
        let buttons: Int
        let hardwareActivity: UInt64
        let leftReleases: UInt32
        let sessionReleases: UInt32
        let sessionLeftDown: Bool

        static func samePoint(_ first: CGPoint?, _ second: CGPoint?) -> Bool {
            guard let first, let second else { return false }
            return abs(first.x - second.x) <= 1.0 / 256 && abs(first.y - second.y) <= 1.0 / 256
        }

        func uninterrupted(_ next: Self) throws {
            guard let focus, next.focus == focus else { throw MotionFailure.foreground }
            guard next.buttons == 0, next.hardwareActivity == hardwareActivity, next.leftReleases == leftReleases,
                  let point = next.point, focus.display.contains(point) else { throw MotionFailure.busy }
        }

        func check(_ next: Self, at expected: CGPoint?) throws {
            try uninterrupted(next)
            guard Self.samePoint(next.point, expected) else { throw MotionFailure.busy }
        }
    }

    private static func pageFocus() -> PageFocus? {
        guard let window = NSApp?.keyWindow ?? NSApp?.windows.first(where: \.isKeyWindow),
              window.isKeyWindow, window.isVisible, window.isOnActiveSpace,
              !window.isMiniaturized, !window.ignoresMouseEvents, window.occlusionState.contains(.visible),
              let front = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              front == getpid() || (window is NSPanel && window.styleMask.contains(.nonactivatingPanel)),
              let number = window.screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        else { return nil }
        return PageFocus(windowNumber: window.windowNumber, frontmostPID: front, screenID: number.uint32Value,
                         display: CGDisplayBounds(number.uint32Value))
    }

    private static let activityTypes: [CGEventType] = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
        .leftMouseDown, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp,
        .scrollWheel, .tabletPointer, .tabletProximity, .keyDown, .keyUp, .flagsChanged]

    private static func pageInput() -> PageInput {
        let focus = pageFocus()
        var buttons = NSEvent.pressedMouseButtons & ~1
        for button in [CGMouseButton.left, .right, .center] where CGEventSource.buttonState(.hidSystemState, button: button) {
            buttons |= 1 << Int(button.rawValue)
        }
        let activity = activityTypes.reduce(UInt64(0)) { $0 + UInt64(CGEventSource.counterForEventType(.hidSystemState, eventType: $1)) }
        return PageInput(focus: focus, point: CGEvent(source: nil)?.location, buttons: buttons, hardwareActivity: activity,
                         leftReleases: CGEventSource.counterForEventType(.hidSystemState, eventType: .leftMouseUp),
                         sessionReleases: CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseUp),
                         sessionLeftDown: CGEventSource.buttonState(.combinedSessionState, button: .left))
    }

    private static func sleep(_ milliseconds: Int) async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(milliseconds)) { continuation.resume() }
        }
    }

    static func waitForPageRelease(sample: () -> PageInput, sleep: (Int) async -> Void) async throws -> PageInput {
        let initial = sample()
        guard let focus = initial.focus, let point = initial.point, focus.display.contains(point) else { throw MotionFailure.foreground }
        guard initial.buttons == 0 || initial.buttons == 1 else { throw MotionFailure.busy }
        let waitingForRelease = initial.buttons == 1 || initial.sessionLeftDown
        var quiet = 0
        for _ in 0..<50 {
            try Task.checkCancellation()
            await sleep(10)
            let current = sample()
            guard current.focus == focus else { throw MotionFailure.foreground }
            let releases = current.leftReleases &- initial.leftReleases
            guard current.hardwareActivity == initial.hardwareActivity, PageInput.samePoint(current.point, point),
                  releases == 0 || (waitingForRelease && releases == 1),
                  current.buttons == 0 || (waitingForRelease && current.buttons == 1) else { throw MotionFailure.busy }
            quiet = current.buttons == 0 && !current.sessionLeftDown ? quiet + 1 : 0
            if quiet == 7 { try Task.checkCancellation(); return current }
        }
        throw MotionFailure.busy
    }

    @MainActor struct PageDrag {
        private let down: CGEvent
        private let steps: [CGEvent]
        private let up: CGEvent
        private let abortUp: CGEvent

        init(from start: CGPoint, to end: CGPoint, source: Destination, target: Destination) throws {
            guard let events = CGEventSource(stateID: .privateState) else { throw MotionFailure.events }
            events.localEventsSuppressionInterval = 0
            let permitted: CGEventFilterMask = [.permitLocalMouseEvents, .permitLocalKeyboardEvents, .permitSystemDefinedEvents]
            events.setLocalEventsFilterDuringSuppressionState(permitted, state: .eventSuppressionStateRemoteMouseDrag)
            events.setLocalEventsFilterDuringSuppressionState(permitted, state: .eventSuppressionStateSuppressionInterval)
            events.userData = MenuExtraMotion.pageEventTag
            let number = Int64.random(in: 200...30000)
            func event(_ type: CGEventType, at point: CGPoint, previous: CGPoint, window: CGWindowID) throws -> CGEvent {
                guard let event = CGEvent(mouseEventSource: events, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
                else { throw MotionFailure.events }
                event.flags = .maskCommand
                event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(source.pid))
                event.setIntegerValueField(.mouseEventNumber, value: number)
                event.setIntegerValueField(.mouseEventClickState, value: 1)
                event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window))
                event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window))
                event.setDoubleValueField(.mouseEventPressure, value: type == .leftMouseUp ? 0 : 1)
                event.setIntegerValueField(.mouseEventDeltaX, value: Int64(point.x - previous.x))
                event.setIntegerValueField(.mouseEventDeltaY, value: Int64(point.y - previous.y))
                return event
            }
            down = try event(.leftMouseDown, at: start, previous: start, window: source.id)
            var previous = start
            steps = try MenuExtraMotion.dragPoints(from: start, to: end).map { point in
                defer { previous = point }
                return try event(.leftMouseDragged, at: point, previous: previous, window: source.id)
            }
            up = try event(.leftMouseUp, at: end, previous: end, window: target.id)
            abortUp = try event(.leftMouseUp, at: start, previous: start, window: source.id)
            abortUp.setIntegerValueField(.mouseEventClickState, value: 0)
        }

        func deliver(from initial: PageInput, sample: () -> PageInput, sleep: (Int) async -> Void,
                     post: (CGEvent) -> Void, restore: (CGPoint) -> CGError) async throws {
            try Task.checkCancellation()
            guard let original = initial.point, let display = initial.focus?.display,
                  display.contains(down.location), display.contains(up.location) else { throw MotionFailure.invalidTarget }
            try initial.check(sample(), at: original)

            func send(_ event: CGEvent) {
                event.timestamp = DispatchTime.now().uptimeNanoseconds
                post(event)
            }
            func waitForPointer(at point: CGPoint, from previous: CGPoint, ticks: Int, interval: Int) async throws {
                var arrived = false
                for _ in 0..<ticks {
                    await sleep(interval)
                    let current = sample()
                    try initial.uninterrupted(current)
                    let atPoint = PageInput.samePoint(current.point, point)
                    guard atPoint || (!arrived && PageInput.samePoint(current.point, previous)) else { throw MotionFailure.busy }
                    arrived = atPoint
                    try Task.checkCancellation()
                }
                guard arrived else { throw MotionFailure.pointer }
            }

            var previous = original
            var last = down.location
            var failure: Error?
            send(down)
            do {
                try await waitForPointer(at: last, from: original, ticks: 7, interval: 10)
                for step in steps {
                    try initial.check(sample(), at: last)
                    try Task.checkCancellation()
                    previous = last
                    last = step.location
                    send(step)
                    try await waitForPointer(at: last, from: previous, ticks: 2, interval: 13)
                }
            } catch { failure = error }

            let beforeUp = sample()
            if failure == nil {
                do { try initial.check(beforeUp, at: last); try Task.checkCancellation() }
                catch { failure = error }
            }
            let releasePoint: CGPoint
            if failure == nil {
                releasePoint = last
                send(up)
            } else {
                releasePoint = beforeUp.point ?? last
                abortUp.location = releasePoint
                send(abortUp)
            }

            let ownedPoint = PageInput.samePoint(releasePoint, last) || PageInput.samePoint(releasePoint, previous)
            if ownedPoint, (failure == nil || failure is CancellationError), (try? initial.check(beforeUp, at: releasePoint)) != nil {
                var acknowledged = false
                var releasedSamples = 0
                for _ in 0..<16 {
                    let current = sample()
                    guard (try? initial.check(current, at: releasePoint)) != nil else { break }
                    releasedSamples = current.sessionLeftDown ? 0 : releasedSamples + 1
                    if releasedSamples > 0 && (current.sessionReleases != beforeUp.sessionReleases || beforeUp.sessionLeftDown || releasedSamples >= 5) {
                        acknowledged = true
                        if !PageInput.samePoint(original, releasePoint), restore(original) != .success { throw MotionFailure.pointer }
                        break
                    }
                    await sleep(8)
                }
                if !acknowledged, (try? initial.check(sample(), at: releasePoint)) != nil, failure == nil { throw MotionFailure.pointer }
            }
            if let failure { throw failure }
            try Task.checkCancellation()
        }
    }
}

private extension CGRect {
    var center: CGPoint { CGPoint(x: midX, y: midY) }
}

private enum MotionFailure: LocalizedError {
    case access, busy, locked, disabled, foreground, stale, hidden, invalidTarget, events, pressUnconfirmed, pointer, order

    var errorDescription: String? {
        switch self {
        case .access: "请在系统设置中允许 Super Dashboard 使用辅助功能后重试。"
        case .busy: "请松开鼠标并等待当前菜单栏操作完成。"
        case .locked: "此菜单栏项目不支持移动。"
        case .disabled: "未能确认这个菜单栏项目已启用。"
        case .foreground: "请在当前屏幕的菜单栏管理页面上操作。"
        case .stale: "菜单栏项目或所属窗口已变化，请刷新后重试。"
        case .hidden: "请展开收纳区，并等待菜单栏图标完整显示。"
        case .invalidTarget: "请选择同一菜单栏上的另一个项目。"
        case .events: "无法向此菜单栏窗口发送鼠标事件。"
        case .pressUnconfirmed: "未能确认菜单栏项目是否已响应点击。"
        case .pointer: "未能确认菜单栏拖动的指针位置或鼠标释放状态。"
        case .order: "macOS 未将图标放到指定位置，已停止移动。"
        }
    }
}
