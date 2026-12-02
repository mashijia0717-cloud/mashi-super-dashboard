import AppKit
import CoreGraphics
import RustDeskDisplayTopology

@MainActor
final class PhysicalDisplayNotifications {
    static let shared = PhysicalDisplayNotifications()
    static let name = Notification.Name("local.mashijia.physicalDisplayParametersChanged")
    static let screenWakeName = Notification.Name("local.mashijia.physicalScreensDidWake")
    nonisolated static let removedExternalIDUserInfoKey = "removedExternalID"
    nonisolated static let externalAwakenedUserInfoKey = "externalAwakened"

    private var gate: RDTopologyGate
    private var onlinePhysicalExternals: Set<CGDirectDisplayID> = []
    private var awakePhysicalExternals: Set<CGDirectDisplayID> = []
    private var settlementTask: Task<Void, Never>?
    private(set) var lastRemovedExternalID: CGDirectDisplayID = 0
    private(set) var lastExternalAwakened = false
    private let snapshot: () -> RDTopology
    private var emit: () -> Void
    private let emitScreenWake: () -> Void
    private var observer: NSObjectProtocol?
    private var registered = false
    private var reliableCallbacks = true
    private var workspaceObservers: [NSObjectProtocol] = []
    private var sleeping = false
    private var systemSleeping = false

    private static func externalIDs(in topology: RDTopology, awakeOnly: Bool = false) -> Set<CGDirectDisplayID> {
        guard topology.valid else { return [] }
        var copy = topology
        var ids: Set<CGDirectDisplayID> = []
        for idx in 0..<copy.physicalCount {
            let row = RDPhysicalDisplayAt(&copy, idx)
            guard (row.flags & (RD_BUILTIN | RD_VIRTUAL | RD_ONLINE)) == RD_ONLINE else { continue }
            let awake = (row.flags & (RD_ACTIVE | RD_ASLEEP)) == RD_ACTIVE && row.boundWidth > 1 && row.boundHeight > 1
            if !awakeOnly || awake { ids.insert(row.id) }
        }
        return ids
    }

