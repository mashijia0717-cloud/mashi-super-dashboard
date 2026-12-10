import AppKit

@MainActor
final class RunningAppsToolbarView: NSView, NSSearchFieldDelegate {
    var onChange: ((RunningAppsSortMode) -> Void)?
    var onSubmodeChange: ((RunningPageSubmode) -> Void)?
    var onSearchChange: ((String) -> Void)?
    var onRefreshPorts: (() -> Void)?
    var onProcessSortChange: ((ProcessSortOrder) -> Void)?
    var onProcessFilterChange: ((ProcessKindFilter) -> Void)?
    var onRefreshProcesses: (() -> Void)?

    private let submodeSegment = AppleSegmentedControl(
        labels: RunningPageSubmode.allCases.map(\.title),
        style: .compact
    )
    private let summaryLabel = NSTextField(labelWithString: "")
    private let popup = NSPopUpButton()
    private let processSortSegment = AppleSegmentedControl(
        labels: ProcessSortOrder.allCases.map(\.title),
        style: .compact
    )
    private let refreshActionButton = NSButton()
    private let searchBar = AppleSearchBar()
    private let processKindSegment = AppleSegmentedControl(
        labels: ProcessKindFilter.allCases.map(\.title),
        style: .compact
    )
    private var currentSubmode: RunningPageSubmode

