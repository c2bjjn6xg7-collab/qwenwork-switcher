import Foundation
import QwenWorkSwitcherCore

// MARK: - 轻量零依赖断言框架（兼容纯 macOS Command Line Tools，无需完整 Xcode）

private struct AssertionFailure: Error, CustomStringConvertible {
    let message: String
    let file: String
    let line: Int

    var description: String {
        "\(URL(fileURLWithPath: file).lastPathComponent):\(line) - \(message)"
    }
}

private func expectEqual<T: Equatable>(
    _ actual: T,
    _ expected: T,
    _ label: String = "",
    file: String = #filePath,
    line: Int = #line
) throws {
    guard actual == expected else {
        let prefix = label.isEmpty ? "" : "\(label): "
        throw AssertionFailure(
            message: "\(prefix)expected \(expected), got \(actual)",
            file: file,
            line: line
        )
    }
}

private func expectTrue(
    _ condition: Bool,
    _ message: String,
    file: String = #filePath,
    line: Int = #line
) throws {
    guard condition else {
        throw AssertionFailure(message: message, file: file, line: line)
    }
}

private func expectNil<T>(
    _ value: T?,
    _ message: String = "expected nil",
    file: String = #filePath,
    line: Int = #line
) throws {
    guard value == nil else {
        throw AssertionFailure(message: "\(message), got \(String(describing: value))", file: file, line: line)
    }
}

private func expectNotNil<T>(
    _ value: T?,
    _ message: String = "expected non-nil",
    file: String = #filePath,
    line: Int = #line
) throws -> T {
    guard let unwrapped = value else {
        throw AssertionFailure(message: message, file: file, line: line)
    }
    return unwrapped
}

private func expectThrowsError<T>(
    _ expression: () throws -> T,
    verify: ((Error) throws -> Void)? = nil,
    file: String = #filePath,
    line: Int = #line
) throws {
    do {
        _ = try expression()
    } catch {
        if let verify {
            try verify(error)
        }
        return
    }
    throw AssertionFailure(message: "expected error to be thrown, but succeeded", file: file, line: line)
}

// MARK: - Test Doubles & Sandbox Fixture

private final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: T

    init(_ value: T) {
        self.storage = value
    }

    func withLock<R>(_ body: (inout T) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&storage)
    }
}

private final class MockAppController: AppControllerProtocol, @unchecked Sendable {
    private let lock = NSLock()
    var running: Bool
    var helperOnlyRunning = false
    var quitError: Error?
    var quitLeavesProcessRunning = false
    var launchError: Error?
    var suggestedName: String?

    private(set) var quitCallCount = 0
    private(set) var launchCallArgs: [Bool] = []
    private(set) var activateCallCount = 0

    init(running: Bool = true) {
        self.running = running
    }

    func isAppRunning() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return running
    }

    func needsGracefulQuitBeforeMutation() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return running || helperOnlyRunning
    }

    func gracefulQuitApp() throws {
        lock.lock()
        quitCallCount += 1
        let err = quitError
        let keepRunning = quitLeavesProcessRunning
        if err == nil && !keepRunning {
            running = false
            helperOnlyRunning = false
        }
        lock.unlock()

        if let err {
            throw err
        }
    }

    func launchApp(activate: Bool) throws {
        lock.lock()
        launchCallArgs.append(activate)
        let err = launchError
        if err == nil {
            running = true
        }
        lock.unlock()

        if let err {
            throw err
        }
    }

    func activateApp() throws {
        lock.lock()
        activateCallCount += 1
        running = true
        lock.unlock()
    }

    func detectSuggestedSlotName() -> String? {
        lock.lock()
        defer { lock.unlock() }
        return suggestedName
    }
}

private final class TempSandbox {
    let tempRoot: URL
    let appSupportURL: URL
    let stateFileURL: URL
    let doubaoStateFileURL: URL
    let slotsMarkdownURL: URL
    let trashURL: URL
    let doubaoCacheURLs: [URL]

    init() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("qwenwork-switcher-tests-\(UUID().uuidString)", isDirectory: true)
        tempRoot = base
        appSupportURL = base.appendingPathComponent("Library/Application Support", isDirectory: true)
        stateFileURL = base.appendingPathComponent(".qwenwork-switcher/state.json", isDirectory: false)
        doubaoStateFileURL = base.appendingPathComponent(".qwenwork-switcher/doubao-state.json", isDirectory: false)
        slotsMarkdownURL = base.appendingPathComponent("slots.md", isDirectory: false)
        trashURL = base.appendingPathComponent("Trash", isDirectory: true)
        doubaoCacheURLs = AppSlotProfile.doubao.defaultCacheDirectoryURLs(homeDirectoryURL: base)

