import AppKit
@preconcurrency import ApplicationServices

struct MenuExtraBarReading {
    let agent: pid_t
    let displays: Set<CGDirectDisplayID>
    let anchors: Set<pid_t>
    let hostedItems: Int
    let visibleItems: Int

    func confirms(_ allowed: Bool, after original: Self) -> Bool {
        guard agent == original.agent, displays == original.displays, !displays.isEmpty,
              !anchors.isDisjoint(with: original.anchors) else { return false }
        return allowed ? visibleItems > 0 : hostedItems == 0
    }
}

enum MenuExtraVisibilityError: LocalizedError, Equatable {
    case unavailable, access, target, ambiguous, busy, settings, observation, unconfirmed, restoration

    var errorDescription: String? {
        switch self {
        case .unavailable: "当前系统没有可用的 MenuBarAgent 菜单栏服务。"
        case .access: "请授予辅助功能权限，并允许读取控制中心的菜单栏设置文件。"
        case .target: "系统没有为这个第三方应用提供可单独控制的菜单栏开关。"
        case .ambiguous: "无法唯一确认这个应用的菜单栏开关。"
        case .busy: "正在处理另一项菜单栏更改。"
        case .settings: "请在系统设置的「菜单栏」中查看此应用的「允许在菜单栏中显示」开关。"
        case .observation: "无法读取当前屏幕上的原生菜单栏，请在应用运行且菜单栏可见时重试。"
        case .unconfirmed: "尚未观察到这个应用的菜单栏项目达到所选状态。"
        case .restoration: "尚未确认这个应用已恢复显示，请保留恢复记录。"
        }
    }
}

@MainActor
struct MenuExtraSettingsSwitch {
    let isOn: Bool
    let press: (_ willPress: () -> Void) throws -> Void
}

@MainActor
protocol MenuExtraVisibilityBackend {
    var accessReady: Bool { get }
    func requestAccess()
    func allowed(_ bundleID: String) throws -> Bool
    func owners(_ bundleID: String) throws -> Set<pid_t>
    func observe(_ owners: Set<pid_t>) throws -> MenuExtraBarReading
    func openSettings() async throws
    func finishSettings()
    func targetSwitch(_ bundleID: String) throws -> MenuExtraSettingsSwitch
}

@MainActor
final class MenuExtraVisibility {
    private let backend: any MenuExtraVisibilityBackend
    private let attempts: Int
    private let pause: () async throws -> Void
    private var changing = false

    init() {
        backend = MenuExtraNativeVisibility()
        attempts = 85
        pause = { try await Task.sleep(for: .milliseconds(160)) }
    }

    init(backend: any MenuExtraVisibilityBackend, attempts: Int, pause: @escaping () async throws -> Void) {
        self.backend = backend
        self.attempts = attempts
        self.pause = pause
    }

    var accessReady: Bool { backend.accessReady }
    func requestAccess() { backend.requestAccess() }

    func isAllowed(bundleID: String) throws -> Bool {
        guard Self.accepts(bundleID) else { throw MenuExtraVisibilityError.target }
        return try backend.allowed(bundleID)
    }

