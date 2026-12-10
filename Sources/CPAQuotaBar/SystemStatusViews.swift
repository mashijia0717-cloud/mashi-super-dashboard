import AppKit
import Foundation

@MainActor
protocol SystemMetricDisplayable: AnyObject {
    var debugSnapshot: [String: Any] { get }
    func update(_ metric: SystemMetric)
}

// MARK: - Apple Control Center Bento Tile (2x2 Core Metrics: CPU / GPU / Memory / Disk)

@MainActor
final class SystemBentoTileView: LiquidGlassCardView, SystemMetricDisplayable {
    var onTap: ((SystemMetric.Kind) -> Void)?

    private let kind: SystemMetric.Kind
    private var currentMetric: SystemMetric
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let statusDot = AppleStatusDot(size: 5.5, color: .tertiaryLabelColor)
    private let primaryLabel = NSTextField(labelWithString: "--")
    private let progressBar = AppleThinProgressBar(value: 0, color: AppleDesign.softBlue, height: 2.5)
    private let secondaryLabel = NSTextField(labelWithString: "采样中…")

    var debugSnapshot: [String: Any] {
        ["kind": kind.rawValue, "detail": currentMetric.detail, "value": currentMetric.clampedValue as Any]
    }

    init(metric: SystemMetric) {
        self.kind = metric.kind
        self.currentMetric = metric
        super.init(frame: .zero)
        allowsHoverHighlight = true
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 86).isActive = true

        iconView.image = NSImage(systemSymbolName: Self.symbol(for: metric.kind), accessibilityDescription: nil)
        iconView.contentTintColor = .secondaryLabelColor
        iconView.symbolConfiguration = .init(pointSize: 11, weight: .medium)
        iconView.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.stringValue = metric.title
        titleLabel.font = .systemFont(ofSize: 11.5, weight: .medium)
        titleLabel.textColor = .secondaryLabelColor
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        primaryLabel.font = .monospacedDigitSystemFont(ofSize: 22, weight: .semibold)
        primaryLabel.textColor = .labelColor
        primaryLabel.lineBreakMode = .byTruncatingTail
        primaryLabel.translatesAutoresizingMaskIntoConstraints = false

        secondaryLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        secondaryLabel.textColor = .secondaryLabelColor
        secondaryLabel.lineBreakMode = .byTruncatingTail
        secondaryLabel.translatesAutoresizingMaskIntoConstraints = false

        addSubview(iconView)
        addSubview(titleLabel)
        addSubview(statusDot)
        addSubview(primaryLabel)
        addSubview(progressBar)
        addSubview(secondaryLabel)

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            iconView.topAnchor.constraint(equalTo: topAnchor, constant: 11),
            iconView.widthAnchor.constraint(equalToConstant: 14),
            iconView.heightAnchor.constraint(equalToConstant: 14),

            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 5),
            titleLabel.centerYAnchor.constraint(equalTo: iconView.centerYAnchor),

            statusDot.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            statusDot.centerYAnchor.constraint(equalTo: iconView.centerYAnchor),

            primaryLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            primaryLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12),
            primaryLabel.topAnchor.constraint(equalTo: iconView.bottomAnchor, constant: 4),

            progressBar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            progressBar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            progressBar.topAnchor.constraint(equalTo: primaryLabel.bottomAnchor, constant: 6),

            secondaryLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            secondaryLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            secondaryLabel.topAnchor.constraint(equalTo: progressBar.bottomAnchor, constant: 5)
        ])

        update(metric)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        let loc = convert(event.locationInWindow, from: nil)
        if bounds.contains(loc) {
            onTap?(kind)
        }
    }

    func update(_ metric: SystemMetric) {
        currentMetric = metric
        let parsed = Self.splitHeadlineAndCaption(for: metric)
        primaryLabel.stringValue = parsed.primary
        secondaryLabel.stringValue = parsed.secondary
        toolTip = "\(metric.title)：\(metric.detail)"

        let ratio = metric.clampedValue
        let barColor = Self.mutedProgressColor(for: ratio)
        progressBar.update(value: ratio ?? 0, color: barColor)
        statusDot.dotColor = Self.statusDotColor(for: ratio)

        setAccessibilityRole(.group)
        setAccessibilityLabel(metric.title)
        setAccessibilityValue(metric.detail)
        setAccessibilityHelp(metric.accessibilityHelp)
    }

    private static func splitHeadlineAndCaption(for metric: SystemMetric) -> (primary: String, secondary: String) {
        let cleanDetail = metric.kind == .disk
            ? (metric.detail.components(separatedBy: "（").first ?? metric.detail)
            : metric.detail
        let parts = cleanDetail.components(separatedBy: " · ")

        if let value = metric.clampedValue {
            let pctText = "\(Int((value * 100).rounded()))%"
            switch metric.kind {
            case .disk:
                let remaining = parts.dropFirst().joined(separator: " · ")
                return (pctText, remaining.isEmpty ? "启动磁盘" : remaining)
            case .cpu, .gpu, .memory:
                let rest = parts.dropFirst().joined(separator: " · ")
                return (pctText, rest.isEmpty ? "实时采样" : rest)
            default:
                return (parts.first ?? pctText, parts.dropFirst().joined(separator: " · "))
            }
        }
        return ("--", cleanDetail)
    }

    private static func mutedProgressColor(for ratio: Double?) -> NSColor {
        guard let ratio else { return .quaternaryLabelColor }
        if ratio >= 0.90 { return AppleDesign.softRed.withAlphaComponent(0.90) }
        if ratio >= 0.78 { return AppleDesign.softAmber.withAlphaComponent(0.88) }
        return AppleDesign.softBlue.withAlphaComponent(0.80)
    }

    private static func statusDotColor(for ratio: Double?) -> NSColor {
        guard let ratio else { return .quaternaryLabelColor }
        if ratio >= 0.90 { return AppleDesign.softRed }
        if ratio >= 0.78 { return AppleDesign.softAmber }
        return AppleDesign.softGreen.withAlphaComponent(0.75)
    }

    private static func symbol(for kind: SystemMetric.Kind) -> String {
        switch kind {
        case .cpu: "cpu"
        case .gpu: "display"
        case .memory: "memorychip"
        case .disk: "internaldrive"
        default: "gauge.medium"
        }
    }
}