        try FileManager.default.createDirectory(at: appSupportURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: trashURL, withIntermediateDirectories: true)
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: tempRoot)
    }

    @discardableResult
    func createSlotDir(_ dirName: String, marker: String) throws -> URL {
        let dir = appSupportURL.appendingPathComponent(dirName, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let markerFile = dir.appendingPathComponent("account.txt")
        try marker.write(to: markerFile, atomically: true, encoding: .utf8)
        return dir
    }

    func createDoubaoCaches(marker: String = "cached-session") throws {
        for url in doubaoCacheURLs {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            let file = url.appendingPathComponent("cache.bin")
            try marker.write(to: file, atomically: true, encoding: .utf8)
        }
    }

    func readMarker(in dirName: String) throws -> String {
        let markerFile = appSupportURL
            .appendingPathComponent(dirName, isDirectory: true)
            .appendingPathComponent("account.txt")
        return try String(contentsOf: markerFile, encoding: .utf8)
    }

    func makeDirectoryManager(
        profile: AppSlotProfile = .qwenWork,
        cacheDirectoryURLs: [URL]? = nil,
        moveHandler: DirectoryMoveHandler? = nil
    ) -> SlotDirectoryManager {
        let localTrash = trashURL
        let resolvedCaches = cacheDirectoryURLs ?? (profile.kind == .doubao ? doubaoCacheURLs : [])
        return SlotDirectoryManager(
            profile: profile,
            appSupportURL: appSupportURL,
            cacheDirectoryURLs: resolvedCaches,
            moveHandler: moveHandler ?? { src, dst in
                try FileManager.default.moveItem(at: src, to: dst)
            },
            trashHandler: { url in
                let dst = localTrash.appendingPathComponent("\(url.lastPathComponent)-\(UUID().uuidString)")
                try FileManager.default.moveItem(at: url, to: dst)
            }
        )
    }

    func makeQwenService(
        controller: MockAppController = MockAppController(),
        moveHandler: DirectoryMoveHandler? = nil,
        useMarkdown: Bool = true
    ) -> SlotSwitcherService {
        let store = StateStore(
            profile: .qwenWork,
            stateFileURL: stateFileURL,
            slotsMarkdownURL: useMarkdown ? slotsMarkdownURL : nil
        )
        let manager = makeDirectoryManager(profile: .qwenWork, moveHandler: moveHandler)
        return SlotSwitcherService(
            profile: .qwenWork,
            stateStore: store,
            directoryManager: manager,
            appController: controller
        )
    }

    func makeDoubaoService(
        controller: MockAppController = MockAppController(),
        cacheDirectoryURLs: [URL]? = nil,
        moveHandler: DirectoryMoveHandler? = nil
    ) -> SlotSwitcherService {
        let store = StateStore(
            profile: .doubao,
            stateFileURL: doubaoStateFileURL,
            slotsMarkdownURL: nil
        )
        let manager = makeDirectoryManager(
            profile: .doubao,
            cacheDirectoryURLs: cacheDirectoryURLs,
            moveHandler: moveHandler
        )
        return SlotSwitcherService(
            profile: .doubao,
            stateStore: store,
            directoryManager: manager,
            appController: controller
        )
    }
}

// MARK: - 25 项全临时目录自动化单元测试