    private static func accepts(_ id: String) -> Bool {
        let components = id.split(separator: ".", omittingEmptySubsequences: false)
        let lower = id.lowercased()
        return components.count >= 2 && components.allSatisfy { component in
            !component.isEmpty && component.utf8.allSatisfy { (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
        } && lower != "com.apple" && !lower.hasPrefix("com.apple.") && lower != "com.local.cpaquotabar" && lower != Bundle.main.bundleIdentifier?.lowercased()
    }

    func setAllowed(_ allowed: Bool, bundleID: String) async throws {
        guard !changing else { throw MenuExtraVisibilityError.busy }
        changing = true
        defer { changing = false }
        try Task.checkCancellation()
        _ = try isAllowed(bundleID: bundleID)
        guard backend.accessReady else { throw MenuExtraVisibilityError.access }
        defer { backend.finishSettings() }
        try await backend.openSettings()
        let owners = allowed ? (try? backend.owners(bundleID)) ?? [] : try backend.owners(bundleID)
        let baseline = owners.isEmpty ? nil : try? backend.observe(owners)
        let control = try backend.targetSwitch(bundleID)
        if !allowed {
            guard !owners.isEmpty, let baseline, !baseline.displays.isEmpty, !baseline.anchors.isEmpty,
                  !control.isOn || baseline.visibleItems > 0 else { throw MenuExtraVisibilityError.observation }
        }
        var attemptedHide = false
        do {
            try Task.checkCancellation()
            if control.isOn != allowed {
                if !allowed, try !backend.allowed(bundleID) { throw MenuExtraVisibilityError.unconfirmed }
                try control.press { attemptedHide = !allowed }
            }
            try await confirm(allowed, bundleID: bundleID, originalOwners: owners, baseline: baseline)
        } catch {
            if attemptedHide {
                let restored = await Task { @MainActor in
                    do {
                        try await backend.openSettings()
                        let current = try backend.targetSwitch(bundleID)
                        if !current.isOn { try current.press {} }
                        try await confirm(true, bundleID: bundleID, originalOwners: owners, baseline: nil)
                        return true
                    } catch { return false }
                }.value
                if !restored { throw MenuExtraVisibilityError.restoration }
            }
            throw error
        }
    }

    private func confirm(_ allowed: Bool, bundleID: String, originalOwners: Set<pid_t>, baseline: MenuExtraBarReading?) async throws {
        var previousOwners: Set<pid_t>?
        var previousBar: MenuExtraBarReading?
        for attempt in 0..<attempts {
            try Task.checkCancellation()
            if (try? backend.allowed(bundleID)) == allowed,
               (try? backend.targetSwitch(bundleID).isOn) == allowed,
               let owners = try? backend.owners(bundleID) {
                if allowed && owners.isEmpty {
                    if previousOwners == owners { return }
                    previousOwners = owners
                    previousBar = nil
                } else if !owners.isEmpty, allowed || owners == originalOwners,
                          let bar = try? backend.observe(owners),
                          bar.confirms(allowed, after: allowed ? bar : baseline ?? bar) {
                    if previousOwners == owners, let previousBar, bar.confirms(allowed, after: previousBar) { return }
                    previousOwners = owners
                    previousBar = bar
                } else { previousOwners = nil }
            } else { previousOwners = nil }
            if attempt + 1 < attempts { try await pause() }
        }
        throw MenuExtraVisibilityError.unconfirmed
    }
}

@MainActor
final class MenuExtraNativeVisibility: NSObject, MenuExtraVisibilityBackend, NSOpenSavePanelDelegate {
    private let settingsFile: URL
    private let defaults: UserDefaults
    private let bookmarkKey = "menuExtraVisibility.controlCenterFile.readOnly.v1"
    private static let menuAgent = "com.apple.MenuBarAgent"
    private static let settingsApp = URL(fileURLWithPath: "/System/Applications/System Settings.app", isDirectory: true)
    private static weak var activeSettingsOwner: MenuExtraNativeVisibility?
    private var cleanUpSettings: (() -> Void)?

    init(settingsFile: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
        "Library/Group Containers/group.com.apple.controlcenter/Library/Preferences/group.com.apple.controlcenter.plist"
    ), defaults: UserDefaults = .standard) {
        self.settingsFile = settingsFile.standardizedFileURL
        self.defaults = defaults
    }

    private var agent: NSRunningApplication? {
        guard #available(macOS 27.0, *) else { return nil }
        let path = "/System/Library/CoreServices/MenuBarAgent.app/Contents/MacOS/MenuBarAgent"
        let matches = NSRunningApplication.runningApplications(withBundleIdentifier: Self.menuAgent).filter {
            !$0.isTerminated && $0.executableURL?.standardizedFileURL.path == path
        }
        return matches.count == 1 ? matches.first : nil
    }

    var accessReady: Bool { agent != nil && AXIsProcessTrusted() && (try? records()) != nil }

    func requestAccess() {
        guard agent != nil else { return }
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        guard AXIsProcessTrustedWithOptions(options), (try? records()) == nil else { return }
        let panel = NSOpenPanel()
        panel.title = "读取控制中心的菜单栏开关"
        panel.message = "请选择 group.com.apple.controlcenter.plist，以便核对每个应用的系统开关。"
        panel.prompt = "允许读取"
        panel.directoryURL = settingsFile.deletingLastPathComponent()
        panel.nameFieldStringValue = settingsFile.lastPathComponent
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = false
        panel.delegate = self
        guard panel.runModal() == .OK, let selected = panel.url, exactFile(selected) else { return }
        let scoped = selected.startAccessingSecurityScopedResource()
        defer { if scoped { selected.stopAccessingSecurityScopedResource() } }
        guard (try? Self.decode(Data(contentsOf: selected))) != nil,
              let bookmark = try? selected.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                                                        includingResourceValuesForKeys: nil, relativeTo: nil) else { return }
        defaults.set(bookmark, forKey: bookmarkKey)
    }

