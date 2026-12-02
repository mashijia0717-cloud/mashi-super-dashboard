import AppKit
import Testing
@testable import CPAQuotaBar

@MainActor
private final class ExampleVisibility: MenuExtraAppVisibility {
    var accessReady = true
    var hidden: Set<String> = []
    var writes: [String] = []
    var refuse = false
    func requestAccess() { accessReady = true }
    func isAllowed(bundleID: String) throws -> Bool { !hidden.contains(bundleID) }
    func setAllowed(_ allowed: Bool, bundleID: String) async throws {
        if refuse && !allowed { throw CocoaError(.userCancelled) }
        writes.append("\(bundleID)=\(allowed)")
        if allowed { hidden.remove(bundleID) } else { hidden.insert(bundleID) }
    }
}

@MainActor
private final class ExampleMenuBar: MenuExtraSystem {
    var switches: ExampleVisibility?
    var appVisibility: MenuExtraAppVisibility? { switches }
    var sameApp = false
    func appIsRunning(_ bundle: String) -> Bool { order.contains { bundleID($0) == bundle } }
    private func bundleID(_ key: String) -> String { sameApp && key == "two" ? "example.one" : "example.\(key)" }
    var authorized = true
    var order = ["built-in", "one", "two", "clock"]
    var concealed = false
    var rejected: String?
    var keepExposed = false
    var clicked = [String]()
    var moves = [String]()
    var userArrangements = [String]()
    var windows = Set<CGWindowID>()
    var ids: [String: CGWindowID] = ["divider": 70, "built-in": 1, "one": 21, "two": 22, "clock": 23]
    var dividerKey: String? { order.contains("divider") ? "divider" : nil }

    func requestAccess() { authorized = true }
    func setDivider(concealed: Bool) {
        if dividerKey == nil { order.insert("divider", at: min(1, order.count)) }
        self.concealed = concealed && !keepExposed
    }
    func removeDivider() { order.removeAll { $0 == "divider" }; concealed = false }
    func snapshot() -> [MenuExtraWindow] {
        var right: CGFloat = 850
        return order.filter { switches?.hidden.contains(bundleID($0)) != true }.reversed().map { key in
            let width: CGFloat = key == "divider" && concealed ? 10000 : 20
            right -= width
            return MenuExtraWindow(key: key, name: key, bundleID: bundleID(key), pid: 1,
                                   windowID: ids[key]!, frame: CGRect(x: right, y: 0, width: width, height: 22),
                                   movable: ["one", "two"].contains(key), isOnScreen: right >= 0)
        }.reversed()
    }
    func move(_ item: MenuExtraWindow, relativeTo target: MenuExtraWindow, before: Bool) async throws {
        guard authorized, item.movable, item.key != rejected, target.windowID == ids[target.key],
              item.windowID == ids[item.key] else { throw CocoaError(.userCancelled) }
        moves.append(item.key)
        order.removeAll { $0 == item.key }
        let offset = try #require(order.firstIndex(of: target.key))
        order.insert(item.key, at: offset + (before ? 0 : 1))
    }
    func click(_ item: MenuExtraWindow) async throws {
        #expect(item.isOnScreen)
        clicked.append(item.key)
        windows.insert(500)
    }
    func arrangeFromPage(_ item: MenuExtraWindow, relativeTo target: MenuExtraWindow, before: Bool) async throws {
        userArrangements.append(item.key)
        try await move(item, relativeTo: target, before: before)
    }
    func popupWindows(for item: MenuExtraWindow) -> Set<CGWindowID> { windows }
}

@Suite @MainActor struct MenuExtraPlacementTests {
    private func make(_ bar: ExampleMenuBar, defaults: UserDefaults? = nil) -> MenuExtraManager {
        MenuExtraManager(system: bar, defaults: defaults ?? UserDefaults(suiteName: UUID().uuidString)!, settle: { await Task.yield() })
    }

