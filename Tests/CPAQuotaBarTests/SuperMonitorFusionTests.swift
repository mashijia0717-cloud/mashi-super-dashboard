import AppKit
import Darwin
import Foundation
import Testing
@testable import CPAQuotaBar

// MARK: - 1. Full Process Monitor Tests

@Suite
struct SystemProcessMonitorTests {
    @Test func psOutputParsingFiltersSelfSystemAndLowNoiseAndHandlesCommas() {
        let sample = """
          1   0.5   10240 /sbin/launchd
         42   0.0    2048 /usr/libexec/tiny_daemon
        500  12,5   65536 /Applications/Demo.app/Contents/MacOS/Demo
        777   8.0   40960 /Applications/Super Dashboard.app/Contents/MacOS/CPAQuotaBar
        900   0.0   20480 /opt/homebrew/bin/node server.js
        901   0.3    4096 /usr/bin/python3 worker.py
        """
        let parsed = SystemProcessMonitor.parsePSOutput(sample, excludingPID: 777)
        #expect(parsed.map(\.pid) == [500, 900, 901])
        #expect(parsed[0].cpuPercent == 12.5)
        #expect(parsed[0].rssBytes == 65536 * 1024)
        #expect(parsed[1].rssBytes == 20480 * 1024)
        #expect(parsed[2].cpuPercent == 0.3)
    }

    @Test func filterAndSortSupportsCPUAndMemoryAndKindAndQuery() {
        let entries = [
            SystemProcessEntry(pid: 101, name: "Safari", executablePath: "/Applications/Safari.app/Contents/MacOS/Safari", cpuPercent: 18.0, memoryBytes: 500_000_000, isGUIApp: true, bundleIdentifier: "com.apple.Safari"),
            SystemProcessEntry(pid: 202, name: "swift-frontend", executablePath: "/Applications/Xcode.app/usr/bin/swift-frontend", cpuPercent: 85.0, memoryBytes: 300_000_000, isGUIApp: false),
            SystemProcessEntry(pid: 303, name: "Cursor", executablePath: "/Applications/Cursor.app/Contents/MacOS/Cursor", cpuPercent: 5.0, memoryBytes: 1_200_000_000, isGUIApp: true, bundleIdentifier: "com.todesktop.cursor")
        ]

        let byCPU = SystemProcessHelpers.filterAndSort(entries, query: "", kindFilter: .all, sortOrder: .cpu)
        #expect(byCPU.map(\.pid) == [202, 101, 303])

        let byMem = SystemProcessHelpers.filterAndSort(entries, query: "", kindFilter: .all, sortOrder: .memory)
        #expect(byMem.map(\.pid) == [303, 101, 202])

        let guiOnly = SystemProcessHelpers.filterAndSort(entries, query: "", kindFilter: .guiApps, sortOrder: .memory)
        #expect(guiOnly.map(\.pid) == [303, 101])

        let bgOnly = SystemProcessHelpers.filterAndSort(entries, query: "", kindFilter: .background, sortOrder: .cpu)
        #expect(bgOnly.map(\.pid) == [202])

        let byPID = SystemProcessHelpers.filterAndSort(entries, query: "202", kindFilter: .all, sortOrder: .cpu)
        #expect(byPID.map(\.name) == ["swift-frontend"])

        let byBundle = SystemProcessHelpers.filterAndSort(entries, query: "todesktop", kindFilter: .all, sortOrder: .cpu)
        #expect(byBundle.map(\.name) == ["Cursor"])
    }

    @Test @MainActor func terminateProtectsSelfAndChecksReusedPIDIdentity() {
        let selfPID: Int32 = 8888
        let id = RunningAppIdentity(processIdentifier: 4321, startTimeSeconds: 1000, startTimeMicroseconds: 5)
        let selfEntry = SystemProcessEntry(pid: selfPID, name: "CPAQuotaBar", executablePath: "/CPAQuotaBar", cpuPercent: 1, memoryBytes: 20_000_000, isGUIApp: false)
        #expect(
            SystemProcessMonitor.terminate(
                selfEntry,
                force: true,
                selfPID: selfPID,
                protectedPIDs: [1, selfPID],
                terminateApp: { _, _ in Issue.record("Must never terminate self"); return true },
                sendSignal: { _, _ in Issue.record("Must never signal self"); return 0 }
            ) == .protectedProcess
        )