    func panel(_ sender: Any, shouldEnable url: URL) -> Bool {
        url.hasDirectoryPath || exactFile(url)
    }

    private func exactFile(_ url: URL) -> Bool {
        url.isFileURL && url.standardizedFileURL.path == settingsFile.path && url.resolvingSymlinksInPath().standardizedFileURL.path == settingsFile.path
    }

    private func records() throws -> [MenuExtraTrackedApp] {
        var stale = false
        let url = defaults.data(forKey: bookmarkKey).flatMap {
            try? URL(resolvingBookmarkData: $0, options: [.withSecurityScope, .withoutUI, .withoutMounting],
                     relativeTo: nil, bookmarkDataIsStale: &stale)
        }.flatMap { exactFile($0) ? $0 : nil } ?? settingsFile
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard exactFile(url), let data = try? Data(contentsOf: url) else { throw MenuExtraVisibilityError.access }
        return try Self.decode(data)
    }

    static func decode(_ data: Data) throws -> [MenuExtraTrackedApp] {
        guard let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let tracked = plist["trackedApplications"] as? Data,
              let rows = try PropertyListSerialization.propertyList(from: tracked, format: nil) as? [Any], rows.count.isMultiple(of: 2)
        else { throw MenuExtraVisibilityError.unavailable }
        return stride(from: 0, to: rows.count, by: 2).map { index in
            MenuExtraTrackedApp(key: rows[index], payload: rows[index + 1])
        }
    }

    private static func installations(_ id: String) throws -> [Bundle] {
        let workspace = NSWorkspace.shared
        let locations = Set((workspace.urlsForApplications(withBundleIdentifier: id) +
            NSRunningApplication.runningApplications(withBundleIdentifier: id).compactMap(\.bundleURL))
            .map { $0.resolvingSymlinksInPath().standardizedFileURL })
        let bundles = locations.compactMap { url -> Bundle? in
            guard FileManager.default.fileExists(atPath: url.path), let bundle = Bundle(url: url),
                  bundle.bundleIdentifier == id, bundle.executableURL != nil else { return nil }
            return bundle
        }
        guard !bundles.isEmpty else { throw MenuExtraVisibilityError.target }
        return bundles
    }

    private static func executables(_ id: String) throws -> Set<URL> {
        let bundles = try installations(id)
        guard bundles.allSatisfy({ bundle in
            !["/System/", "/usr/", "/Library/Apple/"].contains { bundle.bundleURL.path.hasPrefix($0) }
        }) else { throw MenuExtraVisibilityError.target }
        return try Set(bundles.map { bundle in
            guard let executable = bundle.executableURL?.resolvingSymlinksInPath().standardizedFileURL,
                  executable.deletingLastPathComponent().path == bundle.bundleURL.appendingPathComponent("Contents/MacOS").standardizedFileURL.path,
                  FileManager.default.isExecutableFile(atPath: executable.path) else { throw MenuExtraVisibilityError.target }
            return executable
        })
    }