    private lazy var searchBottom = searchBar.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2)
    private lazy var segmentBottom = submodeSegment.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2)
    private lazy var searchTrailingFull = searchBar.trailingAnchor.constraint(equalTo: trailingAnchor)
    private lazy var searchTrailingWithFilter = searchBar.trailingAnchor.constraint(equalTo: processKindSegment.leadingAnchor, constant: -6)

    init(
        mode: RunningAppsSortMode,
        submode: RunningPageSubmode = .apps,
        query: String = "",
        processSort: ProcessSortOrder = .cpu,
        processFilter: ProcessKindFilter = .all
    ) {
        self.currentSubmode = submode
        super.init(frame: .zero)

        submodeSegment.selectedSegment = RunningPageSubmode.allCases.firstIndex(of: submode) ?? 0
        submodeSegment.setAccessibilityLabel("运行页面内容")
        submodeSegment.target = self
        submodeSegment.action = #selector(submodeChanged)
        submodeSegment.translatesAutoresizingMaskIntoConstraints = false

        summaryLabel.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
        summaryLabel.textColor = .secondaryLabelColor
        summaryLabel.lineBreakMode = .byTruncatingTail
        summaryLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        summaryLabel.translatesAutoresizingMaskIntoConstraints = false

        popup.addItems(withTitles: RunningAppsSortMode.allCases.map(\.title))
        popup.selectItem(at: RunningAppsSortMode.allCases.firstIndex(of: mode) ?? 0)
        popup.controlSize = .small
        popup.isBordered = false
        popup.font = .systemFont(ofSize: 11, weight: .medium)
        popup.target = self
        popup.action = #selector(changed)
        popup.translatesAutoresizingMaskIntoConstraints = false

        processSortSegment.selectedSegment = ProcessSortOrder.allCases.firstIndex(of: processSort) ?? 0
        processSortSegment.setAccessibilityLabel("进程排序方式")
        processSortSegment.target = self
        processSortSegment.action = #selector(processSortChanged)
        processSortSegment.translatesAutoresizingMaskIntoConstraints = false

        refreshActionButton.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: "刷新")
        refreshActionButton.imagePosition = .imageOnly
        refreshActionButton.controlSize = .small
        refreshActionButton.bezelStyle = .inline
        refreshActionButton.isBordered = false
        refreshActionButton.contentTintColor = .secondaryLabelColor
        refreshActionButton.target = self
        refreshActionButton.action = #selector(refreshTapped)
        refreshActionButton.translatesAutoresizingMaskIntoConstraints = false

        searchBar.field.stringValue = query
        searchBar.field.delegate = self

        processKindSegment.selectedSegment = ProcessKindFilter.allCases.firstIndex(of: processFilter) ?? 0
        processKindSegment.setAccessibilityLabel("进程类型筛选")
        processKindSegment.target = self
        processKindSegment.action = #selector(processFilterChanged)
        processKindSegment.translatesAutoresizingMaskIntoConstraints = false

        addSubview(submodeSegment)
        addSubview(summaryLabel)
        addSubview(popup)
        addSubview(processSortSegment)
        addSubview(refreshActionButton)
        addSubview(searchBar)
        addSubview(processKindSegment)

        NSLayoutConstraint.activate([
            submodeSegment.leadingAnchor.constraint(equalTo: leadingAnchor),
            submodeSegment.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            submodeSegment.widthAnchor.constraint(equalToConstant: 196),
            submodeSegment.heightAnchor.constraint(equalToConstant: 26),

            summaryLabel.leadingAnchor.constraint(equalTo: submodeSegment.trailingAnchor, constant: 8),
            summaryLabel.centerYAnchor.constraint(equalTo: submodeSegment.centerYAnchor),
            summaryLabel.trailingAnchor.constraint(lessThanOrEqualTo: popup.leadingAnchor, constant: -4),

            popup.trailingAnchor.constraint(equalTo: trailingAnchor),
            popup.centerYAnchor.constraint(equalTo: submodeSegment.centerYAnchor),
            popup.widthAnchor.constraint(equalToConstant: 66),

            refreshActionButton.trailingAnchor.constraint(equalTo: trailingAnchor),
            refreshActionButton.centerYAnchor.constraint(equalTo: submodeSegment.centerYAnchor),
            refreshActionButton.widthAnchor.constraint(equalToConstant: 24),
            refreshActionButton.heightAnchor.constraint(equalToConstant: 24),

            processSortSegment.trailingAnchor.constraint(equalTo: refreshActionButton.leadingAnchor, constant: -6),
            processSortSegment.centerYAnchor.constraint(equalTo: submodeSegment.centerYAnchor),
            processSortSegment.widthAnchor.constraint(equalToConstant: 96),
            processSortSegment.heightAnchor.constraint(equalToConstant: 26),

            searchBar.leadingAnchor.constraint(equalTo: leadingAnchor),
            searchBar.topAnchor.constraint(equalTo: submodeSegment.bottomAnchor, constant: 8),

            processKindSegment.trailingAnchor.constraint(equalTo: trailingAnchor),
            processKindSegment.centerYAnchor.constraint(equalTo: searchBar.centerYAnchor),
            processKindSegment.widthAnchor.constraint(equalToConstant: 126),
            processKindSegment.heightAnchor.constraint(equalToConstant: 26)
        ])
        applySubmode(submode)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func updateSummary(
        _ text: String,
        submode: RunningPageSubmode,
        mode: RunningAppsSortMode,
        processSort: ProcessSortOrder = .cpu,
        processFilter: ProcessKindFilter = .all
    ) {
        currentSubmode = submode
        summaryLabel.stringValue = text
        let targetSegment = RunningPageSubmode.allCases.firstIndex(of: submode) ?? 0
        if submodeSegment.selectedSegment != targetSegment {
            submodeSegment.selectedSegment = targetSegment
        }
        let targetSort = RunningAppsSortMode.allCases.firstIndex(of: mode) ?? 0
        if popup.indexOfSelectedItem != targetSort {
            popup.selectItem(at: targetSort)
        }
        let targetProcSort = ProcessSortOrder.allCases.firstIndex(of: processSort) ?? 0
        if processSortSegment.selectedSegment != targetProcSort {
            processSortSegment.selectedSegment = targetProcSort
        }
        let targetProcFilter = ProcessKindFilter.allCases.firstIndex(of: processFilter) ?? 0
        if processKindSegment.selectedSegment != targetProcFilter {
            processKindSegment.selectedSegment = targetProcFilter
        }
        applySubmode(submode)
    }

    private func applySubmode(_ submode: RunningPageSubmode) {
        currentSubmode = submode
        popup.isHidden = submode != .apps
        processSortSegment.isHidden = submode != .processes
        refreshActionButton.isHidden = !(submode == .ports || submode == .processes)
        summaryLabel.isHidden = submode == .menuBar || submode == .processes
        searchBar.isHidden = submode == .menuBar
        processKindSegment.isHidden = submode != .processes

        if searchBar.isHidden {
            searchBottom.isActive = false
            segmentBottom.isActive = true
        } else {
            segmentBottom.isActive = false
            searchBottom.isActive = true
        }

        if submode == .processes {
            searchTrailingFull.isActive = false
            searchTrailingWithFilter.isActive = true
            refreshActionButton.toolTip = "刷新进程快照"
        } else {
            searchTrailingWithFilter.isActive = false
            searchTrailingFull.isActive = true
            refreshActionButton.toolTip = "重新扫描本机监听端口"
        }

        switch submode {
        case .apps:
            searchBar.field.placeholderString = "搜索应用名称或 Bundle ID"
        case .processes:
            searchBar.field.placeholderString = "搜索进程名、PID 或路径"
        case .ports:
            searchBar.field.placeholderString = "搜索端口号、进程名或 PID"
        case .menuBar:
            break
        }
    }

    func controlTextDidChange(_ obj: Notification) {
        onSearchChange?(searchBar.field.stringValue)
    }

    @objc private func submodeChanged() {
        let idx = min(max(0, submodeSegment.selectedSegment), RunningPageSubmode.allCases.count - 1)
        let next = RunningPageSubmode.allCases[idx]
        applySubmode(next)
        onSubmodeChange?(next)
    }

    @objc private func refreshTapped() {
        if currentSubmode == .processes {
            onRefreshProcesses?()
        } else {
            onRefreshPorts?()
        }
    }

    @objc private func processSortChanged() {
        let idx = min(max(0, processSortSegment.selectedSegment), ProcessSortOrder.allCases.count - 1)
        onProcessSortChange?(ProcessSortOrder.allCases[idx])
    }

    @objc private func processFilterChanged() {
        let idx = min(max(0, processKindSegment.selectedSegment), ProcessKindFilter.allCases.count - 1)
        onProcessFilterChange?(ProcessKindFilter.allCases[idx])
    }

    @objc private func changed() {
        let index = min(
            max(0, popup.indexOfSelectedItem),
            RunningAppsSortMode.allCases.count - 1
        )
        onChange?(RunningAppsSortMode.allCases[index])
    }
}