        let staleEntry = SystemProcessEntry(pid: 4321, name: "worker", executablePath: "/bin/worker", cpuPercent: 10, memoryBytes: 50_000_000, isGUIApp: false, identity: id)
        let reusedIdentity = RunningAppIdentity(processIdentifier: 4321, startTimeSeconds: 1001, startTimeMicroseconds: 0)
        #expect(
            SystemProcessMonitor.terminate(
                staleEntry,
                force: false,
                selfPID: selfPID,
                protectedPIDs: [1, selfPID],
                readIdentity: { _ in reusedIdentity },
                terminateApp: { _, _ in Issue.record("Must not terminate reused PID"); return true },
                sendSignal: { _, _ in Issue.record("Must not signal reused PID"); return 0 }
            ) == .identityChanged
        )

        var recordedSignal: Int32 = 0
        let ok = SystemProcessMonitor.terminate(
            staleEntry,
            force: true,
            selfPID: selfPID,
            protectedPIDs: [1, selfPID],
            readIdentity: { _ in id },
            terminateApp: { _, _ in false },
            sendSignal: { _, sig in recordedSignal = sig; return 0 }
        )
        #expect(ok == .requested)
        #expect(recordedSignal == SIGKILL)
    }
}

// MARK: - 2. Merged Cache, App Uninstall, Big Files & AI Data Tests

