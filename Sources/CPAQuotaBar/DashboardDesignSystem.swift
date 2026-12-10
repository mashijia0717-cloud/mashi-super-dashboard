import AppKit
import Foundation

// MARK: - Apple Minimalist Design System Tokens (macOS Sequoia / Tahoe Aesthetic)

@MainActor
enum AppleDesign {
    static let panelWidth: CGFloat = 400
    static let contentWidth: CGFloat = 376
    static let horizontalPadding: CGFloat = 12
    static let sectionSpacing: CGFloat = 10
    static let panelCornerRadius: CGFloat = 16
    static let cardCornerRadius: CGFloat = 12
    static let controlCornerRadius: CGFloat = 9

    static var reduceTransparency: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency }
    static var increaseContrast: Bool { NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast }
    static var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    // MARK: Semantic Muted Palette (Apple HIG Dynamic Light/Dark Calibrated — 90% Monochrome + 10% Signals)

    private static func dynamicColor(light: (CGFloat, CGFloat, CGFloat), dark: (CGFloat, CGFloat, CGFloat)) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let c = isDark ? dark : light
            return NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1.0)
        }
    }

    static let softBlue = dynamicColor(light: (0.00, 0.45, 0.92), dark: (0.04, 0.52, 1.00))
    static let softGreen = dynamicColor(light: (0.12, 0.62, 0.25), dark: (0.19, 0.82, 0.35))
    static let softAmber = dynamicColor(light: (0.76, 0.44, 0.00), dark: (1.00, 0.62, 0.04))
    static let softRed = dynamicColor(light: (0.84, 0.14, 0.14), dark: (1.00, 0.27, 0.23))
    static let softPurple = dynamicColor(light: (0.56, 0.22, 0.78), dark: (0.75, 0.35, 0.95))
    static let softCyan = dynamicColor(light: (0.04, 0.56, 0.78), dark: (0.39, 0.82, 1.00))

    static func isDark(in view: NSView) -> Bool {
        view.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    static func cgColor(_ color: NSColor, in view: NSView) -> CGColor {
        var result = color.cgColor
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            result = color.cgColor
        }
        return result
    }

    static func cardFill(in view: NSView, hovered: Bool = false) -> CGColor {
        if reduceTransparency {
            return cgColor(.controlBackgroundColor, in: view)
        }
        let dark = isDark(in: view)
        if dark {
            let alpha: CGFloat = hovered ? 0.088 : 0.052
            return NSColor.white.withAlphaComponent(alpha).cgColor
        } else {
            let alpha: CGFloat = hovered ? 0.92 : 0.74
            return NSColor.white.withAlphaComponent(alpha).cgColor
        }
    }

    static func cardHairlineBorder(in view: NSView) -> CGColor {
        if increaseContrast {
            return cgColor(.separatorColor.withAlphaComponent(0.75), in: view)
        }
        let dark = isDark(in: view)
        return dark
            ? NSColor.white.withAlphaComponent(0.085).cgColor
            : NSColor.black.withAlphaComponent(0.065).cgColor
    }

    static func rowHoverFill(in view: NSView) -> CGColor {
        let dark = isDark(in: view)
        return dark
            ? NSColor.white.withAlphaComponent(0.06).cgColor
            : NSColor.black.withAlphaComponent(0.04).cgColor
    }

    static func rowSelectedFill(in view: NSView) -> CGColor {
        cgColor(.controlAccentColor.withAlphaComponent(isDark(in: view) ? 0.16 : 0.10), in: view)
    }

    static func hairlineSeparatorColor(in view: NSView) -> NSColor {
        let dark = isDark(in: view)
        return dark
            ? NSColor.white.withAlphaComponent(0.075)
            : NSColor.black.withAlphaComponent(0.075)
    }

    static func trackFill(in view: NSView) -> NSColor {
        let dark = isDark(in: view)
        return dark
            ? NSColor.white.withAlphaComponent(0.10)
            : NSColor.black.withAlphaComponent(0.08)
    }

    static func subtleTileFill(in view: NSView, hovered: Bool = false) -> CGColor {
        let dark = isDark(in: view)
        if dark {
            return NSColor.white.withAlphaComponent(hovered ? 0.11 : 0.06).cgColor
        } else {
            return NSColor.black.withAlphaComponent(hovered ? 0.08 : 0.045).cgColor
        }
    }

    static func subtleControlFill(in view: NSView, hovered: Bool = false, enabled: Bool = true) -> CGColor {
        let dark = isDark(in: view)
        if !enabled {
            return dark ? NSColor.white.withAlphaComponent(0.035).cgColor : NSColor.black.withAlphaComponent(0.035).cgColor
        }
        if dark {
            return NSColor.white.withAlphaComponent(hovered ? 0.14 : 0.085).cgColor
        } else {
            return NSColor.black.withAlphaComponent(hovered ? 0.10 : 0.055).cgColor
        }
    }

    /// 指标微信号颜色：90% 情况下极克制，仅在偏高或警戒区间轻点柔和语义色。
    static func metricAccent(for ratio: Double?, invertForBattery: Bool = false) -> NSColor {
        guard let ratio, ratio.isFinite else { return .tertiaryLabelColor }
        let v = min(max(ratio, 0), 1)
        if invertForBattery {
            if v <= 0.18 { return softRed }
            if v <= 0.35 { return softAmber }
            return softGreen
        }
        if v >= 0.90 { return softRed }
        if v >= 0.78 { return softAmber }
        return softBlue.withAlphaComponent(0.85)
    }

    static func makeHairline(leadingInset: CGFloat = 0, trailingInset: CGFloat = 0) -> NSView {
        AppleHairlineSeparatorView(leadingInset: leadingInset, trailingInset: trailingInset)
    }

    static func makeSectionCaption(_ title: String) -> NSTextField {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 11.5, weight: .semibold)
        label.textColor = .secondaryLabelColor
        return label
    }
}

