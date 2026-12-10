import AppKit
import Foundation

// MARK: - Persistent Context Footer Bar (Docked Below Scroll Area)

struct CleanupFooterState: Equatable {
    let showSelectSafe: Bool
    let showClearSelection: Bool
    let actionTitle: String
    let canPerformAction: Bool
    let isBusy: Bool
}

@MainActor
final class CleanupContextFooterBar: NSView {
    var onSelectSafe: (() -> Void)?
    var onClearSelection: (() -> Void)?
    var onPrimaryAction: (() -> Void)?

    private let selectSafeButton = NSButton(title: "一键选安全项", target: nil, action: nil)
    private let clearSelectionButton = NSButton(title: "取消", target: nil, action: nil)
    private let primaryActionButton = MinimalPillButton(title: "移入废纸篓", style: .primary)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 44).isActive = true
        wantsLayer = true
        applyAppearance()

        let sep = AppleHairlineSeparatorView()
        addSubview(sep)

        selectSafeButton.controlSize = .small
        selectSafeButton.bezelStyle = .inline
        selectSafeButton.isBordered = false
        selectSafeButton.font = .systemFont(ofSize: 11.5, weight: .medium)
        selectSafeButton.contentTintColor = .controlAccentColor
        selectSafeButton.target = self
        selectSafeButton.action = #selector(selectSafeTapped)

        clearSelectionButton.controlSize = .small
        clearSelectionButton.bezelStyle = .inline
        clearSelectionButton.isBordered = false
        clearSelectionButton.font = .systemFont(ofSize: 11.5)
        clearSelectionButton.contentTintColor = .secondaryLabelColor
        clearSelectionButton.target = self
        clearSelectionButton.action = #selector(clearTapped)

        primaryActionButton.target = self
        primaryActionButton.action = #selector(primaryTapped)
        primaryActionButton.isEnabled = false

        let row = NSStackView(views: [selectSafeButton, clearSelectionButton, NSView(), primaryActionButton])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)

        NSLayoutConstraint.activate([
            sep.leadingAnchor.constraint(equalTo: leadingAnchor),
            sep.trailingAnchor.constraint(equalTo: trailingAnchor),
            sep.topAnchor.constraint(equalTo: topAnchor),

            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: AppleDesign.horizontalPadding),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -AppleDesign.horizontalPadding),
            row.centerYAnchor.constraint(equalTo: centerYAnchor, constant: 1)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }

    private func applyAppearance() {
        let dark = AppleDesign.isDark(in: self)
        layer?.backgroundColor = dark
            ? NSColor.white.withAlphaComponent(0.03).cgColor
            : NSColor.white.withAlphaComponent(0.45).cgColor
    }

    func apply(_ state: CleanupFooterState) {
        selectSafeButton.isHidden = !state.showSelectSafe
        selectSafeButton.isEnabled = !state.isBusy && state.showSelectSafe
        clearSelectionButton.isHidden = !state.showClearSelection
        clearSelectionButton.isEnabled = !state.isBusy && state.showClearSelection
        primaryActionButton.title = state.actionTitle
        primaryActionButton.isEnabled = state.canPerformAction && !state.isBusy
        primaryActionButton.invalidateIntrinsicContentSize()
    }

    @objc private func selectSafeTapped() { onSelectSafe?() }
    @objc private func clearTapped() { onClearSelection?() }
    @objc private func primaryTapped() { onPrimaryAction?() }
}

// MARK: - Hit-through helpers

@MainActor
private final class CleanupHitThroughTextField: NSTextField {
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }
}

@MainActor
private final class CleanupHitThroughImageView: NSImageView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }
}

// MARK: - Category Group Row (Inset Grouped Row, Circular Apple Checkbox)

@MainActor
final class StorageCleanupCategoryRow: NSView {
    let category: StorageCleanupCategory
    var onSelectionChanged: ((Bool) -> Void)?
    var onExpansionChanged: ((Bool) -> Void)?

    private let checkbox = AppleCircularCheckbox()
    private let disclosureButton = NSButton()
    private var expanded = false
    private var hasSelection = false
    private var isHovered = false
    private var hoverArea: NSTrackingArea?

    init(category: StorageCleanupCategory) {
        self.category = category
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 50).isActive = true
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous

        checkbox.target = self
        checkbox.action = #selector(selectionChanged)
        checkbox.allowsMixedState = true
        checkbox.setAccessibilityLabel("选择清理\(category.title)")
        checkbox.translatesAutoresizingMaskIntoConstraints = false
        addSubview(checkbox)

        disclosureButton.image = NSImage(
            systemSymbolName: "chevron.right",
            accessibilityDescription: "展开\(category.title)"
        )?.withSymbolConfiguration(.init(pointSize: 10.5, weight: .semibold))
        disclosureButton.imagePosition = .imageOnly
        disclosureButton.bezelStyle = .inline
        disclosureButton.isBordered = false
        disclosureButton.contentTintColor = .tertiaryLabelColor
        disclosureButton.target = self
        disclosureButton.action = #selector(toggleExpansion)
        disclosureButton.setAccessibilityLabel("展开\(category.title)明细")
        disclosureButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(disclosureButton)