    init(snapshot: @escaping () -> RDTopology = { RDReadSystemTopology() }, watchSystem: Bool = true, emit: (() -> Void)? = nil, emitScreenWake: (() -> Void)? = nil) {
        self.snapshot = snapshot
        self.emit = emit ?? {}
        self.emitScreenWake = emitScreenWake ?? { NSWorkspace.shared.notificationCenter.post(name: Self.screenWakeName, object: nil) }
        let initial = snapshot()
        gate = RDTopologyGateCreate(initial)
        onlinePhysicalExternals = Self.externalIDs(in: initial)
        awakePhysicalExternals = Self.externalIDs(in: initial, awakeOnly: true)
        if emit == nil {
            self.emit = { [weak self] in
                var info: [AnyHashable: Any] = [:]
                if let removed = self?.lastRemovedExternalID, removed != 0 {
                    info[Self.removedExternalIDUserInfoKey] = removed
                }
                if self?.lastExternalAwakened == true {
                    info[Self.externalAwakenedUserInfoKey] = true
                }
                NotificationCenter.default.post(name: Self.name, object: nil, userInfo: info.isEmpty ? nil : info)
            }
        }
        guard watchSystem else { return }
        let context = Unmanaged.passUnretained(self).toOpaque()
        registered = CGDisplayRegisterReconfigurationCallback(Self.displayChanged, context) == .success
        if !registered {
            reliableCallbacks = false
            NSLog("Physical display callbacks unavailable; keeping original notification recovery")
        }
        observer = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.receive(RDEventScreenParameters) }
        }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification] {
            workspaceObservers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.noteSleep(system: name == NSWorkspace.willSleepNotification) }
            })
        }
        workspaceObservers.append(workspace.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.receiveScreenWake() }
        })
    }

    func receive(_ event: RDEvent, display: CGDirectDisplayID = 0, flags: CGDisplayChangeSummaryFlags = []) {
        process(snapshot(), event: event, display: display, flags: flags)
    }

    private func updateExternals(_ current: RDTopology, display: CGDirectDisplayID, flags: CGDisplayChangeSummaryFlags) {
        let previousRemoval = lastRemovedExternalID
        let removed = flags.contains(.removeFlag) && onlinePhysicalExternals.contains(display)
        if removed {
            lastRemovedExternalID = display
        }
        lastExternalAwakened = false
        if current.valid {
            let online = Self.externalIDs(in: current)
            let awake = Self.externalIDs(in: current, awakeOnly: true)
            let returned = !removed && online.contains(previousRemoval) &&
                (!onlinePhysicalExternals.contains(previousRemoval) || (display == previousRemoval && flags.contains(.addFlag)))
            if returned {
                lastRemovedExternalID = 0
                settlementTask?.cancel()
            } else if lastRemovedExternalID == 0, online.isEmpty, let vanished = onlinePhysicalExternals.min() {
                lastRemovedExternalID = vanished
            }
            lastExternalAwakened = awake.subtracting(awakePhysicalExternals).contains { $0 != lastRemovedExternalID }
                || (returned && awake.contains(previousRemoval))
            onlinePhysicalExternals = online
            awakePhysicalExternals = awake
        }
        if lastRemovedExternalID != 0 && lastRemovedExternalID != previousRemoval && !systemSleeping {
            observeSettlement()
        }
    }

    private func process(_ current: RDTopology, event: RDEvent, display: CGDirectDisplayID = 0, flags: CGDisplayChangeSummaryFlags = []) {
        let previousRemoval = lastRemovedExternalID
        updateExternals(current, display: display, flags: flags)
        let shouldProcess = RDTopologyShouldProcess(&gate, current, event, display)
        if !reliableCallbacks || shouldProcess || lastExternalAwakened || previousRemoval != lastRemovedExternalID { emit() }
    }

    private func observeSettlement() {
        settlementTask?.cancel()
        settlementTask = Task { [weak self] in
            for delay in [200, 500, 1000, 2000] {
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                guard let self, !Task.isCancelled else { return }
                var current = snapshot()
                if current.valid && (!gate.initialized || !RDSamePhysical(&gate.previous, &current)) {
                    process(current, event: RDEventScreenParameters)
                }
            }
        }
    }

    func clearRemovedExternalIfRecovered(_ id: CGDirectDisplayID) {
        if lastRemovedExternalID == id && !onlinePhysicalExternals.contains(id) {
            lastRemovedExternalID = 0
        }
    }

    func noteSleep(system: Bool = false) {
        if system { systemSleeping = true; settlementTask?.cancel() }
        sleeping = true
        awakePhysicalExternals.removeAll()
        lastExternalAwakened = false
    }
    func receiveScreenWake() {
        let event = sleeping ? RDEventWake : RDEventScreenWake
        let resumeRemoval = systemSleeping ? lastRemovedExternalID : 0
        sleeping = false
        systemSleeping = false
        let current = snapshot()
        updateExternals(current, display: 0, flags: [])
        if resumeRemoval != 0 && lastRemovedExternalID == resumeRemoval { observeSettlement() }
        lastExternalAwakened = false
        if !reliableCallbacks || RDTopologyShouldProcess(&gate, current, event, 0) { emitScreenWake() }
    }

    private nonisolated static let displayChanged: CGDisplayReconfigurationCallBack = { display, flags, context in
        guard !flags.contains(.beginConfigurationFlag), let context else { return }
        let owner = Unmanaged<PhysicalDisplayNotifications>.fromOpaque(context).takeUnretainedValue()
        DispatchQueue.main.async { owner.receive(RDEventDisplayCallback, display: display, flags: flags) }
    }

    func stop() {
        settlementTask?.cancel()
        if let observer { NotificationCenter.default.removeObserver(observer); self.observer = nil }
        workspaceObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        workspaceObservers.removeAll()
        if registered {
            CGDisplayRemoveReconfigurationCallback(Self.displayChanged, Unmanaged.passUnretained(self).toOpaque())
            registered = false
        }
    }
}