// MARK: - Hairline Separator View (0.5pt Adaptive)

@MainActor
final class AppleHairlineSeparatorView: NSView {
    private let line = NSView()

    init(leadingInset: CGFloat = 0, trailingInset: CGFloat = 0) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 0.5).isActive = true
        line.wantsLayer = true
        line.translatesAutoresizingMaskIntoConstraints = false
        addSubview(line)
        NSLayoutConstraint.activate([
            line.leadingAnchor.constraint(equalTo: leadingAnchor, constant: leadingInset),
            line.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -trailingInset),
            line.topAnchor.constraint(equalTo: topAnchor),
            line.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        applyColor()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColor()
    }

    private func applyColor() {
        line.layer?.backgroundColor = AppleDesign.cgColor(AppleDesign.hairlineSeparatorColor(in: self), in: self)
    }
}

// MARK: - Apple Inset Grouped List Container (System Settings Style)

/// Apple System Settings 风格连续圆角分组列表容器：
/// 所有列表行统一收入单张柔和通透卡片内，以左缩进 0.5pt 发丝线分隔，彻底告别每行套硬边框。
@MainActor
final class AppleInsetGroupedContainer: LiquidGlassCardView {
    private let rowsStack = FullWidthStackView()

    override init(frame: NSRect = .zero) {
        super.init(frame: frame)
        allowsHoverHighlight = false
        translatesAutoresizingMaskIntoConstraints = false
        rowsStack.orientation = .vertical
        rowsStack.alignment = .leading
        rowsStack.spacing = 0
        rowsStack.edgeInsets = NSEdgeInsets(top: 4, left: 0, bottom: 4, right: 0)
        rowsStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(rowsStack)
        NSLayoutConstraint.activate([
            rowsStack.leadingAnchor.constraint(equalTo: leadingAnchor),
            rowsStack.trailingAnchor.constraint(equalTo: trailingAnchor),
            rowsStack.topAnchor.constraint(equalTo: topAnchor),
            rowsStack.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setRows(_ rows: [NSView], separatorLeadingInset: CGFloat = 44) {
        rowsStack.arrangedSubviews.forEach {
            rowsStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        for (index, row) in rows.enumerated() {
            if index > 0 {
                rowsStack.addArrangedSubview(AppleHairlineSeparatorView(leadingInset: separatorLeadingInset, trailingInset: 12))
            }
            rowsStack.addArrangedSubview(row)
        }
    }

    var rowViews: [NSView] {
        rowsStack.arrangedSubviews.filter { !($0 is AppleHairlineSeparatorView) }
    }
}

// MARK: - Apple Segmented Control (Divider-less Pill Slider, Subclass of NSSegmentedControl)

/// 无竖线、柔和底槽与浮起胶囊滑块的 Apple 风格分段控件。
/// 继承原生 NSSegmentedControl，完整保留 selectedSegment、label(forSegment:)、isEnabled(forSegment:)
/// 与辅助功能/单测兼容性。
@MainActor
final class AppleSegmentedControl: NSSegmentedControl {
    enum VisualStyle {
        case header
        case compact
    }

    var visualStyle: VisualStyle = .compact {
        didSet { needsDisplay = true }
    }

    private var hoveredSegment: Int?
    private var hoverArea: NSTrackingArea?

    convenience init(
        labels: [String],
        style: VisualStyle = .compact,
        target: AnyObject? = nil,
        action: Selector? = nil
    ) {
        self.init(labels: labels, trackingMode: .selectOne, target: target, action: action)
        self.visualStyle = style
        self.focusRingType = .none
        self.font = .systemFont(ofSize: style == .header ? 11.5 : 11, weight: .medium)
    }

    override var intrinsicContentSize: NSSize {
        let base = super.intrinsicContentSize
        let h: CGFloat = visualStyle == .header ? 30 : 26
        return NSSize(width: base.width, height: h)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.activeAlways, .mouseEnteredAndExited, .mouseMoved],
            owner: self
        )
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let idx = segmentIndex(at: point)
        if hoveredSegment != idx {
            hoveredSegment = idx
            needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        if hoveredSegment != nil {
            hoveredSegment = nil
            needsDisplay = true
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard let idx = segmentIndex(at: point), isEnabled(forSegment: idx) else { return }
        selectedSegment = idx
        needsDisplay = true
        if let action {
            sendAction(action, to: target)
        }
    }

    private func segmentIndex(at point: NSPoint) -> Int? {
        let count = segmentCount
        guard count > 0, bounds.contains(point) else { return nil }
        let segWidth = bounds.width / CGFloat(count)
        guard segWidth > 0 else { return nil }
        let index = Int(floor(point.x / segWidth))
        return (0..<count).contains(index) ? index : nil
    }

    override func draw(_ dirtyRect: NSRect) {
        let count = segmentCount
        guard count > 0, bounds.width > 4, bounds.height > 4 else { return }

        let dark = AppleDesign.isDark(in: self)
        let isPill = visualStyle == .header
        let outerRadius: CGFloat = isPill ? bounds.height / 2 : 8.5
        let inset: CGFloat = 2.0

        // 1. Track background (no harsh borders, no dividers)
        let trackPath = NSBezierPath(roundedRect: bounds, xRadius: outerRadius, yRadius: outerRadius)
        let trackColor: NSColor = dark
            ? NSColor.white.withAlphaComponent(0.068)
            : NSColor.black.withAlphaComponent(0.055)
        trackColor.setFill()
        trackPath.fill()

        if !dark {
            NSColor.black.withAlphaComponent(0.035).setStroke()
            let strokePath = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.25, dy: 0.25), xRadius: outerRadius, yRadius: outerRadius)
            strokePath.lineWidth = 0.5
            strokePath.stroke()
        }

        let innerRect = bounds.insetBy(dx: inset, dy: inset)
        let segWidth = innerRect.width / CGFloat(count)
        let innerRadius = max(5.5, outerRadius - inset)

        // 2. Hover subtle tint on unselected segment
        if let hover = hoveredSegment, hover != selectedSegment, (0..<count).contains(hover), isEnabled(forSegment: hover) {
            let hoverRect = NSRect(
                x: innerRect.minX + CGFloat(hover) * segWidth,
                y: innerRect.minY,
                width: segWidth,
                height: innerRect.height
            )
            let hoverPath = NSBezierPath(roundedRect: hoverRect, xRadius: innerRadius, yRadius: innerRadius)
            (dark ? NSColor.white.withAlphaComponent(0.05) : NSColor.black.withAlphaComponent(0.04)).setFill()
            hoverPath.fill()
        }

        // 3. Selected floating thumb pill
        if (0..<count).contains(selectedSegment) {
            let thumbRect = NSRect(
                x: innerRect.minX + CGFloat(selectedSegment) * segWidth,
                y: innerRect.minY,
                width: segWidth,
                height: innerRect.height
            )
            let thumbPath = NSBezierPath(roundedRect: thumbRect, xRadius: innerRadius, yRadius: innerRadius)

            NSGraphicsContext.saveGraphicsState()
            if !dark {
                let shadow = NSShadow()
                shadow.shadowColor = NSColor.black.withAlphaComponent(0.11)
                shadow.shadowBlurRadius = 2.5
                shadow.shadowOffset = NSSize(width: 0, height: -0.8)
                shadow.set()
            }
            let thumbFill: NSColor = dark
                ? NSColor.white.withAlphaComponent(0.165)
                : NSColor.white
            thumbFill.setFill()
            thumbPath.fill()
            NSGraphicsContext.restoreGraphicsState()

            if dark {
                NSColor.white.withAlphaComponent(0.12).setStroke()
                let borderPath = NSBezierPath(roundedRect: thumbRect.insetBy(dx: 0.25, dy: 0.25), xRadius: innerRadius, yRadius: innerRadius)
                borderPath.lineWidth = 0.5
                borderPath.stroke()
            }
        }

        // 4. Segment labels
        let baseFontSize: CGFloat = visualStyle == .header
            ? (count >= 7 ? 10.5 : 11.5)
            : (count >= 5 ? 11.0 : 11.5)
        for index in 0..<count {
            let title = label(forSegment: index) ?? ""
            let isSelected = index == selectedSegment
            let enabled = isEnabled && isEnabled(forSegment: index)
            let textColor: NSColor
            if !enabled {
                textColor = .tertiaryLabelColor.withAlphaComponent(0.75)
            } else if isSelected {
                textColor = .labelColor
            } else {
                textColor = .secondaryLabelColor
            }
            let font = NSFont.systemFont(ofSize: baseFontSize, weight: isSelected ? .semibold : .medium)
            let style = NSMutableParagraphStyle()
            style.alignment = .center
            style.lineBreakMode = .byTruncatingTail
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: textColor,
                .paragraphStyle: style
            ]
            let segRect = NSRect(
                x: innerRect.minX + CGFloat(index) * segWidth + 2,
                y: innerRect.minY,
                width: max(0, segWidth - 4),
                height: innerRect.height
            )
            let textSize = (title as NSString).size(withAttributes: attrs)
            let drawRect = NSRect(
                x: segRect.minX,
                y: segRect.minY + (segRect.height - textSize.height) / 2 - 0.5,
                width: segRect.width,
                height: ceil(textSize.height)
            )
            (title as NSString).draw(in: drawRect, withAttributes: attrs)
        }
    }
}

// MARK: - Apple Circular Checkbox (NSButton Subclass)

/// 苹果精致圆形勾选框：替换厚重方块复选框，兼容 NSButton 全部状态与单测。
@MainActor
final class AppleCircularCheckbox: NSButton {
    private var isHovered = false
    private var hoverArea: NSTrackingArea?