        let image = CleanupHitThroughImageView(
            image: NSImage(systemSymbolName: category.symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 13.5, weight: .medium)) ?? NSImage()
        )
        image.contentTintColor = .secondaryLabelColor
        image.translatesAutoresizingMaskIntoConstraints = false
        addSubview(image)

        let titleLabel = CleanupHitThroughTextField(labelWithString: category.title)
        titleLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
        titleLabel.textColor = .labelColor
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(titleLabel)

        let countLabel = CleanupHitThroughTextField(labelWithString: "\(category.items.count) 项")
        countLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        countLabel.textColor = .secondaryLabelColor
        countLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(countLabel)

        let sizeLabel = CleanupHitThroughTextField(labelWithString: formatStorageBytes(category.bytes))
        sizeLabel.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        sizeLabel.textColor = .labelColor
        sizeLabel.alignment = .right
        sizeLabel.setContentHuggingPriority(.required, for: .horizontal)
        sizeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        sizeLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(sizeLabel)

        NSLayoutConstraint.activate([
            checkbox.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            checkbox.centerYAnchor.constraint(equalTo: centerYAnchor),
            checkbox.widthAnchor.constraint(equalToConstant: 20),
            checkbox.heightAnchor.constraint(equalToConstant: 20),

            image.leadingAnchor.constraint(equalTo: checkbox.trailingAnchor, constant: 9),
            image.centerYAnchor.constraint(equalTo: centerYAnchor),
            image.widthAnchor.constraint(equalToConstant: 18),
            image.heightAnchor.constraint(equalToConstant: 18),

            titleLabel.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 9),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: sizeLabel.leadingAnchor, constant: -8),
            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 8),

            countLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            countLabel.trailingAnchor.constraint(lessThanOrEqualTo: sizeLabel.leadingAnchor, constant: -8),
            countLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 1.5),

            disclosureButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            disclosureButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            disclosureButton.widthAnchor.constraint(equalToConstant: 18),
            disclosureButton.heightAnchor.constraint(equalToConstant: 20),

            sizeLabel.trailingAnchor.constraint(equalTo: disclosureButton.leadingAnchor, constant: -4),
            sizeLabel.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyFill()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: bounds, options: [.activeAlways, .mouseEnteredAndExited], owner: self)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        isHovered = true
        applyFill()
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        isHovered = false
        applyFill()
    }

    private func applyFill() {
        layer?.backgroundColor = isHovered ? AppleDesign.rowHoverFill(in: self) : NSColor.clear.cgColor
    }

    func setSelectionState(_ state: NSControl.StateValue) {
        checkbox.state = state
        hasSelection = state != .off
        switch state {
        case .on: checkbox.setAccessibilityValue("全部选择")
        case .mixed: checkbox.setAccessibilityValue("部分选择")
        default: checkbox.setAccessibilityValue("未选择")
        }
    }

    func setExpanded(_ isExpanded: Bool) {
        expanded = isExpanded
        let symbol = isExpanded ? "chevron.down" : "chevron.right"
        disclosureButton.image = NSImage(
            systemSymbolName: symbol,
            accessibilityDescription: isExpanded ? "收起\(category.title)" : "展开\(category.title)"
        )?.withSymbolConfiguration(.init(pointSize: 10.5, weight: .semibold))
        disclosureButton.setAccessibilityLabel("\(isExpanded ? "收起" : "展开")\(category.title)明细")
    }

    @objc private func selectionChanged() {
        let shouldSelectAll = !hasSelection
        hasSelection = shouldSelectAll
        onSelectionChanged?(shouldSelectAll)
    }

    @objc private func toggleExpansion() {
        onExpansionChanged?(!expanded)
    }

    override func mouseDown(with event: NSEvent) {
        onExpansionChanged?(!expanded)
    }
}

// MARK: - Unified Cleanup Item Row (Inset Grouped Row)

@MainActor
final class StorageCleanupItemRowView: NSView {
    let item: StorageCleanupItem
    var onSelectionChanged: ((Bool) -> Void)?
    var onTrashSingle: ((StorageCleanupItem) -> Void)?

    private let checkbox = AppleCircularCheckbox()
    private let revealButton = NSButton()
    private let sizeLabel = CleanupHitThroughTextField(labelWithString: "")
    private var selected: Bool
    private var isHovered = false
    private var hoverArea: NSTrackingArea?

    init(item: StorageCleanupItem, selected: Bool, indented: Bool = false) {
        self.item = item
        self.selected = selected
        super.init(frame: .zero)
        let presentation = Self.presentation(for: item)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 46).isActive = true
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous
        applyRowFill()
        toolTip = Self.buildTooltip(for: item)

        checkbox.state = selected ? .on : .off
        checkbox.target = self
        checkbox.action = #selector(selectionChanged)
        checkbox.setAccessibilityLabel("选择\(presentation.name)")
        checkbox.translatesAutoresizingMaskIntoConstraints = false
        addSubview(checkbox)

        let icon = CleanupHitThroughImageView(image: presentation.icon)
        icon.imageScaling = .scaleProportionallyDown
        icon.translatesAutoresizingMaskIntoConstraints = false
        addSubview(icon)

        let nameLabel = CleanupHitThroughTextField(labelWithString: presentation.name)
        nameLabel.font = .systemFont(ofSize: 12, weight: .medium)
        nameLabel.textColor = .labelColor
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(nameLabel)

        var badgeView: NSTextField?
        if let badge = item.badge, !badge.isEmpty {
            let b = CleanupHitThroughTextField(labelWithString: " \(badge) ")
            b.font = .systemFont(ofSize: 9, weight: .medium)
            b.alignment = .center
            b.wantsLayer = true
            b.layer?.cornerRadius = 4
            b.setContentHuggingPriority(.required, for: .horizontal)
            b.setContentCompressionResistancePriority(.required, for: .horizontal)
            b.translatesAutoresizingMaskIntoConstraints = false
            Self.styleBadge(b, item: item)
            addSubview(b)
            badgeView = b
        }