// MARK: - Inset Grouped Telemetry Row (Power / Thermal / Network / Battery / Mouse)

@MainActor
final class SystemTelemetryRowView: NSView, SystemMetricDisplayable {
    var onTap: ((SystemMetric.Kind) -> Void)?

    private let kind: SystemMetric.Kind
    private var currentMetric: SystemMetric
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let valueLabel = NSTextField(labelWithString: "--")
    private let signalDot = AppleStatusDot(size: 5.5, color: .clear)
    private var isHovered = false
    private var hoverArea: NSTrackingArea?

    var debugSnapshot: [String: Any] {
        ["kind": kind.rawValue, "detail": currentMetric.detail, "value": currentMetric.clampedValue as Any]
    }

    init(metric: SystemMetric) {
        self.kind = metric.kind
        self.currentMetric = metric
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 40).isActive = true
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous

        iconView.image = NSImage(systemSymbolName: Self.symbol(for: metric.kind), accessibilityDescription: nil)
        iconView.contentTintColor = .secondaryLabelColor
        iconView.symbolConfiguration = .init(pointSize: 12.5, weight: .medium)
        iconView.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.stringValue = metric.title
        titleLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
        titleLabel.textColor = .labelColor
        titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        titleLabel.setContentHuggingPriority(.required, for: .horizontal)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        valueLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        valueLabel.textColor = .labelColor
        valueLabel.alignment = .right
        valueLabel.lineBreakMode = .byTruncatingTail
        valueLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        valueLabel.translatesAutoresizingMaskIntoConstraints = false

        addSubview(iconView)
        addSubview(titleLabel)
        addSubview(valueLabel)
        addSubview(signalDot)

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 13),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 16),
            iconView.heightAnchor.constraint(equalToConstant: 16),

            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 10),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            signalDot.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -13),
            signalDot.centerYAnchor.constraint(equalTo: centerYAnchor),

            valueLabel.trailingAnchor.constraint(equalTo: signalDot.leadingAnchor, constant: -7),
            valueLabel.leadingAnchor.constraint(greaterThanOrEqualTo: titleLabel.trailingAnchor, constant: 10),
            valueLabel.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])

        update(metric)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyHoverFill()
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
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        isHovered = false
        applyHoverFill()
    }

    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        let loc = convert(event.locationInWindow, from: nil)
        if bounds.contains(loc) {
            onTap?(kind)
        }
    }

    private func applyHoverFill() {
        layer?.backgroundColor = isHovered ? AppleDesign.rowHoverFill(in: self) : NSColor.clear.cgColor
    }

    func update(_ metric: SystemMetric) {
        currentMetric = metric
        valueLabel.stringValue = metric.detail
        valueLabel.toolTip = metric.detail

        // 保持 90% 纯净黑白灰：文字统一 labelColor（不可用时 secondaryLabelColor）
        let isUnavailable = metric.value == nil && (metric.detail == "不可用" || metric.detail.contains("未连接"))
        valueLabel.textColor = isUnavailable ? .secondaryLabelColor : .labelColor

        if let value = metric.clampedValue {
            switch metric.kind {
            case .battery, .mouseBattery:
                signalDot.dotColor = AppleDesign.metricAccent(for: value, invertForBattery: true)
            case .thermal:
                if value >= 0.85 { signalDot.dotColor = AppleDesign.softRed }
                else if value >= 0.65 { signalDot.dotColor = AppleDesign.softAmber }
                else { signalDot.dotColor = AppleDesign.softGreen.withAlphaComponent(0.75) }
            case .power:
                signalDot.dotColor = AppleDesign.softBlue.withAlphaComponent(0.75)
            default:
                signalDot.dotColor = AppleDesign.softGreen.withAlphaComponent(0.72)
            }
        } else {
            signalDot.dotColor = .quaternaryLabelColor
        }

        setAccessibilityRole(.group)
        setAccessibilityLabel(metric.title)
        setAccessibilityValue(metric.detail)
        setAccessibilityHelp(metric.accessibilityHelp)
    }

    private static func symbol(for kind: SystemMetric.Kind) -> String {
        switch kind {
        case .power: "bolt"
        case .thermal: "thermometer.medium"
        case .network: "arrow.up.arrow.down"
        case .battery: "battery.75percent"
        case .mouseBattery: "computermouse"
        default: "circle"
        }
    }
}
