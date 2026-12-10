import Foundation

enum RunningAppsSortMode: String, CaseIterable, Sendable {
    case memory
    case cpu
    case duration
    case name

    var title: String {
        switch self {
        case .memory: "内存"
        case .cpu: "CPU"
        case .duration: "运行时长"
        case .name: "名称"
        }
    }
}

enum RunningPageSubmode: String, CaseIterable, Sendable {
    case apps
    case processes
    case ports
    case menuBar

    var title: String {
        switch self {
        case .apps: "应用"
        case .processes: "进程"
        case .ports: "端口"
        case .menuBar: "菜单栏"
        }
    }
}

enum ProcessSortOrder: String, CaseIterable, Sendable {
    case cpu
    case memory

    var title: String {
        switch self {
        case .cpu: "CPU"
        case .memory: "内存"
        }
    }
}

enum ProcessKindFilter: String, CaseIterable, Sendable {
    case all
    case guiApps
    case background

    var title: String {
        switch self {
        case .all: "全部"
        case .guiApps: "应用"
        case .background: "后台"
        }
    }
}

struct SystemProcessEntry: Identifiable, Hashable, Sendable {
    let pid: Int32
    let name: String
    let executablePath: String
    let cpuPercent: Double
    let memoryBytes: Int64
    let isGUIApp: Bool
    let bundleIdentifier: String?
    let identity: RunningAppIdentity?

    init(
        pid: Int32,
        name: String,
        executablePath: String,
        cpuPercent: Double,
        memoryBytes: Int64,
        isGUIApp: Bool,
        bundleIdentifier: String? = nil,
        identity: RunningAppIdentity? = nil
    ) {
        self.pid = pid
        self.name = name
        self.executablePath = executablePath
        self.cpuPercent = cpuPercent
        self.memoryBytes = memoryBytes
        self.isGUIApp = isGUIApp
        self.bundleIdentifier = bundleIdentifier
        self.identity = identity
    }

    var id: Int32 { pid }
}

enum SystemProcessTerminationResult: Equatable, Sendable {
    case requested
    case protectedProcess
    case identityChanged
    case processNotRunning
    case failed(Int32)
}

enum SystemProcessHelpers {
    static func filterAndSort(
        _ processes: [SystemProcessEntry],
        query: String,
        kindFilter: ProcessKindFilter = .all,
        sortOrder: ProcessSortOrder = .cpu
    ) -> [SystemProcessEntry] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = processes.filter { proc in
            switch kindFilter {
            case .all: break
            case .guiApps:
                if !proc.isGUIApp { return false }
            case .background:
                if proc.isGUIApp { return false }
            }
            guard !trimmed.isEmpty else { return true }
            return proc.name.lowercased().contains(trimmed)
                || String(proc.pid).contains(trimmed)
                || proc.executablePath.lowercased().contains(trimmed)
                || (proc.bundleIdentifier?.lowercased().contains(trimmed) ?? false)
        }

        switch sortOrder {
        case .cpu:
            return filtered.sorted { lhs, rhs in
                if lhs.cpuPercent != rhs.cpuPercent { return lhs.cpuPercent > rhs.cpuPercent }
                if lhs.memoryBytes != rhs.memoryBytes { return lhs.memoryBytes > rhs.memoryBytes }
                return lhs.pid < rhs.pid
            }
        case .memory:
            return filtered.sorted { lhs, rhs in
                if lhs.memoryBytes != rhs.memoryBytes { return lhs.memoryBytes > rhs.memoryBytes }
                if lhs.cpuPercent != rhs.cpuPercent { return lhs.cpuPercent > rhs.cpuPercent }
                return lhs.pid < rhs.pid
            }
        }
    }

    static func isProtected(pid: Int32, selfPID: Int32, protectedPIDs: Set<Int32> = []) -> Bool {
        pid <= 1 || pid == selfPID || protectedPIDs.contains(pid)
    }
}

struct ListeningPortItem: Identifiable, Hashable, Sendable {
    let port: Int
    let address: String
    let pid: pid_t
    let processName: String

    var id: String { "\(pid)-\(address)-\(port)" }

    var browserURL: URL? {
        URL(string: "http://127.0.0.1:\(port)")
    }
}

/// Process identity remains stable across refreshes and protects against PID reuse.
struct RunningAppIdentity: Hashable, Sendable, Codable {
    let processIdentifier: pid_t
    let startTimeSeconds: UInt64
    let startTimeMicroseconds: UInt64
}

