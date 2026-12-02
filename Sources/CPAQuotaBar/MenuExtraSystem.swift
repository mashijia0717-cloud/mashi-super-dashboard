import AppKit
@preconcurrency import ApplicationServices

@MainActor
protocol MenuExtraSystem: AnyObject {
    var appVisibility: MenuExtraAppVisibility? { get }
    func appIsRunning(_ bundle: String) -> Bool
    var authorized: Bool { get }
    var dividerKey: String? { get }
    func requestAccess()
    func snapshot() -> [MenuExtraWindow]
    func setDivider(concealed: Bool)
    func removeDivider()
    func move(_ item: MenuExtraWindow, relativeTo target: MenuExtraWindow, before: Bool) async throws
    func arrangeFromPage(_ item: MenuExtraWindow, relativeTo target: MenuExtraWindow, before: Bool) async throws
    func click(_ item: MenuExtraWindow) async throws
    func popupWindows(for item: MenuExtraWindow) -> Set<CGWindowID>
}

extension MenuExtraSystem {
    func arrangeFromPage(_ item: MenuExtraWindow, relativeTo target: MenuExtraWindow, before: Bool) async throws {
        try await move(item, relativeTo: target, before: before)
    }
    var appVisibility: MenuExtraAppVisibility? { nil }
    func appIsRunning(_ bundle: String) -> Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: bundle).isEmpty }
}

@MainActor
final class NativeMenuExtraSystem: MenuExtraSystem {
    let appVisibility: MenuExtraAppVisibility? = {
        if #available(macOS 27, *) { return MenuExtraVisibility() }
        return nil
    }()
    private let catalog = MenuExtraCatalog()
    private lazy var motion = MenuExtraMotion(catalog: catalog)
    private var divider: NSStatusItem?
    var authorized: Bool { AXIsProcessTrusted() }
    private(set) var dividerKey: String?

    func requestAccess() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        if !AXIsProcessTrustedWithOptions(options),
           let settings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(settings)
        }
    }

    func snapshot() -> [MenuExtraWindow] {
        let rows = catalog.snapshot()
        if divider != nil { dividerKey = rows.first { $0.isDivider && $0.sourcePID == getpid() }?.key }
        return rows
    }

    func setDivider(concealed: Bool) {
        if divider == nil {
            let item = NSStatusBar.system.statusItem(withLength: 14)
            item.autosaveName = "DashboardMenuExtrasDivider"
            item.button?.title = "‹"
            item.button?.alignment = .right
            item.button?.toolTip = "仪表盘收纳区"
            item.button?.setAccessibilityIdentifier("DashboardMenuExtrasDivider")
            catalog.registerOwnStatusItem(item)
            divider = item
        }
        let width = NSScreen.screens.map { $0.frame.width }.max() ?? 4096
        let length: CGFloat = concealed ? max(10000, width + 512) : 14
        if divider?.length != length { divider?.length = length }
    }

    func removeDivider() {
        guard let divider else { return }
        divider.length = 14
        NSStatusBar.system.removeStatusItem(divider)
        self.divider = nil
        dividerKey = nil
    }

    func move(_ item: MenuExtraWindow, relativeTo target: MenuExtraWindow, before: Bool) async throws {
        try await motion.move(item, relativeTo: target, before: before)
    }

    func click(_ item: MenuExtraWindow) async throws { try await motion.click(item) }

    func arrangeFromPage(_ item: MenuExtraWindow, relativeTo target: MenuExtraWindow, before: Bool) async throws {
        try await motion.moveFromPage(item, relativeTo: target, before: before)
    }

    func popupWindows(for item: MenuExtraWindow) -> Set<CGWindowID> {
        let owners = Set(NSRunningApplication.runningApplications(withBundleIdentifier: item.bundleID)
            .map(\.processIdentifier) + [item.sourcePID])
        let menuLevel = Int(CGWindowLevelForKey(.popUpMenuWindow))
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        return Set(windows.compactMap { info -> CGWindowID? in
            guard let owner = info[kCGWindowOwnerPID as String] as? pid_t,
                  let level = info[kCGWindowLayer as String] as? Int,
                  let bounds = info[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                  frame.width > 4, frame.height > 24 else { return nil }
            let nearButton = abs(frame.minY - item.frame.maxY) < 80 &&
                frame.minX < item.frame.maxX + 35 && frame.maxX > item.frame.minX - 35
            if owners.contains(owner) {
                guard level >= menuLevel || nearButton else { return nil }
            } else {
                guard owner == item.pid, level >= menuLevel, nearButton else { return nil }
            }
            return info[kCGWindowNumber as String] as? CGWindowID
        })
    }
}

extension MenuExtraVisibility: MenuExtraAppVisibility {}
