import AppKit
import ApplicationServices
import CryptoKit
import Darwin

struct MenuExtraWindow: Equatable, Sendable {
    enum Kind: Sendable { case item, divider, dashboard, fixedSystem, ambiguousSystem, ambiguousItem }

    let key: String
    fileprivate(set) var name: String
    let bundleID: String
    let pid: pid_t
    let windowID: CGWindowID
    let frame: CGRect
    let movable: Bool
    let isOnScreen: Bool
    let sourcePID: pid_t
    let kind: Kind
    let appKitWindowNumber: Int?
    var isDivider: Bool { kind == .divider }
    var isOwn: Bool { isDivider || kind == .dashboard }

    init(key: String, name: String, bundleID: String, pid: pid_t, windowID: CGWindowID,
         frame: CGRect, movable: Bool, isOnScreen: Bool, sourcePID: pid_t? = nil,
         kind: Kind = .item, appKitWindowNumber: Int? = nil) {
        self.key = key
        self.name = name
        self.bundleID = bundleID
        self.pid = pid
        self.windowID = windowID
        self.frame = frame
        self.movable = movable
        self.isOnScreen = isOnScreen
        self.sourcePID = sourcePID ?? pid
        self.kind = kind
        self.appKitWindowNumber = appKitWindowNumber
    }
}

private let dividerIdentifier = "DashboardMenuExtrasDivider"
private let dividerHelp = "仪表盘收纳区"
private let dashboardBundle = "com.local.CPAQuotaBar"
private let menuAgent = "com.apple.MenuBarAgent"
private let systemHosts = [menuAgent, "com.apple.controlcenter", "com.apple.systemuiserver"]

struct MenuExtraObservation {
    enum VisibilityOrigin { case owner, ownerOnHostedBar, hostedSlot }

    var pid: pid_t
    var sourcePID: pid_t
    var frame: CGRect
    var isOnScreen: Bool
    var windowID: CGWindowID = 0
    var bundleID = ""
    var appName = ""
    var identifier = ""
    var title = ""
    var detail = ""
    var help = ""
    var windowTitle = ""
    var element: AXUIElement?
    var hostElement: AXUIElement?
    var ownerElement: AXUIElement?
    var visibilityOrigin: VisibilityOrigin = .owner
    var appKitWindowNumber: Int?
    var isLocal = false

    var isOwn: Bool { isLocal || bundleID == dashboardBundle }
    var displayed: Bool {
        isOnScreen && Self.usable(frame) && (windowID != 0 || visibilityOrigin != .ownerOnHostedBar)
    }
    var isDivider: Bool {
        isOwn && (identifier == dividerIdentifier || windowTitle == dividerIdentifier ||
                  title == dividerIdentifier || title == "‹" || detail == dividerHelp || help == dividerHelp)
    }

    static func sameSlot(_ first: CGRect, _ second: CGRect) -> Bool {
        usable(first) && usable(second) && abs(first.midX - second.midX) <= 3 &&
            abs(first.midY - second.midY) <= 4 && abs(first.width - second.width) <= 18 &&
            abs(first.height - second.height) <= 16
    }

    static func usable(_ rect: CGRect) -> Bool {
        rect.origin.x.isFinite && rect.origin.y.isFinite && rect.width.isFinite && rect.height.isFinite &&
            rect.maxX.isFinite && rect.maxY.isFinite && !rect.isNull && !rect.isInfinite &&
            rect.width > 0 && rect.height > 0 && rect.height <= 100
    }

    static func isStatusWindow(level: Int, bounds: CGRect, screens: [CGRect], registered: Bool) -> Bool {
        guard usable(bounds), level == Int(CGWindowLevelForKey(.statusWindow)) else { return false }
        return registered || screens.contains { abs($0.minY - bounds.minY) <= bounds.height + 2 }
    }
}

private struct MenuBarGeometry {
    let screens: [CGRect]
    let visibleBars: [CGRect]

    func visible(_ frame: CGRect) -> Bool {
        guard MenuExtraObservation.usable(frame) else { return false }
        return visibleBars.contains { bar in
            frame.midY >= bar.minY && frame.midY < bar.maxY &&
                frame.maxX > bar.minX && frame.minX < bar.maxX
        }
    }