        let subText = item.subtitle.isEmpty ? abbreviateHomePath(item.path) : item.subtitle
        let subLabel = CleanupHitThroughTextField(labelWithString: subText)
        subLabel.font = .systemFont(ofSize: 9.5)
        subLabel.textColor = .secondaryLabelColor
        subLabel.lineBreakMode = .byTruncatingMiddle
        subLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(subLabel)

        sizeLabel.stringValue = formatStorageBytes(item.bytes)
        sizeLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        sizeLabel.textColor = .labelColor
        sizeLabel.alignment = .right
        sizeLabel.setContentHuggingPriority(.required, for: .horizontal)
        sizeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        sizeLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(sizeLabel)

        revealButton.image = NSImage(systemSymbolName: "folder", accessibilityDescription: "在访达中显示")?
            .withSymbolConfiguration(.init(pointSize: 11.5, weight: .medium))
        revealButton.imagePosition = .imageOnly
        revealButton.isBordered = false
        revealButton.bezelStyle = .inline
        revealButton.contentTintColor = .secondaryLabelColor
        revealButton.alphaValue = 0.0
        revealButton.toolTip = "在访达中显示：\(item.path)"
        revealButton.target = self
        revealButton.action = #selector(revealInFinder)
        revealButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(revealButton)

        let leadingInset: CGFloat = indented ? 24 : 12
        var constraints: [NSLayoutConstraint] = [
            checkbox.leadingAnchor.constraint(equalTo: leadingAnchor, constant: leadingInset),
            checkbox.centerYAnchor.constraint(equalTo: centerYAnchor),
            checkbox.widthAnchor.constraint(equalToConstant: 20),
            checkbox.heightAnchor.constraint(equalToConstant: 20),

            icon.leadingAnchor.constraint(equalTo: checkbox.trailingAnchor, constant: 8),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 20),
            icon.heightAnchor.constraint(equalToConstant: 20),

            nameLabel.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
            nameLabel.topAnchor.constraint(equalTo: topAnchor, constant: 7),

