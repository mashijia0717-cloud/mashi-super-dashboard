import AppKit

enum MenuExtraPlace: String, Codable { case system, dashboard }

struct MenuExtraEntry: Equatable {
    let key: String
    let name: String
    let bundleID: String
    let place: MenuExtraPlace
    let online: Bool
    let movable: Bool
}

private struct SavedMenuExtra: Codable {
    var key: String
    var name: String
    var bundleID: String
    var previous: String?
    var next: String?
}

private struct MenuExtraPreferences: Codable {
    var dashboard: [SavedMenuExtra] = []
    var systemOrder: [String] = []
    var arranged: Set<String> = []
    var dashboardKeys: Set<String> { Set(dashboard.map(\.key)) }
    var hasChoices: Bool { !dashboard.isEmpty || !arranged.isEmpty }
}

struct MenuExtraFailure: LocalizedError {
    let errorDescription: String?
    init(_ reason: String) { errorDescription = reason }
}

@MainActor
final class MenuExtraManager {
    static let shared = MenuExtraManager(system: NativeMenuExtraSystem(), defaults: .standard)
    private static let preferenceKey = "dashboardMenuExtraLocations.v1"
    private let system: MenuExtraSystem
    private let appShelf: MenuExtraApplicationShelf?
    private let defaults: UserDefaults
    private var preferences: MenuExtraPreferences
    private(set) var authorized = false
    private(set) var entries: [MenuExtraEntry] = []
    private(set) var busy = false
    private(set) var message: String?
    var onChange: (() -> Void)?

    private var started = false
    private var preparingQuit = false
    private var presented = false
    private var generation = 0
    private var lastInventory: [String]?
    private var timer: Task<Void, Never>?
    private var launchCheck: Task<Void, Never>?
    private var restoration: Task<Void, Never>?
    private var openedMenu: Task<Void, Never>?
    private var openID: UUID?
    private var observers: [NSObjectProtocol] = []
    private let settle: @MainActor () async throws -> Void

    init(system: MenuExtraSystem, defaults: UserDefaults,
         settle: @escaping @MainActor () async throws -> Void = { try await Task.sleep(for: .milliseconds(100)) }) {
        self.system = system
        self.appShelf = system.appVisibility.map { MenuExtraApplicationShelf(control: $0, defaults: defaults) }
        self.defaults = defaults
        self.settle = settle
        preferences = defaults.data(forKey: Self.preferenceKey).flatMap { try? JSONDecoder().decode(MenuExtraPreferences.self, from: $0) } ?? .init()
    }