    func isBar(_ frame: CGRect) -> Bool {
        MenuExtraObservation.usable(frame) && screens.contains {
            abs($0.minX - frame.minX) <= 2 && abs($0.width - frame.width) <= 4 &&
                abs($0.minY - frame.minY) <= frame.height + 2
        }
    }
}

private final class StatusWindowList {
    typealias Connection = @convention(c) () -> Int32
    typealias CopyIDs = @convention(c) (Int32, Int32, Int32, UnsafeMutablePointer<CGWindowID>, UnsafeMutablePointer<Int32>) -> Int32
    private let handle: UnsafeMutableRawPointer
    private let connection: Connection
    private let copyIDs: CopyIDs

    init?() {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY | RTLD_LOCAL) else { return nil }
        guard let connection = dlsym(handle, "SLSMainConnectionID"),
              let copyIDs = dlsym(handle, "SLSGetProcessMenuBarWindowList") else { dlclose(handle); return nil }
        self.handle = handle
        self.connection = unsafeBitCast(connection, to: Connection.self)
        self.copyIDs = unsafeBitCast(copyIDs, to: CopyIDs.self)
    }

    deinit { dlclose(handle) }

    func itemIDs() -> Set<CGWindowID>? {
        let client = connection()
        guard client != 0 else { return nil }
        var capacity = 64
        while capacity <= 16384 {
            var ids = [CGWindowID](repeating: 0, count: capacity)
            var count: Int32 = 0
            guard copyIDs(client, 0, Int32(capacity), &ids, &count) == 0, count >= 0 else { return nil }
            if count < capacity { return Set(ids.prefix(Int(count))) }
            capacity *= 2
        }
        return nil
    }
}

private enum ExtraAX {
    static let fields = [kAXRoleAttribute, "AXFrame", kAXPositionAttribute, kAXSizeAttribute,
                         kAXIdentifierAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute]
    static let containerFields = [kAXRoleAttribute, "AXFrame", kAXPositionAttribute, kAXSizeAttribute, kAXChildrenAttribute]
    static let roles = [kAXMenuBarItemRole, kAXButtonRole, kAXMenuButtonRole, kAXPopUpButtonRole, kAXCheckBoxRole]