@Suite
struct UnifiedCleanupEngineTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SuperDashboardFusionTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writeBytes(_ count: Int, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x41, count: count).write(to: url)
    }

    private func createFakeApp(at root: URL, fileName: String, displayName: String, bundleID: String, payloadBytes: Int = 4096) throws -> URL {
        let appURL = root.appendingPathComponent(fileName, isDirectory: true)
        let contents = appURL.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "CFBundleIdentifier": bundleID,
            "CFBundleName": displayName,
            "CFBundleDisplayName": displayName
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try plistData.write(to: contents.appendingPathComponent("Info.plist"))
        try writeBytes(payloadBytes, to: contents.appendingPathComponent("MacOS/AppBin"))
        return appURL
    }

    @Test func mergedCacheUnionCoversBothRuleSetsWithoutDuplicates() throws {
        let home = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: home) }

        // Super Monitor + Super Dashboard developer caches
        try writeBytes(2048, to: home.appendingPathComponent("Library/Caches/Homebrew/pkg.tar"))
        try writeBytes(2048, to: home.appendingPathComponent("Library/Caches/pip/wheel.whl"))
        try writeBytes(2048, to: home.appendingPathComponent("Library/Caches/ms-playwright/chromium.bin"))
        try writeBytes(2048, to: home.appendingPathComponent("Library/Developer/Xcode/iOS DeviceSupport/18.0/symbols"))
        try writeBytes(2048, to: home.appendingPathComponent("Library/Developer/Xcode/Archives/2026-12/MyApp.xcarchive/bin"))
        try writeBytes(2048, to: home.appendingPathComponent("Library/Developer/Xcode/DerivedData/Proj/obj.o"))
        try writeBytes(2048, to: home.appendingPathComponent(".cache/uv/pkg.tar"))

        // Generic user caches + self/running exclusions
        try writeBytes(2048, to: home.appendingPathComponent("Library/Caches/com.example.idle/data.bin"))
        try writeBytes(2048, to: home.appendingPathComponent("Library/Caches/com.example.running/data.bin"))
        try writeBytes(2048, to: home.appendingPathComponent("Library/Caches/com.local.CPAQuotaBar/self.bin"))
        try writeBytes(2048, to: home.appendingPathComponent("Library/Caches/CloudKit/sync.db"))

        // Browser caches (Safari running -> skipped; Chrome idle -> scanned)
        try writeBytes(2048, to: home.appendingPathComponent("Library/Caches/Google/Chrome/Default/cache.dat"))
        try writeBytes(2048, to: home.appendingPathComponent("Library/Caches/com.apple.Safari/Cache.db"))

        // Logs & incomplete downloads
        try writeBytes(1024, to: home.appendingPathComponent("Library/Logs/demo.log"))
        try writeBytes(1024, to: home.appendingPathComponent("Downloads/movie.mp4.crdownload"))
        try writeBytes(1024, to: home.appendingPathComponent("Downloads/normal.pdf"))

        let categories = StorageCleanupService.scanMergedCaches(
            homePath: home.path,
            runningBundleIdentifiers: ["com.example.running", "com.apple.Safari", "com.apple.dt.Xcode"],
            excludingBundleID: "com.local.CPAQuotaBar"
        )

        let byID = Dictionary(uniqueKeysWithValues: categories.map { ($0.id, $0) })
        #expect(Set(byID.keys) == ["developerCaches", "userCaches", "browserCaches", "logs", "downloads"])

        // Zero duplicate IDs across all categories
        let allItems = categories.flatMap(\.items)
        #expect(Set(allItems.map(\.id)).count == allItems.count)

        let devNames = Set(byID["developerCaches"]?.items.map(\.name) ?? [])
        #expect(devNames.contains("Homebrew 缓存"))
        #expect(devNames.contains("pip 缓存"))
        #expect(devNames.contains("Playwright 浏览器缓存"))
        #expect(devNames.contains("Xcode iOS 设备符号"))
        #expect(devNames.contains("Xcode 构建归档"))
        #expect(devNames.contains("uv 包缓存"))

        // Archives must NOT be safe auto-selected; DerivedData guarded when Xcode is running
        let archives = try #require(byID["developerCaches"]?.items.first { $0.name == "Xcode 构建归档" })
        #expect(!archives.isSafeAutoSelect)
        let derived = try #require(byID["developerCaches"]?.items.first { $0.name == "Xcode DerivedData" })
        #expect(!derived.isSafeAutoSelect)
        let homebrew = try #require(byID["developerCaches"]?.items.first { $0.name == "Homebrew 缓存" })
        #expect(homebrew.isSafeAutoSelect)

        // User caches exclude self, CloudKit, running app, and specialized dev/browser dirs
        let userNames = Set(byID["userCaches"]?.items.map(\.name) ?? [])
        #expect(userNames == ["com.example.idle"])

        // Browser excludes running Safari, keeps idle Chrome
        let browserNames = Set(byID["browserCaches"]?.items.map(\.name) ?? [])
        #expect(browserNames.contains { $0.contains("Chrome") })
        #expect(!browserNames.contains { $0.contains("Safari") })

        // Downloads only picks incomplete suffix
        #expect(byID["downloads"]?.items.map(\.name) == ["movie.mp4.crdownload"])
    }

    @Test func appScannerExcludesSelfAndAppleAppsAndLocatesAllResiduals() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let appsDir = root.appendingPathComponent("Apps", isDirectory: true)
        let home = root.appendingPathComponent("Home", isDirectory: true)
        try FileManager.default.createDirectory(at: appsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)

        _ = try createFakeApp(at: appsDir, fileName: "DemoTool.app", displayName: "DemoTool", bundleID: "com.example.demotool", payloadBytes: 8192)
        let selfApp = try createFakeApp(at: appsDir, fileName: "Super Dashboard.app", displayName: "Super Dashboard", bundleID: "com.local.CPAQuotaBar", payloadBytes: 8192)
        _ = try createFakeApp(at: appsDir, fileName: "Safari.app", displayName: "Safari", bundleID: "com.apple.Safari", payloadBytes: 8192)

        // Create 8 residual locations for DemoTool
        try writeBytes(1024, to: home.appendingPathComponent("Library/Application Support/com.example.demotool/db.sqlite"))
        try writeBytes(1024, to: home.appendingPathComponent("Library/Caches/com.example.demotool/cache.dat"))
        try writeBytes(512, to: home.appendingPathComponent("Library/Preferences/com.example.demotool.plist"))
        try writeBytes(1024, to: home.appendingPathComponent("Library/Containers/com.example.demotool/data"))
        try writeBytes(1024, to: home.appendingPathComponent("Library/Saved Application State/com.example.demotool.savedState/window"))
        try writeBytes(1024, to: home.appendingPathComponent("Library/HTTPStorages/com.example.demotool/storage"))
        try writeBytes(1024, to: home.appendingPathComponent("Library/WebKit/com.example.demotool/wk"))
        try writeBytes(1024, to: home.appendingPathComponent("Library/Application Support/DemoTool/extra.dat"))

        let scanned = await StorageCleanupService.scanApps(
            appRoots: [appsDir],
            homePath: home.path,
            excludingBundleID: "com.local.CPAQuotaBar",
            excludingPath: selfApp.standardizedFileURL.path
        )

        #expect(scanned.count == 1)
        let demo = try #require(scanned.first)
        #expect(demo.name == "DemoTool")
        #expect(demo.bundleID == "com.example.demotool")
        #expect(demo.relatedPaths.count == 8)
        #expect(demo.badge == "含残留 8 项")
        #expect(!demo.isSafeAutoSelect)
        #expect(demo.bytes > 8192)
    }

    @Test func bigFileThresholdFilteringAndAIDataSafeAutoSelectionWork() async throws {
        let home = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: home) }

        // Big files enumeration test (APFS minimum allocation block is 4 KiB)
        let dl = home.appendingPathComponent("Downloads", isDirectory: true)
        try writeBytes(16384, to: dl.appendingPathComponent("big.bin"))
        try writeBytes(512, to: dl.appendingPathComponent("small.bin"))
        try writeBytes(16384, to: dl.appendingPathComponent(".hidden_big.bin"))
        let bigScanned = await StorageCleanupService.scanBigFiles(roots: [dl], minBytes: 8192, homePath: home.path)
        #expect(bigScanned.map(\.name) == ["big.bin"])
        #expect(bigScanned.allSatisfy { !$0.isSafeAutoSelect })

        // Threshold switching on snapshot (50M+ / 200M+ / 1G+)
        let syntheticBig = [
            StorageCleanupItem(id: "/a", categoryID: "bigFiles", path: "/a", name: "a.dmg", bytes: 60_000_000, isDirectory: false, tab: .bigFiles, isSafeAutoSelect: false),
            StorageCleanupItem(id: "/b", categoryID: "bigFiles", path: "/b", name: "b.mov", bytes: 250_000_000, isDirectory: false, tab: .bigFiles, isSafeAutoSelect: false),
            StorageCleanupItem(id: "/c", categoryID: "bigFiles", path: "/c", name: "c.iso", bytes: 1_500_000_000, isDirectory: false, tab: .bigFiles, isSafeAutoSelect: false)
        ]
        let snap = UnifiedCleanupSnapshot(
            cacheCategories: [],
            apps: [],
            bigFiles: syntheticBig,
            aiData: [],
            auxStats: DiskAuxStats(),
            scannedAt: Date()
        )
        #expect(snap.items(for: .bigFiles, bigFileThreshold: .mb50).count == 3)
        #expect(snap.items(for: .bigFiles, bigFileThreshold: .mb200).count == 2)
        #expect(snap.items(for: .bigFiles, bigFileThreshold: .gb1).count == 1)
        #expect(snap.safeAutoSelectIDs(for: .bigFiles).isEmpty)

        // AI data specs count & safe vs non-safe separation
        #expect(StorageCleanupService.aiDataSpecs.count == 15)
        try writeBytes(4096, to: home.appendingPathComponent("Library/Application Support/Claude/Cache/c.dat"))
        try writeBytes(4096, to: home.appendingPathComponent("Library/Application Support/Cursor/Code Cache/j.dat"))
        try writeBytes(4096, to: home.appendingPathComponent(".ollama/models/llama.gguf"))
        try writeBytes(4096, to: home.appendingPathComponent(".claude/settings.json"))
        try writeBytes(4096, to: home.appendingPathComponent(".codex/auth.json"))

        let aiItems = await StorageCleanupService.scanAIData(homePath: home.path)
        #expect(aiItems.count == 5)
        let aiSnap = UnifiedCleanupSnapshot(
            cacheCategories: [],
            apps: [],
            bigFiles: [],
            aiData: aiItems,
            auxStats: DiskAuxStats(),
            scannedAt: Date()
        )
        let safeIDs = aiSnap.safeAutoSelectIDs(for: .ai)
        #expect(safeIDs.count == 2)
        #expect(aiItems.filter { safeIDs.contains($0.id) }.allSatisfy { $0.badge == "AI 缓存" })
    }

    @Test func xcodeDerivedDataMaintenanceCleansContentsSafely() throws {
        let home = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: home) }
        try writeBytes(4096, to: home.appendingPathComponent("Library/Developer/Xcode/DerivedData/BuildA/a.o"))
        try writeBytes(2048, to: home.appendingPathComponent("Library/Developer/Xcode/DerivedData/BuildB/b.o"))

        let before = StorageCleanupService.computeAuxDiskStats(homePath: home.path)
        #expect(before.xcodeDerivedDataBytes >= 6144)

        let outcome = StorageCleanupService.cleanXcodeDerivedData(homePath: home.path)
        #expect(outcome.removedCount == 2)
        #expect(outcome.failedCount == 0)
        #expect(outcome.freedBytes >= 6144)

        let after = StorageCleanupService.computeAuxDiskStats(homePath: home.path)
        #expect(after.xcodeDerivedDataBytes == 0)
    }

    @Test func fullDiskAccessProbeAvoidsProtectedUserFoldersAndEvaluatesReadability() {
        let probes = FullDiskAccessManager.defaultProbePaths(homePath: "/Users/testuser")
        #expect(!probes.isEmpty)
        for forbidden in ["/Desktop", "/Documents", "/Downloads", "/.Trash"] {
            #expect(!probes.contains(where: { $0.contains(forbidden) }))
        }
        #expect(
            FullDiskAccessManager.systemSettingsURL.absoluteString
                == "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"
        )

        let granted = FullDiskAccessManager.checkStatus(
            probePaths: ["/a", "/b"],
            fileExists: { $0 == "/b" },
            canOpenPath: { $0 == "/b" }
        )
        #expect(granted == .granted)

        let denied = FullDiskAccessManager.checkStatus(
            probePaths: ["/a", "/b"],
            fileExists: { _ in true },
            canOpenPath: { _ in false }
        )
        #expect(denied == .notGranted)

        let missing = FullDiskAccessManager.checkStatus(
            probePaths: ["/missing"],
            fileExists: { _ in false },
            canOpenPath: { _ in true }
        )
        #expect(missing == .notGranted)
    }

    @Test func unifiedScanSkippingProtectedFoldersAvoidsTCCFoldersAndFlagsTrash() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let home = root.appendingPathComponent("Home", isDirectory: true)
        let appsDir = root.appendingPathComponent("Apps", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: appsDir, withIntermediateDirectories: true)

        _ = try createFakeApp(at: appsDir, fileName: "DemoTool.app", displayName: "DemoTool", bundleID: "com.example.demotool", payloadBytes: 8192)
        try writeBytes(4096, to: home.appendingPathComponent("Library/Caches/com.example.idle/cache.bin"))
        try writeBytes(4096, to: home.appendingPathComponent("Downloads/unfinished.crdownload"))
        try writeBytes(4096, to: home.appendingPathComponent(".Trash/deleted.bin"))
        try writeBytes(2048, to: home.appendingPathComponent("Library/Application Support/com.example.demotool/app.db"))
        try writeBytes(2048, to: home.appendingPathComponent("Library/Containers/com.example.demotool/container.db"))

        let skipped = await StorageCleanupService.scanUnified(
            homePath: home.path,
            appRoots: [appsDir],
            excludingBundleID: "com.local.CPAQuotaBar",
            excludingBundlePath: "",
            skipProtectedUserFolders: true
        )
        #expect(skipped.skippedProtectedFolders)
        #expect(skipped.auxStats.trashRequiresFDA)
        #expect(skipped.auxStats.trashCount == 0)
        #expect(!skipped.cacheCategories.contains { $0.id == "downloads" })
        #expect(skipped.cacheCategories.contains { $0.id == "userCaches" })
        let skippedApp = try #require(skipped.apps.first { $0.bundleID == "com.example.demotool" })
        #expect(skippedApp.relatedPaths.contains { $0.contains("Library/Application Support/com.example.demotool") })
        #expect(!skippedApp.relatedPaths.contains { $0.contains("Library/Containers/com.example.demotool") })

        let full = await StorageCleanupService.scanUnified(
            homePath: home.path,
            appRoots: [appsDir],
            excludingBundleID: "com.local.CPAQuotaBar",
            excludingBundlePath: "",
            skipProtectedUserFolders: false
        )
        #expect(!full.skippedProtectedFolders)
        #expect(!full.auxStats.trashRequiresFDA)
        #expect(full.auxStats.trashCount == 1)
        #expect(full.cacheCategories.contains { $0.id == "downloads" })
        let fullApp = try #require(full.apps.first { $0.bundleID == "com.example.demotool" })
        #expect(fullApp.relatedPaths.contains { $0.contains("Library/Containers/com.example.demotool") })
    }
}