// MARK: - Running App Row (Inset Grouped Row, No Individual Box Border)

@MainActor
class RunningAppRowView: NSView {
    private(set) var app: RunningApp
    var onKill: (() -> Void)?
    var onGracefulQuit: (() -> Void)?

    private let iconView = NSImageView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private let memLabel = NSTextField(labelWithString: "")
    private let finderButton = NSButton()
    private let killButton = NSButton()
    private var isHovered = false
    private var hoverTrackingArea: NSTrackingArea?

    init(app: RunningApp, frame: NSRect = .zero) {
        self.app = app
        super.init(frame: frame)
        setupViews()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupViews() {
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 48).isActive = true
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous

        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(iconView)

        nameLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
        nameLabel.textColor = .labelColor
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.isEditable = false
        nameLabel.isBordered = false
        nameLabel.drawsBackground = false
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(nameLabel)

        detailLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.lineBreakMode = .byTruncatingTail
        detailLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(detailLabel)

        memLabel.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        memLabel.textColor = .labelColor
        memLabel.alignment = .right
        memLabel.setContentHuggingPriority(.required, for: .horizontal)
        memLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        memLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(memLabel)

        finderButton.image = NSImage(systemSymbolName: "folder", accessibilityDescription: "在访达中显示")
        finderButton.imagePosition = .imageOnly
        finderButton.contentTintColor = .secondaryLabelColor
        finderButton.bezelStyle = .inline
        finderButton.isBordered = false
        finderButton.target = self
        finderButton.action = #selector(revealInFinder)
        finderButton.alphaValue = 0.0
        finderButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(finderButton)

        killButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "退出")
        killButton.imagePosition = .imageOnly
        killButton.contentTintColor = .secondaryLabelColor
        killButton.bezelStyle = .inline
        killButton.isBordered = false
        killButton.target = self
        killButton.action = #selector(killAction)
        killButton.alphaValue = 0.0
        killButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(killButton)

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 24),
            iconView.heightAnchor.constraint(equalToConstant: 24),

            nameLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 10),
            nameLabel.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: memLabel.leadingAnchor, constant: -8),

            detailLabel.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
            detailLabel.trailingAnchor.constraint(lessThanOrEqualTo: memLabel.leadingAnchor, constant: -8),
            detailLabel.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 2),

            memLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            memLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            killButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            killButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            killButton.widthAnchor.constraint(equalToConstant: 22),
            killButton.heightAnchor.constraint(equalToConstant: 22),

            finderButton.trailingAnchor.constraint(equalTo: killButton.leadingAnchor, constant: -4),
            finderButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            finderButton.widthAnchor.constraint(equalToConstant: 22),
            finderButton.heightAnchor.constraint(equalToConstant: 22)
        ])
        update(app: app)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyHoverFill()
    }

    private func applyHoverFill() {
        layer?.backgroundColor = isHovered ? AppleDesign.rowHoverFill(in: self) : NSColor.clear.cgColor
    }

    func update(app: RunningApp) {
        self.app = app
        iconView.image = BoundedIconCache.shared.icon(
            forBundleID: app.bundleIdentifier,
            fallbackPath: app.executableURL?.path,
            size: 24
        )
        nameLabel.stringValue = app.localizedName
        memLabel.stringValue = formatMemory(app.residentMemoryBytes)
        detailLabel.stringValue = [
            app.cpuUsage.map { String(format: "CPU %.1f%%", $0 * 100) } ?? "CPU 采样中",
            app.energyLevel,
            formatDuration(app.runningDuration)
        ].joined(separator: " · ")
        finderButton.toolTip = "在访达中显示 \(app.localizedName)"
        killButton.toolTip = "强制退出（右键可普通退出或访达定位）"
        killButton.setAccessibilityLabel("退出 \(app.localizedName)")
        toolTip = "\(app.localizedName) (PID \(app.identity.processIdentifier))\(app.bundleIdentifier.map { " · \($0)" } ?? "")"
    }

    @objc private func killAction() { onKill?() }
    @objc private func gracefulQuitAction() { onGracefulQuit?() }

    @objc private func revealInFinder() {
        if let bundleID = app.bundleIdentifier,
           let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            NSWorkspace.shared.activateFileViewerSelecting([appURL])
        } else if let execURL = app.executableURL {
            NSWorkspace.shared.activateFileViewerSelecting([execURL])
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        let quitItem = NSMenuItem(title: "普通退出“\(app.localizedName)”", action: #selector(gracefulQuitAction), keyEquivalent: "")
        quitItem.target = self
        menu.addItem(quitItem)
        let forceItem = NSMenuItem(title: "强制退出“\(app.localizedName)”…", action: #selector(killAction), keyEquivalent: "")
        forceItem.target = self
        menu.addItem(forceItem)
        menu.addItem(.separator())
        let finderItem = NSMenuItem(title: "在访达中显示", action: #selector(revealInFinder), keyEquivalent: "")
        finderItem.target = self
        menu.addItem(finderItem)
        return menu
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea { removeTrackingArea(hoverTrackingArea) }
        hoverTrackingArea = NSTrackingArea(
            rect: bounds,
            options: [.activeAlways, .mouseEnteredAndExited],
            owner: self
        )
        addTrackingArea(hoverTrackingArea!)
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        isHovered = true
        applyHoverFill()
        memLabel.alphaValue = 0.0
        finderButton.alphaValue = 0.85
        killButton.contentTintColor = AppleDesign.softRed
        killButton.alphaValue = 0.92
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        isHovered = false
        applyHoverFill()
        memLabel.alphaValue = 1.0
        finderButton.alphaValue = 0.0
        killButton.alphaValue = 0.0
    }

    private func formatMemory(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .memory)
    }

    private func formatDuration(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds / 60)
        if minutes < 60 { return "\(minutes) 分钟" }
        if minutes < 24 * 60 { return "\(minutes / 60) 小时" }
        return "\(minutes / (24 * 60)) 天"
    }
}