    static func value(_ element: AXUIElement, _ name: String, timeout: Float = 0.08) -> CFTypeRef? {
        var value: CFTypeRef?
        AXUIElementSetMessagingTimeout(element, timeout)
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    static func element(_ value: CFTypeRef?) -> AXUIElement? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    static func children(_ element: AXUIElement) -> [AXUIElement] {
        value(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }

    static func structValue<T>(_ value: Any?, _ type: AXValueType, _ initial: T) -> T? {
        guard let value, CFGetTypeID(value as CFTypeRef) == AXValueGetTypeID() else { return nil }
        let box = value as! AXValue
        var result = initial
        guard AXValueGetType(box) == type, withUnsafeMutableBytes(of: &result, { AXValueGetValue(box, type, $0.baseAddress!) }) else { return nil }
        return result
    }

    static func read(_ element: AXUIElement, fields: [String]) -> [Any]? {
        var values: CFArray?
        AXUIElementSetMessagingTimeout(element, 0.08)
        guard AXUIElementCopyMultipleAttributeValues(element, fields as CFArray, [], &values) == .success,
              let values = values as? [Any], values.count == fields.count else { return nil }
        return values
    }

    static func rect(_ values: [Any]) -> CGRect {
        var frame = structValue(values[1], .cgRect, CGRect.zero) ?? .zero
        if !MenuExtraObservation.usable(frame), let origin = structValue(values[2], .cgPoint, CGPoint.zero),
           let size = structValue(values[3], .cgSize, CGSize.zero) { frame = CGRect(origin: origin, size: size) }
        return frame
    }

    static func data(_ element: AXUIElement) -> (role: String, row: MenuExtraObservation)? {
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success, pid > 0,
              let values = read(element, fields: fields), let role = values[0] as? String else { return nil }
        let row = MenuExtraObservation(pid: pid, sourcePID: pid, frame: rect(values), isOnScreen: false,
                                       identifier: values[4] as? String ?? "", title: values[5] as? String ?? "",
                                       detail: values[6] as? String ?? "", help: values[7] as? String ?? "", element: element)
        return (role, row)
    }

    static func items(_ element: AXUIElement, depth: Int = 0) -> [MenuExtraObservation] {
        guard let (role, row) = data(element) else { return [] }
        if roles.contains(role) { return [row] }
        guard role == kAXGroupRole || role == kAXMenuBarRole else {
            return role != kAXMenuRole && role != kAXMenuItemRole && actions(element).contains(where: [kAXPressAction, kAXShowMenuAction].contains) ? [row] : []
        }
        guard depth < 4 else { return [] }
        return children(element).flatMap { items($0, depth: depth + 1) }
    }

    static func extrasBar(_ pid: pid_t, timeout: Float = 0.08) -> AXUIElement? {
        element(value(AXUIElementCreateApplication(pid), kAXExtrasMenuBarAttribute, timeout: timeout))
    }

    static func hitOwner(in frame: CGRect) -> pid_t? {
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(frame.midX), Float(frame.midY), &hit) == .success,
              let hit else { return nil }
        var pid: pid_t = 0
        return AXUIElementGetPid(hit, &pid) == .success && pid > 0 ? pid : nil
    }

    static func hostedItems(_ pid: pid_t, geometry: MenuBarGeometry) -> [MenuExtraObservation] {
        let root = AXUIElementCreateApplication(pid)
        let windows = value(root, kAXWindowsAttribute) as? [AXUIElement] ?? []
        var found = [MenuExtraObservation]()
        for window in windows {
            guard let (_, bar) = data(window), geometry.isBar(bar.frame) else { continue }
            for group in children(window) {
                guard let values = read(group, fields: containerFields), values[0] as? String == kAXGroupRole else { continue }
                let frame = rect(values)
                let contents = values[4] as? [AXUIElement] ?? []
                let leaves = contents.flatMap { items($0) }
                for var leaf in leaves {
                    leaf.pid = pid
                    leaf.visibilityOrigin = .hostedSlot
                    if leaves.count == 1 {
                        leaf.hostElement = group
                        if MenuExtraObservation.usable(frame) { leaf.frame = frame }
                    }
                    leaf.isOnScreen = geometry.visible(leaf.frame)
                    found.append(leaf)
                }
                if leaves.isEmpty, MenuExtraObservation.usable(frame), actions(group).contains(kAXPressAction) {
                    var unresolved = MenuExtraObservation(pid: pid, sourcePID: pid, frame: frame, isOnScreen: geometry.visible(frame), hostElement: group, visibilityOrigin: .hostedSlot)
                    if contents.count == 1, let child = contents.first {
                        var owner: pid_t = 0
                        if AXUIElementGetPid(child, &owner) == .success, owner > 0 { unresolved.sourcePID = owner }
                    }
                    found.append(unresolved)
                }
            }
        }
        return found
    }

    static func actions(_ element: AXUIElement) -> [String] {
        var names: CFArray?
        guard AXUIElementCopyActionNames(element, &names) == .success else { return [] }
        return names as? [String] ?? []
    }

    static func perform(_ elements: [AXUIElement]) -> Bool {
        for element in elements {
            guard value(element, kAXEnabledAttribute) as? Bool != false else { return false }
            let actions = actions(element)
            AXUIElementSetMessagingTimeout(element, 0.4)
            for action in [kAXPressAction, kAXShowMenuAction] where actions.contains(action) {
                let result = AXUIElementPerformAction(element, action as CFString)
                if result != .actionUnsupported && result != .notImplemented { return result == .success }
            }
        }
        return false
    }
}

private extension MenuExtraObservation {
    var nativeIdentity: String { identifier.isEmpty ? windowTitle : identifier }

    var isUnresolvedHost: Bool {
        systemHosts.contains(bundleID) && identifier.isEmpty && systemKind == .ambiguousSystem
    }

