import AppKit
import Testing
@testable import CPAQuotaBar

@MainActor
struct MenuExtraCatalogTests {
    private let slot = CGRect(x: 850, y: 0, width: 32, height: 30)

    private func row(_ bundle: String = "test.status", pid: pid_t = 200, host: pid_t = 100,
                     id: String = "", title: String = "", frame: CGRect? = nil) -> MenuExtraObservation {
        MenuExtraObservation(pid: host, sourcePID: pid, frame: frame ?? slot, isOnScreen: true,
                             bundleID: bundle, appName: "Example", identifier: id, title: title)
    }

    @Test func hostedItemsKeepSourceAndRealWindowOwner() throws {
        let catalog = MenuExtraCatalog()
        var proxy = row("com.apple.controlcenter", pid: 100)
        var rows = [proxy]
        catalog.merge(row(id: "NetworkMeter", frame: slot.insetBy(dx: 4, dy: 3)), into: &rows)
        proxy.windowID = 43
        catalog.attach(proxy, verified: true, to: &rows)
        let inventory = catalog.inventory(rows)
        #expect(inventory.count == 1)
        let item = try #require(inventory.first)
        #expect(item.sourcePID == 200 && item.pid == 100 && item.windowID == 43)
        #expect(item.bundleID == "test.status" && item.frame == slot && item.movable)
    }

    @Test(arguments: [false, true])
    func settingsHideAndShowKeepsOwnerKeyAndUsesDisplayedHostSlot(hostFirst: Bool) throws {
        let catalog = MenuExtraCatalog(readWindowTitles: false)
        var owner = row(host: 200, frame: slot.insetBy(dx: 3, dy: 2))
        owner.element = AXUIElementCreateApplication(owner.sourcePID)
        owner.ownerElement = owner.element
        owner.visibilityOrigin = .ownerOnHostedBar
        var host = row(id: "PrimaryMeter")
        host.visibilityOrigin = .hostedSlot
        var replacement = row("test.replacement", pid: 300, id: "SecondMeter", frame: owner.frame)
        replacement.visibilityOrigin = .hostedSlot

        func snapshot(with displayed: MenuExtraObservation) -> [MenuExtraWindow] {
            var rows = [MenuExtraObservation]()
            for observation in hostFirst ? [displayed, owner] : [owner, displayed] {
                catalog.merge(observation, into: &rows)
            }
            return catalog.inventory(rows)
        }

        let before = snapshot(with: host)
        #expect(before.count == 1)
        let shown = try #require(before.first)
        #expect(shown.isOnScreen && shown.frame == host.frame && shown.pid == host.pid)
        let hidden = snapshot(with: replacement)
        #expect(hidden.count == 2)
        let retained = try #require(hidden.first { $0.key == shown.key })
        #expect(retained.sourcePID == owner.sourcePID && retained.pid == owner.pid)
        #expect(retained.frame == owner.frame && !retained.isOnScreen)
        #expect(hidden.filter(\.isOnScreen).map(\.sourcePID) == [replacement.sourcePID])
        let after = snapshot(with: host)
        #expect(after.count == 1)
        let restored = try #require(after.first { $0.key == shown.key })
        #expect(restored.isOnScreen && restored.frame == host.frame && restored.pid == host.pid)
    }

    @Test func nativeWindowConfirmsOnlyItsOwnItemAndPreservesVisibleHostGeometry() throws {
        let catalog = MenuExtraCatalog(readWindowTitles: false)
        var owner = row(id: "PrimaryMeter")
        owner.visibilityOrigin = .ownerOnHostedBar
        var anonymousHost = row("com.apple.MenuBarAgent", pid: 100)
        anonymousHost.visibilityOrigin = .hostedSlot
        var rows = [anonymousHost]
        catalog.merge(owner, into: &rows)
        let unresolved = catalog.inventory(rows)
        #expect(unresolved.count == 2)
        let hidden = try #require(unresolved.first { $0.sourcePID == owner.sourcePID })
        #expect(!hidden.isOnScreen)

        var hostWindow = row("com.apple.MenuBarAgent", pid: 100, frame: slot.insetBy(dx: 2, dy: 1))
        hostWindow.windowID = 87
        hostWindow.isOnScreen = false
        catalog.attach(hostWindow, verified: true, to: &rows)
        let withWindow = catalog.inventory(rows)
        let hosted = try #require(withWindow.first { $0.windowID == 87 })
        #expect(hosted.sourcePID == anonymousHost.sourcePID && hosted.isOnScreen && hosted.frame == slot)
        #expect(withWindow.first { $0.key == hidden.key }?.isOnScreen == false)

        var sourceWindow = row(pid: owner.sourcePID, host: owner.sourcePID)
        sourceWindow.windowID = 88
        catalog.attach(sourceWindow, verified: true, to: &rows)
        let confirmed = try #require(catalog.inventory(rows).first { $0.key == hidden.key })
        #expect(confirmed.isOnScreen && confirmed.windowID == 88 && confirmed.pid == owner.sourcePID)

        var displaced = row("test.second", pid: 300, id: owner.identifier)
        displaced.visibilityOrigin = .ownerOnHostedBar
        var overlapping = [owner, displaced]
        hostWindow.isOnScreen = true
        hostWindow.windowTitle = owner.identifier
        catalog.attach(hostWindow, verified: true, hitOwner: displaced.sourcePID, to: &overlapping)
        let attributed = catalog.inventory(overlapping)
        #expect(attributed.count == 2)
        #expect(attributed.filter(\.isOnScreen).map(\.sourcePID) == [displaced.sourcePID])
    }

