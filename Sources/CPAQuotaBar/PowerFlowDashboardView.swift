import AppKit
import QuartzCore

@MainActor
final class PowerFlowDashboardView: NSView {
    var onHeightChanged: (() -> Void)?
    var onRefreshNearbyDevices: (() -> Void)?

    private let heroCard = AppleBatteryHeroCard()
    private let nearbyBatteryBars = NearbyDeviceBatteryGroupView()
    private let flowCard = PowerFlowTopologyCardView()
    private let detailsCard = PowerDetailsCardView()

    private var nearbyHeightConstraint: NSLayoutConstraint?
    private var dashboardHeightConstraint: NSLayoutConstraint?

    private static let fixedContentHeight: CGFloat = 80 + 7 + 7 + 136 + 7 + 162 // 399

    init(snapshot: PowerFlowSnapshot = .placeholder) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: AppleDesign.contentWidth).isActive = true

        let initialNearbyHeight = nearbyBatteryBars.preferredHeight
        let dashboardHeight = heightAnchor.constraint(
            equalToConstant: Self.fixedContentHeight + initialNearbyHeight
        )
        dashboardHeight.isActive = true
        dashboardHeightConstraint = dashboardHeight

        heroCard.translatesAutoresizingMaskIntoConstraints = false
        heroCard.heightAnchor.constraint(equalToConstant: 80).isActive = true
        heroCard.onOpenBatterySettings = { [weak self] in
            self?.openBatterySettings()
        }

        nearbyBatteryBars.translatesAutoresizingMaskIntoConstraints = false
        let nearbyHeight = nearbyBatteryBars.heightAnchor.constraint(
            equalToConstant: initialNearbyHeight
        )
        nearbyHeight.isActive = true
        nearbyHeightConstraint = nearbyHeight
        nearbyBatteryBars.onExpansionChanged = { [weak self] _ in
            self?.syncLayoutHeights(notify: true)
        }
        nearbyBatteryBars.onRefreshRequested = { [weak self] in
            self?.onRefreshNearbyDevices?()
        }

        flowCard.translatesAutoresizingMaskIntoConstraints = false
        flowCard.heightAnchor.constraint(equalToConstant: 136).isActive = true

        detailsCard.translatesAutoresizingMaskIntoConstraints = false
        detailsCard.heightAnchor.constraint(equalToConstant: 162).isActive = true

        let stack = NSStackView(views: [heroCard, nearbyBatteryBars, flowCard, detailsCard])
        stack.orientation = .vertical
        stack.alignment = .width
        stack.spacing = 7
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])

        update(snapshot)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(_ snapshot: PowerFlowSnapshot) {
        let routing = PowerFlowRouting(snapshot: snapshot)
        heroCard.update(snapshot, routing: routing)
        nearbyBatteryBars.update(snapshot.nearbyDevices, peripherals: snapshot.wirelessPeripherals)
        syncLayoutHeights(notify: true)
        flowCard.update(snapshot)
        detailsCard.update(snapshot)

        setAccessibilityRole(.group)
        setAccessibilityLabel("电源流向")
        setAccessibilityValue("\(percent(snapshot.batteryLevel))，\(routing.title)")
    }

    func setAnimationsActive(_ active: Bool) {
        heroCard.setAnimationsActive(active)
        flowCard.setAnimationsActive(active)
    }

    private func openBatterySettings() {
        let urls = [
            "x-apple.systempreferences:com.apple.Battery-Settings.extension",
            "x-apple.systempreferences:com.apple.preference.battery"
        ].compactMap(URL.init(string:))
        guard !urls.contains(where: { NSWorkspace.shared.open($0) }) else { return }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "无法打开电池设置"
        alert.informativeText = "请在系统设置中打开“电池”，再进入“充电”旁的信息按钮调整限制。"
        alert.addButton(withTitle: "好")
        alert.runModal()
    }

    private func percent(_ value: Double?) -> String {
        value.map { "\(Int(($0 * 100).rounded()))%" } ?? "电量未知"
    }

    private func syncLayoutHeights(notify: Bool) {
        let nearbyHeight = nearbyBatteryBars.preferredHeight
        let dashHeight = Self.fixedContentHeight + nearbyHeight
        let changed = nearbyHeightConstraint?.constant != nearbyHeight
            || dashboardHeightConstraint?.constant != dashHeight
        nearbyHeightConstraint?.constant = nearbyHeight
        dashboardHeightConstraint?.constant = dashHeight
        guard changed else { return }
        invalidateIntrinsicContentSize()
        superview?.layoutSubtreeIfNeeded()
        if notify {
            DispatchQueue.main.async { [weak self] in
                self?.onHeightChanged?()
            }
        }
    }
}

// MARK: - Apple Minimalist Battery Hero Card

@MainActor
private final class AppleBatteryHeroCard: LiquidGlassCardView {
    var onOpenBatterySettings: (() -> Void)?

    private let percentLabel = NSTextField(labelWithString: "--%")
    private let statusIcon = NSImageView()
    private let limitButton = MinimalPillButton(title: "系统管理 ›", style: .mini)
    private let summaryLabel = NSTextField(labelWithString: "正在读取电源状态…")
    private let inputWattsLabel = NSTextField(labelWithString: "")
    private let progressBar = AppleThinProgressBar(value: 0, color: AppleDesign.softGreen, height: 5)

    private var isCharging = false
    private var animationsAllowed = true
    private var pulseActive = false

