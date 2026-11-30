import AppKit

@MainActor
protocol MenuExtraAppVisibility: AnyObject {
    var accessReady: Bool { get }
    func requestAccess()
    func isAllowed(bundleID: String) throws -> Bool
    func setAllowed(_ allowed: Bool, bundleID: String) async throws
}

@MainActor
final class MenuExtraApplicationShelf {
    let control: MenuExtraAppVisibility
    private let defaults: UserDefaults
    private let storage = "dashboardOwnedMenuVisibility.v1"
    private(set) var owned: Set<String>

    init(control: MenuExtraAppVisibility, defaults: UserDefaults) {
        self.control = control
        self.defaults = defaults
        owned = Set(defaults.stringArray(forKey: storage) ?? [])
    }

    private func record(_ bundle: String, owned value: Bool) {
        if value { owned.insert(bundle) } else { owned.remove(bundle) }
        if owned.isEmpty { defaults.removeObject(forKey: storage) }
        else { defaults.set(owned.sorted(), forKey: storage) }
    }

    func hide(_ bundle: String, visible: Bool) async throws {
        guard !bundle.isEmpty, !bundle.hasPrefix("com.apple."), bundle != Bundle.main.bundleIdentifier else {
            throw MenuExtraFailure("此项目由系统或仪表盘管理。")
        }
        let allowed = try control.isAllowed(bundleID: bundle)
        if !owned.contains(bundle) {
            guard allowed else { throw MenuExtraFailure("这个应用的图标已在系统设置中关闭。") }
            record(bundle, owned: true)
        }
        if allowed || visible { try await control.setAllowed(false, bundleID: bundle) }
    }

    func show(_ bundle: String, release: Bool) async throws {
        guard owned.contains(bundle) else { return }
        try await control.setAllowed(true, bundleID: bundle)
        if release { record(bundle, owned: false) }
    }

    func reconcile(_ desired: Set<String>, visible: Set<String>, running: (String) -> Bool) async throws {
        for bundle in owned.subtracting(desired).sorted() { try await show(bundle, release: true) }
        for bundle in desired.sorted() where running(bundle) { try await hide(bundle, visible: visible.contains(bundle)) }
    }
}