    var systemKind: MenuExtraWindow.Kind {
        guard systemHosts.contains(bundleID) || bundleID == "com.apple.Siri" else { return .item }
        let fixed = ["clock", "bentobox", "controlcenter", "siri", "audiovideomodule", "facetime", "musicrecognition",
                     "screenrecordingindicator", "privacyindicator", "时钟", "控制中心"]
        let tokens = [identifier, windowTitle, title, detail].map {
            $0.lowercased().replacingOccurrences(of: "com.apple.menuextra.", with: "")
                .filter { $0.isLetter || $0.isNumber }
        }
        if tokens.contains(where: fixed.contains) || bundleID == "com.apple.Siri" { return .fixedSystem }
        let modules = ["wifi", "bluetooth", "sound", "battery", "display", "nowplaying", "screenmirroring", "focus",
                       "donotdisturb", "accessibilityshortcuts", "timemachine", "airdrop", "keyboardbrightness",
                       "fastuserswitching", "user", "inputmenu", "textinputmenuagent", "spotlight", "vpn"]
        return tokens.contains(where: modules.contains) ? .item : .ambiguousSystem
    }

    var displayName: String {
        if isDivider { return dividerHelp }
        if isOwn { return "Super Dashboard" }
        for raw in [detail, title, help, windowTitle] {
            guard let line = raw.split(whereSeparator: \.isNewline).first else { continue }
            let name = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, !name.hasPrefix("Item-"), name != "StatusItem", name != "NSStatusItem" else { continue }
            return String(name.prefix(80))
        }
        if !identifier.isEmpty, identifier.count <= 64, let tail = identifier.split(separator: ".").last,
           !tail.hasPrefix("Item-"), !tail.hasPrefix("NSStatus"), !tail.localizedCaseInsensitiveContains("button"),
           tail.count <= 28, tail.contains(where: \.isLetter), UUID(uuidString: identifier) == nil {
            let label = tail.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ")
            return appName.isEmpty || systemHosts.contains(bundleID) ? label : appName + " · " + label
        }
        if !appName.isEmpty { return appName }
        return bundleID.isEmpty ? "菜单栏项目" : bundleID
    }

    func sameObject(_ other: Self) -> Bool {
        if let number = appKitWindowNumber, number > 0, number == other.appKitWindowNumber, sourcePID == other.sourcePID { return true }
        if windowID != 0, windowID == other.windowID, pid == other.pid { return true }
        if let element, let otherElement = other.element, CFEqual(element, otherElement) { return true }
        if let ownerElement, let otherOwner = other.ownerElement, CFEqual(ownerElement, otherOwner) { return true }
        if let hostElement, let otherHost = other.hostElement, CFEqual(hostElement, otherHost) { return true }
        return false
    }

    mutating func includePlacement(from other: Self) {
        let visibleHost = visibilityOrigin == .hostedSlot && displayed
        let preferNativeWindow = other.windowID != 0 && (other.displayed || !visibleHost)
        let preferHostedSlot = other.visibilityOrigin == .hostedSlot && !visibleHost &&
            (windowID == 0 || (other.displayed && !displayed))
        if preferNativeWindow || preferHostedSlot || (windowID == 0 && visibilityOrigin != .hostedSlot && !Self.usable(frame)) {
            frame = other.frame
            isOnScreen = other.isOnScreen
        }
        if other.windowID != 0 {
            windowID = other.windowID
            pid = other.pid
        } else if other.visibilityOrigin == .hostedSlot && windowID == 0 {
            pid = other.pid
        }
        if other.visibilityOrigin == .hostedSlot || visibilityOrigin == .owner { visibilityOrigin = other.visibilityOrigin }
    }
}

@MainActor
final class MenuExtraCatalog {
    private let statusWindows = StatusWindowList()
    private let registered = NSHashTable<NSStatusItem>.weakObjects()
    private let readWindowTitles: Bool
    private var discovery: Task<Void, Never>?
    private var discoveryTime = Date.distantPast
    private var extraOwners = Set<pid_t>()
    private var bars = [pid_t: AXUIElement]()
    private var unavailableBars = [pid_t: Date]()
    private var live = [String: (MenuExtraWindow, MenuExtraObservation)]()

    init(readWindowTitles: Bool = true) { self.readWindowTitles = readWindowTitles }

    deinit { discovery?.cancel() }

    func registerOwnStatusItem(_ item: NSStatusItem) { registered.add(item) }