    override init(frame: NSRect = .zero) {
        super.init(frame: frame)
        allowsHoverHighlight = false

        percentLabel.font = .monospacedDigitSystemFont(ofSize: 28, weight: .semibold)
        percentLabel.textColor = .labelColor
        percentLabel.translatesAutoresizingMaskIntoConstraints = false

        statusIcon.symbolConfiguration = .init(pointSize: 13, weight: .semibold)
        statusIcon.contentTintColor = .secondaryLabelColor
        statusIcon.wantsLayer = true
        statusIcon.translatesAutoresizingMaskIntoConstraints = false

        limitButton.target = self
        limitButton.action = #selector(limitTapped)
        limitButton.toolTip = "点击打开 macOS 电池设置调整充电限制"
        limitButton.translatesAutoresizingMaskIntoConstraints = false

        summaryLabel.font = .systemFont(ofSize: 11.5, weight: .medium)
        summaryLabel.textColor = .secondaryLabelColor
        summaryLabel.lineBreakMode = .byTruncatingTail
        summaryLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        summaryLabel.translatesAutoresizingMaskIntoConstraints = false

        inputWattsLabel.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        inputWattsLabel.textColor = .secondaryLabelColor
        inputWattsLabel.alignment = .right
        inputWattsLabel.setContentHuggingPriority(.required, for: .horizontal)
        inputWattsLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        inputWattsLabel.translatesAutoresizingMaskIntoConstraints = false

        addSubview(percentLabel)
        addSubview(statusIcon)
        addSubview(limitButton)
        addSubview(summaryLabel)
        addSubview(inputWattsLabel)
        addSubview(progressBar)

        NSLayoutConstraint.activate([
            percentLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            percentLabel.topAnchor.constraint(equalTo: topAnchor, constant: 8),

            statusIcon.leadingAnchor.constraint(equalTo: percentLabel.trailingAnchor, constant: 7),
            statusIcon.centerYAnchor.constraint(equalTo: percentLabel.centerYAnchor, constant: 1),
            statusIcon.widthAnchor.constraint(equalToConstant: 16),
            statusIcon.heightAnchor.constraint(equalToConstant: 16),

            limitButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            limitButton.centerYAnchor.constraint(equalTo: percentLabel.centerYAnchor),

            summaryLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            summaryLabel.topAnchor.constraint(equalTo: percentLabel.bottomAnchor, constant: 1),
            summaryLabel.trailingAnchor.constraint(lessThanOrEqualTo: inputWattsLabel.leadingAnchor, constant: -8),

            inputWattsLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            inputWattsLabel.centerYAnchor.constraint(equalTo: summaryLabel.centerYAnchor),

            progressBar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            progressBar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            progressBar.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(_ snapshot: PowerFlowSnapshot, routing: PowerFlowRouting) {
        let level = min(max(snapshot.batteryLevel ?? 0, 0), 1)
        isCharging = snapshot.isCharging

        percentLabel.stringValue = snapshot.batteryLevel.map { "\(Int(($0 * 100).rounded()))%" } ?? "--%"

        let symbolName: String
        let iconTint: NSColor
        switch routing.mode {
        case .adapterCharging:
            symbolName = "bolt.fill"
            iconTint = AppleDesign.softGreen
            summaryLabel.stringValue = "外接电源 · 正在充电"
        case .adapterDirect:
            symbolName = "powerplug.fill"
            iconTint = .secondaryLabelColor
            summaryLabel.stringValue = "适配器直供 · 电池待机"
        case .batteryOnly:
            symbolName = level <= 0.2 ? "battery.25percent" : "battery.75percent"
            iconTint = level <= 0.2 ? AppleDesign.softRed : .secondaryLabelColor
            summaryLabel.stringValue = "正在使用电池"
        case .adapterWithBatteryAssist:
            symbolName = "arrow.triangle.merge"
            iconTint = AppleDesign.softAmber
            summaryLabel.stringValue = "混合供电 · 电池辅助"
        }
        statusIcon.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)
        statusIcon.contentTintColor = iconTint

        let limitTitle = snapshot.chargeLimitPercent.map { "限制 \($0)% ›" } ?? "系统管理 ›"
        if limitButton.title != limitTitle {
            limitButton.title = limitTitle
            limitButton.setAccessibilityLabel(limitTitle)
        }

        if snapshot.externalConnected {
            let actualInput = routing.adapterOutputWatts > 0 ? routing.adapterOutputWatts : snapshot.inputWatts
            inputWattsLabel.stringValue = actualInput.map { String(format: "输入 %.1f W", $0) } ?? "输入 --"
        } else {
            let discharge = routing.batteryToLoadsWatts
            inputWattsLabel.stringValue = discharge > 0.05 ? String(format: "输出 %.1f W", discharge) : ""
        }

        let barColor = AppleDesign.metricAccent(for: snapshot.batteryLevel, invertForBattery: true)
        progressBar.update(value: level, color: barColor)
        updatePulse()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updatePulse()
    }

    func setAnimationsActive(_ active: Bool) {
        guard animationsAllowed != active else { return }
        animationsAllowed = active
        updatePulse()
    }

    private func updatePulse() {
        let shouldPulse = animationsAllowed && window != nil && isCharging && !AppleDesign.reduceMotion
        guard shouldPulse != pulseActive else { return }
        pulseActive = shouldPulse
        statusIcon.layer?.removeAnimation(forKey: "boltPulse")
        guard shouldPulse else { return }
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 1.0
        pulse.toValue = 0.4
        pulse.duration = 0.95
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        statusIcon.layer?.add(pulse, forKey: "boltPulse")
    }

    @objc private func limitTapped() {
        onOpenBatterySettings?()
    }
}

// MARK: - Nearby Apple Devices & Wireless Peripherals (Apple Batteries Widget Style)

@MainActor
private final class NearbyDeviceBatteryGroupView: NSView {
    private var appleRows: [NearbyAppleDeviceKind: NearbyDeviceBatteryRowView] = [:]
    private var peripheralRowIDs: [String] = []
    private var peripheralRows: [NearbyDeviceBatteryRowView] = []
    private let groupedContainer = AppleInsetGroupedContainer()
    private let refreshButton = NSButton()
    private let disclosure = NSButton()

    var onExpansionChanged: ((Bool) -> Void)?
    var onRefreshRequested: (() -> Void)?

    private(set) var isExpanded = UserDefaults.standard.object(
        forKey: "nearbyDevicesExpanded"
    ) as? Bool ?? true

    private static let headerHeight: CGFloat = 20
    private static let rowHeight: CGFloat = 28
    private static let stackGap: CGFloat = 4

    var preferredHeight: CGFloat {
        guard isExpanded else { return Self.headerHeight }
        let totalRows = NearbyAppleDeviceKind.allCases.count + peripheralRows.count
        let separators = CGFloat(max(0, totalRows - 1)) * 0.5
        let cardHeight = 8 + CGFloat(totalRows) * Self.rowHeight + separators
        return Self.headerHeight + Self.stackGap + cardHeight
    }

    override init(frame: NSRect) {
        super.init(frame: frame)

        let baseRows: [NSView] = NearbyAppleDeviceKind.allCases.map { kind in
            let row = NearbyDeviceBatteryRowView(kind: kind)
            appleRows[kind] = row
            return row
        }
        groupedContainer.setRows(baseRows, separatorLeadingInset: 38)

        let title = AppleDesign.makeSectionCaption("附近与外设")
        let headerSpacer = NSView()
        headerSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        refreshButton.isBordered = false
        refreshButton.bezelStyle = .inline
        refreshButton.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: "立即刷新附近设备与无线外设")?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .medium))
        refreshButton.contentTintColor = .secondaryLabelColor
        refreshButton.toolTip = "立即重新扫描已配对的 Apple 设备及蓝牙/无线外设电量"
        refreshButton.target = self
        refreshButton.action = #selector(refreshTapped)

