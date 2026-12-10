import AppKit
import Darwin
import Foundation

enum FullDiskAccessStatus: Equatable, Sendable {
    case granted
    case notGranted

    var isGranted: Bool { self == .granted }
}

/// 完全磁盘访问权限（Full Disk Access）只读检测与一键授权入口。
/// 严格遵守 macOS TCC 安全边界：仅以只读方式探测受 FDA 独占保护的路径，
/// 绝不主动访问桌面、文稿、下载或废纸篓，从而避免提前触发多次目录弹窗。
enum FullDiskAccessManager {
    static let systemSettingsURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"
    )!

    static let protectedUserFolderNames: Set<String> = [
        "Desktop",
        "Documents",
        "Downloads"
    ]

    static func defaultProbePaths(homePath: String = NSHomeDirectory()) -> [String] {
        let normalizedHome = URL(fileURLWithPath: homePath).standardizedFileURL.path
        return [
            "/Library/Application Support/com.apple.TCC/TCC.db",
            normalizedHome + "/Library/Safari/Bookmarks.plist",
            normalizedHome + "/Library/Safari"
        ]
    }

    static func checkStatus(
        probePaths: [String]? = nil,
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
        canOpenPath: (String) -> Bool = Self.canReadProtectedPath
    ) -> FullDiskAccessStatus {
        let paths = probePaths ?? defaultProbePaths()
        var testedAny = false
        for path in paths where fileExists(path) {
            testedAny = true
            if canOpenPath(path) {
                return .granted
            }
        }
        return testedAny ? .notGranted : .notGranted
    }

    private static func canReadProtectedPath(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir) else {
            return false
        }
        if isDir.boolValue {
            guard let dir = opendir(path) else { return false }
            closedir(dir)
            return true
        }
        let fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return false }
        close(fd)
        return true
    }

    @MainActor
    @discardableResult
    static func openSystemSettings() -> Bool {
        NSWorkspace.shared.open(systemSettingsURL)
    }

    @MainActor
    static func appBundleURLForReveal() -> URL {
        let current = Bundle.main.bundleURL
        if current.pathExtension == "app", FileManager.default.fileExists(atPath: current.path) {
            return current
        }
        let installed = URL(fileURLWithPath: "/Applications/Super Dashboard.app")
        if FileManager.default.fileExists(atPath: installed.path) {
            return installed
        }
        return current
    }

    @MainActor
    static func revealAppInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([appBundleURLForReveal()])
    }
}