    @Test func movedHostAndOverlappingOwnerSiblingsKeepDistinctIdentities() throws {
        let catalog = MenuExtraCatalog()
        var owner = row(id: "PrimaryMeter")
        owner.element = AXUIElementCreateApplication(201)
        owner.ownerElement = owner.element
        owner.visibilityOrigin = .ownerOnHostedBar
        var host = row(id: owner.identifier, frame: slot.offsetBy(dx: 120, dy: 0))
        host.visibilityOrigin = .hostedSlot
        var rows = [host]
        catalog.mergeOwnerExtras([owner], into: &rows)
        let moved = catalog.inventory(rows)
        let visible = try #require(moved.first)
        #expect(moved.count == 1 && visible.frame == host.frame && visible.isOnScreen)

        var sibling = owner
        sibling.element = AXUIElementCreateApplication(202)
        sibling.ownerElement = sibling.element
        rows = []
        catalog.mergeOwnerExtras([sibling, owner], into: &rows)
        let hidden = catalog.inventory(rows)
        #expect(hidden.count == 2 && hidden.allSatisfy { !$0.isOnScreen })
        #expect(hidden.contains { $0.key == visible.key })
        let keys = Set(hidden.map(\.key))
        #expect(keys.count == 2)
        rows = []
        catalog.mergeOwnerExtras([owner, sibling], into: &rows)
        #expect(Set(catalog.inventory(rows).map(\.key)) == keys)
    }

    @Test func registeredProxyDividerKeepsHostSlotWithoutRecordingTitles() throws {
        let catalog = MenuExtraCatalog(readWindowTitles: false)
        let own = "com.local.CPAQuotaBar"
        let wide = CGRect(x: -9000, y: 0, width: 10000, height: 30)
        var divider = row(own, title: "‹", frame: wide)
        divider.visibilityOrigin = .hostedSlot
        let main = row(own, title: "", frame: slot)
        let wifi = row("com.apple.MenuBarAgent", pid: 100, id: "com.apple.menuextra.wifi")
        var rows = [main, divider, wifi, row("test.external", pid: 300, id: "helper")]
        divider.frame = .zero
        divider.visibilityOrigin = .ownerOnHostedBar
        divider.title = ""
        divider.identifier = "DashboardMenuExtrasDivider"
        divider.appKitWindowNumber = 8_589_934_592
        catalog.merge(divider, into: &rows)
        let snapshot = catalog.inventory(rows)
        #expect(snapshot.count == 4)
        let dividerRow = snapshot.first(where: \.isDivider)
        let actual = try #require(dividerRow)
        #expect(actual.key == own + "/id/DashboardMenuExtrasDivider")
        #expect(actual.windowID == 0 && actual.appKitWindowNumber == 8_589_934_592)
        #expect(actual.frame == wide && actual.isOnScreen && !actual.movable)
        #expect(snapshot.filter(\.isOwn).count == 2)
        #expect(snapshot.filter(\.movable).count == 2)
        #expect(MenuExtraCatalog.quartzID(forAppKitNumber: 4_294_967_296) == nil)
        #expect(MenuExtraCatalog.quartzID(forAppKitNumber: 8_589_934_592) == nil)
        #expect(MenuExtraCatalog.quartzID(forAppKitNumber: -1) == nil)
        #expect(MenuExtraCatalog.quartzID(forAppKitNumber: 0) == nil)
        #expect(MenuExtraCatalog.quartzID(forAppKitNumber: 42) == 42)
    }