        disclosure.isBordered = false
        disclosure.bezelStyle = .inline
        disclosure.target = self
        disclosure.action = #selector(toggleExpanded)

        let header = NSStackView(views: [title, headerSpacer, refreshButton, disclosure])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 8
        header.edgeInsets = NSEdgeInsets(top: 0, left: 4, bottom: 0, right: 4)
        header.heightAnchor.constraint(equalToConstant: Self.headerHeight).isActive = true

        let stack = NSStackView(views: [header, groupedContainer])
        stack.orientation = .vertical
        stack.alignment = .width
        stack.spacing = Self.stackGap
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        applyExpansion()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func update(_ devices: [NearbyAppleDeviceBattery], peripherals: [WirelessPeripheralBattery] = []) {
        let values = Dictionary(uniqueKeysWithValues: devices.map { ($0.kind, $0) })
        for kind in NearbyAppleDeviceKind.allCases {
            appleRows[kind]?.update(values[kind] ?? .placeholder(for: kind))
        }
        let incomingIDs = peripherals.map(\.id)
        if incomingIDs != peripheralRowIDs {
            peripheralRows = peripherals.map { item in
                NearbyDeviceBatteryRowView(symbol: item.symbol, title: item.name)
            }
            peripheralRowIDs = incomingIDs
            var allRows: [NSView] = NearbyAppleDeviceKind.allCases.compactMap { appleRows[$0] }
            allRows.append(contentsOf: peripheralRows)
            groupedContainer.setRows(allRows, separatorLeadingInset: 38)
        }
        for (row, item) in zip(peripheralRows, peripherals) {
            row.updatePeripheral(item)
        }
    }

    @objc private func toggleExpanded() {
        isExpanded.toggle()
        UserDefaults.standard.set(isExpanded, forKey: "nearbyDevicesExpanded")
        applyExpansion()
        onExpansionChanged?(isExpanded)
    }

    @objc private func refreshTapped() {
        onRefreshRequested?()
    }

    private func applyExpansion() {
        groupedContainer.isHidden = !isExpanded
        disclosure.image = NSImage(
            systemSymbolName: isExpanded ? "chevron.up" : "chevron.down",
            accessibilityDescription: nil
        )?.withSymbolConfiguration(.init(pointSize: 10.5, weight: .semibold))
        disclosure.contentTintColor = .secondaryLabelColor
        disclosure.setAccessibilityLabel(isExpanded ? "折叠附近与外设" : "展开附近与外设")
    }
}

@MainActor
private final class NearbyDeviceBatteryRowView: NSView {
    private let icon = NSImageView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let miniBar = AppleThinProgressBar(value: 0, color: AppleDesign.softGreen, height: 3.5)
    private let valueLabel = NSTextField(labelWithString: "正在搜索…")

    convenience init(kind: NearbyAppleDeviceKind) {
        self.init(symbol: kind.symbolName, title: kind.displayName)
    }

