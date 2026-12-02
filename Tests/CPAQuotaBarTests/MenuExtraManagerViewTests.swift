import AppKit
import Testing
@testable import CPAQuotaBar

@MainActor
private final class RecordedMenuExtras: MenuExtraViewManaging {
    enum Action: Equatable {
        case present(Bool), refresh, request, open(String), restore(String), move(String, MenuExtraPlace, String?)
    }
    var entries = [
        MenuExtraEntry(key: "one", name: "同步", bundleID: "", place: .system, online: true, movable: true),
        MenuExtraEntry(key: "two", name: "同步", bundleID: "", place: .system, online: true, movable: true),
        MenuExtraEntry(key: "clock", name: "时钟", bundleID: "", place: .system, online: true, movable: false),
        MenuExtraEntry(key: "stored", name: "音频", bundleID: "", place: .dashboard, online: true, movable: true),
        MenuExtraEntry(key: "offline", name: "备份", bundleID: "", place: .dashboard, online: false, movable: true)
    ]
    var authorized = true
    var permissionHint = "打开原菜单栏项目需要辅助功能权限。"
    var groupableKeys: Set<String> = []
    var busy = false
    var message: String?
    var onChange: (() -> Void)?
    var actions: [Action] = []

    func present(_ visible: Bool) { actions.append(.present(visible)); if visible { refresh() } }
    func refresh() { actions.append(.refresh); onChange?() }
    func requestAccess() { actions.append(.request) }
    func allowsMove(_ entry: MenuExtraEntry, to destination: MenuExtraPlace) -> Bool {
        entry.movable && (authorized || entry.place == .dashboard || (destination == .dashboard && groupableKeys.contains(entry.key)))
    }
    func open(_ key: String) async { actions.append(.open(key)) }
    func move(_ key: String, to place: MenuExtraPlace, before next: String?) async {
        actions.append(.move(key, place, next))
        relocate(key, to: place, before: next)
    }
    func returnToSystem(_ key: String) async {
        actions.append(.restore(key))
        relocate(key, to: .system, before: nil)
    }
    private func relocate(_ key: String, to place: MenuExtraPlace, before next: String?) {
        guard let index = entries.firstIndex(where: { $0.key == key }) else { return }
        let entry = entries.remove(at: index)
        let anchor = entries.firstIndex(where: { $0.key == next }) ?? entries.endIndex
        entries.insert(MenuExtraEntry(key: key, name: entry.name, bundleID: entry.bundleID, place: place,
                                      online: entry.online, movable: entry.movable), at: anchor)
        onChange?()
    }

    func expectNext(_ action: Action, performing operation: () throws -> Void) async throws {
        let previous = actions.count
        try operation()
        for _ in 0..<100 where actions.count == previous { try await Task.sleep(for: .milliseconds(5)) }
        #expect(Array(actions.dropFirst(previous)) == [action])
    }
}

@MainActor
private final class MenuExtraTestDrag: NSObject, NSDraggingInfo {
    let draggingPasteboard = NSPasteboard.withUniqueName()
    var draggingSource: Any?
    var draggingDestinationWindow: NSWindow? { nil }
    var draggingSourceOperationMask: NSDragOperation { .move }
    var draggingLocation: NSPoint { .zero }
    var draggedImageLocation: NSPoint { .zero }
    var draggingSequenceNumber: Int { 1 }
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    nonisolated var draggedImage: NSImage? { nil }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
                                searchOptions: [NSPasteboard.ReadingOptionKey: Any],
                                using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
}