    func snapshot() -> [MenuExtraWindow] {
        let apps = Dictionary(NSWorkspace.shared.runningApplications.map { ($0.processIdentifier, $0) },
                              uniquingKeysWith: { first, _ in first })
        let agentPID = apps.values.first { $0.bundleIdentifier == menuAgent }?.processIdentifier
        let nativeIDs = statusWindows?.itemIDs()
        var info = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        if let nativeIDs {
            let missing = nativeIDs.subtracting(info.compactMap { $0[kCGWindowNumber as String] as? CGWindowID })
            if !missing.isEmpty {
                var pointers = missing.map { UnsafeRawPointer(bitPattern: UInt($0)) }
                let ids = CFArrayCreate(nil, &pointers, pointers.count, nil)
                info += CGWindowListCreateDescriptionFromArray(ids) as? [[String: Any]] ?? []
            }
        }
        let screens = NSScreen.screens.compactMap { screen -> CGRect? in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            return CGDisplayBounds(number.uint32Value)
        }
        let mainLevel = Int(CGWindowLevelForKey(.mainMenuWindow))
        let geometry = MenuBarGeometry(screens: screens, visibleBars: info.compactMap { record in
            guard record[kCGWindowLayer as String] as? Int == mainLevel,
                  record[kCGWindowIsOnscreen as String] as? Bool == true,
                  let bounds = Self.bounds(record), MenuExtraObservation.usable(bounds),
                  screens.contains(where: { abs($0.minX - bounds.minX) < 2 && abs($0.width - bounds.width) < 4 && abs($0.minY - bounds.minY) < 4 }) else { return nil }
            return bounds
        })
        lazy var titlesGranted = readWindowTitles && CGPreflightScreenCaptureAccess()
        let windows = info.compactMap { record -> (row: MenuExtraObservation, verified: Bool)? in
            guard let id = record[kCGWindowNumber as String] as? CGWindowID, id != 0,
                  let pid = record[kCGWindowOwnerPID as String] as? pid_t, pid > 0,
                  let level = record[kCGWindowLayer as String] as? Int, let bounds = Self.bounds(record) else { return nil }
            let verified = nativeIDs?.contains(id) == true
            guard MenuExtraObservation.isStatusWindow(level: level, bounds: bounds, screens: screens, registered: verified) else { return nil }
            let title = titlesGranted || pid == getpid() ? record[kCGWindowName as String] as? String ?? "" : ""
            let row = MenuExtraObservation(pid: pid, sourcePID: pid, frame: bounds,
                                           isOnScreen: record[kCGWindowIsOnscreen as String] as? Bool == true && screens.contains { $0.intersects(bounds) },
                                           windowID: id, appName: record[kCGWindowOwnerName as String] as? String ?? "", windowTitle: title)
            return (row, verified)
        }
        var rows = [MenuExtraObservation]()
        var nativeHitOwners = [CGWindowID: pid_t]()
        let trusted = AXIsProcessTrusted()
        if trusted {
            if let agentPID {
                rows = ExtraAX.hostedItems(agentPID, geometry: geometry).map { identify($0, apps: apps) }
            }
            extraOwners.formIntersection(apps.keys)
            extraOwners.formUnion(rows.map(\.sourcePID))
            var owners = extraOwners.union(windows.map(\.row.sourcePID))
            if NSApp != nil { owners.insert(getpid()) }
            owners.formUnion(apps.values.filter { systemHosts.contains($0.bundleIdentifier ?? "") }.map(\.processIdentifier))
            for (window, verified) in windows where verified && window.isOnScreen && systemHosts.contains(apps[window.pid]?.bundleIdentifier ?? "") {
                if let source = ExtraAX.hitOwner(in: window.frame) {
                    nativeHitOwners[window.windowID] = source
                    owners.insert(source)
                }
            }
            findExtraOwners(among: Set(apps.keys).subtracting(owners))
            bars = bars.filter { apps[$0.key] != nil }
            unavailableBars = unavailableBars.filter { $0.value > Date() && apps[$0.key] != nil }
            for pid in owners.sorted() where apps[pid] != nil || pid == getpid() {
                guard let children = extraChildren(pid) else { continue }
                let ownerItems = children.flatMap { ExtraAX.items($0) }.map { observation in
                    var item = observation
                    item.pid = pid
                    item.ownerElement = item.element
                    item.visibilityOrigin = agentPID == nil ? .owner : .ownerOnHostedBar
                    item.isOnScreen = agentPID == nil && geometry.visible(item.frame)
                    return identify(item, apps: apps)
                }
                mergeOwnerExtras(ownerItems, into: &rows)
            }
        } else {
            discovery?.cancel()
            discovery = nil
            discoveryTime = .distantPast
            extraOwners.removeAll()
            bars.removeAll()
            unavailableBars.removeAll()
        }
        for item in registered.allObjects {
            let button = item.button
            let number = button?.window?.windowNumber
            let appKitFrame = button?.accessibilityFrame() ?? .zero
            let top = CGDisplayBounds(CGMainDisplayID()).height
            let frame = CGRect(x: appKitFrame.minX, y: top - appKitFrame.maxY, width: appKitFrame.width, height: appKitFrame.height)
            let identifier = item.autosaveName == dividerIdentifier ? dividerIdentifier : button?.accessibilityIdentifier() ?? ""
            var local = MenuExtraObservation(pid: getpid(), sourcePID: getpid(), frame: frame, isOnScreen: item.isVisible && geometry.visible(frame),
                                             bundleID: Bundle.main.bundleIdentifier ?? dashboardBundle,
                                             identifier: identifier, title: button?.title ?? "", help: button?.toolTip ?? "",
                                             visibilityOrigin: agentPID == nil ? .owner : .ownerOnHostedBar,
                                             appKitWindowNumber: number, isLocal: true)
            if let number, let id = Self.quartzID(forAppKitNumber: number),
               let window = windows.first(where: { $0.row.windowID == id && ($0.row.pid == getpid() || systemHosts.contains(apps[$0.row.pid]?.bundleIdentifier ?? "")) }) {
                local.windowID = id
                local.pid = window.row.pid
                local.frame = window.row.frame
                local.isOnScreen = window.row.isOnScreen
            }
            merge(local, into: &rows)
        }
        for candidate in windows {
            let window = identify(candidate.row, apps: apps)
            let fallback = nativeIDs == nil && (window.windowTitle.hasPrefix("Item-") || window.systemKind == .fixedSystem)
            attach(window, verified: candidate.verified || fallback, hitOwner: nativeHitOwners[window.windowID], to: &rows)
        }
        return inventory(rows)
    }