    init(symbol: String, title: String) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 28).isActive = true

        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        icon.contentTintColor = .secondaryLabelColor
        icon.symbolConfiguration = .init(pointSize: 12, weight: .medium)
        icon.translatesAutoresizingMaskIntoConstraints = false

        nameLabel.stringValue = title
        nameLabel.font = .systemFont(ofSize: 12, weight: .medium)
        nameLabel.textColor = .labelColor
        nameLabel.lineBreakMode = .byTruncatingMiddle
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        nameLabel.translatesAutoresizingMaskIntoConstraints = false

        miniBar.isHidden = true

        valueLabel.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        valueLabel.textColor = .secondaryLabelColor
        valueLabel.alignment = .right
        valueLabel.setContentHuggingPriority(.required, for: .horizontal)
        valueLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        valueLabel.translatesAutoresizingMaskIntoConstraints = false

        addSubview(icon)
        addSubview(nameLabel)
        addSubview(miniBar)
        addSubview(valueLabel)

        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 13),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16),

            nameLabel.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 9),
            nameLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: miniBar.leadingAnchor, constant: -8),

            valueLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -13),
            valueLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            miniBar.trailingAnchor.constraint(equalTo: valueLabel.leadingAnchor, constant: -8),
            miniBar.centerYAnchor.constraint(equalTo: centerYAnchor),
            miniBar.widthAnchor.constraint(equalToConstant: 42)
        ])

        setAccessibilityRole(.progressIndicator)
        setAccessibilityLabel(title)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(_ device: NearbyAppleDeviceBattery) {
        nameLabel.stringValue = device.name
        let clamped = device.level.map { min(max($0, 0), 1) }
        switch device.availability {
        case .available:
            let pct = Int(((clamped ?? 0) * 100).rounded())
            valueLabel.stringValue = device.isCharging ? "\(pct)% 充电中" : "\(pct)%"
            valueLabel.textColor = (clamped ?? 1) <= 0.2 ? AppleDesign.softRed : .labelColor
            miniBar.isHidden = false
            miniBar.update(value: clamped ?? 0, color: AppleDesign.metricAccent(for: clamped, invertForBattery: true))
            toolTip = device.lastUpdated.map {
                "更新于 \($0.formatted(date: .omitted, time: .standard))"
            }
        case .scanning:
            valueLabel.stringValue = "正在搜索…"
            valueLabel.textColor = .tertiaryLabelColor
            miniBar.isHidden = true
            toolTip = "正在搜索同一局域网中的已配对设备"
        case .pairingRequired:
            valueLabel.stringValue = "需开启 Wi‑Fi 同步"
            valueLabel.textColor = AppleDesign.softAmber
            miniBar.isHidden = true
            toolTip = "请先用数据线连接并信任此 Mac，再在 Finder 中开启“连接到 Wi‑Fi 时显示此设备”"
        case .notFound:
            valueLabel.stringValue = device.lastUpdated.map {
                "上次 \($0.formatted(date: .omitted, time: .shortened))"
            } ?? "未发现"
            valueLabel.textColor = .tertiaryLabelColor
            miniBar.isHidden = true
            toolTip = "设备未在附近，或尚未与这台 Mac 配对"
        }
        setAccessibilityLabel(device.name)
        setAccessibilityValue(valueLabel.stringValue)
    }

    func updatePeripheral(_ item: WirelessPeripheralBattery) {
        let clampedPercent = min(max(item.percent, 0), 100)
        let ratio = Double(clampedPercent) / 100.0
        icon.image = NSImage(systemSymbolName: item.symbol, accessibilityDescription: nil)
        icon.contentTintColor = clampedPercent <= 20 ? AppleDesign.softRed : .secondaryLabelColor
        nameLabel.stringValue = item.name
        valueLabel.stringValue = item.isCharging ? "\(clampedPercent)% 充电中" : "\(clampedPercent)%"
        valueLabel.textColor = clampedPercent <= 20 ? AppleDesign.softRed : .labelColor
        miniBar.isHidden = false
        miniBar.update(value: ratio, color: AppleDesign.metricAccent(for: ratio, invertForBattery: true))
        toolTip = item.isCharging ? "\(item.name) · 充电中（\(clampedPercent)%）" : "\(item.name) · 剩余电量 \(clampedPercent)%"
        setAccessibilityLabel(item.name)
        setAccessibilityValue(valueLabel.stringValue)
    }
}

// MARK: - Power Flow Topology Card (Zero Truncation + 4 Real Supply Topologies)

@MainActor
private final class PowerFlowTopologyCardView: LiquidGlassCardView {
    private let canvas = PowerFlowCanvasView()