    func start() {
        guard !started else { return }
        preparingQuit = false
        started = true
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
                     NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didWakeNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.inventoryChanged() }
            })
        }
        if hasWork { refresh() }
        updateTimer()
    }

    func stop() {
        generation += 1
        started = false
        presented = false
        timer?.cancel(); timer = nil
        launchCheck?.cancel(); launchCheck = nil
        restoration?.cancel(); restoration = nil
        endMenuObservation()
        for observer in observers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        observers.removeAll()
        system.removeDivider()
        lastInventory = nil
        busy = false
    }

    func present(_ visible: Bool) {
        guard presented != visible else { return }
        presented = visible
        if visible { inspect(force: false) }
        updateTimer()
    }

    private var hasWork: Bool { preferences.hasChoices || appShelf?.owned.isEmpty == false }

    var placementHint: String {
        appShelf == nil ? "拖动项目可排序或更换位置。" : "拖动可排序，跨栏拖动可切换位置。同一应用的图标一起收纳或移回。"
    }

    var permissionHint: String {
        !system.authorized ? "移动和打开其他应用的菜单项需要辅助功能权限。" : "请允许读取控制中心的菜单栏设置文件。"
    }

    func requestAccess() {
        if !system.authorized { system.requestAccess() }
        else if let appShelf, !appShelf.control.accessReady { appShelf.control.requestAccess() }
        refresh()
    }

    func refresh() { inspect(force: true) }

    private func inventoryChanged() {
        guard started && (presented || hasWork), !busy else { return }
        inspect(force: false)
        if appShelf != nil && hasWork && !presented {
            launchCheck?.cancel()
            launchCheck = Task { [weak self] in
                for delay in [700, 2300] {
                    try? await Task.sleep(for: .milliseconds(delay))
                    guard !Task.isCancelled else { return }
                    self?.inspect(force: false)
                }
            }
        }
    }

    private func updateTimer() {
        timer?.cancel()
        timer = nil
        guard presented || (started && hasWork && appShelf == nil) else { return }
        timer = Task { [weak self] in
            while !Task.isCancelled {
                let interval = self?.presented == true ? 3 : 12
                try? await Task.sleep(for: .seconds(interval))
                guard !Task.isCancelled, let self else { return }
                self.inspect(force: false)
            }
        }
    }

    private func inspect(force: Bool) {
        guard !busy, !preparingQuit else { return }
        let previouslyAuthorized = authorized
        authorized = system.authorized && (appShelf?.control.accessReady ?? true)
        if !authorized {
            endMenuObservation()
            system.removeDivider()
            lastInventory = nil
        }
        let rows = system.snapshot()
        publish(rows)
        if authorized, started, hasWork, openID == nil, restoration == nil,
           force || !previouslyAuthorized || signature(rows) != lastInventory {
            restoration = Task { [weak self] in
                guard let self, !Task.isCancelled, !self.busy else { self?.restoration = nil; return }
                let token = self.begin()
                defer { self.restoration = nil; self.finish(token) }
                do {
                    try await self.apply(self.preferences, token: token)
                    self.message = nil
                } catch {
                    if self.generation == token {
                        self.system.removeDivider()
                        self.message = error.localizedDescription
                    }
                }
            }
        }
    }

    private func signature(_ rows: [MenuExtraWindow]) -> [String] {
        rows.filter { $0.key != system.dividerKey }.map { "\($0.key)@\($0.sourcePID):\($0.windowID)" }.sorted()
    }

    private func ordered(_ rows: [MenuExtraWindow]) -> [MenuExtraWindow] {
        rows.sorted { $0.frame.minX == $1.frame.minX ? $0.windowID < $1.windowID : $0.frame.minX < $1.frame.minX }
    }

    private func publish(_ rows: [MenuExtraWindow]) {
        let keys = preferences.dashboardKeys
        let managedBundles = appShelf == nil ? Set<String>() : Set(preferences.dashboard.map(\.bundleID))
        let visible = ordered(rows.filter { $0.key != system.dividerKey && (appShelf == nil || $0.isOnScreen || keys.contains($0.key)) })
        var blocked = appShelf == nil ? Set<String>() : Set(visible.filter { !$0.movable || $0.bundleID.hasPrefix("com.apple.") }.map(\.bundleID))
        if let appShelf, authorized {
            for bundle in Set(visible.map(\.bundleID)).subtracting(blocked) where !appShelf.owned.contains(bundle) {
                if (try? appShelf.control.isAllowed(bundleID: bundle)) != true { blocked.insert(bundle) }
            }
        }
        let systemEntries = visible.filter { !keys.contains($0.key) && !managedBundles.contains($0.bundleID) }.map {
            MenuExtraEntry(key: $0.key, name: $0.name, bundleID: $0.bundleID, place: .system, online: true, movable: $0.movable && !blocked.contains($0.bundleID))
        }
        entries = systemEntries + preferences.dashboard.map { saved in
            let item = visible.first { $0.key == saved.key }
            return MenuExtraEntry(key: saved.key, name: item?.name ?? saved.name, bundleID: saved.bundleID,
                                  place: .dashboard, online: item != nil || (appShelf != nil && system.appIsRunning(saved.bundleID)), movable: true)
        }
        onChange?()
    }

    private func begin() -> Int {
        busy = true
        message = nil
        onChange?()
        return generation
    }

    private func finish(_ token: Int) {
        guard generation == token else { return }
        busy = false
        authorized = system.authorized && (appShelf?.control.accessReady ?? true)
        if !authorized { system.removeDivider() }
        let rows = system.snapshot()
        lastInventory = signature(rows)
        publish(rows)
        updateTimer()
    }

    private func check(_ token: Int) throws {
        guard generation == token, !Task.isCancelled else { throw CancellationError() }
        guard system.authorized else { throw MenuExtraFailure("请在系统设置中允许 Super Dashboard 使用辅助功能。") }
    }

    private func save(_ changes: MenuExtraPreferences) throws {
        defaults.set(try JSONEncoder().encode(changes), forKey: Self.preferenceKey)
        preferences = changes
    }

    private func layout() -> [MenuExtraWindow] { ordered(system.snapshot()) }

    private func divider(in rows: [MenuExtraWindow]) throws -> MenuExtraWindow {
        guard let key = system.dividerKey, let row = rows.first(where: { $0.key == key }) else {
            throw MenuExtraFailure("未能在当前菜单栏定位收纳分隔项。请显示系统菜单栏后重试。")
        }
        return row
    }

    private func reveal(_ token: Int) async throws {
        try check(token)
        system.setDivider(concealed: false)
        for _ in 0..<12 {
            try await settle()
            try check(token)
            if let row = try? divider(in: system.snapshot()), row.frame.width < 160 { return }
        }
        throw MenuExtraFailure("菜单栏分隔项暂时不可用，图标将保持可见。")
    }

    private func put(_ source: MenuExtraWindow, nextTo anchor: MenuExtraWindow, before: Bool, token: Int) async throws {
        try check(token)
        guard source.key != anchor.key else { return }
        try await system.move(source, relativeTo: anchor, before: before)
        try check(token)
    }

    private func apply(_ config: MenuExtraPreferences, token: Int) async throws {
        try check(token)
        if let appShelf {
            let visible = Set(system.snapshot().filter(\.isOnScreen).map(\.bundleID))
            try await appShelf.reconcile(Set(config.dashboard.map(\.bundleID)), visible: visible, running: system.appIsRunning)
            try check(token)
            return
        }
        if config.dashboard.isEmpty {
            system.removeDivider()
        } else {
            try await reveal(token)
            var rows = layout()
            var boundary = try divider(in: rows)
            let wanted = config.dashboardKeys
            let active = rows.filter { wanted.contains($0.key) }
            if !active.isEmpty {
                if let other = rows.first(where: { $0.frame.midX < boundary.frame.midX && !wanted.contains($0.key) }) {
                    let own = MenuExtraWindow(key: boundary.key, name: boundary.name, bundleID: boundary.bundleID,
                                              pid: boundary.pid, windowID: boundary.windowID, frame: boundary.frame,
                                              movable: true, isOnScreen: boundary.isOnScreen, sourcePID: boundary.sourcePID,
                                              kind: boundary.kind, appKitWindowNumber: boundary.appKitWindowNumber)
                    try await put(own, nextTo: other, before: true, token: token)
                }
                for saved in config.dashboard {
                    rows = layout()
                    boundary = try divider(in: rows)
                    guard let row = rows.first(where: { $0.key == saved.key }) else { continue }
                    guard row.movable else { throw MenuExtraFailure("系统已锁定“\(row.name)”，图标将保持可见。") }
                    if row.frame.midX > boundary.frame.midX { try await put(row, nextTo: boundary, before: true, token: token) }
                }
            } else {
                system.removeDivider()
            }
        }
        try await restoreSystemOrder(config, token: token)
        if system.dividerKey != nil {
            let rows = layout()
            let boundary = try divider(in: rows)
            let left = Set(rows.filter { $0.frame.midX < boundary.frame.midX }.map(\.key))
            let expected = Set(rows.map(\.key)).intersection(config.dashboardKeys)
            guard !expected.isEmpty, left == expected else {
                throw MenuExtraFailure("菜单栏的位置发生了变化，已展开图标。请重试。")
            }
            try check(token)
            system.setDivider(concealed: true)
            for _ in 0..<12 {
                try await settle()
                try check(token)
                let live = system.snapshot()
                if let boundary = try? divider(in: live), boundary.frame.width > 256,
                   live.filter({ expected.contains($0.key) }).allSatisfy({ !$0.isOnScreen || $0.frame.maxX <= boundary.frame.minX + 2 }) { return }
            }
            throw MenuExtraFailure("macOS 没有完成收起，已展开图标。")
        }
    }

    private func restoreSystemOrder(_ config: MenuExtraPreferences, token: Int) async throws {
        guard !config.arranged.isEmpty else { return }
        let desired = config.systemOrder.filter { !config.dashboardKeys.contains($0) }
        let known = Set(desired)
        for key in desired.reversed() where config.arranged.contains(key) {
            let rows = layout().filter { known.contains($0.key) }
            let online = Set(rows.map(\.key))
            let order = desired.filter { online.contains($0) }
            guard let index = order.firstIndex(of: key), let actual = rows.firstIndex(where: { $0.key == key }),
                  rows[actual].movable else { continue }
            if index + 1 < order.count, let next = rows.firstIndex(where: { $0.key == order[index + 1] }) {
                if actual + 1 != next { try await put(rows[actual], nextTo: rows[next], before: true, token: token) }
            } else if index > 0, let previous = rows.firstIndex(where: { $0.key == order[index - 1] }), actual < previous {
                try await put(rows[actual], nextTo: rows[previous], before: false, token: token)
            }
        }
    }

    func returnToSystem(_ key: String) async {
        if appShelf != nil {
            await move(key, to: .system, before: nil, keepNativePosition: true)
            return
        }
        let saved = preferences.dashboard.first { $0.key == key }
        let keys = entries.filter { $0.place == .system }.map(\.key)
        var next = saved?.next.flatMap { keys.contains($0) ? $0 : nil }
        if next == nil, let previous = saved?.previous, let index = keys.firstIndex(of: previous), index + 1 < keys.count {
            next = keys[index + 1]
        }
        await move(key, to: .system, before: next)
    }

    func move(_ key: String, to destination: MenuExtraPlace, before nextKey: String?) async {
        await move(key, to: destination, before: nextKey, keepNativePosition: false)
    }

    private func move(_ key: String, to destination: MenuExtraPlace, before nextKey: String?, keepNativePosition: Bool) async {
        guard !busy, !preparingQuit, key != nextKey else { return }
        let wasRevealed = openID != nil
        endMenuObservation()
        let token = begin()
        defer { finish(token) }
        var changes = preferences
        let saved = changes.dashboard.first { $0.key == key }
        do {
            if destination == .dashboard, let saved {
                changes.dashboard.removeAll { $0.key == key }
                let index = try insertion(before: nextKey, in: changes.dashboard)
                changes.dashboard.insert(saved, at: index)
                if wasRevealed { try await apply(changes, token: token) }
                try save(changes)
                return
            }
            if let appShelf {
                if destination == .system {
                    if let saved {
                        try await appShelf.show(saved.bundleID, release: true)
                        if system.appIsRunning(saved.bundleID) { try await verifyApp(saved.bundleID, visible: true, token: token) }
                        changes.dashboard.removeAll { $0.bundleID == saved.bundleID }
                    }
                    if !keepNativePosition && (saved == nil || saved.map { system.appIsRunning($0.bundleID) } == true) {
                        try check(token)
                        let rows = layout().filter { $0.isOnScreen && !changes.dashboardKeys.contains($0.key) }
                        guard let item = rows.first(where: { $0.key == key }), item.movable else { throw MenuExtraFailure("这个菜单项当前不可移动。") }
                        let peers = rows.filter { $0.key != key }
                        if let nextKey {
                            guard let target = peers.first(where: { $0.key == nextKey }) else { throw MenuExtraFailure("目标菜单项已离开。") }
                            try await system.arrangeFromPage(item, relativeTo: target, before: true)
                        } else if let target = peers.last(where: \.movable) {
                            try await system.arrangeFromPage(item, relativeTo: target, before: false)
                        } else if let target = peers.first {
                            try await system.arrangeFromPage(item, relativeTo: target, before: true)
                        }
                    }
                } else {
                    try check(token)
                    let rows = layout()
                    guard let item = rows.first(where: { $0.key == key }), !item.bundleID.isEmpty else {
                        throw MenuExtraFailure("这个应用的菜单项已离开。")
                    }
                    let group = rows.filter { $0.bundleID == item.bundleID }
                    guard !group.isEmpty, group.allSatisfy(\.movable) else { throw MenuExtraFailure("这个应用含有无法单独辨认或移动的菜单项。") }
                    let offset = try insertion(before: nextKey, in: changes.dashboard)
                    let additions = group.filter { !changes.dashboardKeys.contains($0.key) }.map {
                        SavedMenuExtra(key: $0.key, name: $0.name, bundleID: item.bundleID)
                    }
                    changes.dashboard.insert(contentsOf: additions, at: offset)
                    try await appShelf.hide(item.bundleID, visible: true)
                    try await verifyApp(item.bundleID, visible: false, token: token)
                }
                try check(token)
                try save(changes)
                if wasRevealed { try await apply(changes, token: token) }
                return
            }
            if destination == .system, saved != nil, (!system.authorized || !layout().contains { $0.key == key }) {
                changes.dashboard.removeAll { $0.key == key }
                changes.arranged.remove(key)
                try save(changes)
                if system.authorized { try await apply(changes, token: token) }
                return
            }
            try check(token)
            if system.dividerKey != nil { try await reveal(token) }
            let rows = layout()
            guard let item = rows.first(where: { $0.key == key }), item.movable else {
                throw MenuExtraFailure("此菜单项已退出或由系统固定。")
            }
            changes.dashboard.removeAll { $0.key == key }
            if destination == .dashboard {
                let index = try insertion(before: nextKey, in: changes.dashboard)
                let peers = rows.filter { $0.key != system.dividerKey && !changes.dashboardKeys.contains($0.key) }
                let position = peers.firstIndex { $0.key == key } ?? 0
                changes.dashboard.insert(.init(key: key, name: item.name, bundleID: item.bundleID,
                                               previous: peers[..<position].last?.key, next: peers.dropFirst(position + 1).first?.key), at: index)
                changes.arranged.remove(key)
                changes.systemOrder.removeAll { $0 == key }
            } else {
                let peers = rows.filter { $0.key != key && $0.key != system.dividerKey && !changes.dashboardKeys.contains($0.key) }
                if let nextKey {
                    guard let anchor = peers.first(where: { $0.key == nextKey }) else { throw MenuExtraFailure("目标菜单项已离开，刷新后可重试。") }
                    try await put(item, nextTo: anchor, before: true, token: token)
                } else if let last = peers.last(where: \.movable) {
                    try await put(item, nextTo: last, before: false, token: token)
                } else if let first = peers.first {
                    try await put(item, nextTo: first, before: true, token: token)
                } else if let boundary = try? divider(in: rows) {
                    try await put(item, nextTo: boundary, before: false, token: token)
                }
                let online = layout().filter { $0.key != system.dividerKey && !changes.dashboardKeys.contains($0.key) }
                changes.systemOrder = mergeOffline(changes.systemOrder, with: online.map(\.key))
                changes.arranged.insert(key)
            }
            try await apply(changes, token: token)
            try check(token)
            try save(changes)
        } catch {
            guard generation == token else { return }
            do { try await apply(preferences, token: token) } catch { system.removeDivider() }
            message = error.localizedDescription
        }
    }

    private func insertion(before key: String?, in items: [SavedMenuExtra]) throws -> Int {
        guard let key else { return items.count }
        guard let index = items.firstIndex(where: { $0.key == key }) else { throw MenuExtraFailure("目标菜单项已离开，刷新后可重试。") }
        return index
    }

    private func mergeOffline(_ previous: [String], with visible: [String]) -> [String] {
        var result = visible
        let online = Set(visible)
        for (index, key) in previous.enumerated().reversed() where !online.contains(key) {
            let next = previous.dropFirst(index + 1).first.flatMap { result.firstIndex(of: $0) } ?? result.count
            result.insert(key, at: next)
        }
        return result
    }

    func allowsMove(_ entry: MenuExtraEntry, to destination: MenuExtraPlace) -> Bool {
        guard entry.movable else { return false }
        if entry.place == .dashboard && destination == .dashboard { return true }
        return authorized || (appShelf == nil && entry.place == .dashboard)
    }

    private func verifyApp(_ bundle: String, visible: Bool, token: Int) async throws {
        for _ in 0..<25 {
            try check(token)
            if system.snapshot().contains(where: { $0.bundleID == bundle && $0.isOnScreen }) == visible { return }
            try await settle()
        }
        throw MenuExtraFailure("macOS 尚未确认这个应用的图标已" + (visible ? "显示。" : "收起。"))
    }

    func open(_ key: String) async {
        guard !busy, !preparingQuit else { return }
        let wasRevealed = openID != nil
        endMenuObservation()
        let token = begin()
        defer { finish(token) }
        let wasStored = preferences.dashboardKeys.contains(key)
        do {
            try check(token)
            if wasRevealed && !wasStored { try await apply(preferences, token: token) }
            if let appShelf, let saved = preferences.dashboard.first(where: { $0.key == key }) {
                guard system.appIsRunning(saved.bundleID) else { throw MenuExtraFailure("这个应用已退出。") }
                try await appShelf.show(saved.bundleID, release: false)
                try await verifyApp(saved.bundleID, visible: true, token: token)
            } else if wasStored { try await reveal(token) }
            let rows = layout()
            var current = rows.first { $0.key == key && (appShelf == nil || $0.isOnScreen) }
            if current == nil, appShelf != nil, let saved = preferences.dashboard.first(where: { $0.key == key }),
               preferences.dashboard.filter({ $0.bundleID == saved.bundleID }).count == 1 {
                let candidates = rows.filter { $0.bundleID == saved.bundleID && $0.isOnScreen && $0.movable }
                if candidates.count == 1 { current = candidates[0] }
            }
            guard var row = current else { throw MenuExtraFailure("无法确认原来的菜单项。可先把应用移回系统菜单栏。") }
            if wasStored && appShelf == nil {
                let boundary = try divider(in: rows)
                let anchor = rows.first { $0.bundleID == Bundle.main.bundleIdentifier && $0.key != boundary.key && $0.isOnScreen } ?? boundary
                try await put(row, nextTo: anchor, before: false, token: token)
                guard let live = layout().first(where: { $0.key == key && $0.sourcePID == row.sourcePID && $0.windowID == row.windowID }) else {
                    throw MenuExtraFailure("菜单项在打开前已更换。")
                }
                row = live
            }
            let baseline = system.popupWindows(for: row)
            try await system.click(row)
            try check(token)
            if wasStored { observeMenu(row, baseline: baseline) }
        } catch {
            guard generation == token else { return }
            if wasStored { do { try await apply(preferences, token: token) } catch { system.removeDivider() } }
            message = error.localizedDescription
        }
    }

    private func observeMenu(_ row: MenuExtraWindow, baseline: Set<CGWindowID>) {
        let id = UUID()
        openID = id
        openedMenu = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(850))
            guard let self else { return }
            while !Task.isCancelled, self.openID == id, !self.system.popupWindows(for: row).subtracting(baseline).isEmpty {
                try? await Task.sleep(for: .milliseconds(400))
            }
            guard !Task.isCancelled, self.openID == id else { return }
            self.openID = nil
            self.openedMenu = nil
            self.refresh()
        }
    }

    private func endMenuObservation() {
        openedMenu?.cancel()
        openedMenu = nil
        openID = nil
    }

    var requiresQuitRestoration: Bool { appShelf != nil && (appShelf?.owned.isEmpty == false || busy) }

    func restoreForQuit() async -> Bool {
        guard let appShelf else { return true }
        preparingQuit = true
        endMenuObservation()
        restoration?.cancel()
        do {
            for _ in 0..<100 where busy { try await Task.sleep(for: .milliseconds(100)) }
            guard !busy else { throw MenuExtraFailure("菜单栏仍在处理上一次操作。") }
            for bundle in appShelf.owned.sorted() { try await appShelf.show(bundle, release: true) }
            return true
        } catch {
            preparingQuit = false
            message = error.localizedDescription
            onChange?()
            return false
        }
    }
}