// MARK: - Full System Process Row (Inset Grouped Row)

@MainActor
final class SystemProcessRowView: NSView {
    private(set) var entry: SystemProcessEntry
    var onQuit: ((SystemProcessEntry) -> Void)?
    var onForceQuit: ((SystemProcessEntry) -> Void)?

    private let iconView = NSImageView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let kindBadge = NSTextField(labelWithString: "")
    private let pidLabel = NSTextField(labelWithString: "")
    private let cpuLabel = NSTextField(labelWithString: "")
    private let memLabel = NSTextField(labelWithString: "")
    private let quitButton = NSButton()
    private var isHovered = false
    private var hoverArea: NSTrackingArea?

    init(entry: SystemProcessEntry) {
        self.entry = entry
        super.init(frame: .zero)
        setup()
        update(entry: entry)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setup() {
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 46).isActive = true
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous

        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(iconView)

        nameLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
        nameLabel.textColor = .labelColor
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(nameLabel)

        kindBadge.font = .systemFont(ofSize: 9, weight: .medium)
        kindBadge.alignment = .center
        kindBadge.wantsLayer = true
        kindBadge.layer?.cornerRadius = 4
        kindBadge.setContentHuggingPriority(.required, for: .horizontal)
        kindBadge.setContentCompressionResistancePriority(.required, for: .horizontal)
        kindBadge.translatesAutoresizingMaskIntoConstraints = false
        addSubview(kindBadge)

        pidLabel.font = .monospacedDigitSystemFont(ofSize: 9.5, weight: .regular)
        pidLabel.textColor = .tertiaryLabelColor
        pidLabel.lineBreakMode = .byTruncatingTail
        pidLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(pidLabel)

        cpuLabel.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
        cpuLabel.alignment = .right
        cpuLabel.setContentHuggingPriority(.required, for: .horizontal)
        cpuLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        cpuLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(cpuLabel)

        memLabel.font = .monospacedDigitSystemFont(ofSize: 9.5, weight: .regular)
        memLabel.textColor = .secondaryLabelColor
        memLabel.alignment = .right
        memLabel.setContentHuggingPriority(.required, for: .horizontal)
        memLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        memLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(memLabel)

        quitButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "结束进程")
        quitButton.imagePosition = .imageOnly
        quitButton.bezelStyle = .inline
        quitButton.isBordered = false
        quitButton.contentTintColor = AppleDesign.softRed
        quitButton.alphaValue = 0.0
        quitButton.target = self
        quitButton.action = #selector(quitTapped)
        quitButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(quitButton)

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 20),
            iconView.heightAnchor.constraint(equalToConstant: 20),

            nameLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 10),
            nameLabel.topAnchor.constraint(equalTo: topAnchor, constant: 7),
            nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: kindBadge.leadingAnchor, constant: -5),

            kindBadge.leadingAnchor.constraint(equalTo: nameLabel.trailingAnchor, constant: 5),
            kindBadge.centerYAnchor.constraint(equalTo: nameLabel.centerYAnchor),
            kindBadge.trailingAnchor.constraint(lessThanOrEqualTo: cpuLabel.leadingAnchor, constant: -8),

            pidLabel.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
            pidLabel.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 2),
            pidLabel.trailingAnchor.constraint(lessThanOrEqualTo: memLabel.leadingAnchor, constant: -8),

            cpuLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            cpuLabel.topAnchor.constraint(equalTo: topAnchor, constant: 7),
            cpuLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 48),

            memLabel.trailingAnchor.constraint(equalTo: cpuLabel.trailingAnchor),
            memLabel.topAnchor.constraint(equalTo: cpuLabel.bottomAnchor, constant: 1),

            quitButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            quitButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            quitButton.widthAnchor.constraint(equalToConstant: 24),
            quitButton.heightAnchor.constraint(equalToConstant: 24)
        ])
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyHoverFill()
        styleBadge()
    }

    private func applyHoverFill() {
        layer?.backgroundColor = isHovered ? AppleDesign.rowHoverFill(in: self) : NSColor.clear.cgColor
    }

    private func styleBadge() {
        if entry.isGUIApp {
            kindBadge.stringValue = " 应用 "
            kindBadge.textColor = AppleDesign.softBlue
            kindBadge.layer?.backgroundColor = AppleDesign.softBlue.withAlphaComponent(0.12).cgColor
        } else {
            kindBadge.stringValue = " 后台 "
            kindBadge.textColor = .secondaryLabelColor
            kindBadge.layer?.backgroundColor = AppleDesign.subtleTileFill(in: self)
        }
    }

    func update(entry: SystemProcessEntry) {
        self.entry = entry
        iconView.image = BoundedIconCache.shared.icon(forProcess: entry, size: 20)
        nameLabel.stringValue = entry.name
        styleBadge()
        pidLabel.stringValue = "PID \(entry.pid)"
        cpuLabel.stringValue = String(format: "%.1f%%", entry.cpuPercent)
        cpuLabel.textColor = entry.cpuPercent >= 50 ? AppleDesign.softAmber : .labelColor
        memLabel.stringValue = ByteCountFormatter.string(fromByteCount: entry.memoryBytes, countStyle: .memory)
        quitButton.toolTip = "点击结束 \(entry.name)（右键可强制结束或访达定位）"
        quitButton.setAccessibilityLabel("结束进程 \(entry.name)")
        toolTip = "\(entry.name) · PID \(entry.pid)\n\(entry.executablePath)"
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        let quitItem = NSMenuItem(title: "结束进程“\(entry.name)”", action: #selector(quitTapped), keyEquivalent: "")
        quitItem.target = self
        menu.addItem(quitItem)
        let forceItem = NSMenuItem(title: "强制结束“\(entry.name)”…", action: #selector(forceQuitTapped), keyEquivalent: "")
        forceItem.target = self
        menu.addItem(forceItem)
        if FileManager.default.fileExists(atPath: entry.executablePath) {
            menu.addItem(.separator())
            let revealItem = NSMenuItem(title: "在访达中显示", action: #selector(revealInFinder), keyEquivalent: "")
            revealItem.target = self
            menu.addItem(revealItem)
        }
        return menu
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
        applyHoverFill()
        cpuLabel.alphaValue = 0.0
        memLabel.alphaValue = 0.0
        quitButton.alphaValue = 0.92
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        isHovered = false
        applyHoverFill()
        cpuLabel.alphaValue = 1.0
        memLabel.alphaValue = 1.0
        quitButton.alphaValue = 0.0
    }

    @objc private func quitTapped() { onQuit?(entry) }
    @objc private func forceQuitTapped() { onForceQuit?(entry) }

    @objc private func revealInFinder() {
        let targetPath = BoundedIconCache.enclosingAppBundlePath(for: entry.executablePath) ?? entry.executablePath
        guard FileManager.default.fileExists(atPath: targetPath) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: targetPath)])
    }
}