    func allowed(_ bundleID: String) throws -> Bool {
        try MenuExtraTrackedApp.allowed(bundleID, in: records(), executables: Self.executables(bundleID))
    }

    func owners(_ bundleID: String) throws -> Set<pid_t> {
        let executables = try Self.executables(bundleID)
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).filter { !$0.isTerminated }
        if !running.isEmpty {
            guard running.allSatisfy({ app in
                app.processIdentifier > 0 && app.bundleIdentifier == bundleID &&
                app.executableURL.map { executables.contains($0.resolvingSymlinksInPath().standardizedFileURL) } == true
            }) else { throw MenuExtraVisibilityError.observation }
            return Set(running.map(\.processIdentifier))
        }
        for executable in executables {
            var holder: pid_t = 0
            guard FileManager.default.isExecutableFile(atPath: executable.path),
                  proc_listpidspath(UInt32(PROC_UID_ONLY), getuid(), executable.path, UInt32(PROC_LISTPIDSPATH_EXCLUDE_EVTONLY),
                                   &holder, Int32(MemoryLayout<pid_t>.size)) == 0 else { throw MenuExtraVisibilityError.observation }
        }
        return []
    }
}

struct MenuExtraTrackedApp {
    enum Location: Hashable {
        case bundle(String), binary(URL)

        init?(_ raw: Any?) {
            guard let raw = raw as? [String: Any], raw.count == 1 else { return nil }
            if let payload = raw["bundle"] as? [String: String], payload.count == 1,
               let id = payload["_0"], !id.isEmpty { self = .bundle(id); return }
            guard let payload = raw["adhocBinary"] as? [String: [String: String]], payload.count == 1,
                  let address = payload["_0"], address.count == 1, let relative = address["relative"],
                  let url = URL(string: relative), url.isFileURL, url.host?.isEmpty != false,
                  url.path.hasPrefix("/"), url.query == nil, url.fragment == nil else { return nil }
            self = .binary(url.resolvingSymlinksInPath().standardizedFileURL)
        }
    }

    let location: Location?
    let declaredLocation: Location?
    let sources: [Location]
    let flag: Bool?

    init(key: Any, payload: Any) {
        location = Location(key)
        let row = payload as? [String: Any]
        declaredLocation = Location(row?["location"])
        let items = row?["menuItemLocations"] as? [Any]
        sources = items?.compactMap(Location.init) ?? []
        if let value = row?["isAllowed"] as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID(),
           let items, !items.isEmpty, sources.count == items.count { flag = value.boolValue } else { flag = nil }
    }

    static func allowed(_ id: String, in records: [Self], executables: Set<URL>) throws -> Bool {
        let owner = Location.bundle(id)
        let owned = Set(executables.map(Location.binary)).union([owner])
        let matches = records.filter { $0.location == owner }
        guard let target = matches.first else { throw MenuExtraVisibilityError.target }
        guard matches.count == 1, target.declaredLocation == owner, let flag = target.flag, Set(target.sources).isSubset(of: owned),
              !records.contains(where: { row in
                  row.location != owner && (row.location.map(owned.contains) == true || row.declaredLocation.map(owned.contains) == true || !owned.isDisjoint(with: row.sources))
              })
        else { throw MenuExtraVisibilityError.ambiguous }
        return flag
    }
}

private enum VisibilityAX {
    static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        AXUIElementSetMessagingTimeout(element, 0.35)
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    static func children(_ element: AXUIElement) throws -> [AXUIElement] {
        guard let children = attribute(element, kAXChildrenAttribute) as? [AXUIElement] else { throw MenuExtraVisibilityError.observation }
        return children
    }

    static func process(_ element: AXUIElement) throws -> pid_t {
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success, pid > 0 else { throw MenuExtraVisibilityError.observation }
        return pid
    }

    static func frame(_ element: AXUIElement) throws -> CGRect {
        guard let value = attribute(element, "AXFrame"), CFGetTypeID(value) == AXValueGetTypeID() else { throw MenuExtraVisibilityError.observation }
        var frame = CGRect.zero
        guard AXValueGetValue(value as! AXValue, .cgRect, &frame), !frame.isNull, !frame.isInfinite,
              frame.minX.isFinite, frame.minY.isFinite, frame.width.isFinite, frame.height.isFinite else { throw MenuExtraVisibilityError.observation }
        return frame
    }

