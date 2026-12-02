import AppKit

@MainActor
protocol MenuExtraViewManaging: AnyObject {
    var placementHint: String { get }
    var permissionHint: String { get }
    var entries: [MenuExtraEntry] { get }
    var authorized: Bool { get }
    var busy: Bool { get }
    var message: String? { get }
    var onChange: (() -> Void)? { get set }
    func present(_ visible: Bool)
    func refresh()
    func requestAccess()
    func allowsMove(_ entry: MenuExtraEntry, to destination: MenuExtraPlace) -> Bool
    func move(_ key: String, to destination: MenuExtraPlace, before nextKey: String?) async
    func returnToSystem(_ key: String) async
    func open(_ key: String) async
}

extension MenuExtraViewManaging {
    var placementHint: String { "拖动项目可排序或更换位置。" }
    var permissionHint: String { "打开原菜单栏项目需要辅助功能权限。" }
    func allowsMove(_ entry: MenuExtraEntry, to destination: MenuExtraPlace) -> Bool {
        entry.movable && (authorized || entry.place == .dashboard)
    }

    func returnToSystem(_ key: String) async {
        await move(key, to: .system, before: nil)
    }
}

extension MenuExtraManager: MenuExtraViewManaging {}

@MainActor
final class MenuExtraManagerView: NSView, NSTableViewDataSource, NSTableViewDelegate {
    private static let dragType = NSPasteboard.PasteboardType("com.superdashboard.menu-extra-key")
    private static let preview = [
        MenuExtraEntry(key: "preview.clock", name: "时钟", bundleID: "", place: .system, online: true, movable: false),
        MenuExtraEntry(key: "preview.audio", name: "音频工具", bundleID: "", place: .dashboard, online: true, movable: true),
        MenuExtraEntry(key: "preview.sync", name: "同步工具", bundleID: "", place: .dashboard, online: false, movable: true)
    ]
    private let manager: (any MenuExtraViewManaging)?
    private let system = MenuExtraList(place: .system, title: "系统菜单栏")
    private let dashboard = MenuExtraList(place: .dashboard, title: "仪表盘")
    private let status = NSTextField(wrappingLabelWithString: "")
    private let access = NSButton(title: "授权…", target: nil, action: nil)
    private let refresh = NSButton(title: "刷新", target: nil, action: nil)
    private let open = NSButton(title: "打开原项目", target: nil, action: nil)
    private let up = NSButton(title: "上移", target: nil, action: nil)
    private let down = NSButton(title: "下移", target: nil, action: nil)
    private let transfer = NSButton(title: "移到仪表盘", target: nil, action: nil)
    private var isPresented = false
    private var restoringSelection = false
    var onHeightChanged: (() -> Void)?