    @Test func onlyDashboardSourceClaimsDividerMarkers() {
        let catalog = MenuExtraCatalog()
        var own = row("com.local.CPAQuotaBar")
        own.help = "仪表盘收纳区"
        let foreign = row(title: "‹")
        let items = catalog.inventory([foreign, own])
        #expect(items.filter(\.isDivider).map(\.bundleID) == ["com.local.CPAQuotaBar"])
        #expect(items.filter(\.movable).map(\.bundleID) == ["test.status"])
    }

    @Test func anonymousAndPinnedSystemControlsKeepSeparateEntries() {
        let catalog = MenuExtraCatalog()
        let host = "com.apple.MenuBarAgent"
        let rows = [row(host, pid: 100, id: "com.apple.menuextra.clock"), row(host, pid: 100, id: "com.apple.menuextra.controlcenter"),
                    row(host, pid: 100, id: "OpaqueWidget"), row(host, pid: 100, id: "com.apple.menuextra.sound"),
                    row(pid: 700, id: "Clock")]
        let result = catalog.inventory(rows)
        #expect(result.count == 5)
        #expect(result.filter { $0.kind == .fixedSystem && !$0.movable }.count == 2)
        #expect(result.filter { $0.kind == .ambiguousSystem && !$0.movable }.count == 1)
        #expect(result.filter(\.movable).count == 2)
    }

    @Test func realIdentifiersRemainStableWhenSiblingsReorderOrDisappear() {
        let catalog = MenuExtraCatalog()
        var first = row(id: "quota/primary", title: "40%")
        var second = row(id: "quota%2Fprimary", title: "70%")
        let initial = catalog.inventory([first, second])
        #expect(Set(initial.map(\.key)).count == 2)
        first.frame.origin.x = -4000
        first.isOnScreen = false
        first.title = "91%"
        second.frame.origin.x = 400
        let result = catalog.inventory([second, first])
        #expect(Set(initial.map(\.key)) == Set(result.map(\.key)))
        #expect(result.first?.frame == first.frame && result.first?.isOnScreen == false)
        #expect(catalog.inventory([first]).first?.key == result.first?.key)
    }

    @Test func duplicateIdentifiersAndLabelsCannotOverwriteAnItem() throws {
        let catalog = MenuExtraCatalog()
        var first = row(id: "Shared", title: "One")
        first.windowID = 901
        var second = row(id: "Shared", title: "Two")
        second.windowID = 902
        let initial = catalog.inventory([first, second])
        #expect(initial.count == 2)
        let keys = Dictionary(uniqueKeysWithValues: initial.map { ($0.windowID, $0.key) })
        first.title = "Two"
        second.title = "One"
        let swapped = catalog.inventory([second, first])
        #expect(Dictionary(uniqueKeysWithValues: swapped.map { ($0.windowID, $0.key) }) == keys)
        first.title = "Same"
        second.title = "Same"
        let ambiguous = catalog.inventory([first, second])
        #expect(ambiguous.count == 2 && ambiguous.allSatisfy { !$0.movable })
        #expect(Set(ambiguous.map(\.key)) == Set(keys.values))
        let single = try #require(catalog.inventory([first]).first)
        #expect(single.key == keys[901])
    }

    @Test func rejectsTheRegisteredCompositeBarAndPreservesOffscreenStatusWindows() {
        let screens = [CGRect(x: 0, y: 0, width: 1920, height: 1080)]
        let composite = CGRect(x: 0, y: 0, width: 1920, height: 30)
        #expect(!MenuExtraObservation.isStatusWindow(level: Int(CGWindowLevelForKey(.mainMenuWindow)), bounds: composite,
                                                     screens: screens, registered: true))
        #expect(!MenuExtraObservation.isStatusWindow(level: 0, bounds: slot, screens: screens, registered: false))
        let offscreen = slot.offsetBy(dx: -7500, dy: 0)
        #expect(MenuExtraObservation.isStatusWindow(level: Int(CGWindowLevelForKey(.statusWindow)), bounds: offscreen,
                                                    screens: screens, registered: true))
        var unknown = row(id: "hidden", frame: .zero)
        unknown.isOnScreen = true
        let item = MenuExtraCatalog().inventory([unknown]).first
        #expect(item?.isOnScreen == false && item?.movable == false && item?.frame == .zero)
    }
}