    override var state: NSControl.StateValue {
        didSet { updateGlyph() }
    }

    override var isEnabled: Bool {
        didSet { updateGlyph() }
    }

    convenience init(target: AnyObject? = nil, action: Selector? = nil) {
        self.init(frame: .zero)
        self.target = target
        self.action = action
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setButtonType(.toggle)
        title = ""
        isBordered = false
        bezelStyle = .inline
        imagePosition = .imageOnly
        focusRingType = .none
        updateGlyph()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: NSSize { NSSize(width: 20, height: 20) }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateGlyph()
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
        updateGlyph()
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        isHovered = false
        updateGlyph()
    }

    private func updateGlyph() {
        let symbolName: String
        let tint: NSColor
        switch state {
        case .on:
            symbolName = "checkmark.circle.fill"
            tint = isEnabled ? .controlAccentColor : .tertiaryLabelColor
        case .mixed:
            symbolName = "minus.circle.fill"
            tint = isEnabled ? .controlAccentColor : .tertiaryLabelColor
        default:
            symbolName = "circle"
            tint = isEnabled ? (isHovered ? .secondaryLabelColor : .tertiaryLabelColor) : .quaternaryLabelColor
        }
        let cfg = NSImage.SymbolConfiguration(pointSize: 14.5, weight: .regular)
        let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: accessibilityLabel())?
            .withSymbolConfiguration(cfg)
        img?.isTemplate = true
        image = img
        contentTintColor = tint
    }
}