// MARK: - 3. Bounded Icon Cache & Unified Cleanup View Tests

@Suite(.serialized)
@MainActor
struct UnifiedCleanupUIAndCacheTests {
    @Test func boundedIconCacheEnforcesCapacityCeiling() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("IconCacheTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let cache = BoundedIconCache(maxEntries: 20)
        for i in 0..<35 {
            let f = dir.appendingPathComponent("f\(i).txt")
            try Data("x".utf8).write(to: f)
            _ = cache.icon(forFilePath: f.path, size: 20)
        }
        #expect(cache.count <= 20)
    }

    @Test func unifiedDiskCleanupViewSupportsSafeSelectionThresholdAndSearch() {
        _ = NSApplication.shared
        let view = UnifiedDiskCleanupView(frame: .zero)
        let aiSafe = StorageCleanupItem(id: "/ai/cache", categoryID: "aiData", path: "/ai/cache", name: "Claude 资源缓存", bytes: 50_000_000, isDirectory: true, tab: .ai, isSafeAutoSelect: true, badge: "AI 缓存")
        let aiModel = StorageCleanupItem(id: "/ai/model", categoryID: "aiData", path: "/ai/model", name: "Ollama 本地模型", bytes: 4_000_000_000, isDirectory: true, tab: .ai, isSafeAutoSelect: false, badge: "模型")
        let bigSmall = StorageCleanupItem(id: "/big/1", categoryID: "bigFiles", path: "/big/1", name: "archive.zip", bytes: 80_000_000, isDirectory: false, tab: .bigFiles, isSafeAutoSelect: false)
        let bigHuge = StorageCleanupItem(id: "/big/2", categoryID: "bigFiles", path: "/big/2", name: "video.mov", bytes: 1_400_000_000, isDirectory: false, tab: .bigFiles, isSafeAutoSelect: false)

        let snap = UnifiedCleanupSnapshot(
            cacheCategories: [],
            apps: [],
            bigFiles: [bigHuge, bigSmall],
            aiData: [aiModel, aiSafe],
            auxStats: DiskAuxStats(totalBytes: 500_000_000_000, freeBytes: 120_000_000_000, trashCount: 3, trashBytes: 15_000_000, xcodeDerivedDataBytes: 800_000_000),
            scannedAt: Date()
        )
        view.apply(snapshot: snap)

        // AI safe selection only picks safe item
        view.setTab(.ai)
        #expect(view.safeSelectableIDsInCurrentView == ["/ai/cache"])
        view.selectSafeItemsInCurrentView()
        #expect(view.selectedItemsInCurrentTab.map(\.id) == ["/ai/cache"])
        #expect(view.selectedBytesInCurrentTab == 50_000_000)

        view.clearSelectionInCurrentTab()
        #expect(view.selectedItemsInCurrentTab.isEmpty)

        // Big files threshold switch
        view.setTab(.bigFiles)
        view.setThreshold(.gb1)
        #expect(view.snapshot?.items(for: .bigFiles, bigFileThreshold: view.bigFileThreshold).map(\.id) == ["/big/2"])
    }