    static func fields(_ element: AXUIElement) throws -> [Any] {
        let names = [kAXRoleAttribute, kAXSubroleAttribute, kAXValueAttribute] as CFArray
        var values: CFArray?
        AXUIElementSetMessagingTimeout(element, 0.35)
        guard AXUIElementCopyMultipleAttributeValues(element, names, [], &values) == .success,
              let values = values as? [Any], values.count == 3 else { throw MenuExtraVisibilityError.settings }
        return values
    }
}

extension MenuExtraNativeVisibility {
    private func hostedOwners(_ element: AXUIElement, agent: pid_t, depth: Int = 0) throws -> Set<pid_t> {
        let owner = try VisibilityAX.process(element)
        guard owner == agent else { return [owner] }
        guard let role = VisibilityAX.attribute(element, kAXRoleAttribute) as? String else { throw MenuExtraVisibilityError.observation }
        guard role == kAXGroupRole else { return [owner] }
        guard depth < 6 else { throw MenuExtraVisibilityError.observation }
        let children = try VisibilityAX.children(element)
        guard !children.isEmpty else { return [owner] }
        return try children.reduce(into: Set<pid_t>()) { $0.formUnion(try hostedOwners($1, agent: agent, depth: depth + 1)) }
    }

    func observe(_ owners: Set<pid_t>) throws -> MenuExtraBarReading {
        guard AXIsProcessTrusted(), !owners.isEmpty, let agent = agent?.processIdentifier,
              let windows = VisibilityAX.attribute(AXUIElementCreateApplication(agent), kAXWindowsAttribute) as? [AXUIElement],
              let onScreen = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { throw MenuExtraVisibilityError.observation }
        let bars = onScreen.compactMap { row -> CGRect? in
            guard row[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(.mainMenuWindow)),
                  let bounds = row[kCGWindowBounds as String] as? [String: Any] else { return nil }
            return CGRect(dictionaryRepresentation: bounds as CFDictionary)
        }
        var active = [CGDirectDisplayID: CGRect]()
        for screen in NSScreen.screens {
            guard let display = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { throw MenuExtraVisibilityError.observation }
            let bounds = CGDisplayBounds(display)
            if let bar = bars.first(where: {
                $0.height > 0 && $0.height < 100 && abs($0.minY - bounds.minY) <= 2 &&
                abs($0.minX - bounds.minX) <= 2 && abs($0.width - bounds.width) <= 4
            }) { active[display] = bar }
        }
        var displays = Set<CGDirectDisplayID>()
        var anchors = Set<pid_t>()
        var hosted = 0
        var visible = 0
        for window in windows {
            let frame = try VisibilityAX.frame(window)
            guard let (display, bar) = active.first(where: { _, rect in
                abs(frame.minX - rect.minX) <= 2 && abs(frame.width - rect.width) <= 4 &&
                abs(frame.minY - rect.minY) <= 2 && abs(frame.height - rect.height) <= 4
            }) else { continue }
            displays.insert(display)
            for group in try VisibilityAX.children(window) {
                guard try VisibilityAX.process(group) == agent,
                      VisibilityAX.attribute(group, kAXRoleAttribute) as? String == kAXGroupRole else { throw MenuExtraVisibilityError.observation }
                let box = try VisibilityAX.frame(group)
                let children = try VisibilityAX.children(group)
                guard !children.isEmpty else { throw MenuExtraVisibilityError.observation }
                let sources = try children.reduce(into: Set<pid_t>()) { $0.formUnion(try hostedOwners($1, agent: agent)) }
                let onBar = !box.isEmpty && bar.contains(CGPoint(x: box.midX, y: box.midY))
                if !sources.isDisjoint(with: owners) {
                    guard sources.isSubset(of: owners) else { throw MenuExtraVisibilityError.ambiguous }
                    hosted += 1
                    if onBar { visible += 1 }
                } else if onBar { anchors.formUnion(sources) }
            }
        }
        guard !displays.isEmpty, displays == Set(active.keys), !anchors.isEmpty else { throw MenuExtraVisibilityError.observation }
        return MenuExtraBarReading(agent: agent, displays: displays, anchors: anchors, hostedItems: hosted, visibleItems: visible)
    }
}