// MARK: - Apple Soft Capsule Search Field

/// 柔和半透明无硬边框胶囊搜索框（内部持有原生 NSSearchField，兼容所有 delegate 与单测）。
@MainActor
final class AppleSearchBar: NSView {
    let field = NSSearchField()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 28).isActive = true
        wantsLayer = true
        layer?.cornerRadius = 9
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 0.5

        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.controlSize = .small
        field.font = .systemFont(ofSize: 12)
        field.sendsWholeSearchString = false
        field.sendsSearchStringImmediately = true
        field.translatesAutoresizingMaskIntoConstraints = false
        addSubview(field)

        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            field.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            field.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        applyAppearance()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }

    private func applyAppearance() {
        let dark = AppleDesign.isDark(in: self)
        layer?.backgroundColor = dark
            ? NSColor.white.withAlphaComponent(0.06).cgColor
            : NSColor.black.withAlphaComponent(0.05).cgColor
        layer?.borderColor = dark
            ? NSColor.white.withAlphaComponent(0.07).cgColor
            : NSColor.black.withAlphaComponent(0.06).cgColor
    }
}

// MARK: - Minimalist Adaptive Pill & Control Center Tile Button

/// 极简自适应胶囊/磁贴按钮（深浅双模式高对比、柔和微光、NSButton 子类完全兼容所有测试）。
@MainActor
final class MinimalPillButton: NSButton {
    enum Style {
        case subtle
        case primary
        case destructive
        case controlTile
        case controlTileActive
        case mini
        case icon
    }