    @Test func popoverControllerNavigatesRunningProcessesAndCleanupModesCleanly() throws {
        _ = NSApplication.shared
        let controller = QuotaPopoverViewController()
        let panel = AnchoredStatusPanel(contentViewController: controller)
        defer { panel.close() }

        controller.showRunningAppsPage(.processes)
        controller.view.layoutSubtreeIfNeeded()
        #expect(controller.selectedPage == 2)

        for mode in CleanupPageMode.allCases {
            controller.showCleanupPage(mode)
            controller.view.layoutSubtreeIfNeeded()
            #expect(controller.selectedPage == 4)
        }
        controller.setPopoverVisible(false)
    }

    @Test func concurrentMapperRespectsCancellationFlag() async {
        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func bump() -> Int { lock.withLock { value += 1; return value } }
            var current: Int { lock.withLock { value } }
        }
        let flag = CleanupScanCancellation()
        flag.cancel()
        let counter = Counter()
        let results = await StorageCleanupService.mapConcurrent(Array(0..<100), maxConcurrency: 4, shouldContinue: { !flag.isCancelled }) { item -> Int? in
            _ = counter.bump()
            return item
        }
        #expect(results.isEmpty)
        #expect(counter.current == 0)
    }

    @Test func unifiedDiskCleanupViewTogglesFDABannerAndCallbacks() throws {
        _ = NSApplication.shared
        let view = UnifiedDiskCleanupView(frame: .zero)
        var authorizeClicks = 0
        var revealClicks = 0
        view.onAuthorizeFullDiskAccess = { authorizeClicks += 1 }
        view.onRevealAppInFinder = { revealClicks += 1 }

        func allSubviews(_ root: NSView) -> [NSView] {
            [root] + root.subviews.flatMap(allSubviews)
        }

        view.setFullDiskAccessStatus(.notGranted)
        view.apply(snapshot: UnifiedCleanupSnapshot(
            cacheCategories: [],
            apps: [],
            bigFiles: [],
            aiData: [],
            auxStats: DiskAuxStats(trashRequiresFDA: true),
            scannedAt: Date(),
            skippedProtectedFolders: true
        ))
        let grantBtn = try #require(
            allSubviews(view).compactMap { $0 as? NSButton }.first { $0.title == "一键授权全部目录" }
        )
        let revealBtn = try #require(
            allSubviews(view).compactMap { $0 as? NSButton }.first { $0.title == "定位应用" }
        )
        let trashBtn = try #require(
            allSubviews(view).compactMap { $0 as? NSButton }.first { $0.title.contains("废纸篓") }
        )
        #expect(!grantBtn.isHiddenOrHasHiddenAncestor)
        #expect(trashBtn.title == "废纸篓（需授权）")
        grantBtn.performClick(nil)
        revealBtn.performClick(nil)
        #expect(authorizeClicks == 1)
        #expect(revealClicks == 1)

        view.setFullDiskAccessStatus(.granted)
        #expect(grantBtn.isHiddenOrHasHiddenAncestor)
        #expect(trashBtn.title == "废纸篓为空")
    }
}