            subLabel.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
            subLabel.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 1.5),
            subLabel.trailingAnchor.constraint(lessThanOrEqualTo: sizeLabel.leadingAnchor, constant: -8),

            sizeLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            sizeLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            revealButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            revealButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            revealButton.widthAnchor.constraint(equalToConstant: 22),
            revealButton.heightAnchor.constraint(equalToConstant: 22)
        ]

        if let badgeView {
            constraints.append(contentsOf: [
                badgeView.leadingAnchor.constraint(equalTo: nameLabel.trailingAnchor, constant: 5),
                badgeView.centerYAnchor.constraint(equalTo: nameLabel.centerYAnchor),
                badgeView.trailingAnchor.constraint(lessThanOrEqualTo: sizeLabel.leadingAnchor, constant: -8)
            ])
        } else {
            constraints.append(nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: sizeLabel.leadingAnchor, constant: -8))
        }
        NSLayoutConstraint.activate(constraints)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyRowFill()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: bounds, options: [.activeAlways, .mouseEnteredAndExited], owner: self)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        isHovered = true
        applyRowFill()
        sizeLabel.alphaValue = 0.0
        revealButton.alphaValue = 0.9
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        isHovered = false
        applyRowFill()
        sizeLabel.alphaValue = 1.0
        revealButton.alphaValue = 0.0
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        let revealItem = NSMenuItem(title: "在访达中显示", action: #selector(revealInFinder), keyEquivalent: "")
        revealItem.target = self
        menu.addItem(revealItem)
        menu.addItem(.separator())
        let title = item.tab == .apps ? "彻底卸载（移入废纸篓）…" : "移入废纸篓…"
        let trashItem = NSMenuItem(title: title, action: #selector(trashSingleTapped), keyEquivalent: "")
        trashItem.target = self
        menu.addItem(trashItem)
        return menu
    }

    private func applyRowFill() {
        if selected {
            layer?.backgroundColor = AppleDesign.rowSelectedFill(in: self)
        } else if isHovered {
            layer?.backgroundColor = AppleDesign.rowHoverFill(in: self)
        } else {
            layer?.backgroundColor = NSColor.clear.cgColor
        }
    }

    func setSelected(_ isSelected: Bool) {
        selected = isSelected
        checkbox.state = isSelected ? .on : .off
        applyRowFill()
    }

    @objc private func selectionChanged() {
        selected = checkbox.state == .on
        applyRowFill()
        onSelectionChanged?(selected)
    }

    @objc private func revealInFinder() {
        let url = URL(fileURLWithPath: item.path)
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    @objc private func trashSingleTapped() {
        onTrashSingle?(item)
    }

    override func mouseDown(with event: NSEvent) {
        setSelected(!selected)
        onSelectionChanged?(selected)
    }

    private static func styleBadge(_ label: NSTextField, item: StorageCleanupItem) {
        if item.tab == .apps {
            label.textColor = AppleDesign.softAmber
            label.layer?.backgroundColor = AppleDesign.cgColor(AppleDesign.softAmber.withAlphaComponent(0.13), in: label)
        } else if !item.isSafeAutoSelect {
            label.textColor = AppleDesign.softAmber
            label.layer?.backgroundColor = AppleDesign.cgColor(AppleDesign.softAmber.withAlphaComponent(0.12), in: label)
        } else {
            label.textColor = .secondaryLabelColor
            label.layer?.backgroundColor = AppleDesign.cgColor(NSColor.labelColor.withAlphaComponent(0.06), in: label)
        }
    }

    private static func buildTooltip(for item: StorageCleanupItem) -> String {
        if item.relatedPaths.isEmpty {
            return "\(item.name)\n\(item.path)"
        }
        let extra = item.relatedPaths.prefix(5).map { "• \(abbreviateHomePath($0))" }.joined(separator: "\n")
        let more = item.relatedPaths.count > 5 ? "\n… 其余 \(item.relatedPaths.count - 5) 项" : ""
        return "\(item.name)\n\(item.path)\n关联残留（\(item.relatedPaths.count) 项）：\n\(extra)\(more)"
    }

    private static func presentation(for item: StorageCleanupItem) -> (name: String, icon: NSImage) {
        switch item.tab {
        case .apps, .bigFiles:
            return (item.name, BoundedIconCache.shared.icon(forFilePath: item.path, size: 20))
        case .ai:
            let sym = item.isSafeAutoSelect ? "sparkles" : (item.badge == "模型" ? "cpu" : "folder.fill")
            return (item.name, BoundedIconCache.shared.symbol(sym, size: 17))
        case .cache:
            if item.categoryID == "userCaches",
               let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: item.name) {
                let bundle = Bundle(url: appURL)
                let friendly = (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                    ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
                    ?? appURL.deletingPathExtension().lastPathComponent
                return (friendly, BoundedIconCache.shared.icon(forFilePath: appURL.path, size: 20))
            }
            let sym = item.isDirectory ? "folder.fill" : "doc.fill"
            return (item.name, BoundedIconCache.shared.symbol(sym, size: 17))
        }
    }
}

// MARK: - Unified Minimalist Disk Cleanup Workbench

@MainActor
final class UnifiedDiskCleanupView: NSView, NSSearchFieldDelegate {
    var onToggleScan: (() -> Void)?
    var onCleanSelected: (([StorageCleanupItem]) -> Void)?
    var onCleanSingle: ((StorageCleanupItem) -> Void)?
    var onCleanXcode: (() -> Void)?
    var onEmptyTrash: (() -> Void)?
    var onAuthorizeFullDiskAccess: (() -> Void)?
    var onRevealAppInFinder: (() -> Void)?
    var onFooterStateChanged: ((CleanupFooterState) -> Void)?
    var onHeightChanged: (() -> Void)?

    private let stack = FullWidthStackView()
    private let fdaBannerCard = LiquidGlassCardView()
    private let headlineCaption = NSTextField(labelWithString: "可清理空间")
    private let headlineValue = NSTextField(labelWithString: "—")
    private let statusLabel = NSTextField(labelWithString: "准备扫描磁盘空间…")
    private let scanButton = MinimalPillButton(title: "全面扫描", symbol: "arrow.clockwise", style: .subtle)
    private let scanSpinner = NSProgressIndicator()
    private let xcodeButton = MinimalPillButton(title: "Xcode 0 B", symbol: "hammer", style: .subtle)
    private let trashButton = MinimalPillButton(title: "废纸篓为空", symbol: "trash", style: .subtle)

    private let filterBar = NSView()
    private let searchBar = AppleSearchBar()
    private let thresholdControl = AppleSegmentedControl(
        labels: BigFileThreshold.allCases.map(\.label),
        style: .compact
    )
    private lazy var searchTrailingFull = searchBar.trailingAnchor.constraint(equalTo: filterBar.trailingAnchor)
    private lazy var searchTrailingWithThreshold = searchBar.trailingAnchor.constraint(equalTo: thresholdControl.leadingAnchor, constant: -6)

    private let rowsStack = FullWidthStackView()
    private let groupedList = AppleInsetGroupedContainer()

    private(set) var currentTab: DiskCleanupTab = .cache
    private(set) var bigFileThreshold: BigFileThreshold = .mb50
    private(set) var searchQuery: String = ""
    private(set) var snapshot: UnifiedCleanupSnapshot?
    private(set) var isBusy: Bool = false
    private(set) var fullDiskAccessStatus: FullDiskAccessStatus = .granted
    private var statusOverride: String?

    private var selectedIDs = Set<String>()
    private var expandedCategoryIDs = Set<String>()
    private var expandedAllList = false
    private var categoryRows: [String: StorageCleanupCategoryRow] = [:]
    private static let initialRowRenderCap = 80

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        setupUI()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: NSSize {
        layoutSubtreeIfNeeded()
        return NSSize(width: AppleDesign.contentWidth, height: max(200, stack.fittingSize.height))
    }

    private func setupUI() {
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 2, left: 0, bottom: 6, right: 0)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        stack.addArrangedSubview(makeFDABannerCard())
        fdaBannerCard.isHidden = true
        stack.addArrangedSubview(makeOverviewAndMaintenanceCard())
        stack.addArrangedSubview(makeFilterBar())

        rowsStack.orientation = .vertical
        rowsStack.alignment = .leading
        rowsStack.spacing = 8
        rowsStack.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(rowsStack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            widthAnchor.constraint(equalToConstant: AppleDesign.contentWidth)
        ])

        applyTabUI()
        rebuildListAndFooter()
    }

    private func makeFDABannerCard() -> NSView {
        let inner = FullWidthStackView()
        inner.orientation = .vertical
        inner.alignment = .leading
        inner.spacing = 7
        inner.edgeInsets = NSEdgeInsets(top: 11, left: 13, bottom: 11, right: 13)
        inner.translatesAutoresizingMaskIntoConstraints = false
        fdaBannerCard.addSubview(inner)
        NSLayoutConstraint.activate([
            inner.leadingAnchor.constraint(equalTo: fdaBannerCard.leadingAnchor),
            inner.trailingAnchor.constraint(equalTo: fdaBannerCard.trailingAnchor),
            inner.topAnchor.constraint(equalTo: fdaBannerCard.topAnchor),
            inner.bottomAnchor.constraint(equalTo: fdaBannerCard.bottomAnchor)
        ])

        let shield = NSImageView(
            image: NSImage(systemSymbolName: "lock.shield", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 12.5, weight: .semibold)) ?? NSImage()
        )
        shield.contentTintColor = AppleDesign.softAmber
        shield.translatesAutoresizingMaskIntoConstraints = false
        shield.widthAnchor.constraint(equalToConstant: 15).isActive = true
        shield.heightAnchor.constraint(equalToConstant: 15).isActive = true

        let title = NSTextField(labelWithString: "一键授权全部目录")
        title.font = .systemFont(ofSize: 12, weight: .semibold)
        title.textColor = .labelColor

        let badge = NSTextField(labelWithString: " 未授权 ")
        badge.font = .systemFont(ofSize: 9.5, weight: .medium)
        badge.textColor = AppleDesign.softAmber
        badge.wantsLayer = true
        badge.layer?.cornerRadius = 5
        badge.layer?.backgroundColor = AppleDesign.cgColor(AppleDesign.softAmber.withAlphaComponent(0.13), in: badge)
        badge.setContentHuggingPriority(.required, for: .horizontal)

        let titleRow = NSStackView(views: [shield, title, NSView(), badge])
        titleRow.orientation = .horizontal
        titleRow.alignment = .centerY
        titleRow.spacing = 6
        inner.addArrangedSubview(titleRow)

        let desc = NSTextField(
            wrappingLabelWithString: "开启「完全磁盘访问」总开关后，即可一次授权桌面、文稿、下载与废纸篓，无需逐个弹窗确认。"
        )
        desc.font = .systemFont(ofSize: 10.5)
        desc.textColor = .secondaryLabelColor
        desc.maximumNumberOfLines = 2
        inner.addArrangedSubview(desc)

        let grantBtn = MinimalPillButton(
            title: "一键授权全部目录",
            symbol: "checkmark.shield",
            style: .primary,
            target: self,
            action: #selector(authorizeFDATapped)
        )
        grantBtn.toolTip = "直达系统设置 → 隐私与安全性 → 完全磁盘访问权限"

        let revealBtn = MinimalPillButton(
            title: "定位应用",
            symbol: "folder",
            style: .subtle,
            target: self,
            action: #selector(revealAppTapped)
        )
        revealBtn.toolTip = "在访达中定位 Super Dashboard.app，方便拖入或勾选"

        let actions = NSStackView(views: [grantBtn, revealBtn, NSView()])
        actions.orientation = .horizontal
        actions.alignment = .centerY
        actions.spacing = 8
        inner.addArrangedSubview(actions)

        return fdaBannerCard
    }

    private func makeOverviewAndMaintenanceCard() -> NSView {
        let card = LiquidGlassCardView()
        let inner = FullWidthStackView()
        inner.orientation = .vertical
        inner.alignment = .leading
        inner.spacing = 8
        inner.edgeInsets = NSEdgeInsets(top: 11, left: 13, bottom: 11, right: 13)
        inner.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(inner)
        NSLayoutConstraint.activate([
            inner.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            inner.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            inner.topAnchor.constraint(equalTo: card.topAnchor),
            inner.bottomAnchor.constraint(equalTo: card.bottomAnchor)
        ])

        headlineCaption.font = .systemFont(ofSize: 11, weight: .medium)
        headlineCaption.textColor = .secondaryLabelColor

        headlineValue.font = .monospacedDigitSystemFont(ofSize: 22, weight: .semibold)
        headlineValue.textColor = .labelColor

        let leftCol = NSStackView(views: [headlineCaption, headlineValue])
        leftCol.orientation = .vertical
        leftCol.alignment = .leading
        leftCol.spacing = 2

        scanSpinner.style = .spinning
        scanSpinner.controlSize = .small
        scanSpinner.isHidden = true

        scanButton.target = self
        scanButton.action = #selector(toggleScanTapped)

        let topRow = NSStackView(views: [leftCol, NSView(), scanSpinner, scanButton])
        topRow.orientation = .horizontal
        topRow.alignment = .centerY
        topRow.spacing = 6
        inner.addArrangedSubview(topRow)

        statusLabel.font = .systemFont(ofSize: 10.5)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail
        inner.addArrangedSubview(statusLabel)

        inner.addArrangedSubview(AppleHairlineSeparatorView())

        xcodeButton.target = self
        xcodeButton.action = #selector(cleanXcodeTapped)
        xcodeButton.toolTip = "清理 Xcode DerivedData 编译中间缓存（不影响工程源码）"

        trashButton.target = self
        trashButton.action = #selector(emptyTrashTapped)
        trashButton.toolTip = "永久清空系统废纸篓（需二次确认）"

        let maintRow = NSStackView(views: [xcodeButton, trashButton])
        maintRow.orientation = .horizontal
        maintRow.distribution = .fillEqually
        maintRow.spacing = 8
        inner.addArrangedSubview(maintRow)

        return card
    }

    private func makeFilterBar() -> NSView {
        filterBar.translatesAutoresizingMaskIntoConstraints = false
        filterBar.heightAnchor.constraint(equalToConstant: 28).isActive = true

        searchBar.field.delegate = self

        thresholdControl.selectedSegment = 0
        thresholdControl.setAccessibilityLabel("大文件体积阈值")
        thresholdControl.target = self
        thresholdControl.action = #selector(thresholdChanged)
        thresholdControl.translatesAutoresizingMaskIntoConstraints = false

        filterBar.addSubview(searchBar)
        filterBar.addSubview(thresholdControl)

        NSLayoutConstraint.activate([
            searchBar.leadingAnchor.constraint(equalTo: filterBar.leadingAnchor),
            searchBar.centerYAnchor.constraint(equalTo: filterBar.centerYAnchor),
            thresholdControl.trailingAnchor.constraint(equalTo: filterBar.trailingAnchor),
            thresholdControl.centerYAnchor.constraint(equalTo: filterBar.centerYAnchor),
            thresholdControl.widthAnchor.constraint(equalToConstant: 144),
            thresholdControl.heightAnchor.constraint(equalToConstant: 26)
        ])
        return filterBar
    }

    // MARK: - Public State API

    func setFullDiskAccessStatus(_ status: FullDiskAccessStatus) {
        fullDiskAccessStatus = status
        let shouldHide = status.isGranted
        let visibilityChanged = fdaBannerCard.isHidden != shouldHide
        fdaBannerCard.isHidden = shouldHide
        updateHeaderMetrics()
        if visibilityChanged {
            notifyHeightChanged()
        }
    }

    func setTab(_ tab: DiskCleanupTab) {
        guard currentTab != tab else { return }
        currentTab = tab
        expandedAllList = false
        applyTabUI()
        rebuildListAndFooter()
        notifyHeightChanged()
    }

    func setThreshold(_ threshold: BigFileThreshold) {
        bigFileThreshold = threshold
        let idx = BigFileThreshold.allCases.firstIndex(of: threshold) ?? 0
        thresholdControl.selectedSegment = idx
        thresholdControl.needsDisplay = true
        expandedAllList = false
        rebuildListAndFooter()
        notifyHeightChanged()
    }

    func setSearchQuery(_ query: String) {
        searchQuery = query
        if searchBar.field.stringValue != query {
            searchBar.field.stringValue = query
        }
        expandedAllList = false
        rebuildListAndFooter()
        notifyHeightChanged()
    }

    func setBusy(_ busy: Bool, message: String? = nil) {
        isBusy = busy
        if let message { statusOverride = message }
        scanSpinner.isHidden = !busy
        if busy { scanSpinner.startAnimation(nil) } else { scanSpinner.stopAnimation(nil) }
        scanButton.title = busy ? "停止" : "全面扫描"
        scanButton.setSymbol(busy ? "xmark" : "arrow.clockwise")
        xcodeButton.isEnabled = !busy
        trashButton.isEnabled = !busy
        updateHeaderMetrics()
        publishFooterState()
        if snapshot == nil {
            rebuildListAndFooter()
        }
    }

    func apply(snapshot newSnapshot: UnifiedCleanupSnapshot, message: String? = nil) {
        snapshot = newSnapshot
        statusOverride = message
        let validIDs = Set(newSnapshot.allItems.map(\.id))
        selectedIDs.formIntersection(validIDs)
        let validCategories = Set(newSnapshot.cacheCategories.map(\.id))
        expandedCategoryIDs.formIntersection(validCategories)
        expandedAllList = false
        rebuildCategoryRowCache(for: newSnapshot)
        updateHeaderMetrics()
        rebuildListAndFooter()
        notifyHeightChanged()
    }

    func updateAuxStats(_ aux: DiskAuxStats, message: String? = nil) {
        if let existing = snapshot {
            snapshot = UnifiedCleanupSnapshot(
                cacheCategories: existing.cacheCategories,
                apps: existing.apps,
                bigFiles: existing.bigFiles,
                aiData: existing.aiData,
                auxStats: aux,
                scannedAt: existing.scannedAt,
                skippedProtectedFolders: existing.skippedProtectedFolders
            )
        }
        if let message { statusOverride = message }
        updateHeaderMetrics()
    }

    func showMessage(_ message: String) {
        statusOverride = message
        statusLabel.stringValue = message
    }

    var selectedItemsInCurrentTab: [StorageCleanupItem] {
        guard let snapshot, !selectedIDs.isEmpty else { return [] }
        return snapshot.items(for: currentTab, bigFileThreshold: bigFileThreshold).filter {
            selectedIDs.contains($0.id)
        }
    }

    var selectedBytesInCurrentTab: Int64 {
        selectedItemsInCurrentTab.reduce(0) { $0 + $1.bytes }
    }

    var safeSelectableIDsInCurrentView: Set<String> {
        snapshot?.safeAutoSelectIDs(for: currentTab, bigFileThreshold: bigFileThreshold, query: searchQuery) ?? []
    }

    var currentFooterState: CleanupFooterState {
        let safeIDs = safeSelectableIDsInCurrentView
        let showSafe = !safeIDs.isEmpty && !safeIDs.isSubset(of: selectedIDs)
        let selectedInTab = selectedItemsInCurrentTab
        let base = currentTab.primaryActionTitle
        let actionTitle: String
        if selectedInTab.isEmpty {
            actionTitle = base
        } else {
            let bytes = selectedInTab.reduce(Int64(0)) { $0 + $1.bytes }
            actionTitle = "\(base) · \(formatStorageBytes(bytes))"
        }
        return CleanupFooterState(
            showSelectSafe: showSafe,
            showClearSelection: !selectedInTab.isEmpty,
            actionTitle: actionTitle,
            canPerformAction: !selectedInTab.isEmpty,
            isBusy: isBusy
        )
    }

    func selectSafeItemsInCurrentView() {
        selectedIDs.formUnion(safeSelectableIDsInCurrentView)
        rebuildListAndFooter()
    }

    func clearSelectionInCurrentTab() {
        guard let snapshot else { return }
        let tabIDs = Set(snapshot.items(for: currentTab, bigFileThreshold: .mb50).map(\.id))
        selectedIDs.subtract(tabIDs)
        rebuildListAndFooter()
    }

    func triggerPrimaryAction() {
        let targets = selectedItemsInCurrentTab
        guard !targets.isEmpty, !isBusy else { return }
        onCleanSelected?(targets)
    }

    // MARK: - UI Sync

    private func applyTabUI() {
        searchBar.field.placeholderString = currentTab.searchPlaceholder
        let isBigFiles = currentTab == .bigFiles
        thresholdControl.isHidden = !isBigFiles
        if isBigFiles {
            searchTrailingFull.isActive = false
            searchTrailingWithThreshold.isActive = true
        } else {
            searchTrailingWithThreshold.isActive = false
            searchTrailingFull.isActive = true
        }
        updateHeaderMetrics()
    }

    private func updateHeaderMetrics() {
        let aux = snapshot?.auxStats ?? DiskAuxStats()
        xcodeButton.title = aux.xcodeDerivedDataBytes > 0
            ? "Xcode \(formatStorageBytes(aux.xcodeDerivedDataBytes))"
            : "Xcode 0 B"
        if aux.trashRequiresFDA && !fullDiskAccessStatus.isGranted {
            trashButton.title = "废纸篓（需授权）"
        } else if aux.trashBytes > 0 || aux.trashCount > 0 {
            trashButton.title = "废纸篓 \(formatStorageBytes(aux.trashBytes)) (\(aux.trashCount))"
        } else {
            trashButton.title = "废纸篓为空"
        }

        guard let snapshot else {
            headlineCaption.stringValue = captionTitle(for: currentTab)
            headlineValue.stringValue = "—"
            statusLabel.stringValue = statusOverride ?? (isBusy ? "正在并发扫描缓存、应用、大文件与 AI 数据…" : "点击「全面扫描」开始分析")
            return
        }

        headlineCaption.stringValue = captionTitle(for: currentTab)
        let currentItems = snapshot.items(for: currentTab, bigFileThreshold: bigFileThreshold, query: searchQuery)
        let currentBytes = currentItems.reduce(Int64(0)) { $0 + $1.bytes }
        if currentTab == .apps {
            headlineValue.stringValue = "\(currentItems.count) 个应用 · \(formatStorageBytes(currentBytes))"
        } else {
            headlineValue.stringValue = formatStorageBytes(currentBytes)
        }

        if let statusOverride, !statusOverride.isEmpty {
            statusLabel.stringValue = statusOverride
        } else if snapshot.skippedProtectedFolders && !fullDiskAccessStatus.isGranted {
            let freePart = aux.freeBytes > 0 ? "磁盘可用 \(formatStorageBytes(aux.freeBytes)) · " : ""
            statusLabel.stringValue = "\(freePart)已跳过受限目录，开启上方总开关后完整扫描"
        } else {
            let freePart = aux.freeBytes > 0 ? "磁盘可用 \(formatStorageBytes(aux.freeBytes)) · " : ""
            let timePart = snapshot.scannedAt.formatted(date: .omitted, time: .shortened)
            statusLabel.stringValue = "\(freePart)\(currentItems.count) 项 · 扫描于 \(timePart)"
        }
    }

    private func captionTitle(for tab: DiskCleanupTab) -> String {
        switch tab {
        case .cache: "可清理缓存"
        case .apps: "已安装应用（含关联残留）"
        case .bigFiles: "大文件（\(bigFileThreshold.label)）"
        case .ai: "AI 工具缓存与模型"
        }
    }

    private func rebuildCategoryRowCache(for snapshot: UnifiedCleanupSnapshot) {
        categoryRows.removeAll()
        for category in snapshot.cacheCategories {
            let row = StorageCleanupCategoryRow(category: category)
            row.onSelectionChanged = { [weak self] selected in
                self?.setCategory(category.id, selected: selected)
            }
            row.onExpansionChanged = { [weak self] expanded in
                self?.setCategory(category.id, expanded: expanded)
            }
            categoryRows[category.id] = row
        }
    }

    private func rebuildListAndFooter() {
        rowsStack.arrangedSubviews.forEach {
            rowsStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }

        guard let snapshot else {
            let hint = isBusy ? "正在并发扫描磁盘项，可随时点击「停止」取消…" : "点击「全面扫描」按需分析，零后台常驻开销"
            rowsStack.addArrangedSubview(makeEmptyCard(text: hint))
            publishFooterState()
            return
        }

        let trimmedQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        var listRows: [NSView] = []
        var overflowRemaining = 0

        if currentTab == .cache && trimmedQuery.isEmpty {
            if snapshot.cacheCategories.isEmpty {
                rowsStack.addArrangedSubview(makeEmptyCard(text: "当前未发现可清理缓存项"))
                updateHeaderMetrics()
                publishFooterState()
                return
            }
            for category in snapshot.cacheCategories {
                guard let catRow = categoryRows[category.id] else { continue }
                let isExpanded = expandedCategoryIDs.contains(category.id)
                catRow.setExpanded(isExpanded)
                updateCategorySelectionState(category)
                listRows.append(catRow)
                guard isExpanded else { continue }
                let limit = expandedAllList ? category.items.count : min(Self.initialRowRenderCap, category.items.count)
                for item in category.items.prefix(limit) {
                    listRows.append(makeItemRow(item, indented: true))
                }
                if category.items.count > limit {
                    overflowRemaining += category.items.count - limit
                }
            }
        } else {
            let list = snapshot.items(for: currentTab, bigFileThreshold: bigFileThreshold, query: trimmedQuery)
            if list.isEmpty {
                let emptyText: String
                if !trimmedQuery.isEmpty {
                    emptyText = "没有匹配「\(trimmedQuery)」的项目"
                } else {
                    switch currentTab {
                    case .cache: emptyText = "未发现可清理缓存项"
                    case .apps: emptyText = "未发现可卸载的第三方应用"
                    case .bigFiles:
                        emptyText = (snapshot.skippedProtectedFolders && !fullDiskAccessStatus.isGranted)
                            ? "已跳过桌面/文稿/下载（避免多次弹窗）；开启上方「一键授权全部目录」即可完整扫描大文件"
                            : "未发现大于 \(bigFileThreshold.label) 的文件"
                    case .ai: emptyText = "未发现常见 AI 工具缓存或本地模型目录"
                    }
                }
                rowsStack.addArrangedSubview(makeEmptyCard(text: emptyText))
                updateHeaderMetrics()
                publishFooterState()
                return
            }
            let limit = expandedAllList ? list.count : min(Self.initialRowRenderCap, list.count)
            for item in list.prefix(limit) {
                listRows.append(makeItemRow(item, indented: false))
            }
            if list.count > limit {
                overflowRemaining = list.count - limit
            }
        }

        groupedList.setRows(listRows, separatorLeadingInset: 42)
        rowsStack.addArrangedSubview(groupedList)
        if overflowRemaining > 0 {
            rowsStack.addArrangedSubview(makeExpandMoreButton(remaining: overflowRemaining))
        }

        updateHeaderMetrics()
        publishFooterState()
    }

    private func makeItemRow(_ item: StorageCleanupItem, indented: Bool) -> StorageCleanupItemRowView {
        let row = StorageCleanupItemRowView(
            item: item,
            selected: selectedIDs.contains(item.id),
            indented: indented
        )
        row.onSelectionChanged = { [weak self] selected in
            self?.setItem(item, selected: selected)
        }
        row.onTrashSingle = { [weak self] target in
            self?.onCleanSingle?(target)
        }
        return row
    }

    private func makeEmptyCard(text: String) -> NSView {
        let card = LiquidGlassCardView()
        let inner = FullWidthStackView()
        inner.orientation = .vertical
        inner.alignment = .leading
        inner.edgeInsets = NSEdgeInsets(top: 22, left: 16, bottom: 22, right: 16)
        inner.translatesAutoresizingMaskIntoConstraints = false
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: 11.5)
        label.textColor = .secondaryLabelColor
        label.alignment = .center
        inner.addArrangedSubview(label)
        card.addSubview(inner)
        NSLayoutConstraint.activate([
            inner.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            inner.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            inner.topAnchor.constraint(equalTo: card.topAnchor),
            inner.bottomAnchor.constraint(equalTo: card.bottomAnchor)
        ])
        return card
    }

    private func makeExpandMoreButton(remaining: Int) -> NSView {
        MinimalPillButton(title: "展开其余 \(remaining) 项…", style: .subtle, target: self, action: #selector(expandAllTapped))
    }

    private func updateCategorySelectionState(_ category: StorageCleanupCategory) {
        let count = category.items.reduce(0) { $0 + (selectedIDs.contains($1.id) ? 1 : 0) }
        let state: NSControl.StateValue = count == 0 ? .off : (count == category.items.count ? .on : .mixed)
        categoryRows[category.id]?.setSelectionState(state)
    }

    private func publishFooterState() {
        onFooterStateChanged?(currentFooterState)
    }

    private func setCategory(_ categoryID: String, selected: Bool) {
        guard let category = snapshot?.cacheCategories.first(where: { $0.id == categoryID }) else { return }
        let ids = Set(category.items.map(\.id))
        if selected { selectedIDs.formUnion(ids) } else { selectedIDs.subtract(ids) }
        rebuildListAndFooter()
    }

    private func setCategory(_ categoryID: String, expanded: Bool) {
        if expanded { expandedCategoryIDs.insert(categoryID) } else { expandedCategoryIDs.remove(categoryID) }
        expandedAllList = false
        rebuildListAndFooter()
        notifyHeightChanged()
    }

    private func setItem(_ item: StorageCleanupItem, selected: Bool) {
        if selected { selectedIDs.insert(item.id) } else { selectedIDs.remove(item.id) }
        if item.tab == .cache,
           let category = snapshot?.cacheCategories.first(where: { $0.id == item.categoryID }) {
            updateCategorySelectionState(category)
        }
        publishFooterState()
    }

    private func notifyHeightChanged() {
        invalidateIntrinsicContentSize()
        DispatchQueue.main.async { [weak self] in self?.onHeightChanged?() }
    }

    // MARK: - Actions

    func controlTextDidChange(_ obj: Notification) {
        searchQuery = searchBar.field.stringValue
        expandedAllList = false
        rebuildListAndFooter()
        notifyHeightChanged()
    }

    @objc private func toggleScanTapped() { onToggleScan?() }

    @objc private func thresholdChanged() {
        let idx = min(max(0, thresholdControl.selectedSegment), BigFileThreshold.allCases.count - 1)
        bigFileThreshold = BigFileThreshold.allCases[idx]
        expandedAllList = false
        rebuildListAndFooter()
        notifyHeightChanged()
    }

    @objc private func cleanXcodeTapped() {
        guard !isBusy else { return }
        onCleanXcode?()
    }

    @objc private func emptyTrashTapped() {
        guard !isBusy else { return }
        onEmptyTrash?()
    }

    @objc private func authorizeFDATapped() {
        onAuthorizeFullDiskAccess?()
    }

    @objc private func revealAppTapped() {
        onRevealAppInFinder?()
    }

    @objc private func expandAllTapped() {
        expandedAllList = true
        rebuildListAndFooter()
        notifyHeightChanged()
    }
}