private let testCases: [(String, (TempSandbox) throws -> Void)] = [
    // --- 千问办公测试 ---
    ("解析 slots.md 与无障碍欢迎语 4 位尾号提取", { _ in
        let sampleMarkdown = """
        # 千问办公账号槽位记录
        - **当前活跃槽位**：`1002`（位于默认路径 `QwenWorkCN`，已启动）
        - **主力账号槽位**：`主力账号`（当前暂存目录：`QwenWorkCN.主力账号`）
        """
        let parsed = SlotsMarkdownParser.parse(markdown: sampleMarkdown)
        try expectEqual(parsed.activeSlot, "1002", "activeSlot")
        try expectEqual(parsed.primarySlot, "主力账号", "primarySlot")

        try expectEqual(
            SlotsMarkdownParser.extractSuggestedSlotName(from: ["千问办公", "下午好，1234", "任务中心"]),
            "1234"
        )
        try expectEqual(
            SlotsMarkdownParser.extractSuggestedSlotName(from: ["晚上好, 2003"]),
            "2003"
        )
        try expectNil(SlotsMarkdownParser.extractSuggestedSlotName(from: ["任务中心", "设置"]))
    }),

    ("千问办公首次初始化优先解析 slots.md 并持久化 state.json", { sandbox in
        let markdown = """
        - **当前活跃槽位**：`1002`（位于默认路径 `QwenWorkCN`）
        - **主力账号槽位**：`主力账号`（当前暂存目录：`QwenWorkCN.主力账号`）
        """
        try markdown.write(to: sandbox.slotsMarkdownURL, atomically: true, encoding: .utf8)

        let store = StateStore(profile: .qwenWork, stateFileURL: sandbox.stateFileURL, slotsMarkdownURL: sandbox.slotsMarkdownURL)
        let state = try store.loadOrInitialize(existingArchiveSlots: ["主力账号", "2003"])

        try expectEqual(state.activeSlot, "1002")
        try expectEqual(state.primarySlot, "主力账号")
        try expectEqual(state.pendingNewSlot, false)
        try expectTrue(FileManager.default.fileExists(atPath: sandbox.stateFileURL.path), "state.json should exist")

        let reloaded = try expectNotNil(try store.loadIfExists(), "reloaded state")
        try expectEqual(reloaded, state)
    }),

    ("千问办公缺少 slots.md 时安全回退通用槽位配置", { sandbox in
        let store = StateStore(profile: .qwenWork, stateFileURL: sandbox.stateFileURL, slotsMarkdownURL: sandbox.slotsMarkdownURL)
        let state = try store.loadOrInitialize(existingArchiveSlots: ["主力账号", "2003"])
        try expectEqual(state.activeSlot, "当前账号")
        try expectEqual(state.primarySlot, "主力账号")
        try expectEqual(state.pendingNewSlot, false)
    }),

    ("全新用户首次初始化默认生成通用主力槽位且豆包带 3 账号提示配置", { sandbox in
        try sandbox.createSlotDir("QwenWorkCN", marker: "fresh-qwen")
        try sandbox.createSlotDir("Doubao", marker: "fresh-doubao")

        let qwenSnap = try sandbox.makeQwenService(useMarkdown: false).refreshSnapshot()
        try expectEqual(qwenSnap.state.primarySlot, "主力账号")
        try expectEqual(qwenSnap.state.activeSlot, "主力账号")
        try expectEqual(qwenSnap.slots.map(\.name), ["主力账号"])
        try expectTrue(qwenSnap.slots[0].isPrimary && qwenSnap.slots[0].isActive, "fresh qwen slot should be primary & active")

        let doubaoSnap = try sandbox.makeDoubaoService().refreshSnapshot()
        try expectEqual(doubaoSnap.state.primarySlot, "主力账号")
        try expectEqual(doubaoSnap.state.activeSlot, "主力账号")
        try expectEqual(doubaoSnap.slots.map(\.name), ["主力账号"])
        try expectTrue(doubaoSnap.slots[0].isPrimary && doubaoSnap.slots[0].isActive, "fresh doubao slot should be primary & active")
        try expectEqual(AppSlotProfile.doubao.recommendedMaxAccounts, 3)
    }),

    ("千问办公账号列表排序保证主力账号置顶、其余按名称排序", { sandbox in
        try sandbox.createSlotDir("QwenWorkCN", marker: "active-data")
        try sandbox.createSlotDir("QwenWorkCN.主力账号", marker: "primary-data")
        try sandbox.createSlotDir("QwenWorkCN.2003", marker: "2003-data")
        try sandbox.createSlotDir("QwenWorkCN.1001", marker: "1001-data")

        let service = sandbox.makeQwenService(useMarkdown: false)
        let snapshot = try service.refreshSnapshot()

        try expectEqual(snapshot.slots.map(\.name), ["主力账号", "1001", "2003", "当前账号"])
        try expectTrue(snapshot.slots[0].isPrimary, "first item should be primary")
        try expectTrue(!snapshot.slots[0].isActive, "primary should not be active")
        try expectTrue(snapshot.slots.first(where: { $0.name == "当前账号" })?.isActive == true, "active slot should be marked active")
        try expectNil(snapshot.conflictWarning)
    }),

    ("千问办公切换账号原子交换目录并更新 state.json", { sandbox in
        try sandbox.createSlotDir("QwenWorkCN", marker: "account-current")
        try sandbox.createSlotDir("QwenWorkCN.主力账号", marker: "account-primary")
        try sandbox.createSlotDir("QwenWorkCN.2003", marker: "account-2003")

        let controller = MockAppController(running: true)
        let service = sandbox.makeQwenService(controller: controller, useMarkdown: false)

        let snapshot = try service.switchToSlot("2003")

        try expectEqual(controller.quitCallCount, 1)
        try expectEqual(controller.launchCallArgs, [true])
        try expectEqual(snapshot.state.activeSlot, "2003")
        try expectEqual(snapshot.state.pendingNewSlot, false)
        try expectEqual(try sandbox.readMarker(in: "QwenWorkCN"), "account-2003")
        try expectEqual(try sandbox.readMarker(in: "QwenWorkCN.当前账号"), "account-current")
        try expectEqual(try sandbox.readMarker(in: "QwenWorkCN.主力账号"), "account-primary")
        try expectTrue(
            !FileManager.default.fileExists(atPath: sandbox.appSupportURL.appendingPathComponent("QwenWorkCN.2003").path),
            "old target archive should have been moved to QwenWorkCN"
        )
    }),

    ("千问办公点击当前活跃账号仅激活应用不改目录", { sandbox in
        try sandbox.createSlotDir("QwenWorkCN", marker: "account-current")
        try sandbox.createSlotDir("QwenWorkCN.主力账号", marker: "account-primary")
        try sandbox.createSlotDir("QwenWorkCN.2003", marker: "account-2003")

        let controller = MockAppController(running: true)
        let service = sandbox.makeQwenService(controller: controller, useMarkdown: false)

        let snapshot = try service.switchToSlot("当前账号")

        try expectEqual(controller.quitCallCount, 0)
        try expectEqual(controller.activateCallCount, 1)
        try expectEqual(snapshot.state.activeSlot, "当前账号")
        try expectEqual(try sandbox.readMarker(in: "QwenWorkCN"), "account-current")
    }),

    ("进程未退出时严禁执行目录改名（千问办公）", { sandbox in
        try sandbox.createSlotDir("QwenWorkCN", marker: "account-current")
        try sandbox.createSlotDir("QwenWorkCN.主力账号", marker: "account-primary")
        try sandbox.createSlotDir("QwenWorkCN.2003", marker: "account-2003")

        let controller = MockAppController(running: true)
        controller.quitLeavesProcessRunning = true
        let service = sandbox.makeQwenService(controller: controller, useMarkdown: false)

        try expectThrowsError({ try service.switchToSlot("2003") }) { error in
            try expectEqual(error as? SwitcherError, .appStillRunning(appName: "千问办公"))
        }

        try expectEqual(try sandbox.readMarker(in: "QwenWorkCN"), "account-current")
        try expectEqual(try sandbox.readMarker(in: "QwenWorkCN.2003"), "account-2003")
        try expectTrue(
            !FileManager.default.fileExists(atPath: sandbox.appSupportURL.appendingPathComponent("QwenWorkCN.当前账号").path),
            "must not rename directory while app is running"
        )
    }),

    ("缺少辅助功能权限时安全中止且不改动任何目录", { sandbox in
        try sandbox.createSlotDir("QwenWorkCN", marker: "account-current")
        try sandbox.createSlotDir("QwenWorkCN.主力账号", marker: "account-primary")
        try sandbox.createSlotDir("QwenWorkCN.2003", marker: "account-2003")

        let controller = MockAppController(running: true)
        controller.quitError = SwitcherError.accessibilityPermissionDenied(appName: "千问办公")
        let service = sandbox.makeQwenService(controller: controller, useMarkdown: false)

        try expectThrowsError({ try service.switchToSlot("2003") }) { error in
            try expectEqual(error as? SwitcherError, .accessibilityPermissionDenied(appName: "千问办公"))
        }

        try expectEqual(try sandbox.readMarker(in: "QwenWorkCN"), "account-current")
        try expectEqual(try sandbox.readMarker(in: "QwenWorkCN.2003"), "account-2003")
    }),

    ("千问办公活跃槽位与归档同名冲突时前置拦截不关应用", { sandbox in
        try sandbox.createSlotDir("QwenWorkCN", marker: "active-dir")
        try sandbox.createSlotDir("QwenWorkCN.1002", marker: "conflicting-archive")
        try sandbox.createSlotDir("QwenWorkCN.主力账号", marker: "account-primary")
        try sandbox.createSlotDir("QwenWorkCN.2003", marker: "account-2003")

        let store = StateStore(profile: .qwenWork, stateFileURL: sandbox.stateFileURL)
        try store.save(SwitcherState(activeSlot: "1002", primarySlot: "主力账号", pendingNewSlot: false))

        let controller = MockAppController(running: true)
        let service = SlotSwitcherService(
            profile: .qwenWork,
            stateStore: store,
            directoryManager: sandbox.makeDirectoryManager(profile: .qwenWork),
            appController: controller
        )

        let snapshot = try service.refreshSnapshot()
        _ = try expectNotNil(snapshot.conflictWarning, "conflict warning expected")

        try expectThrowsError({ try service.switchToSlot("2003") }) { error in
            try expectEqual(
                error as? SwitcherError,
                .activeSlotConflictsWithArchive(slot: "1002", archiveDirectoryName: "QwenWorkCN.1002")
            )
        }
        try expectEqual(controller.quitCallCount, 0)
        try expectEqual(try sandbox.readMarker(in: "QwenWorkCN.1002"), "conflicting-archive")
    }),

    ("第二步改名失败时自动回滚第一步且不丢数据（千问办公）", { sandbox in
        try sandbox.createSlotDir("QwenWorkCN", marker: "account-current")
        try sandbox.createSlotDir("QwenWorkCN.主力账号", marker: "account-primary")
        try sandbox.createSlotDir("QwenWorkCN.2003", marker: "account-2003")

        let moveAttempts = LockedBox(0)
        let failingMover: DirectoryMoveHandler = { src, dst in
            let currentAttempt = moveAttempts.withLock { value in
                value += 1
                return value
            }
            if currentAttempt == 2 {
                throw NSError(domain: "TestError", code: 42, userInfo: [NSLocalizedDescriptionKey: "simulated failure"])
            }
            try FileManager.default.moveItem(at: src, to: dst)
        }

        let controller = MockAppController(running: true)
        let service = sandbox.makeQwenService(controller: controller, moveHandler: failingMover, useMarkdown: false)

        try expectThrowsError({ try service.switchToSlot("2003") })

        try expectEqual(try sandbox.readMarker(in: "QwenWorkCN"), "account-current")
        try expectEqual(try sandbox.readMarker(in: "QwenWorkCN.2003"), "account-2003")
        try expectTrue(
            !FileManager.default.fileExists(atPath: sandbox.appSupportURL.appendingPathComponent("QwenWorkCN.当前账号").path),
            "first rename should have been rolled back"
        )
    }),

    ("千问办公新增账号登录与命名保存完整流程", { sandbox in
        try sandbox.createSlotDir("QwenWorkCN", marker: "account-current")
        try sandbox.createSlotDir("QwenWorkCN.主力账号", marker: "account-primary")
        try sandbox.createSlotDir("QwenWorkCN.2003", marker: "account-2003")

        let controller = MockAppController(running: true)
        controller.suggestedName = "5678"
        let service = sandbox.makeQwenService(controller: controller, useMarkdown: false)

        let pendingSnapshot = try service.beginAddNewAccount()
        try expectEqual(pendingSnapshot.state.pendingNewSlot, true)
        try expectEqual(pendingSnapshot.state.activeSlot, SwitcherConstants.pendingNewSlotSentinel)
        try expectEqual(pendingSnapshot.statusBarTitle, "新账号")
        try expectEqual(try sandbox.readMarker(in: "QwenWorkCN.当前账号"), "account-current")
        try expectTrue(
            !FileManager.default.fileExists(atPath: sandbox.appSupportURL.appendingPathComponent("QwenWorkCN").path),
            "QwenWorkCN should not exist before fresh login"
        )
        try expectEqual(controller.launchCallArgs, [true])

        try expectThrowsError({ try service.switchToSlot("2003") }) { error in
            try expectEqual(error as? SwitcherError, .alreadyPendingNewSlot(appName: "千问办公"))
        }

        try sandbox.createSlotDir("QwenWorkCN", marker: "account-5678")

        try expectThrowsError({ try service.savePendingNewAccount(named: "2003") }) { error in
            try expectEqual(error as? SwitcherError, .slotAlreadyExists("2003"))
        }

        try expectEqual(service.suggestNewSlotName(), "5678")
        let savedSnapshot = try service.savePendingNewAccount(named: "5678")
        try expectEqual(savedSnapshot.state.pendingNewSlot, false)
        try expectEqual(savedSnapshot.state.activeSlot, "5678")
        try expectEqual(savedSnapshot.statusBarTitle, "5678")
        try expectEqual(savedSnapshot.slots.map(\.name), ["主力账号", "2003", "5678", "当前账号"])
    }),

    ("千问办公放弃新增账号移入回收站并恢复主力账号", { sandbox in
        try sandbox.createSlotDir("QwenWorkCN", marker: "account-current")
        try sandbox.createSlotDir("QwenWorkCN.主力账号", marker: "account-primary")
        try sandbox.createSlotDir("QwenWorkCN.2003", marker: "account-2003")

        let controller = MockAppController(running: true)
        let service = sandbox.makeQwenService(controller: controller, useMarkdown: false)

        _ = try service.beginAddNewAccount()
        try sandbox.createSlotDir("QwenWorkCN", marker: "unlogged-temp")

        let restoredSnapshot = try service.discardPendingNewAccount()
        try expectEqual(restoredSnapshot.state.pendingNewSlot, false)
        try expectEqual(restoredSnapshot.state.activeSlot, "主力账号")
        try expectEqual(try sandbox.readMarker(in: "QwenWorkCN"), "account-primary")
        try expectEqual(try sandbox.readMarker(in: "QwenWorkCN.当前账号"), "account-current")
        try expectTrue(
            !FileManager.default.fileExists(atPath: sandbox.appSupportURL.appendingPathComponent("QwenWorkCN.主力账号").path),
            "primary archive should have been restored"
        )

        let trashedContents = try FileManager.default.contentsOfDirectory(atPath: sandbox.trashURL.path)
        try expectEqual(trashedContents.count, 1)
    }),

    ("槽位名合法性校验（含手机号、中文与非法路径拦截）", { _ in
        try expectEqual(try SlotNameValidator.validate("  1002  "), "1002")
        try expectEqual(try SlotNameValidator.validate("13800000001"), "13800000001")
        try expectEqual(try SlotNameValidator.validate("主力账号"), "主力账号")
        try expectThrowsError({ try SlotNameValidator.validate("   ") })
        try expectThrowsError({ try SlotNameValidator.validate("../bad") })
        try expectThrowsError({ try SlotNameValidator.validate("a/b") })
        try expectThrowsError({ try SlotNameValidator.validate(".hidden") })
        try expectThrowsError({ try SlotNameValidator.validate(SwitcherConstants.pendingNewSlotSentinel) })
    }),

    ("开机自启 LaunchAgent 写入与卸载", { sandbox in
        let plistURL = sandbox.tempRoot.appendingPathComponent("LaunchAgents/com.qwenwork.switcher.plist")
        let recordedCommands = LockedBox<[[String]]>([])

        let manager = LaunchAgentManager(
            label: "com.qwenwork.switcher",
            plistURL: plistURL,
            executablePath: "/Applications/QwenWorkSwitcher.app/Contents/MacOS/QwenWorkSwitcher",
            uid: 501,
            runLaunchctl: { args in
                recordedCommands.withLock { $0.append(args) }
                return 0
            }
        )

        try expectEqual(manager.isEnabled(), false)

        try manager.setEnabled(true)
        try expectEqual(manager.isEnabled(), true)

        let data = try Data(contentsOf: plistURL)
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        try expectEqual(plist?["Label"] as? String, "com.qwenwork.switcher")
        try expectEqual(
            plist?["ProgramArguments"] as? [String],
            ["/Applications/QwenWorkSwitcher.app/Contents/MacOS/QwenWorkSwitcher"]
        )
        try expectEqual(plist?["RunAtLoad"] as? Bool, true)
        try expectTrue(
            recordedCommands.withLock { $0.contains(["bootstrap", "gui/501", plistURL.path]) },
            "launchctl bootstrap should be invoked"
        )

        try manager.setEnabled(false)
        try expectEqual(manager.isEnabled(), false)
        try expectTrue(!FileManager.default.fileExists(atPath: plistURL.path), "plist should be removed")
        try expectTrue(
            recordedCommands.withLock { $0.contains(["bootout", "gui/501/com.qwenwork.switcher"]) },
            "launchctl bootout should be invoked"
        )
    }),

    // --- 豆包桌面端专项测试 ---
    ("豆包目录扫描严格过滤 doubao_cli 与非槽位目录", { sandbox in
        try sandbox.createSlotDir("Doubao", marker: "active-new")
        try sandbox.createSlotDir("Doubao.13800000001", marker: "primary-doubao")
        try sandbox.createSlotDir("Doubao.13800000002", marker: "second-doubao")
        try sandbox.createSlotDir("doubao_cli", marker: "cli-must-not-touch")
        try sandbox.createSlotDir("Doubao_other", marker: "other-prefix")
        try sandbox.createSlotDir("DoubaoBackup", marker: "backup-dir")
        try sandbox.createSlotDir("Doubao..hidden", marker: "hidden-slot")
        try sandbox.createSlotDir("QwenWorkCN.1002", marker: "qwen-slot")
        // 普通文件也不应被当作槽位目录
        let fakeFile = sandbox.appSupportURL.appendingPathComponent("Doubao.notadir")
        try "file".write(to: fakeFile, atomically: true, encoding: .utf8)

        let manager = sandbox.makeDirectoryManager(profile: .doubao)
        let archived = try manager.listArchivedSlots()

        try expectEqual(archived, ["13800000001", "13800000002"])
        try expectEqual(try sandbox.readMarker(in: "doubao_cli"), "cli-must-not-touch")
    }),

    ("豆包已有 doubao-state.json（含 pendingNewSlot 与 null 兼容）原样读取不破坏", { sandbox in
        try sandbox.createSlotDir("Doubao", marker: "logging-in-3rd")
        try sandbox.createSlotDir("Doubao.13800000001", marker: "primary-doubao")
        try sandbox.createSlotDir("Doubao.13800000002", marker: "second-doubao")
        try sandbox.createSlotDir("doubao_cli", marker: "cli-safe")

        let rawJSON = """
        {
          "activeSlot": "__pending_new__",
          "pendingNewSlot": true,
          "primarySlot": "13800000001",
          "updatedAt": "2026-12-15T10:02:10Z"
        }
        """
        try FileManager.default.createDirectory(
            at: sandbox.doubaoStateFileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try rawJSON.write(to: sandbox.doubaoStateFileURL, atomically: true, encoding: .utf8)

        let service = sandbox.makeDoubaoService(controller: MockAppController(running: true))
        let snapshot = try service.refreshSnapshot()

        try expectTrue(snapshot.isConfigured, "doubao should be configured")
        try expectEqual(snapshot.state.pendingNewSlot, true)
        try expectEqual(snapshot.state.activeSlot, "__pending_new__")
        try expectEqual(snapshot.state.primarySlot, "13800000001")
        try expectEqual(snapshot.statusBarTitle, "新账号")
        try expectEqual(snapshot.slots.map(\.name), ["13800000001", "13800000002"])
        try expectTrue(snapshot.slots[0].isPrimary, "13800000001 should be primary")
        try expectTrue(!snapshot.slots[0].isActive, "no archived slot active while pending")

        // 确认 refreshSnapshot 未修改原 doubao-state.json 文件内容
        let afterContent = try String(contentsOf: sandbox.doubaoStateFileURL, encoding: .utf8)
        try expectEqual(afterContent, rawJSON, "existing doubao-state.json must not be modified")

        // 额外验证 activeSlot 为 null + pendingNewSlot: true 的容错解码
        let nullActiveJSON = """
        {
          "activeSlot": null,
          "pendingNewSlot": true,
          "primarySlot": "13800000001",
          "updatedAt": "2026-12-15T10:02:10Z"
        }
        """
        let decoded = try JSONDecoder().decode(SwitcherState.self, from: Data(nullActiveJSON.utf8))
        try expectEqual(decoded.activeSlot, SwitcherConstants.pendingNewSlotSentinel)
        try expectEqual(decoded.pendingNewSlot, true)
    }),

    ("豆包未配置时不强行写 doubao-state.json，有目录时安全初始化", { sandbox in
        let service = sandbox.makeDoubaoService(controller: MockAppController(running: false))
        let emptySnapshot = try service.refreshSnapshot()
        try expectEqual(emptySnapshot.isConfigured, false)
        try expectTrue(
            !FileManager.default.fileExists(atPath: sandbox.doubaoStateFileURL.path),
            "should not create doubao-state.json when unconfigured"
        )

        // 出现真实 Doubao 与归档目录后，再刷新可安全初始化
        try sandbox.createSlotDir("Doubao", marker: "current-session")
        try sandbox.createSlotDir("Doubao.13800000001", marker: "primary-session")
        let configuredSnapshot = try service.refreshSnapshot()
        try expectEqual(configuredSnapshot.isConfigured, true)
        try expectEqual(configuredSnapshot.state.primarySlot, "13800000001")
        try expectEqual(configuredSnapshot.state.activeSlot, "当前账号")
        try expectTrue(
            FileManager.default.fileExists(atPath: sandbox.doubaoStateFileURL.path),
            "doubao-state.json should be initialized once directories exist"
        )
    }),

    ("豆包切号原子交换目录、同步清理 3 个外层缓存且零干扰 doubao_cli", { sandbox in
        try sandbox.createSlotDir("Doubao", marker: "doubao-13800000001")
        try sandbox.createSlotDir("Doubao.13800000002", marker: "doubao-13800000002")
        try sandbox.createSlotDir("doubao_cli", marker: "cli-intact")
        try sandbox.createDoubaoCaches(marker: "old-account-cache")

        let store = StateStore(profile: .doubao, stateFileURL: sandbox.doubaoStateFileURL)
        try store.save(SwitcherState(activeSlot: "13800000001", primarySlot: "13800000001", pendingNewSlot: false))

        let controller = MockAppController(running: true)
        let service = sandbox.makeDoubaoService(controller: controller)

        let snapshot = try service.switchToSlot("13800000002")

        try expectEqual(controller.quitCallCount, 1)
        try expectEqual(controller.launchCallArgs, [true])
        try expectEqual(snapshot.state.activeSlot, "13800000002")
        try expectEqual(try sandbox.readMarker(in: "Doubao"), "doubao-13800000002")
        try expectEqual(try sandbox.readMarker(in: "Doubao.13800000001"), "doubao-13800000001")
        try expectEqual(try sandbox.readMarker(in: "doubao_cli"), "cli-intact")
        try expectTrue(
            !FileManager.default.fileExists(atPath: sandbox.appSupportURL.appendingPathComponent("Doubao.13800000002").path),
            "target archive should have moved into Doubao"
        )

        // 3 个外层缓存目录应已全部清理
        for cacheURL in sandbox.doubaoCacheURLs {
            try expectTrue(
                !FileManager.default.fileExists(atPath: cacheURL.path),
                "cache directory should be removed: \(cacheURL.path)"
            )
        }
    }),

    ("豆包新增账号、手机号命名保存与放弃新增恢复主力完整流程（含缓存清理与冲突回滚）", { sandbox in
        try sandbox.createSlotDir("Doubao", marker: "doubao-13800000001")
        try sandbox.createSlotDir("Doubao.13800000002", marker: "doubao-13800000002")
        try sandbox.createSlotDir("doubao_cli", marker: "cli-intact")
        try sandbox.createDoubaoCaches(marker: "before-new-login")

        let store = StateStore(profile: .doubao, stateFileURL: sandbox.doubaoStateFileURL)
        try store.save(SwitcherState(activeSlot: "13800000001", primarySlot: "13800000001", pendingNewSlot: false))

        let controller = MockAppController(running: true)
        let service = sandbox.makeDoubaoService(controller: controller)

        // 1. 开始新增登录 -> 归档当前并清理外层缓存
        let pending = try service.beginAddNewAccount()
        try expectEqual(pending.state.pendingNewSlot, true)
        try expectEqual(pending.state.activeSlot, SwitcherConstants.pendingNewSlotSentinel)
        try expectEqual(try sandbox.readMarker(in: "Doubao.13800000001"), "doubao-13800000001")
        try expectTrue(
            !FileManager.default.fileExists(atPath: sandbox.appSupportURL.appendingPathComponent("Doubao").path),
            "Doubao active dir should be absent before fresh login"
        )
        for cacheURL in sandbox.doubaoCacheURLs {
            try expectTrue(!FileManager.default.fileExists(atPath: cacheURL.path), "caches must be cleaned on beginAdd")
        }

        // 2. 模拟登录第 3 个手机号账号并保存命名
        try sandbox.createSlotDir("Doubao", marker: "doubao-13800000003")
        try expectThrowsError({ try service.savePendingNewAccount(named: "13800000002") }) { error in
            try expectEqual(error as? SwitcherError, .slotAlreadyExists("13800000002"))
        }
        let saved = try service.savePendingNewAccount(named: "13800000003")
        try expectEqual(saved.state.pendingNewSlot, false)
        try expectEqual(saved.state.activeSlot, "13800000003")
        try expectEqual(saved.slots.map(\.name), ["13800000001", "13800000002", "13800000003"])

        // 3. 再次开启新增登录，随后放弃新增并恢复主力 13800000001
        _ = try service.beginAddNewAccount()
        try sandbox.createSlotDir("Doubao", marker: "abandoned-temp")
        try sandbox.createDoubaoCaches(marker: "abandoned-cache")

        let restored = try service.discardPendingNewAccount()
        try expectEqual(restored.state.pendingNewSlot, false)
        try expectEqual(restored.state.activeSlot, "13800000001")
        try expectEqual(try sandbox.readMarker(in: "Doubao"), "doubao-13800000001")
        try expectEqual(try sandbox.readMarker(in: "Doubao.13800000003"), "doubao-13800000003")
        try expectEqual(try sandbox.readMarker(in: "doubao_cli"), "cli-intact")
        for cacheURL in sandbox.doubaoCacheURLs {
            try expectTrue(!FileManager.default.fileExists(atPath: cacheURL.path), "caches must be cleaned on discard")
        }
    }),

    ("豆包冲突保护与第二步改名失败自动回滚（回滚时保留外层缓存不误清）", { sandbox in
        try sandbox.createSlotDir("Doubao", marker: "doubao-13800000001")
        try sandbox.createSlotDir("Doubao.13800000001", marker: "conflict-archive")
        try sandbox.createSlotDir("Doubao.13800000002", marker: "doubao-13800000002")
        try sandbox.createDoubaoCaches(marker: "keep-on-failure")

        let store = StateStore(profile: .doubao, stateFileURL: sandbox.doubaoStateFileURL)
        try store.save(SwitcherState(activeSlot: "13800000001", primarySlot: "13800000001", pendingNewSlot: false))

        let conflictController = MockAppController(running: true)
        let conflictService = sandbox.makeDoubaoService(controller: conflictController)
        try expectThrowsError({ try conflictService.switchToSlot("13800000002") }) { error in
            try expectEqual(
                error as? SwitcherError,
                .activeSlotConflictsWithArchive(slot: "13800000001", archiveDirectoryName: "Doubao.13800000001")
            )
        }
        try expectEqual(conflictController.quitCallCount, 0)

        // 移除冲突归档后模拟第二步改名失败 -> 自动回滚且不清理外层缓存
        try FileManager.default.removeItem(at: sandbox.appSupportURL.appendingPathComponent("Doubao.13800000001"))
        let attempts = LockedBox(0)
        let failingMover: DirectoryMoveHandler = { src, dst in
            let step = attempts.withLock { v in
                v += 1
                return v
            }
            if step == 2 {
                throw NSError(domain: "DoubaoTest", code: 99, userInfo: [NSLocalizedDescriptionKey: "simulated step2 failure"])
            }
            try FileManager.default.moveItem(at: src, to: dst)
        }
        let rollbackService = sandbox.makeDoubaoService(controller: MockAppController(running: true), moveHandler: failingMover)
        try expectThrowsError({ try rollbackService.switchToSlot("13800000002") })

        try expectEqual(try sandbox.readMarker(in: "Doubao"), "doubao-13800000001")
        try expectEqual(try sandbox.readMarker(in: "Doubao.13800000002"), "doubao-13800000002")
        for cacheURL in sandbox.doubaoCacheURLs {
            try expectTrue(FileManager.default.fileExists(atPath: cacheURL.path), "caches should remain intact on rollback")
        }
    }),

    ("豆包外层缓存安全护栏禁止误删 Application Support 或 doubao_cli", { sandbox in
        let cliDir = try sandbox.createSlotDir("doubao_cli", marker: "cli-protected")
        let dotDoubao = sandbox.tempRoot.appendingPathComponent(".doubao", isDirectory: true)
        try FileManager.default.createDirectory(at: dotDoubao, withIntermediateDirectories: true)

        let dangerousManager1 = sandbox.makeDirectoryManager(profile: .doubao, cacheDirectoryURLs: [cliDir])
        try expectThrowsError({ _ = try dangerousManager1.clearExternalCaches() })
        try expectEqual(try sandbox.readMarker(in: "doubao_cli"), "cli-protected")

        let dangerousManager2 = sandbox.makeDirectoryManager(profile: .doubao, cacheDirectoryURLs: [dotDoubao])
        try expectThrowsError({ _ = try dangerousManager2.clearExternalCaches() })
        try expectTrue(FileManager.default.fileExists(atPath: dotDoubao.path), ".doubao must never be deleted")
    }),

    ("豆包仅常驻菜单栏助手运行时切号前仍会先执行优雅退出", { sandbox in
        try sandbox.createSlotDir("Doubao", marker: "doubao-13800000001")
        try sandbox.createSlotDir("Doubao.13800000002", marker: "doubao-13800000002")

        let store = StateStore(profile: .doubao, stateFileURL: sandbox.doubaoStateFileURL)
        try store.save(SwitcherState(activeSlot: "13800000001", primarySlot: "13800000001", pendingNewSlot: false))

        let controller = MockAppController(running: false)
        controller.helperOnlyRunning = true
        let service = sandbox.makeDoubaoService(controller: controller)

        _ = try service.switchToSlot("13800000002")
        try expectEqual(controller.quitCallCount, 1, "must invoke gracefulQuit when menu bar helper is running")
        try expectEqual(try sandbox.readMarker(in: "Doubao"), "doubao-13800000002")
    }),

    ("DoubaoProcessMatcher 精准匹配主进程与 Helpers/豆包.app 且严禁误命中 doubao_cli", { _ in
        let mainCmd = "/Applications/Doubao.app/Contents/MacOS/Doubao --force-renderer-accessibility"
        let browserCmd = "/Applications/Doubao.app/Contents/Helpers/Doubao Browser.app/Contents/MacOS/Doubao Browser --saman-from-chat=12568"
        let helperCmd = "/Applications/Doubao.app/Contents/Helpers/豆包.app/Contents/MacOS/豆包"
        let cliCmd1 = "/usr/local/bin/doubao_cli serve"
        let cliCmd2 = "/opt/homebrew/bin/python3 /var/tmp/demo/Library/Application Support/doubao_cli/run.py"
        let randomCmd = "/usr/bin/curl https://www.doubao.com/"

        try expectTrue(DoubaoProcessMatcher.isMainOrBrowserProcess(command: mainCmd), "should match main process")
        try expectTrue(DoubaoProcessMatcher.isMainOrBrowserProcess(command: browserCmd), "should match browser helper")
        try expectTrue(!DoubaoProcessMatcher.isMainOrBrowserProcess(command: helperCmd), "menu bar helper is distinct")
        try expectTrue(!DoubaoProcessMatcher.isMainOrBrowserProcess(command: cliCmd1), "must not match doubao_cli")
        try expectTrue(!DoubaoProcessMatcher.isMainOrBrowserProcess(command: cliCmd2), "must not match doubao_cli python")
        try expectTrue(!DoubaoProcessMatcher.isMainOrBrowserProcess(command: randomCmd), "must not match curl")

        try expectTrue(DoubaoProcessMatcher.isMenuBarHelperProcess(command: helperCmd), "should match menu bar helper")
        try expectTrue(!DoubaoProcessMatcher.isMenuBarHelperProcess(command: mainCmd), "main is not menu bar helper")
        try expectTrue(!DoubaoProcessMatcher.isMenuBarHelperProcess(command: browserCmd), "browser is not menu bar helper")
        try expectTrue(!DoubaoProcessMatcher.isMenuBarHelperProcess(command: cliCmd1), "must NEVER match doubao_cli")
        try expectTrue(!DoubaoProcessMatcher.isMenuBarHelperProcess(command: cliCmd2), "must NEVER match doubao_cli")
    }),

    ("MenuBarTitleFormatter 极简纯图标空标题、图标切换与多行悬停提示", { _ in
        let qwenSnap = SwitcherSnapshot(
            profile: .qwenWork,
            state: SwitcherState(activeSlot: "主力账号", primarySlot: "主力账号", pendingNewSlot: false),
            slots: [],
            isAppRunning: true,
            isConfigured: true
        )
        let doubaoPhoneSnap = SwitcherSnapshot(
            profile: .doubao,
            state: SwitcherState(activeSlot: "13800000001", primarySlot: "13800000001", pendingNewSlot: false),
            slots: [],
            isAppRunning: false,
            isConfigured: true
        )
        let doubaoPendingSnap = SwitcherSnapshot(
            profile: .doubao,
            state: SwitcherState(activeSlot: "__pending_new__", primarySlot: "13800000001", pendingNewSlot: true),
            slots: [],
            isAppRunning: true,
            isConfigured: true
        )
        let unconfiguredDoubao = SwitcherSnapshot(
            profile: .doubao,
            state: SwitcherState(activeSlot: "主力账号", primarySlot: "主力账号", pendingNewSlot: false),
            slots: [],
            isAppRunning: false,
            isConfigured: false
        )

        // 任何状态下顶部状态栏均保持极简纯图标，绝不向 button.title 拼接账号文字或切号长文案
        try expectEqual(
            MenuBarTitleFormatter.statusBarTitle(qwen: qwenSnap, doubao: doubaoPhoneSnap, isBusy: false),
            ""
        )
        try expectEqual(
            MenuBarTitleFormatter.statusBarTitle(qwen: qwenSnap, doubao: doubaoPendingSnap, isBusy: false),
            ""
        )
        try expectEqual(
            MenuBarTitleFormatter.statusBarTitle(qwen: qwenSnap, doubao: unconfiguredDoubao, isBusy: false),
            ""
        )
        try expectEqual(
            MenuBarTitleFormatter.statusBarTitle(qwen: nil, doubao: nil, isBusy: false),
            ""
        )
        try expectEqual(
            MenuBarTitleFormatter.statusBarTitle(qwen: qwenSnap, doubao: doubaoPhoneSnap, isBusy: true),
            ""
        )

        // 空闲与切换中图标区分
        try expectEqual(MenuBarTitleFormatter.statusBarSymbolName(isBusy: false), "person.2.circle")
        try expectEqual(MenuBarTitleFormatter.statusBarSymbolName(isBusy: true), "arrow.triangle.2.circlepath")

        // 双应用已配置：多行清晰展示完整账号名与运行状态
        let dualTip = MenuBarTitleFormatter.statusBarToolTip(
            qwen: qwenSnap,
            doubao: doubaoPhoneSnap,
            isBusy: false,
            busyMessage: nil
        )
        try expectEqual(dualTip, "千问办公：主力账号（运行中）\n豆包桌面端：13800000001（未运行）")

        // 待命名新账号与单应用未配置
        let pendingTip = MenuBarTitleFormatter.statusBarToolTip(
            qwen: qwenSnap,
            doubao: doubaoPendingSnap,
            isBusy: false,
            busyMessage: nil
        )
        try expectEqual(pendingTip, "千问办公：主力账号（运行中）\n豆包桌面端：新账号（运行中）")

        let singleTip = MenuBarTitleFormatter.statusBarToolTip(
            qwen: qwenSnap,
            doubao: unconfiguredDoubao,
            isBusy: false,
            busyMessage: nil
        )
        try expectEqual(singleTip, "千问办公：主力账号（运行中）")

        let emptyTip = MenuBarTitleFormatter.statusBarToolTip(
            qwen: nil,
            doubao: unconfiguredDoubao,
            isBusy: false,
            busyMessage: nil
        )
        try expectEqual(emptyTip, "多账号切号小工具（千问办公 / 豆包桌面端）")

        // 切号进行中：优先展示具体切换文案，空文案回退默认提示
        let busyTip = MenuBarTitleFormatter.statusBarToolTip(
            qwen: qwenSnap,
            doubao: doubaoPhoneSnap,
            isBusy: true,
            busyMessage: "正在切换豆包桌面端到账号 13800000001…"
        )
        try expectEqual(busyTip, "正在切换豆包桌面端到账号 13800000001…")

        let defaultBusyTip = MenuBarTitleFormatter.statusBarToolTip(
            qwen: qwenSnap,
            doubao: doubaoPhoneSnap,
            isBusy: true,
            busyMessage: "   "
        )
        try expectEqual(defaultBusyTip, "正在切换账号…")
    }),
]

// MARK: - Runner

var passed = 0
var failed = 0

print("开始执行 QwenWorkSwitcherCore 自动化单元测试（共 \(testCases.count) 项，全基于临时目录）...")
for (index, (name, body)) in testCases.enumerated() {
    do {
        let sandbox = try TempSandbox()
        defer { sandbox.cleanup() }
        try body(sandbox)
        passed += 1
        print("  [PASS] (\(index + 1)/\(testCases.count)) \(name)")
    } catch {
        failed += 1
        fputs("  [FAIL] (\(index + 1)/\(testCases.count)) \(name): \(error)\n", stderr)
    }
}

print("测试汇总：通过 \(passed)/\(testCases.count)，失败 \(failed)")
if failed > 0 {
    exit(1)
}