    @Test func hidesOnlySelectedItemsAndReturnsAtTheRequestedPosition() async {
        let bar = ExampleMenuBar(), manager = make(bar)
        manager.start()
        defer { manager.stop() }
        #expect(bar.dividerKey == nil)
        await manager.move("two", to: .dashboard, before: nil)
        #expect(manager.message == nil)
        #expect(bar.order == ["two", "divider", "built-in", "one", "clock"])
        #expect(bar.concealed)
        #expect(bar.snapshot().filter { !$0.isOnScreen && $0.key != "divider" }.map(\.key) == ["two"])
        #expect(manager.entries.filter { $0.place == .dashboard }.map(\.key) == ["two"])
        await manager.move("two", to: .system, before: "one")
        #expect(bar.order == ["built-in", "two", "one", "clock"])
        #expect(manager.message == nil && bar.dividerKey == nil)
    }

    @Test func dashboardOrderPersistsThroughRestartAndOfflineItemsCanBeReleased() async throws {
        let bar = ExampleMenuBar(), defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        let first = make(bar, defaults: defaults)
        first.start()
        await first.move("one", to: .dashboard, before: nil)
        await first.move("two", to: .dashboard, before: "one")
        await first.move("one", to: .dashboard, before: "two")
        first.stop()
        #expect(!bar.concealed && bar.dividerKey == nil)
        bar.order = ["built-in", "two", "clock"]
        bar.ids["two"] = 82
        let second = make(bar, defaults: defaults)
        second.start()
        defer { second.stop() }
        try await wait { bar.concealed && !second.busy }
        #expect(second.entries.filter { $0.place == .dashboard }.map(\.key) == ["one", "two"])
        #expect(second.entries.first { $0.key == "one" }?.online == false)
        await second.move("one", to: .system, before: nil)
        #expect(second.entries.filter { $0.place == .dashboard }.map(\.key) == ["two"])
        #expect(!bar.moves.contains("clock"))
    }

    @Test func rejectedMotionOrUnconfirmedConcealmentDoesNotRecordTheDrop() async {
        let bar = ExampleMenuBar(), manager = make(bar)
        manager.start()
        defer { manager.stop() }
        bar.rejected = "one"
        await manager.move("one", to: .dashboard, before: nil)
        #expect(manager.message != nil && !bar.concealed)
        #expect(manager.entries.allSatisfy { $0.place == .system })
        bar.rejected = nil
        bar.keepExposed = true
        await manager.move("one", to: .dashboard, before: nil)
        #expect(manager.message != nil && bar.dividerKey == nil)
        #expect(manager.entries.allSatisfy { $0.place == .system })
    }

    @Test func fixedItemsAndRevokedAccessCannotMoveAnotherApp() async {
        let bar = ExampleMenuBar(), manager = make(bar)
        manager.start()
        defer { manager.stop() }
        await manager.move("clock", to: .dashboard, before: nil)
        #expect(bar.moves.isEmpty && bar.dividerKey == nil)
        await manager.move("two", to: .dashboard, before: nil)
        bar.authorized = false
        manager.refresh()
        #expect(!manager.authorized && !bar.concealed)
        let count = bar.moves.count
        await manager.move("one", to: .dashboard, before: nil)
        #expect(manager.message != nil && bar.moves.count == count)
        await manager.move("two", to: .system, before: nil)
        #expect(manager.entries.allSatisfy { $0.place == .system })
    }

    @Test func openingUsesOriginalItemAndKeepsItExposedUntilMenuDismissal() async throws {
        let bar = ExampleMenuBar(), manager = make(bar)
        manager.start()
        defer { manager.stop() }
        await manager.move("one", to: .dashboard, before: nil)
        await manager.open("one")
        #expect(bar.clicked == ["one"] && !bar.concealed)
        try await Task.sleep(for: .seconds(1))
        #expect(!bar.concealed)
        bar.windows.removeAll()
        try await wait { bar.concealed && !manager.busy }
        #expect(manager.message == nil)
    }