    init(manager: (any MenuExtraViewManaging)?) {
        self.manager = manager
        super.init(frame: .zero)
        for list in [system, dashboard] {
            list.table.dataSource = self
            list.table.delegate = self
            list.table.target = self
            list.table.doubleAction = #selector(openOriginal(_:))
            list.table.registerForDraggedTypes([Self.dragType])
            list.table.setDraggingSourceOperationMask(.move, forLocal: true)
            list.table.setDraggingSourceOperationMask([], forLocal: false)
        }
        for (button, action) in [(access, #selector(requestAccess)), (refresh, #selector(refreshList)),
                                 (open, #selector(openOriginal(_:))), (transfer, #selector(transferSelection)),
                                 (up, #selector(reorderSelection(_:))), (down, #selector(reorderSelection(_:)))] {
            button.controlSize = .small
            button.target = self
            button.action = action
        }
        access.setAccessibilityLabel("授予菜单栏管理权限")
        refresh.setAccessibilityLabel("刷新菜单栏项目")
        open.toolTip = "打开所选应用原来的菜单栏项目（回车或连按两下）"
        status.font = .systemFont(ofSize: 11)
        status.textColor = .secondaryLabelColor
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let information = NSStackView(views: [status, access, refresh])
        let actions = NSStackView(views: [open, NSView(), up, down, transfer])
        for row in [information, actions] {
            row.alignment = .centerY
            row.spacing = 5
        }
        let stack = FullWidthStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        for child in [information, system, dashboard, actions] { stack.addArrangedSubview(child) }
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        render()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setPresented(_ visible: Bool) {
        guard isPresented != visible else { return }
        isPresented = visible
        if visible {
            manager?.onChange = { [weak self] in self?.render() }
        } else {
            manager?.onChange = nil
        }
        manager?.present(visible)
        render()
    }

    private func render() {
        let key = selection?.key
        let focusedTable = window?.firstResponder as? NSTableView
        let entries = manager?.entries ?? Self.preview
        let oldStatus = status.stringValue
        if let manager {
            var lines: [String] = []
            if !manager.authorized {
                let hint = manager.permissionHint
                lines.append(hint)
                access.setAccessibilityHelp(hint)
            }
            if let message = manager.message, !message.isEmpty {
                lines.append(message)
            } else if manager.busy {
                lines.append("正在处理菜单栏项目…")
            }
            if lines.isEmpty { lines.append(manager.placementHint) }
            status.stringValue = lines.joined(separator: "\n")
        } else {
            status.stringValue = "离线预览 · 示例项目"
        }
        access.isHidden = manager?.authorized != false
        access.isEnabled = isPresented && manager?.busy == false
        refresh.isEnabled = isPresented && manager?.busy == false
        var heightChanged = oldStatus != status.stringValue
        restoringSelection = true
        for list in [system, dashboard] {
            if list.update(entries.filter { $0.place == list.place }, canOpenOriginals: canOpenOriginals) { heightChanged = true }
            if let key, let row = list.entries.firstIndex(where: { $0.key == key }) {
                if list.table.selectedRow != row {
                    list.table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                    list.table.scrollRowToVisible(row)
                    if focusedTable === system.table || focusedTable === dashboard.table { window?.makeFirstResponder(list.table) }
                }
            } else if list.table.selectedRow >= 0 {
                list.table.deselectAll(nil)
            }
        }
        restoringSelection = false
        updateActions()
        if heightChanged && isPresented { onHeightChanged?() }
    }

    private func list(for table: NSTableView) -> MenuExtraList { table === system.table ? system : dashboard }
    private func list(for place: MenuExtraPlace) -> MenuExtraList { place == .system ? system : dashboard }
    private var selection: MenuExtraEntry? { system.selected ?? dashboard.selected }

    private func canMove(_ entry: MenuExtraEntry, to destination: MenuExtraPlace) -> Bool {
        guard isPresented, let manager, !manager.busy else { return false }
        return manager.allowsMove(entry, to: destination)
    }

    private var canOpenOriginals: Bool { isPresented && manager?.authorized == true && manager?.busy == false }

    private func updateActions() {
        let entry = selection
        let selectedList = entry.map { list(for: $0.place) }
        let movable = entry.map { canMove($0, to: $0.place) } ?? false
        let index = selectedList?.table.selectedRow ?? -1
        up.isEnabled = movable && index > 0
        down.isEnabled = movable && index + 1 < (selectedList?.entries.count ?? 0)
        open.isEnabled = canOpenOriginals && entry?.online == true
        transfer.isEnabled = entry.map { canMove($0, to: $0.place == .dashboard ? .system : .dashboard) } ?? false
        if let entry, entry.place == .dashboard {
            transfer.title = "移到系统菜单栏"
            transfer.toolTip = entry.online ? "移回系统菜单栏，尽可能恢复原来的位置。" : "取消收纳，应用重新上线后显示在系统菜单栏。"
        } else {
            transfer.title = "移到仪表盘"
            transfer.toolTip = nil
        }
        transfer.setAccessibilityHelp(transfer.toolTip)
    }

    @objc private func requestAccess() {
        guard isPresented, manager?.authorized == false, manager?.busy == false else { return }
        manager?.requestAccess()
    }

    @objc private func refreshList() {
        guard isPresented, manager?.busy == false else { return }
        manager?.refresh()
    }

    @objc private func openOriginal(_ sender: Any?) {
        let entry: MenuExtraEntry?
        if let table = sender as? NSTableView { entry = list(for: table).selected } else { entry = selection }
        if let entry { openItem(entry.key) }
    }

    private func openItem(_ key: String) {
        guard canOpenOriginals, let manager, manager.entries.contains(where: { $0.key == key && $0.online }) else { return }
        Task { await manager.open(key) }
    }

    @objc private func transferSelection() {
        guard let entry = selection, let manager else { return }
        if entry.place == .dashboard {
            guard canMove(entry, to: .system) else { return }
            Task { await manager.returnToSystem(entry.key) }
        } else {
            move(entry, to: .dashboard, before: nil)
        }
    }

    @objc private func reorderSelection(_ sender: NSButton) {
        guard let entry = selection else { return }
        let list = list(for: entry.place)
        let row = list.table.selectedRow
        if sender === up, row > 0 {
            move(entry, to: entry.place, before: list.entries[row - 1].key)
        } else if sender === down, row + 1 < list.entries.count {
            move(entry, to: entry.place, before: list.entry(at: row + 2)?.key)
        }
    }

    private func move(_ entry: MenuExtraEntry, to destination: MenuExtraPlace, before nextKey: String?) {
        guard canMove(entry, to: destination), let manager else { return }
        Task { await manager.move(entry.key, to: destination, before: nextKey) }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { max(1, list(for: tableView).entries.count) }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { MenuExtraTableRow() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let entry = list(for: tableView).entry(at: row) else {
            let empty = NSTextField(labelWithString: "暂无项目")
            empty.font = .systemFont(ofSize: 11)
            empty.textColor = .secondaryLabelColor
            return empty
        }
        let cell = tableView.makeView(withIdentifier: MenuExtraCell.reuseID, owner: self) as? MenuExtraCell ?? MenuExtraCell()
        cell.display(entry, canOpen: canOpenOriginals && entry.online)
        cell.onOpen = { [weak self] in self?.openItem(entry.key) }
        return cell
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { list(for: tableView).entry(at: row) != nil }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !restoringSelection, let table = notification.object as? NSTableView else { return }
        if table.selectedRow >= 0 { (table === system.table ? dashboard : system).table.deselectAll(nil) }
        updateActions()
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
        guard let entry = list(for: tableView).entry(at: row), canMove(entry, to: .system) || canMove(entry, to: .dashboard) else { return nil }
        let item = NSPasteboardItem()
        item.setString(entry.key, forType: Self.dragType)
        return item
    }

    private func drop(_ info: any NSDraggingInfo, into target: MenuExtraList, at row: Int) -> (entry: MenuExtraEntry, row: Int)? {
        guard let source = info.draggingSource as? NSTableView, source === system.table || source === dashboard.table,
              let key = info.draggingPasteboard.string(forType: Self.dragType),
              let entry = list(for: source).entries.first(where: { $0.key == key }), canMove(entry, to: target.place) else { return nil }
        let insertion = row < 0 ? target.entries.count : min(row, target.entries.count)
        if source === target.table, target.entry(at: insertion)?.key == key || target.entry(at: insertion - 1)?.key == key { return nil }
        return (entry, insertion)
    }

    func tableView(_ tableView: NSTableView, validateDrop info: any NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
        guard let drop = drop(info, into: list(for: tableView), at: row) else { return [] }
        tableView.setDropRow(drop.row, dropOperation: .above)
        return .move
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: any NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        let target = list(for: tableView)
        guard let drop = drop(info, into: target, at: row) else { return false }
        move(drop.entry, to: target.place, before: target.entry(at: drop.row)?.key)
        return true
    }
}

private final class MenuExtraTable: NSTableView {
    override func keyDown(with event: NSEvent) {
        if [36, 76].contains(event.keyCode), selectedRow >= 0,
           event.modifierFlags.intersection([.command, .option, .control]).isEmpty {
            sendAction(doubleAction, to: target)
        } else {
            super.keyDown(with: event)
        }
    }
}

private final class MenuExtraTableRow: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        let fill = isEmphasized ? NSColor.selectedContentBackgroundColor : .unemphasizedSelectedContentBackgroundColor
        fill.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 4, yRadius: 4).fill()
    }
}

private final class MenuExtraList: LiquidGlassCardView {
    let place: MenuExtraPlace
    let table = MenuExtraTable()
    private(set) var entries: [MenuExtraEntry] = []
    private let count = NSTextField(labelWithString: "0 项")
    private let scroll = NSScrollView()
    private lazy var listHeight = scroll.heightAnchor.constraint(equalToConstant: table.rowHeight)
    private var showsEnabledOpenButtons = false

    init(place: MenuExtraPlace, title: String) {
        self.place = place
        super.init(frame: .zero)
        let heading = NSTextField(labelWithString: title)
        heading.font = .systemFont(ofSize: 12, weight: .semibold)
        count.font = .monospacedDigitSystemFont(ofSize: 10, weight: .medium)
        count.textColor = .secondaryLabelColor
        let column = NSTableColumn(identifier: .init("menuExtra"))
        column.title = "项目"
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.autoresizingMask = [.width]
        table.rowHeight = 26
        table.intercellSpacing = .zero
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.setAccessibilityLabel(title)
        table.setAccessibilityHelp("使用上下方向键选择项目，按回车打开原项目。也可以使用列表下方的移动按钮。")
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        for child in [heading, count, scroll] {
            child.translatesAutoresizingMaskIntoConstraints = false
            addSubview(child)
        }
        NSLayoutConstraint.activate([
            heading.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            heading.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            count.centerYAnchor.constraint(equalTo: heading.centerYAnchor),
            count.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            scroll.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: 3),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 5),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -5),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5), listHeight
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    var selected: MenuExtraEntry? { entry(at: table.selectedRow) }
    func entry(at row: Int) -> MenuExtraEntry? { entries.indices.contains(row) ? entries[row] : nil }

    func update(_ items: [MenuExtraEntry], canOpenOriginals: Bool) -> Bool {
        let enabled = place == .dashboard && canOpenOriginals
        guard entries != items || enabled != showsEnabledOpenButtons else { return false }
        showsEnabledOpenButtons = enabled
        entries = items
        count.stringValue = "\(items.count) 项"
        let height = CGFloat(min(5, max(1, items.count))) * table.rowHeight
        let changedHeight = height != listHeight.constant
        listHeight.constant = height
        table.reloadData()
        return changedHeight
    }
}

private final class MenuExtraCell: NSTableCellView {
    static let reuseID = NSUserInterfaceItemIdentifier("menuExtraCell")
    private static let icons = NSCache<NSString, NSImage>()
    private let icon = NSImageView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let state = NSTextField(labelWithString: "")
    private let openButton = NSButton(title: "打开", target: nil, action: nil)
    var onOpen: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = Self.reuseID
        imageView = icon
        textField = nameLabel
        icon.imageScaling = .scaleProportionallyUpOrDown
        nameLabel.font = .systemFont(ofSize: 12)
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        state.font = .systemFont(ofSize: 10.5)
        state.textColor = .secondaryLabelColor
        openButton.controlSize = .mini
        openButton.target = self
        openButton.action = #selector(openOriginal)
        let accessories = NSStackView(views: [state, openButton])
        accessories.spacing = 6
        accessories.alignment = .centerY
        for child in [icon, nameLabel, accessories] {
            child.translatesAutoresizingMaskIntoConstraints = false
            addSubview(child)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4), icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 17), icon.heightAnchor.constraint(equalToConstant: 17),
            nameLabel.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 7),
            nameLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: accessories.leadingAnchor, constant: -6),
            accessories.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6), accessories.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.cell)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func openOriginal() { onOpen?() }

    func display(_ entry: MenuExtraEntry, canOpen: Bool) {
        nameLabel.stringValue = entry.name
        openButton.isHidden = entry.place != .dashboard
        openButton.isEnabled = canOpen
        openButton.setAccessibilityLabel("打开“\(entry.name)”的原菜单栏项目")
        state.stringValue = !entry.online ? "离线" : (entry.movable ? "" : "系统固定")
        let label = [entry.name, state.stringValue].filter { !$0.isEmpty }.joined(separator: "，")
        setAccessibilityLabel(label)
        toolTip = [label, entry.bundleID].filter { !$0.isEmpty }.joined(separator: " · ")
        if let cached = Self.icons.object(forKey: entry.bundleID as NSString) {
            icon.image = cached
        } else if !entry.bundleID.isEmpty, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: entry.bundleID) {
            let image = NSWorkspace.shared.icon(forFile: url.path)
            Self.icons.setObject(image, forKey: entry.bundleID as NSString)
            icon.image = image
        } else {
            icon.image = NSImage(systemSymbolName: "menubar.rectangle", accessibilityDescription: nil)
        }
    }
}