    override init(frame: NSRect = .zero) {
        super.init(frame: frame)
        allowsHoverHighlight = false
        canvas.translatesAutoresizingMaskIntoConstraints = false
        addSubview(canvas)
        NSLayoutConstraint.activate([
            canvas.leadingAnchor.constraint(equalTo: leadingAnchor),
            canvas.trailingAnchor.constraint(equalTo: trailingAnchor),
            canvas.topAnchor.constraint(equalTo: topAnchor),
            canvas.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(_ snapshot: PowerFlowSnapshot) {
        canvas.update(snapshot)
    }

    func setAnimationsActive(_ active: Bool) {
        canvas.setAnimationsActive(active)
    }
}

@MainActor
private final class DisplayLinkWeakProxy: NSObject {
    weak var owner: PowerFlowCanvasView?
    init(_ owner: PowerFlowCanvasView) { self.owner = owner }
    @objc func tick(_ link: CADisplayLink) {
        owner?.stepFlowAnimation(link)
    }
}

@MainActor
private final class PowerFlowCanvasView: NSView {
    private let source = PowerFlowNodeView(symbol: "powerplug.fill", accent: AppleDesign.softAmber, layoutStyle: .vertical)
    private let battery = PowerFlowNodeView(symbol: "battery.75percent", accent: AppleDesign.softGreen, layoutStyle: .stackedMedium)
    private let system = PowerFlowNodeView(symbol: "laptopcomputer", accent: AppleDesign.softBlue, layoutStyle: .stackedMedium)
    private let cpu = PowerFlowNodeView(symbol: "cpu", accent: AppleDesign.softCyan, layoutStyle: .compactHorizontal)
    private let gpu = PowerFlowNodeView(symbol: "display", accent: AppleDesign.softPurple, layoutStyle: .compactHorizontal)
    private let other = PowerFlowNodeView(symbol: "ellipsis", accent: .secondaryLabelColor, layoutStyle: .compactHorizontal)

    private var snapshot = PowerFlowSnapshot.placeholder
    private var displayLink: CADisplayLink?
    private var animationsAllowed = true
    private var flowPhase: CGFloat = 0
    private var lastFrameTimestamp: CFTimeInterval = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        [source, system, battery, cpu, gpu, other].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        syncAnimationState()
    }

    func setAnimationsActive(_ active: Bool) {
        guard animationsAllowed != active else { return }
        animationsAllowed = active
        syncAnimationState()
        if !active {
            source.setChargingPulse(false)
            battery.setChargingPulse(false)
        } else {
            update(snapshot)
        }
    }

    private func syncAnimationState() {
        stopFlowAnimation()
        guard animationsAllowed,
              let window,
              window.isVisible || window.occlusionState.contains(.visible),
              !AppleDesign.reduceMotion else {
            needsDisplay = true
            return
        }
        startFlowAnimation()
    }

    private func startFlowAnimation() {
        let proxy = DisplayLinkWeakProxy(self)
        let link = displayLink(target: proxy, selector: #selector(DisplayLinkWeakProxy.tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 20, maximum: 30, preferred: 24)
        link.add(to: .main, forMode: .common)
        displayLink = link
        lastFrameTimestamp = CACurrentMediaTime()
    }

    private func stopFlowAnimation() {
        displayLink?.invalidate()
        displayLink = nil
        lastFrameTimestamp = 0
    }

    fileprivate func stepFlowAnimation(_ link: CADisplayLink) {
        guard animationsAllowed, window?.isVisible == true else {
            stopFlowAnimation()
            return
        }
        let now = CACurrentMediaTime()
        let dt = lastFrameTimestamp == 0 ? link.duration : max(now - lastFrameTimestamp, 0)
        lastFrameTimestamp = now
        let speed: CGFloat
        switch PowerFlowRouting(snapshot: snapshot).mode {
        case .adapterCharging: speed = 0.55
        case .adapterWithBatteryAssist: speed = 0.50
        case .adapterDirect: speed = 0.42
        case .batteryOnly: speed = 0.36
        }
        flowPhase = (flowPhase + speed * CGFloat(dt)).truncatingRemainder(dividingBy: 1)
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        // 376 x 136 精确三列排布，确保中文标题与功率数字永不截断
        source.frame = NSRect(x: 10, y: 18, width: 78, height: 100)
        battery.frame = NSRect(x: 112, y: 74, width: 116, height: 50)
        system.frame = NSRect(x: 112, y: 12, width: 116, height: 50)
        cpu.frame = NSRect(x: 254, y: 94, width: 112, height: 30)
        gpu.frame = NSRect(x: 254, y: 53, width: 112, height: 30)
        other.frame = NSRect(x: 254, y: 12, width: 112, height: 30)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let routing = PowerFlowRouting(snapshot: snapshot)
        let systemPower = routing.systemLoadWatts
        let cpuPower = max(snapshot.cpuWatts ?? 0, 0)
        let gpuPower = max(snapshot.gpuWatts ?? 0, 0)
        let otherPower = max(snapshot.otherWatts ?? 0, 0)
        let loadTotal = max(cpuPower + gpuPower + otherPower, 0.1)

        // 场景一：外接适配器真实流向（充电池 / 直供系统 / 电池混合辅助）
        if routing.adapterToBatteryWatts > 0 || routing.mode == .adapterCharging {
            let visualBatteryPower = max(routing.adapterToBatteryWatts, 0.1)
            let adapterTotal = max(routing.adapterOutputWatts, 0.1)
            let chargingPulse = 0.85 + 0.15 * sin(flowPhase * 2 * .pi)
            drawRibbon(
                from: NSPoint(x: source.frame.maxX, y: source.frame.maxY - 28),
                to: NSPoint(x: battery.frame.minX, y: battery.frame.midY),
                startHalfWidth: flowHalfWidth(value: visualBatteryPower, total: adapterTotal, minimum: 2.0, maximum: 5.5),
                endHalfWidth: flowHalfWidth(value: visualBatteryPower, total: adapterTotal, minimum: 2.0, maximum: 5.5),
                color: AppleDesign.softGreen.withAlphaComponent(0.24 * chargingPulse),
                particleColor: AppleDesign.softGreen,
                particleCount: 3,
                emphasized: true
            )
        }
        let adapterSystemRouteIsActive = routing.adapterToSystemWatts > 0.05 ||
            routing.mode == .adapterDirect || routing.mode == .adapterCharging
        if adapterSystemRouteIsActive {
            let adapterTotal = max(routing.adapterOutputWatts, 0.1)
            let visualSystemPower = max(routing.adapterToSystemWatts, 0.1)
            drawRibbon(
                from: NSPoint(x: source.frame.maxX, y: source.frame.minY + 28),
                to: NSPoint(x: system.frame.minX, y: system.frame.midY),
                startHalfWidth: flowHalfWidth(value: visualSystemPower, total: adapterTotal, minimum: 2.5, maximum: 7.5),
                endHalfWidth: flowHalfWidth(value: visualSystemPower, total: adapterTotal, minimum: 2.8, maximum: 8.5),
                color: AppleDesign.softAmber.withAlphaComponent(0.24),
                particleColor: AppleDesign.softAmber,
                particleCount: routing.mode == .adapterCharging ? 3 : 2,
                emphasized: routing.mode != .adapterCharging
            )
        }
        if routing.batteryToSystemWatts > 0.05 {
            drawVerticalRibbon(
                from: NSPoint(x: battery.frame.midX, y: battery.frame.minY),
                to: NSPoint(x: system.frame.midX, y: system.frame.maxY),
                halfWidth: flowHalfWidth(value: routing.batteryToSystemWatts, total: max(systemPower, 0.1), minimum: 2.0, maximum: 5.5),
                color: AppleDesign.softGreen.withAlphaComponent(0.24),
                particleColor: AppleDesign.softGreen,
                particleCount: 2,
                emphasized: true
            )
        }

        // 场景二：右侧负载从真实供电起点发出（电池独供从电池发出，外接场景从系统发出）
        let outputNode = routing.mode == .batteryOnly ? battery : system
        let cpuStart = NSPoint(x: outputNode.frame.maxX, y: outputNode.frame.maxY - 12)
        let gpuStart = NSPoint(x: outputNode.frame.maxX, y: outputNode.frame.midY)
        let otherStart = NSPoint(x: outputNode.frame.maxX, y: outputNode.frame.minY + 12)

        if cpuPower > 0.05 {
            drawRibbon(
                from: cpuStart,
                to: NSPoint(x: cpu.frame.minX, y: cpu.frame.midY),
                startHalfWidth: flowHalfWidth(value: cpuPower, total: loadTotal, minimum: 1.8, maximum: 6.0),
                endHalfWidth: flowHalfWidth(value: cpuPower, total: loadTotal, minimum: 1.8, maximum: 4.8),
                color: AppleDesign.softCyan.withAlphaComponent(0.22),
                particleColor: AppleDesign.softCyan,
                particleCount: 2
            )
        }
        if gpuPower > 0.05 {
            drawRibbon(
                from: gpuStart,
                to: NSPoint(x: gpu.frame.minX, y: gpu.frame.midY),
                startHalfWidth: flowHalfWidth(value: gpuPower, total: loadTotal, minimum: 1.8, maximum: 6.0),
                endHalfWidth: flowHalfWidth(value: gpuPower, total: loadTotal, minimum: 1.8, maximum: 4.8),
                color: AppleDesign.softPurple.withAlphaComponent(0.20),
                particleColor: AppleDesign.softPurple,
                particleCount: 2
            )
        }
        if otherPower > 0.05 {
            drawRibbon(
                from: otherStart,
                to: NSPoint(x: other.frame.minX, y: other.frame.midY),
                startHalfWidth: flowHalfWidth(value: otherPower, total: loadTotal, minimum: 1.8, maximum: 6.0),
                endHalfWidth: flowHalfWidth(value: otherPower, total: loadTotal, minimum: 1.8, maximum: 4.8),
                color: AppleDesign.softBlue.withAlphaComponent(0.18),
                particleColor: AppleDesign.softBlue,
                particleCount: 2
            )
        }
    }

    private func drawVerticalRibbon(
        from start: NSPoint,
        to end: NSPoint,
        halfWidth: CGFloat,
        color: NSColor,
        particleColor: NSColor,
        particleCount: Int,
        emphasized: Bool
    ) {
        let rect = NSRect(
            x: start.x - halfWidth,
            y: min(start.y, end.y),
            width: halfWidth * 2,
            height: abs(end.y - start.y)
        )
        let path = NSBezierPath(roundedRect: rect, xRadius: halfWidth, yRadius: halfWidth)
        color.setFill()
        path.fill()
        particleColor.withAlphaComponent(emphasized ? 0.35 : 0.22).setStroke()
        path.lineWidth = 0.65
        path.stroke()

        let reduceMotion = AppleDesign.reduceMotion
        let count = reduceMotion ? 1 : max(particleCount, 1)
        for index in 0..<count {
            let progress = reduceMotion
                ? 0.5
                : PowerFlowGeometry.particleOffset(phase: flowPhase, index: index, count: count)
            let opacity = PowerFlowGeometry.particleOpacity(progress: progress)
            guard opacity > 0.04 else { continue }
            let t = 0.12 + 0.76 * progress
            let point = NSPoint(x: start.x, y: start.y + (end.y - start.y) * t)
            drawParticle(at: point, opacity: opacity, color: particleColor, emphasized: emphasized)
        }
    }

    private func flowHalfWidth(value: Double, total: Double, minimum: CGFloat, maximum: CGFloat) -> CGFloat {
        guard total > 0 else { return minimum }
        let ratio = CGFloat(min(max(value / total, 0), 1))
        return minimum + (maximum - minimum) * sqrt(ratio)
    }

    private func drawRibbon(
        from start: NSPoint,
        to end: NSPoint,
        startHalfWidth: CGFloat,
        endHalfWidth: CGFloat,
        color: NSColor,
        particleColor: NSColor,
        particleCount: Int,
        emphasized: Bool = false
    ) {
        let controlX = start.x + (end.x - start.x) * 0.5
        let path = NSBezierPath()
        path.move(to: NSPoint(x: start.x, y: start.y + startHalfWidth))
        path.curve(
            to: NSPoint(x: end.x, y: end.y + endHalfWidth),
            controlPoint1: NSPoint(x: controlX, y: start.y + startHalfWidth),
            controlPoint2: NSPoint(x: controlX, y: end.y + endHalfWidth)
        )
        path.line(to: NSPoint(x: end.x, y: end.y - endHalfWidth))
        path.curve(
            to: NSPoint(x: start.x, y: start.y - startHalfWidth),
            controlPoint1: NSPoint(x: controlX, y: end.y - endHalfWidth),
            controlPoint2: NSPoint(x: controlX, y: start.y - startHalfWidth)
        )
        path.close()
        color.setFill()
        path.fill()
        particleColor.withAlphaComponent(emphasized ? 0.34 : 0.22).setStroke()
        path.lineWidth = 0.65
        path.stroke()

        let control1 = CGPoint(x: controlX, y: start.y)
        let control2 = CGPoint(x: controlX, y: end.y)
        let startPoint = CGPoint(x: start.x, y: start.y)
        let endPoint = CGPoint(x: end.x, y: end.y)
        let reduceMotion = AppleDesign.reduceMotion
        let count = reduceMotion ? 1 : max(particleCount, 1)
        for index in 0..<count {
            let progress = reduceMotion
                ? 0.5
                : PowerFlowGeometry.particleOffset(phase: flowPhase, index: index, count: count)
            let opacity = PowerFlowGeometry.particleOpacity(progress: progress)
            guard opacity > 0.04 else { continue }
            let t = 0.1 + 0.8 * progress
            let point = PowerFlowGeometry.cubicPoint(
                t: t,
                start: startPoint,
                control1: control1,
                control2: control2,
                end: endPoint
            )
            drawParticle(at: point, opacity: opacity, color: particleColor, emphasized: emphasized)
        }
    }

    private func drawParticle(
        at point: NSPoint,
        opacity: CGFloat,
        color: NSColor,
        emphasized: Bool
    ) {
        let radius: CGFloat = (emphasized ? 2.4 : 1.9) + 0.7 * opacity
        let glow = NSBezierPath(
            ovalIn: NSRect(
                x: point.x - radius * 2.0,
                y: point.y - radius * 2.0,
                width: radius * 4.0,
                height: radius * 4.0
            )
        )
        color.withAlphaComponent(0.18 * opacity).setFill()
        glow.fill()
        let core = NSBezierPath(
            ovalIn: NSRect(
                x: point.x - radius,
                y: point.y - radius,
                width: radius * 2,
                height: radius * 2
            )
        )
        let coreTint: NSColor = AppleDesign.isDark(in: self) ? .white : color
        coreTint.withAlphaComponent((emphasized ? 0.82 : 0.65) * opacity).setFill()
        core.fill()
    }

    func update(_ snapshot: PowerFlowSnapshot) {
        self.snapshot = snapshot
        let routing = PowerFlowRouting(snapshot: snapshot)
        let actualInput: Double?
        if snapshot.externalConnected {
            actualInput = routing.adapterOutputWatts > 0
                ? routing.adapterOutputWatts
                : snapshot.inputWatts
        } else {
            actualInput = nil
        }
        source.update(
            title: snapshot.externalConnected ? "适配器" : "未连接",
            value: snapshot.externalConnected ? watts(actualInput) : "--"
        )
        system.update(title: "系统负载", value: watts(routing.systemLoadWatts))

        let batteryValue: String
        switch routing.mode {
        case .adapterCharging:
            batteryValue = routing.adapterToBatteryWatts > 0
                ? String(format: "+%.1f W", routing.adapterToBatteryWatts)
                : "充电中"
        case .adapterDirect:
            batteryValue = "待机"
        case .batteryOnly:
            batteryValue = routing.batteryToLoadsWatts > 0
                ? String(format: "-%.1f W", routing.batteryToLoadsWatts)
                : "供电中"
        case .adapterWithBatteryAssist:
            batteryValue = String(format: "辅助 %.1f W", routing.batteryToSystemWatts)
        }
        battery.update(title: "电池", value: batteryValue)
        cpu.update(title: "CPU", value: watts(snapshot.cpuWatts))
        gpu.update(title: "GPU", value: watts(snapshot.gpuWatts))
        other.update(title: "其他", value: watts(snapshot.otherWatts))

        source.setChargingPulse(animationsAllowed && snapshot.externalConnected && routing.adapterOutputWatts > 0)
        battery.setChargingPulse(
            animationsAllowed && (routing.mode == .adapterCharging ||
            routing.mode == .batteryOnly ||
            routing.mode == .adapterWithBatteryAssist)
        )
        source.setActive(snapshot.externalConnected)
        system.setActive(routing.mode != .batteryOnly)
        battery.setActive(routing.mode != .adapterDirect)
        cpu.setActive(powerIsAvailable(snapshot.cpuWatts))
        gpu.setActive(powerIsAvailable(snapshot.gpuWatts))
        other.setActive(powerIsAvailable(snapshot.otherWatts))

        if animationsAllowed && displayLink == nil && window?.isVisible == true {
            syncAnimationState()
        }
        needsDisplay = true
    }

    private func powerIsAvailable(_ value: Double?) -> Bool {
        guard let value else { return false }
        return value.isFinite && value > 0.05
    }

    private func watts(_ value: Double?) -> String {
        value.map { String(format: "%.1f W", $0) } ?? "-- W"
    }
}

@MainActor
private final class PowerFlowNodeView: NSView {
    enum LayoutStyle {
        case vertical
        case stackedMedium
        case compactHorizontal
    }

    private let icon = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let valueLabel = NSTextField(labelWithString: "")
    private let accent: NSColor
    private let layoutStyle: LayoutStyle
    private var pulsing = false
    private var active = true

    init(symbol: String, accent: NSColor, layoutStyle: LayoutStyle) {
        self.accent = accent
        self.layoutStyle = layoutStyle
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 0.5
        applyAppearance()

        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        icon.contentTintColor = accent
        icon.symbolConfiguration = .init(
            pointSize: layoutStyle == .vertical ? 14 : (layoutStyle == .stackedMedium ? 11.5 : 11),
            weight: .medium
        )
        icon.alignment = .center

        titleLabel.font = .systemFont(ofSize: layoutStyle == .stackedMedium ? 10 : 9.5, weight: .medium)
        titleLabel.textColor = .secondaryLabelColor
        titleLabel.lineBreakMode = .byTruncatingTail

        valueLabel.font = .monospacedDigitSystemFont(
            ofSize: layoutStyle == .compactHorizontal ? 10.5 : 12,
            weight: .semibold
        )
        valueLabel.textColor = .labelColor
        valueLabel.lineBreakMode = .byTruncatingTail

        switch layoutStyle {
        case .vertical:
            titleLabel.alignment = .center
            valueLabel.alignment = .center
        case .stackedMedium:
            titleLabel.alignment = .left
            valueLabel.alignment = .left
        case .compactHorizontal:
            titleLabel.alignment = .left
            valueLabel.alignment = .right
        }

        addSubview(icon)
        addSubview(titleLabel)
        addSubview(valueLabel)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }

    private func applyAppearance() {
        layer?.backgroundColor = AppleDesign.subtleTileFill(in: self)
        layer?.borderColor = AppleDesign.cardHairlineBorder(in: self)
        alphaValue = active ? 1 : 0.36
    }

    override func layout() {
        super.layout()
        switch layoutStyle {
        case .vertical:
            icon.frame = NSRect(x: (bounds.width - 20) / 2, y: bounds.height - 34, width: 20, height: 20)
            titleLabel.frame = NSRect(x: 4, y: 34, width: bounds.width - 8, height: 14)
            valueLabel.frame = NSRect(x: 4, y: 14, width: bounds.width - 8, height: 17)
        case .stackedMedium:
            // Top row: icon + title; Bottom row: crisp monospaced value (zero truncation!)
            icon.frame = NSRect(x: 10, y: bounds.height - 21, width: 14, height: 14)
            titleLabel.frame = NSRect(x: 28, y: bounds.height - 21, width: bounds.width - 36, height: 14)
            valueLabel.frame = NSRect(x: 10, y: 7, width: bounds.width - 20, height: 18)
        case .compactHorizontal:
            // Icon + short title + generous right-aligned value (fits "100.0 W")
            icon.frame = NSRect(x: 8, y: (bounds.height - 14) / 2, width: 14, height: 14)
            titleLabel.frame = NSRect(x: 25, y: (bounds.height - 13) / 2, width: 30, height: 13)
            valueLabel.frame = NSRect(x: 54, y: (bounds.height - 15) / 2, width: bounds.width - 62, height: 15)
        }
    }

    func update(title: String, value: String) {
        titleLabel.stringValue = title
        valueLabel.stringValue = value
        setAccessibilityLabel(title)
        setAccessibilityValue(value)
    }

    func setChargingPulse(_ enabled: Bool) {
        let shouldPulse = enabled && !AppleDesign.reduceMotion
        guard shouldPulse != pulsing else { return }
        pulsing = shouldPulse
        layer?.removeAnimation(forKey: "chargePulse")
        guard shouldPulse else {
            layer?.shadowOpacity = 0
            layer?.shadowRadius = 0
            return
        }
        layer?.shadowColor = accent.cgColor
        layer?.shadowOffset = .zero
        layer?.shadowRadius = 8
        let anim = CABasicAnimation(keyPath: "shadowOpacity")
        anim.fromValue = 0.08
        anim.toValue = 0.32
        anim.duration = 1.15
        anim.autoreverses = true
        anim.repeatCount = .infinity
        anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer?.add(anim, forKey: "chargePulse")
    }

    func setActive(_ enabled: Bool) {
        guard active != enabled else { return }
        active = enabled
        alphaValue = enabled ? 1 : 0.36
        if !enabled {
            setChargingPulse(false)
        }
    }
}

// MARK: - Power Details Inset Grouped Card

@MainActor
private final class PowerDetailsCardView: LiquidGlassCardView {
    private let temperature = PowerDetailRow(symbol: "thermometer.medium", title: "电池 / 芯片温度")
    private let fullTime = PowerDetailRow(symbol: "clock", title: "充满 / 续航预估")
    private let health = PowerDetailRow(symbol: "heart.text.square", title: "电池健康 / 循环")
    private let systemPower = PowerDetailRow(symbol: "laptopcomputer", title: "系统功率")
    private let lowPower = PowerDetailRow(symbol: "battery.25percent", title: "低电量模式")
    private let adapter = PowerDetailRow(symbol: "powerplug.fill", title: "输入功率 / 能力")

    override init(frame: NSRect) {
        super.init(frame: frame)
        allowsHoverHighlight = false

        let rows: [NSView] = [temperature, fullTime, health, systemPower, lowPower, adapter]
        let stack = FullWidthStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.edgeInsets = NSEdgeInsets(top: 4, left: 0, bottom: 4, right: 0)
        stack.translatesAutoresizingMaskIntoConstraints = false
        for (idx, row) in rows.enumerated() {
            if idx > 0 {
                stack.addArrangedSubview(AppleHairlineSeparatorView(leadingInset: 38, trailingInset: 14))
            }
            stack.addArrangedSubview(row)
        }
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(_ snapshot: PowerFlowSnapshot) {
        let routing = PowerFlowRouting(snapshot: snapshot)
        let tempParts = [
            snapshot.temperatureCelsius.map { String(format: "电池 %.1f°C", $0) },
            snapshot.cpuTemperatureCelsius.map { String(format: "CPU %.0f°C", $0) }
        ].compactMap { $0 }
        temperature.value = tempParts.isEmpty ? "--" : tempParts.joined(separator: " · ")

        switch routing.mode {
        case .adapterCharging:
            if let minutes = snapshot.timeToFullMinutes {
                fullTime.value = "充满还需 \(minutes / 60)小时\(minutes % 60)分钟"
            } else {
                fullTime.value = "计算中"
            }
        case .adapterDirect:
            fullTime.value = (snapshot.batteryLevel ?? 0) >= 0.99 ? "已充满（直供）" : "充电已暂停（直供）"
        case .batteryOnly:
            if let minutes = snapshot.timeToEmptyMinutes {
                fullTime.value = "预计续航 \(minutes / 60)小时\(minutes % 60)分钟"
            } else {
                fullTime.value = "电池供电（估算中）"
            }
        case .adapterWithBatteryAssist:
            fullTime.value = "电池正在辅助供电"
        }

        let healthParts = [
            snapshot.batteryHealthPercent.map { "\($0)%" },
            snapshot.cycleCount.map { "\($0) 次循环" }
        ].compactMap { $0 }
        health.value = healthParts.isEmpty ? "--" : healthParts.joined(separator: " · ")

        if let usb = snapshot.usbOutputWatts {
            systemPower.value = "\(watts(routing.systemLoadWatts)) · USB \(String(format: "%.1f W", usb))"
        } else {
            systemPower.value = watts(routing.systemLoadWatts)
        }
        lowPower.value = snapshot.lowPowerMode ? "已开启" : "已关闭"

        let actualInput: Double?
        if snapshot.externalConnected {
            actualInput = routing.adapterOutputWatts > 0
                ? routing.adapterOutputWatts
                : snapshot.inputWatts
        } else {
            actualInput = nil
        }
        let pdSpec: String = {
            if snapshot.externalConnected,
               let v = snapshot.adapterVoltageVolts,
               let a = snapshot.adapterCurrentAmps {
                return String(format: " (%.0fV·%.1fA)", v, a)
            }
            return ""
        }()
        if let input = actualInput, let maximum = snapshot.adapterWatts {
            adapter.value = "\(String(format: "%.1f W", input)) / \(Int(maximum.rounded())) W\(pdSpec)"
        } else {
            adapter.value = watts(actualInput ?? snapshot.adapterWatts)
        }
    }

    private func watts(_ value: Double?) -> String {
        value.map { String(format: "%.1f W", $0) } ?? "--"
    }
}

@MainActor
private final class PowerDetailRow: NSView {
    private let icon = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let valueLabel = NSTextField(labelWithString: "--")

    var value: String {
        get { valueLabel.stringValue }
        set {
            valueLabel.stringValue = newValue
            setAccessibilityValue(newValue)
        }
    }

    init(symbol: String, title: String) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 25).isActive = true

        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        icon.contentTintColor = .secondaryLabelColor
        icon.symbolConfiguration = .init(pointSize: 11.5, weight: .medium)
        icon.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.stringValue = title
        titleLabel.font = .systemFont(ofSize: 11.5, weight: .medium)
        titleLabel.textColor = .secondaryLabelColor
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        valueLabel.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        valueLabel.textColor = .labelColor
        valueLabel.alignment = .right
        valueLabel.lineBreakMode = .byTruncatingTail
        valueLabel.translatesAutoresizingMaskIntoConstraints = false

        addSubview(icon)
        addSubview(titleLabel)
        addSubview(valueLabel)
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 15),
            icon.heightAnchor.constraint(equalToConstant: 15),
            titleLabel.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 9),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            valueLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            valueLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            valueLabel.leadingAnchor.constraint(greaterThanOrEqualTo: titleLabel.trailingAnchor, constant: 8)
        ])

        setAccessibilityLabel(title)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}