// MARK: - Listening Port Row (Inset Grouped Row)

@MainActor
final class ListeningPortRowView: NSView {
    private(set) var item: ListeningPortItem
    var onTerminatePID: ((ListeningPortItem) -> Void)?
    var onCopied: ((String) -> Void)?

    private let badgeLabel = NSTextField(labelWithString: "")
    private let titleLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private let copyButton = NSButton()
    private let openButton = NSButton()
    private let stopButton = NSButton()
    private var isHovered = false
    private var hoverArea: NSTrackingArea?

    init(item: ListeningPortItem) {
        self.item = item
        super.init(frame: .zero)
        setup()
        update(item: item)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setup() {
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 46).isActive = true
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous

        badgeLabel.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
        badgeLabel.textColor = .labelColor
        badgeLabel.alignment = .center
        badgeLabel.wantsLayer = true
        badgeLabel.layer?.cornerRadius = 6
        badgeLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(badgeLabel)

        titleLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(titleLabel)

        detailLabel.font = .monospacedDigitSystemFont(ofSize: 9.5, weight: .regular)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.lineBreakMode = .byTruncatingMiddle
        detailLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(detailLabel)

        for (btn, sym, tip, act) in [
            (copyButton, "doc.on.doc", "复制地址", #selector(copyAddress)),
            (openButton, "safari", "在浏览器打开", #selector(openInBrowser)),
            (stopButton, "xmark.circle.fill", "结束监听进程", #selector(stopProcess))
        ] {
            btn.image = NSImage(systemSymbolName: sym, accessibilityDescription: tip)
            btn.imagePosition = .imageOnly
            btn.bezelStyle = .inline
            btn.isBordered = false
            btn.contentTintColor = btn === stopButton ? AppleDesign.softRed : .secondaryLabelColor
            btn.toolTip = tip
            btn.target = self
            btn.action = act
            btn.alphaValue = 0.0
            btn.translatesAutoresizingMaskIntoConstraints = false
            addSubview(btn)
        }

        NSLayoutConstraint.activate([
            badgeLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            badgeLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            badgeLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 54),
            badgeLabel.heightAnchor.constraint(equalToConstant: 23),

            titleLabel.leadingAnchor.constraint(equalTo: badgeLabel.trailingAnchor, constant: 10),
            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 7),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: copyButton.leadingAnchor, constant: -6),

            detailLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            detailLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 2),
            detailLabel.trailingAnchor.constraint(lessThanOrEqualTo: copyButton.leadingAnchor, constant: -6),

            copyButton.trailingAnchor.constraint(equalTo: openButton.leadingAnchor, constant: -3),
            copyButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            copyButton.widthAnchor.constraint(equalToConstant: 22),
            copyButton.heightAnchor.constraint(equalToConstant: 22),

            openButton.trailingAnchor.constraint(equalTo: stopButton.leadingAnchor, constant: -3),
            openButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            openButton.widthAnchor.constraint(equalToConstant: 22),
            openButton.heightAnchor.constraint(equalToConstant: 22),

            stopButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            stopButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            stopButton.widthAnchor.constraint(equalToConstant: 22),
            stopButton.heightAnchor.constraint(equalToConstant: 22)
        ])
        applyAppearance()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }

    private func applyAppearance() {
        layer?.backgroundColor = isHovered ? AppleDesign.rowHoverFill(in: self) : NSColor.clear.cgColor
        badgeLabel.layer?.backgroundColor = AppleDesign.subtleTileFill(in: self)
    }

    func update(item: ListeningPortItem) {
        self.item = item
        badgeLabel.stringValue = ":\(item.port)"
        titleLabel.stringValue = item.processName
        detailLabel.stringValue = "\(item.address) · PID \(item.pid)"
        toolTip = "\(item.processName) 监听 \(item.address) (PID \(item.pid))"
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
        applyAppearance()
        copyButton.alphaValue = 0.85
        openButton.alphaValue = 0.85
        stopButton.alphaValue = 0.92
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        isHovered = false
        applyAppearance()
        copyButton.alphaValue = 0.0
        openButton.alphaValue = 0.0
        stopButton.alphaValue = 0.0
    }

    @objc private func copyAddress() {
        let text = "http://127.0.0.1:\(item.port)"
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        onCopied?("已复制 \(text)")
    }

    @objc private func openInBrowser() {
        guard let url = item.browserURL else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func stopProcess() { onTerminatePID?(item) }
}