    var pillStyle: Style = .subtle {
        didSet {
            layer?.cornerRadius = cornerRadiusForStyle()
            applyStyle()
            invalidateIntrinsicContentSize()
        }
    }

    private var isHovered = false
    private var hoverArea: NSTrackingArea?

    override var isEnabled: Bool {
        didSet { applyStyle() }
    }

    override var title: String {
        didSet { applyStyle() }
    }

    init(title: String, symbol: String? = nil, style: Style = .subtle, target: AnyObject? = nil, action: Selector? = nil) {
        self.pillStyle = style
        super.init(frame: .zero)
        self.title = title
        self.target = target
        self.action = action
        isBordered = false
        bezelStyle = .inline
        focusRingType = .none
        font = fontForStyle()
        wantsLayer = true
        layer?.cornerRadius = cornerRadiusForStyle()
        layer?.cornerCurve = .continuous
        if let symbol {
            setSymbol(symbol)
        }
        applyStyle()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func cornerRadiusForStyle() -> CGFloat {
        switch pillStyle {
        case .controlTile, .controlTileActive: return 9.5
        case .mini: return 10
        case .icon: return 14
        default: return 12
        }
    }

    private func fontForStyle() -> NSFont {
        switch pillStyle {
        case .primary: return .monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
        case .mini: return .systemFont(ofSize: 10.5, weight: .medium)
        case .controlTile, .controlTileActive: return .systemFont(ofSize: 11.5, weight: .medium)
        default: return .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        }
    }

    override var intrinsicContentSize: NSSize {
        if pillStyle == .icon {
            return NSSize(width: 28, height: 28)
        }
        let base = super.intrinsicContentSize
        switch pillStyle {
        case .controlTile, .controlTileActive:
            return NSSize(width: max(84, base.width + 20), height: 32)
        case .mini:
            return NSSize(width: max(46, base.width + 14), height: 21)
        default:
            let hPad: CGFloat = image != nil ? 18 : 22
            return NSSize(width: max(56, base.width + hPad), height: 25)
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func setSymbol(_ name: String?) {
        guard let name else {
            image = nil
            imagePosition = .noImage
            invalidateIntrinsicContentSize()
            return
        }
        let pointSize: CGFloat
        switch pillStyle {
        case .icon: pointSize = 12.5
        case .controlTile, .controlTileActive: pointSize = 11.5
        default: pointSize = 10.5
        }
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .medium)
        let img = NSImage(systemSymbolName: name, accessibilityDescription: title.isEmpty ? nil : title)?
            .withSymbolConfiguration(config)
        img?.isTemplate = true
        image = img
        imagePosition = (pillStyle == .icon || title.isEmpty) ? .imageOnly : .imageLeading
        imageHugsTitle = true
        invalidateIntrinsicContentSize()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyStyle()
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
        applyStyle()
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        isHovered = false
        applyStyle()
    }

    private func applyStyle() {
        font = fontForStyle()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let fg: NSColor
            let bg: CGColor
            var border: CGColor?
            let dark = AppleDesign.isDark(in: self)

            switch pillStyle {
            case .subtle, .mini:
                fg = isEnabled ? .labelColor : .tertiaryLabelColor
                bg = AppleDesign.subtleControlFill(in: self, hovered: isHovered, enabled: isEnabled)
            case .icon:
                fg = isEnabled ? (isHovered ? .labelColor : .secondaryLabelColor) : .tertiaryLabelColor
                bg = AppleDesign.subtleControlFill(in: self, hovered: isHovered, enabled: isEnabled)
            case .controlTile:
                fg = isEnabled ? .labelColor : .tertiaryLabelColor
                bg = AppleDesign.subtleTileFill(in: self, hovered: isHovered)
                border = dark
                    ? NSColor.white.withAlphaComponent(0.06).cgColor
                    : NSColor.black.withAlphaComponent(0.05).cgColor
            case .controlTileActive:
                fg = .white
                bg = AppleDesign.softBlue.withAlphaComponent(isHovered ? 0.88 : 0.96).cgColor
            case .primary:
                if isEnabled {
                    fg = .white
                    bg = NSColor.controlAccentColor.withAlphaComponent(isHovered ? 0.88 : 1.0).cgColor
                } else {
                    fg = .tertiaryLabelColor
                    bg = AppleDesign.subtleControlFill(in: self, hovered: false, enabled: false)
                }
            case .destructive:
                if isEnabled {
                    fg = AppleDesign.softRed
                    bg = AppleDesign.softRed.withAlphaComponent(isHovered ? 0.22 : 0.13).cgColor
                } else {
                    fg = .tertiaryLabelColor
                    bg = AppleDesign.subtleControlFill(in: self, hovered: false, enabled: false)
                }
            }

            contentTintColor = fg
            attributedTitle = NSAttributedString(
                string: title,
                attributes: [
                    .font: font ?? fontForStyle(),
                    .foregroundColor: fg
                ]
            )
            layer?.backgroundColor = bg
            layer?.borderWidth = border == nil ? 0 : 0.5
            layer?.borderColor = border
        }
    }
}

// MARK: - Thin Apple Progress Bar (2.5 - 3pt Muted Pill)

@MainActor
final class AppleThinProgressBar: NSView {
    private var fraction: CGFloat
    private var fillColor: NSColor