    func press(_ item: MenuExtraWindow) -> Bool {
        guard AXIsProcessTrusted() else { return false }
        let previous = live[item.key]?.1
        _ = snapshot()
        guard let (current, observation) = live[item.key], current.pid == item.pid,
              current.sourcePID == item.sourcePID, current.bundleID == item.bundleID,
              current.windowID == item.windowID, !current.isDivider,
              let previous,
              previous.sameObject(observation) || (!previous.nativeIdentity.isEmpty && previous.nativeIdentity == observation.nativeIdentity && current.kind != .ambiguousItem)
        else { return false }
        return ExtraAX.perform([observation.element, observation.ownerElement, observation.hostElement].compactMap { $0 })
    }

    static func quartzID(forAppKitNumber number: Int) -> CGWindowID? {
        guard number > 0 else { return nil }
        return CGWindowID(exactly: number)
    }

    func attach(_ window: MenuExtraObservation, verified: Bool, hitOwner: pid_t? = nil, to rows: inout [MenuExtraObservation]) {
        guard window.windowID != 0 else { return }
        let exact = rows.indices.filter { rows[$0].windowID == window.windowID && rows[$0].pid == window.pid }
        let candidates = exact.isEmpty ? rows.indices.filter { index in
            let row = rows[index]
            guard row.windowID == 0, MenuExtraObservation.sameSlot(window.frame, row.frame) else { return false }
            if let hitOwner, hitOwner != window.pid { return row.sourcePID == hitOwner }
            if row.sourcePID == window.pid { return true }
            return systemHosts.contains(window.bundleID) && row.visibilityOrigin != .ownerOnHostedBar
        } : exact
        let hostMatches = candidates.filter { rows[$0].visibilityOrigin == .hostedSlot }
        let matches = hostMatches.isEmpty ? candidates : hostMatches
        guard matches.count == 1, let index = matches.first else {
            if verified { rows.append(window) }
            return
        }
        rows[index].includePlacement(from: window)
        rows[index].windowTitle = window.windowTitle
    }

    private static func bounds(_ record: [String: Any]) -> CGRect? {
        guard let bounds = record[kCGWindowBounds as String] as? [String: Any] else { return nil }
        return CGRect(dictionaryRepresentation: bounds as CFDictionary)
    }