    @Test func nativePositionRestoresForTheRelaunchedItemOnly() async throws {
        let bar = ExampleMenuBar(), defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        let first = make(bar, defaults: defaults)
        first.start()
        await first.move("two", to: .system, before: "one")
        #expect(bar.order == ["built-in", "two", "one", "clock"])
        first.stop()
        bar.order = ["built-in", "one", "clock", "two"]
        bar.moves.removeAll()
        let second = make(bar, defaults: defaults)
        second.start()
        defer { second.stop() }
        try await wait { bar.order == ["built-in", "two", "one", "clock"] && !second.busy }
        #expect(bar.moves == ["two"])
    }

    private func wait(for condition: @MainActor () -> Bool) async throws {
        let start = ContinuousClock.now
        while !condition(), start.duration(to: .now) < .seconds(4) { try await Task.sleep(for: .milliseconds(15)) }
        try #require(condition())
    }

    @Test func nativeSwitchMovesTheWholeAppAndOpensTheRequestedOriginalItem() async throws {
        let bar = ExampleMenuBar(), switches = ExampleVisibility()
        bar.switches = switches
        bar.sameApp = true
        let manager = make(bar)
        defer { manager.stop() }
        manager.start()
        await manager.move("one", to: .dashboard, before: nil)
        #expect(manager.message == nil && switches.hidden == ["example.one"])
        #expect(manager.entries.filter { $0.place == .dashboard && $0.online }.map(\.key) == ["one", "two"])
        #expect(bar.dividerKey == nil && bar.moves.isEmpty)
        await manager.open("two")
        #expect(bar.clicked == ["two"] && switches.hidden.isEmpty)
        bar.windows.removeAll()
        try await wait { !manager.busy && switches.hidden.contains("example.one") }
        await manager.returnToSystem("one")
        #expect(switches.hidden.isEmpty && manager.entries.allSatisfy { $0.place == .system })
    }

    @Test func cleanQuitRestoresOnlyOwnedSwitchesAndRestartReappliesSavedChoices() async throws {
        let bar = ExampleMenuBar(), switches = ExampleVisibility()
        bar.switches = switches
        switches.hidden = ["unrelated.app"]
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        let first = make(bar, defaults: defaults)
        first.start()
        await first.move("two", to: .dashboard, before: nil)
        #expect(first.requiresQuitRestoration)
        #expect(await first.restoreForQuit())
        first.stop()
        #expect(switches.hidden == ["unrelated.app"])
        let next = make(bar, defaults: defaults)
        next.start()
        try await wait { !next.busy && switches.hidden.contains("example.two") }
        #expect(await next.restoreForQuit())
        next.stop()
        #expect(switches.writes == ["example.two=false", "example.two=true", "example.two=false", "example.two=true"])
    }

    @Test func rejectedNativeDropLeavesNoOwnedSwitchOrSavedItem() async {
        let bar = ExampleMenuBar(), switches = ExampleVisibility()
        bar.switches = switches
        switches.refuse = true
        let manager = make(bar)
        manager.start()
        defer { manager.stop() }
        await manager.move("one", to: .dashboard, before: nil)
        #expect(manager.message != nil && !manager.requiresQuitRestoration)
        #expect(manager.entries.allSatisfy { $0.place == .system } && switches.hidden.isEmpty)
    }

    @Test func onlyAnExplicitSystemDropUsesTheForegroundDrag() async throws {
        let bar = ExampleMenuBar(), switches = ExampleVisibility()
        bar.switches = switches
        let manager = make(bar)
        manager.start()
        defer { manager.stop() }
        await manager.move("two", to: .system, before: "one")
        #expect(bar.userArrangements == ["two"] && bar.order == ["built-in", "two", "one", "clock"])
        await manager.move("two", to: .dashboard, before: nil)
        manager.refresh()
        try await wait { !manager.busy && switches.hidden.contains("example.two") }
        await manager.returnToSystem("two")
        #expect(bar.userArrangements == ["two"] && switches.hidden.isEmpty)
    }
}