enum RunningAppMemoryMeasurement: Sendable, Hashable {
    case physicalFootprint
    case resident
}

struct RunningApp: Identifiable, Hashable, Sendable {
    let identity: RunningAppIdentity
    let localizedName: String
    let bundleIdentifier: String?
    let executableURL: URL?
    let residentMemoryBytes: UInt64
    let cpuUsage: Double?
    let runningDuration: TimeInterval
    let memoryDeltaBytes: Int64
    let recentMemoryDeltaBytes: Int64?
    let memorySampleInterval: TimeInterval?
    let memoryMeasurement: RunningAppMemoryMeasurement
    let isActive: Bool

    init(
        identity: RunningAppIdentity,
        localizedName: String,
        bundleIdentifier: String?,
        executableURL: URL?,
        residentMemoryBytes: UInt64,
        cpuUsage: Double?,
        runningDuration: TimeInterval,
        memoryDeltaBytes: Int64 = 0,
        recentMemoryDeltaBytes: Int64? = nil,
        memorySampleInterval: TimeInterval? = nil,
        memoryMeasurement: RunningAppMemoryMeasurement = .physicalFootprint,
        isActive: Bool = false
    ) {
        self.identity = identity
        self.localizedName = localizedName
        self.bundleIdentifier = bundleIdentifier
        self.executableURL = executableURL
        self.residentMemoryBytes = residentMemoryBytes
        self.cpuUsage = cpuUsage
        self.runningDuration = runningDuration
        self.memoryDeltaBytes = memoryDeltaBytes
        self.recentMemoryDeltaBytes = recentMemoryDeltaBytes
        self.memorySampleInterval = memorySampleInterval
        self.memoryMeasurement = memoryMeasurement
        self.isActive = isActive
    }

    var id: RunningAppIdentity { identity }

    var energyLevel: String {
        guard let cpuUsage else { return "能耗未知" }
        if cpuUsage >= 0.45 { return "高能耗" }
        if cpuUsage >= 0.10 { return "中等能耗" }
        return "低能耗"
    }
}

/// Input independent from AppKit and libproc, suitable for unit tests.
struct RunningAppCandidate: Equatable, Sendable {
    let identity: RunningAppIdentity
    var processIdentifier: pid_t { identity.processIdentifier }
    let localizedName: String?
    let bundleIdentifier: String?
    let executableURL: URL?
    let isRegular: Bool
    let isCurrentApplication: Bool
    let isActive: Bool

    init(
        identity: RunningAppIdentity,
        localizedName: String?,
        bundleIdentifier: String?,
        executableURL: URL?,
        isRegular: Bool,
        isCurrentApplication: Bool,
        isActive: Bool = false
    ) {
        self.identity = identity
        self.localizedName = localizedName
        self.bundleIdentifier = bundleIdentifier
        self.executableURL = executableURL
        self.isRegular = isRegular
        self.isCurrentApplication = isCurrentApplication
        self.isActive = isActive
    }
}

enum RunningAppHelpers {
    static func memoryChange(from previous: UInt64, to current: UInt64) -> Int64 {
        if current >= previous { return Int64(clamping: current - previous) }
        return -Int64(clamping: previous - current)
    }

    static func eligibleCandidates(_ candidates: [RunningAppCandidate]) -> [RunningAppCandidate] {
        candidates.filter {
            $0.isRegular && !$0.isCurrentApplication && $0.processIdentifier > 0
        }
    }

    static func sortedByResidentMemory(_ apps: [RunningApp]) -> [RunningApp] {
        apps.sorted { left, right in
            if left.residentMemoryBytes != right.residentMemoryBytes {
                return left.residentMemoryBytes > right.residentMemoryBytes
            }
            let nameOrder = left.localizedName.localizedStandardCompare(right.localizedName)
            if nameOrder != .orderedSame {
                return nameOrder == .orderedAscending
            }
            if left.identity.processIdentifier != right.identity.processIdentifier {
                return left.identity.processIdentifier < right.identity.processIdentifier
            }
            if left.identity.startTimeSeconds != right.identity.startTimeSeconds {
                return left.identity.startTimeSeconds < right.identity.startTimeSeconds
            }
            return left.identity.startTimeMicroseconds < right.identity.startTimeMicroseconds
        }
    }

    static func identityMatches(expected: RunningAppIdentity, observed: RunningAppIdentity?) -> Bool {
        expected == observed
    }
}

enum RunningAppTerminationResult: Equatable, Sendable {
    case terminated
    case applicationNotRunning
    case identityChanged
    case requestRejected
}