    private func identify(_ observation: MenuExtraObservation, apps: [pid_t: NSRunningApplication]) -> MenuExtraObservation {
        var row = observation
        let app = apps[row.sourcePID] ?? NSRunningApplication(processIdentifier: row.sourcePID)
        row.bundleID = app?.bundleIdentifier ?? ""
        row.appName = app?.localizedName ?? row.appName
        row.isLocal = row.sourcePID == getpid() || (Bundle.main.bundleIdentifier != nil && row.bundleID == Bundle.main.bundleIdentifier)
        if row.isLocal && row.bundleID.isEmpty { row.bundleID = Bundle.main.bundleIdentifier ?? dashboardBundle }
        return row
    }

    private func findExtraOwners(among candidates: Set<pid_t>) {
        guard !candidates.isEmpty, discovery == nil, Date().timeIntervalSince(discoveryTime) >= 30 else { return }
        discoveryTime = Date()
        discovery = Task.detached(priority: .utility) { [weak self] in
            var owners = Set<pid_t>()
            for pid in candidates where pid != getpid() {
                guard !Task.isCancelled, AXIsProcessTrusted() else { break }
                if ExtraAX.extrasBar(pid, timeout: 0.03) != nil { owners.insert(pid) }
            }
            await self?.finishedDiscovery(owners)
        }
    }

    private func finishedDiscovery(_ owners: Set<pid_t>) {
        guard !Task.isCancelled else { return }
        extraOwners.formUnion(owners)
        discovery = nil
    }

    private func extraChildren(_ pid: pid_t) -> [AXUIElement]? {
        if let bar = bars[pid], let children = ExtraAX.value(bar, kAXChildrenAttribute) as? [AXUIElement] { return children }
        bars[pid] = nil
        guard unavailableBars[pid] == nil else { return nil }
        guard let bar = ExtraAX.extrasBar(pid), let children = ExtraAX.value(bar, kAXChildrenAttribute) as? [AXUIElement] else {
            unavailableBars[pid] = Date().addingTimeInterval(3)
            return nil
        }
        bars[pid] = bar
        return children
    }

    func mergeOwnerExtras(_ items: [MenuExtraObservation], into rows: inout [MenuExtraObservation]) {
        let identifiers = Dictionary(grouping: items, by: \.identifier)
        for item in items {
            merge(item, into: &rows, uniqueOwnerIdentifier: !item.identifier.isEmpty && identifiers[item.identifier]?.count == 1)
        }
    }

    func merge(_ item: MenuExtraObservation, into rows: inout [MenuExtraObservation], uniqueOwnerIdentifier: Bool = false) {
        var matches = rows.indices.filter {
            rows[$0].sourcePID == item.sourcePID && (rows[$0].sameObject(item) || (item.isDivider && rows[$0].isDivider))
        }
        if matches.isEmpty && uniqueOwnerIdentifier {
            let sameID = rows.indices.filter {
                rows[$0].sourcePID == item.sourcePID && rows[$0].visibilityOrigin == .hostedSlot && rows[$0].identifier == item.identifier
            }
            if sameID.count == 1, let index = sameID.first, rows[index].ownerElement == nil { matches = sameID }
        }
        if matches.isEmpty {
            matches = rows.indices.filter {
                let row = rows[$0]
                guard MenuExtraObservation.sameSlot(row.frame, item.frame) else { return false }
                if row.sourcePID != item.sourcePID { return row.displayed && item.displayed && row.isUnresolvedHost != item.isUnresolvedHost }
                if row.ownerElement != nil && item.ownerElement != nil { return false }
                if let first = row.appKitWindowNumber, let second = item.appKitWindowNumber, first != second { return false }
                return row.identifier.isEmpty || item.identifier.isEmpty || row.identifier == item.identifier
            }
        }
        guard matches.count == 1, let index = matches.first else { rows.append(item); return }
        var row = rows[index]
        if row.sourcePID != item.sourcePID && row.isUnresolvedHost {
            row.sourcePID = item.sourcePID
            row.bundleID = item.bundleID
            row.appName = item.appName
            row.isLocal = item.isLocal
            row.element = item.element
            row.identifier = item.identifier
            row.title = item.title
            row.detail = item.detail
            row.help = item.help
        }
        if item.isDivider { row.identifier = dividerIdentifier }
        else if row.identifier.isEmpty { row.identifier = item.identifier }
        if row.detail.isEmpty { row.detail = item.detail }
        if row.help.isEmpty { row.help = item.help }
        if row.title.isEmpty { row.title = item.title }
        if row.element == nil { row.element = item.element }
        if row.hostElement == nil { row.hostElement = item.hostElement }
        if let ownerElement = item.ownerElement { row.ownerElement = ownerElement }
        if let number = item.appKitWindowNumber { row.appKitWindowNumber = number }
        row.includePlacement(from: item)
        rows[index] = row
    }