    init(value: Double = 0, color: NSColor = AppleDesign.softBlue, height: CGFloat = 3) {
        self.fraction = CGFloat(min(max(value, 0), 1))
        self.fillColor = color
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: height).isActive = true
        wantsLayer = true
        setAccessibilityRole(.progressIndicator)
        setAccessibilityValue(value)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(value: Double, color: NSColor) {
        fraction = CGFloat(min(max(value, 0), 1))
        fillColor = color
        setAccessibilityValue(value)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let r = bounds.height / 2
        let track = NSBezierPath(roundedRect: bounds, xRadius: r, yRadius: r)
        AppleDesign.trackFill(in: self).setFill()
        track.fill()
        guard fraction > 0.004 else { return }
        let fillWidth = max(bounds.height, bounds.width * fraction)
        let fillRect = NSRect(x: 0, y: 0, width: min(bounds.width, fillWidth), height: bounds.height)
        let fillPath = NSBezierPath(roundedRect: fillRect, xRadius: r, yRadius: r)
        fillColor.setFill()
        fillPath.fill()
    }
}

// MARK: - Status Micro-Dot (6pt Subtle Signal)

@MainActor
final class AppleStatusDot: NSView {
    var dotColor: NSColor = .tertiaryLabelColor {
        didSet { needsDisplay = true }
    }

    init(size: CGFloat = 6, color: NSColor = .tertiaryLabelColor) {
        self.dotColor = color
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: size).isActive = true
        heightAnchor.constraint(equalToConstant: size).isActive = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ dirtyRect: NSRect) {
        dotColor.setFill()
        NSBezierPath(ovalIn: bounds).fill()
    }
}