extension MenuExtraNativeVisibility {
    private struct Section {
        let group: AXUIElement
        let window: AXUIElement
        let pid: pid_t
        let languages: [String]
    }

    private static let sectionTitles: [String: [String: String]] = {
        let path = "/System/Library/ExtensionKit/Extensions/ControlCenterSettings.appex/Contents/Resources/Localizable.loctable"
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let translations = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return [:] }
        return translations.compactMapValues { $0 as? [String: String] }
    }()

    private func sections(in element: AXUIElement, window: AXUIElement, pid: pid_t, depth: Int = 0) throws -> [Section] {
        guard depth < 12, let role = VisibilityAX.attribute(element, kAXRoleAttribute) as? String else { throw MenuExtraVisibilityError.settings }
        guard [kAXWindowRole, kAXGroupRole, kAXSplitGroupRole, kAXScrollAreaRole].contains(role) else { return [] }
        let children = try VisibilityAX.children(element)
        if role != kAXScrollAreaRole { return try children.flatMap { try sections(in: $0, window: window, pid: pid, depth: depth + 1) } }
        var sections = [Section]()
        for index in children.indices.dropLast(2) {
            guard VisibilityAX.attribute(children[index], kAXRoleAttribute) as? String == "AXHeading",
                  let title = VisibilityAX.attribute(children[index], kAXDescriptionAttribute) as? String,
                  VisibilityAX.attribute(children[index + 1], kAXRoleAttribute) as? String == kAXStaticTextRole,
                  let detail = VisibilityAX.attribute(children[index + 1], kAXValueAttribute) as? String,
                  VisibilityAX.attribute(children[index + 2], kAXRoleAttribute) as? String == kAXGroupRole,
                  try VisibilityAX.process(children[index + 2]) == pid else { continue }
            let languages = Self.sectionTitles.compactMap { language, strings in
                strings["Allow in the Menu Bar"] == title && strings["ALLOW_IN_MENU_BAR_SECTION_DESCRIPTION"] == detail ? language : nil
            }
            if !languages.isEmpty { sections.append(Section(group: children[index + 2], window: window, pid: pid, languages: languages)) }
        }
        return sections
    }

    private func settingsWindows() throws -> [AXUIElement] {
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences")
        if apps.isEmpty { return [] }
        guard apps.count == 1, let app = apps.first, app.bundleURL?.standardizedFileURL == Self.settingsApp,
              let windows = VisibilityAX.attribute(AXUIElementCreateApplication(app.processIdentifier), kAXWindowsAttribute) as? [AXUIElement]
        else { throw MenuExtraVisibilityError.settings }
        return windows
    }

    private func section() throws -> Section {
        let found = try settingsWindows().flatMap { window -> [Section] in
            if let sheets = VisibilityAX.attribute(window, "AXSheets") as? [AXUIElement], !sheets.isEmpty { return [] }
            return try sections(in: window, window: window, pid: VisibilityAX.process(window))
        }
        guard found.count == 1, let result = found.first else { throw MenuExtraVisibilityError.settings }
        return result
    }

    func openSettings() async throws {
        guard agent != nil else { throw MenuExtraVisibilityError.unavailable }
        guard AXIsProcessTrusted() else { throw MenuExtraVisibilityError.access }
        guard Self.activeSettingsOwner == nil || Self.activeSettingsOwner === self else { throw MenuExtraVisibilityError.busy }
        let alreadyOpened = Self.activeSettingsOwner === self
        Self.activeSettingsOwner = self
        if (try? section()) != nil { return }
        guard !alreadyOpened else { throw MenuExtraVisibilityError.settings }
        let previous = try settingsWindows()
        let titles = previous.map { VisibilityAX.attribute($0, kAXTitleAttribute) as? String }
        guard cleanUpSettings == nil, previous.allSatisfy({ window in
            (VisibilityAX.attribute(window, "AXSheets") as? [AXUIElement] ?? []).isEmpty && VisibilityAX.attribute(window, kAXModalAttribute) as? Bool != true
        }), let url = URL(string: "x-apple.systempreferences:com.apple.ControlCenter-Settings.extension") else { throw MenuExtraVisibilityError.settings }
        let front = NSWorkspace.shared.frontmostApplication
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        let settings = try await NSWorkspace.shared.open([url], withApplicationAt: Self.settingsApp, configuration: configuration)
        if settings.isActive, let front, front.processIdentifier != settings.processIdentifier { front.activate(options: []) }
        for _ in 0..<35 {
            if let opened = try? section() {
                let originalTitle = previous.firstIndex(of: opened.window).flatMap { titles[$0] }
                let openedTitle = VisibilityAX.attribute(opened.window, kAXTitleAttribute) as? String
                let changedPane = originalTitle != nil && openedTitle != nil && originalTitle != openedTitle
                let current = try settingsWindows()
                let cleanup = Self.windowCleanup(for: opened.window, previous: previous, current: current, changedPane: changedPane)
                let wasActive = settings.isActive
                cleanUpSettings = { [weak self] in
                    guard let self, wasActive || !settings.isActive, let active = try? self.section(),
                          active.pid == opened.pid, CFEqual(active.window, opened.window) else { return }
                    if cleanup == .close, let close = VisibilityAX.attribute(active.window, kAXCloseButtonAttribute), CFGetTypeID(close) == AXUIElementGetTypeID() {
                        _ = AXUIElementPerformAction(close as! AXUIElement, kAXPressAction as CFString)
                    } else if cleanup == .back, let back = self.backButton(in: active.window), VisibilityAX.attribute(back, kAXEnabledAttribute) as? Bool == true {
                        _ = AXUIElementPerformAction(back, kAXPressAction as CFString)
                    }
                }
                try Task.checkCancellation()
                return
            }
            try await Task.sleep(for: .milliseconds(160))
        }
        throw MenuExtraVisibilityError.settings
    }

    func finishSettings() {
        guard Self.activeSettingsOwner === self else { return }
        cleanUpSettings?()
        cleanUpSettings = nil
        Self.activeSettingsOwner = nil
    }

    enum WindowCleanup { case leave, back, close }

    static func windowCleanup<Window: Equatable>(for window: Window, previous: [Window], current: [Window], changedPane: Bool) -> WindowCleanup {
        guard current.contains(window) else { return .leave }
        if previous.contains(window) { return changedPane ? .back : .leave }
        return previous.allSatisfy(current.contains) && current.filter({ !previous.contains($0) }).count == 1 ? .close : .leave
    }

    private func backButton(in window: AXUIElement) -> AXUIElement? {
        func find(_ element: AXUIElement, depth: Int) -> AXUIElement? {
            if VisibilityAX.attribute(element, kAXIdentifierAttribute) as? String == "chevron.backward",
               VisibilityAX.attribute(element, kAXSubroleAttribute) as? String == "AXSegment" { return element }
            guard depth < 4 else { return nil }
            return (try? VisibilityAX.children(element))?.lazy.compactMap { find($0, depth: depth + 1) }.first
        }
        guard let toolbar = (try? VisibilityAX.children(window))?.first(where: { VisibilityAX.attribute($0, kAXRoleAttribute) as? String == kAXToolbarRole }) else { return nil }
        return find(toolbar, depth: 0)
    }

    private static func names(for id: String, languages: [String]) throws -> Set<String> {
        guard #available(macOS 15.4, *) else { throw MenuExtraVisibilityError.unavailable }
        let preferences = languages.map { Locale.Language(identifier: $0.replacingOccurrences(of: "_", with: "-")) }
        var values = Set(NSRunningApplication.runningApplications(withBundleIdentifier: id).compactMap(\.localizedName))
        for bundle in try installations(id) {
            let url = bundle.bundleURL
            values.insert(url.deletingPathExtension().lastPathComponent)
            values.insert(FileManager.default.displayName(atPath: url.path))
            for key in ["CFBundleDisplayName", "CFBundleName"] {
                let localized = preferences.map { bundle.localizedString(forKey: key, value: nil, table: "InfoPlist", localizations: [$0]) }
                    .filter { $0 != key && !$0.isEmpty }
                if !localized.isEmpty { values.formUnion(localized); break }
                if let raw = bundle.infoDictionary?[key] as? String, !raw.isEmpty { values.insert(raw); break }
            }
        }
        values.formUnion(values.filter { $0.hasSuffix(".app") }.map { String($0.dropLast(4)) })
        return values.filter { !$0.isEmpty }
    }

    static func rowIndex(for id: String, names: [String: Set<String>], labels: [String]) throws -> Int {
        guard let target = names[id] else { throw MenuExtraVisibilityError.target }
        let indices = labels.indices.filter { target.contains(labels[$0]) }
        guard !indices.isEmpty else { throw MenuExtraVisibilityError.target }
        guard indices.count == 1, let index = indices.first,
              !names.contains(where: { $0.key != id && $0.value.contains(labels[index]) }) else { throw MenuExtraVisibilityError.ambiguous }
        return index
    }

    private struct Row {
        let label: String
        let control: AXUIElement
        let isOn: Bool
    }

    private func row(in section: Section, bundleID: String, names: [String: Set<String>]) throws -> Row {
        let children = try VisibilityAX.children(section.group)
        var labels = [(index: Int, name: String)]()
        for (index, element) in children.enumerated() {
            let fields = try VisibilityAX.fields(element)
            guard let role = fields[0] as? String else { throw MenuExtraVisibilityError.settings }
            if role == kAXStaticTextRole {
                guard let name = fields[2] as? String else { throw MenuExtraVisibilityError.settings }
                labels.append((index, name))
            }
        }
        let label = labels[try Self.rowIndex(for: bundleID, names: names, labels: labels.map(\.name))]
        guard label.index + 1 < children.count, try VisibilityAX.process(children[label.index]) == section.pid else { throw MenuExtraVisibilityError.settings }
        let button = children[label.index + 1], fields = try VisibilityAX.fields(button)
        guard try VisibilityAX.process(button) == section.pid, fields[0] as? String == kAXCheckBoxRole, fields[1] as? String == "AXSwitch",
              let value = fields[2] as? NSNumber, value == 0 || value == 1 else { throw MenuExtraVisibilityError.settings }
        return Row(label: label.name, control: button, isOn: value.boolValue)
    }

    func targetSwitch(_ bundleID: String) throws -> MenuExtraSettingsSwitch {
        let section = try section()
        let records = try records()
        _ = try MenuExtraTrackedApp.allowed(bundleID, in: records, executables: Self.executables(bundleID))
        var names = [bundleID: try Self.names(for: bundleID, languages: section.languages)]
        for entry in records {
            if case let .bundle(id) = entry.location, names[id] == nil {
                names[id] = try? Self.names(for: id, languages: section.languages)
            }
        }
        let selected = try row(in: section, bundleID: bundleID, names: names)
        return MenuExtraSettingsSwitch(isOn: selected.isOn) { willPress in
            let currentSection = try self.section()
            guard currentSection.pid == section.pid, CFEqual(currentSection.group, section.group) else { throw MenuExtraVisibilityError.settings }
            let row = try self.row(in: currentSection, bundleID: bundleID, names: names)
            guard row.label == selected.label, row.isOn == selected.isOn, CFEqual(row.control, selected.control),
                  VisibilityAX.attribute(row.control, kAXEnabledAttribute) as? Bool == true else { throw MenuExtraVisibilityError.settings }
            willPress()
            guard AXUIElementPerformAction(row.control, kAXPressAction as CFString) == .success else { throw MenuExtraVisibilityError.settings }
        }
    }
}