    func inventory(_ observations: [MenuExtraObservation]) -> [MenuExtraWindow] {
        let previous = live
        live.removeAll(keepingCapacity: true)
        let groups = Dictionary(grouping: observations.indices) { Self.base(for: observations[$0]) }
        var keys = [Int: String]()
        var reserved = Set<String>()
        for (index, row) in observations.enumerated() {
            if let prior = previous.values.first(where: {
                let old = $0.1
                return old.sourcePID == row.sourcePID && old.bundleID == row.bundleID && old.isDivider == row.isDivider &&
                    (old.nativeIdentity.isEmpty || row.nativeIdentity.isEmpty || old.nativeIdentity == row.nativeIdentity) && old.sameObject(row)
            }), reserved.insert(prior.0.key).inserted { keys[index] = prior.0.key }
        }
        for (base, indices) in groups {
            let labels = Dictionary(grouping: indices) { observations[$0].displayName }
            for index in indices {
                let row = observations[index]
                var kind: MenuExtraWindow.Kind = row.isDivider ? .divider : (row.isOwn ? .dashboard : row.systemKind)
                let uniqueLabel = labels[row.displayName]?.count == 1 && row.displayName != row.appName
                if kind == .item && (row.bundleID.isEmpty || (indices.count > 1 && !uniqueLabel)) { kind = .ambiguousItem }
                var key = keys[index] ?? base
                if keys[index] == nil {
                    if indices.count > 1 {
                        if uniqueLabel {
                            let digest = SHA256.hash(data: Data(row.displayName.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
                            key += "/label/" + digest
                        } else if row.windowID != 0 {
                            key += "/window/\(row.pid)-\(row.windowID)"
                        } else if let element = row.element {
                            key += "/session/\(row.sourcePID)-\(CFHash(element))"
                        } else {
                            key += "/session/" + UUID().uuidString
                        }
                    }
                    if !reserved.insert(key).inserted { key = base + "/session/" + UUID().uuidString }
                }
                keys[index] = key
                let frame = MenuExtraObservation.usable(row.frame) ? row.frame : .zero
                let item = MenuExtraWindow(key: key, name: row.displayName, bundleID: row.bundleID, pid: row.pid,
                                           windowID: row.windowID, frame: frame, movable: kind == .item && !frame.isEmpty,
                                           isOnScreen: row.displayed, sourcePID: row.sourcePID,
                                           kind: kind, appKitWindowNumber: row.appKitWindowNumber)
                live[key] = (item, row)
            }
        }
        let names = Dictionary(grouping: live.values.map(\.0)) { [$0.bundleID, $0.name] }
        for repeated in names.values where repeated.count > 1 {
            for (index, item) in repeated.sorted(by: { $0.key < $1.key }).enumerated() {
                live[item.key]?.0.name += " (\(index + 1))"
            }
        }
        return live.values.map(\.0).sorted {
            if $0.frame.minY != $1.frame.minY { return $0.frame.minY < $1.frame.minY }
            if $0.frame.minX != $1.frame.minX { return $0.frame.minX < $1.frame.minX }
            return $0.key < $1.key
        }
    }

    private static func base(for row: MenuExtraObservation) -> String {
        let owner = row.bundleID.isEmpty ? "pid-\(row.sourcePID)" : row.bundleID
        if row.isDivider { return owner + "/id/" + dividerIdentifier }
        if row.isOwn { return owner + "/dashboard" }
        if !row.nativeIdentity.isEmpty {
            return owner + "/id/" + row.nativeIdentity.replacingOccurrences(of: "%", with: "%25").replacingOccurrences(of: "/", with: "%2F")
        }
        return owner + "/item"
    }
}