@Suite(.serialized) @MainActor
struct MenuExtraManagerViewTests {
    private func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }

    private func table(_ title: String, in view: NSView) throws -> NSTableView {
        try #require(descendants(view).compactMap { $0 as? NSTableView }.first { $0.accessibilityLabel() == title })
    }

    private func button(_ title: String, in view: NSView) throws -> NSButton {
        try #require(descendants(view).compactMap { $0 as? NSButton }.first { $0.title == title })
    }

    private func press(_ title: String, in view: NSView) throws {
        let control = try button(title, in: view)
        try #require(control.isEnabled && !control.isHiddenOrHasHiddenAncestor)
        #expect(control.sendAction(control.action, to: control.target))
    }

    @Test func runningPageSelectorRefreshesOnlyWhilePresented() throws {
        let model = RecordedMenuExtras()
        let controller = QuotaPopoverViewController()
        controller.menuExtraManager = model
        let window = AnchoredStatusPanel(contentViewController: controller)
        controller.onPreferredSizeChanged = { [weak window] in window?.resizeContent(to: $0) }
        controller.showRunningAppsPage()
        let selector = try #require(descendants(controller.view).compactMap { $0 as? NSSegmentedControl }
            .first { $0.accessibilityLabel() == "运行页面内容" })
        let segment = try #require((0..<selector.segmentCount).first { selector.label(forSegment: $0) == "菜单栏" })
        selector.selectedSegment = segment
        #expect(selector.sendAction(selector.action, to: selector.target))
        let page = try #require(descendants(controller.view).compactMap { $0 as? MenuExtraManagerView }.first)
        #expect(model.actions.isEmpty && model.onChange == nil)
        controller.setPopoverVisible(true)
        controller.setPopoverVisible(true)
        #expect(model.actions == [.present(true), .refresh])
        try press("刷新", in: page)
        controller.view.layoutSubtreeIfNeeded()
        let system = try table("系统菜单栏", in: page)
        let dashboard = try table("仪表盘", in: page)
        #expect(system.numberOfRows == 3 && dashboard.numberOfRows == 2)
        #expect(system.visibleRect.width > 250, "table \(system.frame), scroll \(system.enclosingScrollView?.frame ?? .zero), page \(page.frame)")
        #expect(dashboard.visibleRect.height >= dashboard.rowHeight)
        #expect(!window.isVisible)
        let visibleSearchFields = descendants(controller.view).compactMap { $0 as? NSSearchField }.filter { !$0.isHiddenOrHasHiddenAncestor }
        #expect(visibleSearchFields.isEmpty)
        selector.selectedSegment = 0
        #expect(selector.sendAction(selector.action, to: selector.target))
        controller.setPopoverVisible(false)
        #expect(model.actions == [.present(true), .refresh, .refresh, .present(false)])
        #expect(model.onChange == nil)
        controller.showRunningAppsPage(.menuBar)
        controller.setPopoverVisible(true)
        controller.setPopoverVisible(false)
        #expect(model.actions.suffix(3) == [.present(true), .refresh, .present(false)])
    }

    @Test func controlsReorderTransferAndOpenTheSelectedOriginal() async throws {
        let model = RecordedMenuExtras()
        let view = MenuExtraManagerView(manager: model)
        view.setPresented(true)
        let system = try table("系统菜单栏", in: view)
        let dashboard = try table("仪表盘", in: view)
        system.selectRowIndexes([0], byExtendingSelection: false)
        #expect(try !button("上移", in: view).isEnabled)
        try await model.expectNext(.move("one", .system, "clock")) { try press("下移", in: view) }
        try await model.expectNext(.move("one", .system, "two")) { try press("上移", in: view) }
        try await model.expectNext(.move("one", .dashboard, nil)) { try press("移到仪表盘", in: view) }
        #expect(dashboard.selectedRow == 2 && system.selectedRow == -1)
        #expect(try button("移到系统菜单栏", in: view).accessibilityHelp()?.contains("原来的位置") == true)
        try await model.expectNext(.restore("one")) { try press("移到系统菜单栏", in: view) }
        let storedCell = try #require(view.tableView(dashboard, viewFor: dashboard.tableColumns.first, row: 0))
        try await model.expectNext(.open("stored")) { try press("打开", in: storedCell) }
        dashboard.selectRowIndexes([0], byExtendingSelection: false)
        try await model.expectNext(.open("stored")) { try press("打开原项目", in: view) }
        let enter = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                  windowNumber: 0, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                                                  isARepeat: false, keyCode: 36))
        try await model.expectNext(.open("stored")) { dashboard.keyDown(with: enter) }
    }

    @Test func compactPanelShowsTheSelectedManagedItemAndItsOpenButton() async throws {
        let model = RecordedMenuExtras()
        model.entries = [
            .init(key: "shortcuts", name: "快捷指令", bundleID: "com.apple.shortcuts", place: .system, online: true, movable: true),
            .init(key: "clock", name: "时钟", bundleID: "com.apple.clock", place: .system, online: true, movable: false),
            .init(key: "audio", name: "音频助手", bundleID: "", place: .dashboard, online: true, movable: true),
            .init(key: "clips", name: "剪贴板助手", bundleID: "", place: .dashboard, online: true, movable: true),
            .init(key: "sync", name: "文件同步", bundleID: "", place: .dashboard, online: false, movable: true)
        ]
        let controller = QuotaPopoverViewController()
        controller.menuExtraManager = model
        let panel = AnchoredStatusPanel(contentViewController: controller)
        panel.appearance = NSAppearance(named: .aqua)
        controller.onPreferredSizeChanged = { [weak panel] in panel?.resizeContent(to: $0) }
        controller.showRunningAppsPage(.menuBar)
        controller.setPopoverVisible(true)
        defer { controller.setPopoverVisible(false) }
        let root = controller.view
        let dashboard = try table("仪表盘", in: root)
        dashboard.selectRowIndexes([1], byExtendingSelection: false)
        panel.makeFirstResponder(dashboard)
        root.layoutSubtreeIfNeeded()
        let cell = try #require(dashboard.view(atColumn: 0, row: 1, makeIfNecessary: true))
        let direct = try button("打开", in: cell)
        let middle = NSPoint(x: direct.bounds.midX, y: direct.bounds.midY)
        let hit = root.hitTest(direct.convert(middle, to: root.superview))
        #expect(hit === direct || hit?.isDescendant(of: direct) == true)
        #expect(direct.isEnabled && direct.accessibilityLabel() == "打开“剪贴板助手”的原菜单栏项目")
        #expect(try button("上移", in: root).isEnabled && button("下移", in: root).isEnabled)
        #expect(try button("移到系统菜单栏", in: root).isEnabled)
        #expect(!panel.isVisible && root.bounds.width == 400 && root.bounds.height < 600)
        if let path = ProcessInfo.processInfo.environment["SUPER_DASHBOARD_MENU_BAR_PREVIEW_PNG"] {
            let bounds = root.bounds.integral
            let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(bounds.width) * 2,
                pixelsHigh: Int(bounds.height) * 2, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            bitmap.size = bounds.size
            root.cacheDisplay(in: bounds, to: bitmap)
            let context = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            root.effectiveAppearance.performAsCurrentDrawingAppearance {
                NSColor.windowBackgroundColor.setFill()
                bounds.fill(using: .destinationOver)
            }
            NSGraphicsContext.restoreGraphicsState()
            let data = try #require(bitmap.representation(using: .png, properties: [:]))
            try data.write(to: URL(fileURLWithPath: path), options: .atomic)
        }
        try await model.expectNext(.open("clips")) { try press("打开", in: cell) }
    }

    @Test func nativeDragReordersAndTransfersIntoEmptyAndPopulatedDestinations() async throws {
        let model = RecordedMenuExtras()
        model.entries.removeAll { $0.place == .dashboard }
        let view = MenuExtraManagerView(manager: model)
        view.setPresented(true)
        let system = try table("系统菜单栏", in: view)
        let dashboard = try table("仪表盘", in: view)
        let drag = MenuExtraTestDrag()
        defer { drag.draggingPasteboard.releaseGlobally() }
        drag.draggingSource = system
        let writer = try #require(view.tableView(system, pasteboardWriterForRow: 0))
        try #require(drag.draggingPasteboard.writeObjects([writer]))
        #expect(view.tableView(system, validateDrop: drag, proposedRow: 1, proposedDropOperation: .above).isEmpty)
        #expect(view.tableView(system, validateDrop: drag, proposedRow: 2, proposedDropOperation: .on) == .move)
        try await model.expectNext(.move("one", .system, "clock")) {
            #expect(view.tableView(system, acceptDrop: drag, row: 2, dropOperation: .above))
        }
        #expect(view.tableView(dashboard, validateDrop: drag, proposedRow: 0, proposedDropOperation: .on) == .move)
        try await model.expectNext(.move("one", .dashboard, nil)) {
            #expect(view.tableView(dashboard, acceptDrop: drag, row: 0, dropOperation: .above))
        }
        #expect(!view.tableView(system, acceptDrop: drag, row: 0, dropOperation: .above))
        drag.draggingSource = NSTableView()
        #expect(!view.tableView(system, acceptDrop: drag, row: 0, dropOperation: .above))
        drag.draggingSource = dashboard
        try await model.expectNext(.move("one", .system, "two")) {
            #expect(view.tableView(system, acceptDrop: drag, row: 0, dropOperation: .above))
        }
        drag.draggingSource = system
        try await model.expectNext(.move("one", .dashboard, nil)) {
            #expect(view.tableView(dashboard, acceptDrop: drag, row: 0, dropOperation: .above))
        }
        drag.draggingSource = dashboard
        try await model.expectNext(.move("one", .system, nil)) {
            #expect(view.tableView(system, acceptDrop: drag, row: system.numberOfRows, dropOperation: .above))
        }
    }

    @Test func permissionsFixedOfflineAndPreviewStatesGateActions() async throws {
        let model = RecordedMenuExtras()
        model.authorized = false
        let view = MenuExtraManagerView(manager: model)
        view.setPresented(true)
        let system = try table("系统菜单栏", in: view)
        let dashboard = try table("仪表盘", in: view)
        try press("授权…", in: view)
        #expect(model.actions.last == .request)
        model.permissionHint = "请允许读取控制中心的菜单栏设置文件。"
        model.onChange?()
        #expect(try button("授权…", in: view).accessibilityHelp() == model.permissionHint)
        #expect(descendants(view).compactMap { $0 as? NSTextField }.contains { $0.stringValue == model.permissionHint })
        #expect(view.tableView(system, pasteboardWriterForRow: 0) == nil)
        model.authorized = true
        model.onChange?()
        system.selectRowIndexes([2], byExtendingSelection: false)
        #expect(view.tableView(system, pasteboardWriterForRow: 2) == nil)
        #expect(try !button("移到仪表盘", in: view).isEnabled && button("打开原项目", in: view).isEnabled)
        #expect(view.tableView(system, viewFor: nil, row: 2)?.accessibilityLabel()?.contains("系统固定") == true)
        dashboard.selectRowIndexes([1], byExtendingSelection: false)
        #expect(try !button("打开原项目", in: view).isEnabled)
        #expect(view.tableView(dashboard, viewFor: nil, row: 1)?.accessibilityLabel()?.contains("离线") == true)
        model.authorized = false
        model.onChange?()
        try await model.expectNext(.restore("offline")) { try press("移到系统菜单栏", in: view) }
        model.busy = true
        model.onChange?()
        #expect(try !button("刷新", in: view).isEnabled)
        let preview = MenuExtraManagerView(manager: nil)
        preview.setPresented(true)
        let example = try table("仪表盘", in: preview)
        example.selectRowIndexes([0], byExtendingSelection: false)
        #expect(preview.tableView(example, pasteboardWriterForRow: 0) == nil)
        #expect(descendants(preview).compactMap { $0 as? NSButton }.allSatisfy { !$0.isEnabled || $0.isHidden })
    }

    @Test func modelCanOfferAppGroupingWithoutAccessibilityPermission() async throws {
        let model = RecordedMenuExtras()
        model.authorized = false
        model.groupableKeys = ["one"]
        let view = MenuExtraManagerView(manager: model)
        view.setPresented(true)
        let system = try table("系统菜单栏", in: view)
        system.selectRowIndexes([0], byExtendingSelection: false)
        #expect(try !button("打开原项目", in: view).isEnabled && !button("下移", in: view).isEnabled)
        let dashboard = try table("仪表盘", in: view)
        let drag = MenuExtraTestDrag()
        defer { drag.draggingPasteboard.releaseGlobally() }
        drag.draggingSource = system
        let writer = try #require(view.tableView(system, pasteboardWriterForRow: 0))
        try #require(drag.draggingPasteboard.writeObjects([writer]))
        #expect(view.tableView(system, validateDrop: drag, proposedRow: 2, proposedDropOperation: .above).isEmpty)
        #expect(view.tableView(dashboard, validateDrop: drag, proposedRow: 0, proposedDropOperation: .above) == .move)
        try await model.expectNext(.move("one", .dashboard, nil)) { try press("移到仪表盘", in: view) }
    }
}
