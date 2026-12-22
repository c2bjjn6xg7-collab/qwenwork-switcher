import Foundation

public enum ManagedAppKind: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case qwenWork
    case doubao
}

public enum SwitcherConstants {
    public static let pendingNewSlotSentinel = "__pending_new__"

    // 千问办公
    public static let qwenWorkBundleIdentifier = "cn.qwenwork.desktop.mac"
    public static let qwenWorkAppPath = "/Applications/QwenWorkCN.app"
    public static let activeDirectoryName = "QwenWorkCN"
    public static let archiveDirectoryPrefix = "QwenWorkCN."
    public static let defaultPrimarySlot = "主力账号"
    public static let defaultFallbackActiveSlot = "主力账号"
    public static let doubaoRecommendedMaxAccounts = 3

    // 豆包桌面端
    public static let doubaoBundleIdentifier = "com.bot.pc.doubao"
    public static let doubaoAppPath = "/Applications/Doubao.app"
    public static let doubaoMainExecutablePath = "/Applications/Doubao.app/Contents/MacOS/Doubao"
    public static let doubaoMenuBarHelperPathPrefix = "/Applications/Doubao.app/Contents/Helpers/豆包.app"
    public static let doubaoBrowserAppPathPrefix = "/Applications/Doubao.app/Contents/Helpers/Doubao Browser.app"
    public static let doubaoActiveDirectoryName = "Doubao"
    public static let doubaoArchiveDirectoryPrefix = "Doubao."
    public static let doubaoStateFileName = "doubao-state.json"
    public static let doubaoCheckInURLString = "https://www.doubao.com/pc/agent-explore?enter_method=fixed_entry"
    public static let doubaoCacheRelativePaths: [String] = [
        "Library/Caches/Doubao",
        "Library/Caches/com.bot.pc.doubao.browser",
        "Library/HTTPStorages/com.bot.pc.doubao.browser",
    ]

    // 共享配置
    public static let launchAgentLabel = "com.qwenwork.switcher"
    public static let installedAppExecutablePath = "/Applications/QwenWorkSwitcher.app/Contents/MacOS/QwenWorkSwitcher"
    public static let stateDirectoryName = ".qwenwork-switcher"
    public static let stateFileName = "state.json"
}

public struct AppSlotProfile: Equatable, Sendable {
    public let kind: ManagedAppKind
    public let displayName: String
    public let shortDisplayName: String
    public let bundleIdentifier: String
    public let appPath: String
    public let activeDirectoryName: String
    public let archiveDirectoryPrefix: String
    public let stateFileName: String
    public let defaultPrimarySlot: String?
    public let defaultFallbackActiveSlot: String
    public let cacheCleanupRelativePaths: [String]
    public let slotNamePlaceholder: String
    public let slotNamePromptHint: String
    public let quickLinkTitle: String?
    public let quickLinkURLString: String?
    public let recommendedMaxAccounts: Int?

    public init(
        kind: ManagedAppKind,
        displayName: String,
        shortDisplayName: String,
        bundleIdentifier: String,
        appPath: String,
        activeDirectoryName: String,
        archiveDirectoryPrefix: String,
        stateFileName: String,
        defaultPrimarySlot: String?,
        defaultFallbackActiveSlot: String,
        cacheCleanupRelativePaths: [String],
        slotNamePlaceholder: String,
        slotNamePromptHint: String,
        quickLinkTitle: String? = nil,
        quickLinkURLString: String? = nil,
        recommendedMaxAccounts: Int? = nil
    ) {
        self.kind = kind
        self.displayName = displayName
        self.shortDisplayName = shortDisplayName
        self.bundleIdentifier = bundleIdentifier
        self.appPath = appPath
        self.activeDirectoryName = activeDirectoryName
        self.archiveDirectoryPrefix = archiveDirectoryPrefix
        self.stateFileName = stateFileName
        self.defaultPrimarySlot = defaultPrimarySlot
        self.defaultFallbackActiveSlot = defaultFallbackActiveSlot
        self.cacheCleanupRelativePaths = cacheCleanupRelativePaths
        self.slotNamePlaceholder = slotNamePlaceholder
        self.slotNamePromptHint = slotNamePromptHint
        self.quickLinkTitle = quickLinkTitle
        self.quickLinkURLString = quickLinkURLString
        self.recommendedMaxAccounts = recommendedMaxAccounts
    }

    public static let qwenWork = AppSlotProfile(
        kind: .qwenWork,
        displayName: "千问办公",
        shortDisplayName: "千问",
        bundleIdentifier: SwitcherConstants.qwenWorkBundleIdentifier,
        appPath: SwitcherConstants.qwenWorkAppPath,
        activeDirectoryName: SwitcherConstants.activeDirectoryName,
        archiveDirectoryPrefix: SwitcherConstants.archiveDirectoryPrefix,
        stateFileName: SwitcherConstants.stateFileName,
        defaultPrimarySlot: SwitcherConstants.defaultPrimarySlot,
        defaultFallbackActiveSlot: SwitcherConstants.defaultFallbackActiveSlot,
        cacheCleanupRelativePaths: [],
        slotNamePlaceholder: "例如：账号2 或 1234",
        slotNamePromptHint: "请输入千问办公新账号的槽位名称（推荐使用手机号后四位或简洁昵称，例如 账号2 或 1234）："
    )

    public static let doubao = AppSlotProfile(
        kind: .doubao,
        displayName: "豆包桌面端",
        shortDisplayName: "豆包",
        bundleIdentifier: SwitcherConstants.doubaoBundleIdentifier,
        appPath: SwitcherConstants.doubaoAppPath,
        activeDirectoryName: SwitcherConstants.doubaoActiveDirectoryName,
        archiveDirectoryPrefix: SwitcherConstants.doubaoArchiveDirectoryPrefix,
        stateFileName: SwitcherConstants.doubaoStateFileName,
        defaultPrimarySlot: nil,
        defaultFallbackActiveSlot: "主力账号",
        cacheCleanupRelativePaths: SwitcherConstants.doubaoCacheRelativePaths,
        slotNamePlaceholder: "例如：13800138000 或 小号1",
        slotNamePromptHint: "请输入豆包新账号的槽位名称（推荐使用手机号或自定义简称，例如 小号1；单机建议不超过 3 个账号）：",
        quickLinkTitle: "打开豆包每日签到页",
        quickLinkURLString: SwitcherConstants.doubaoCheckInURLString,
        recommendedMaxAccounts: SwitcherConstants.doubaoRecommendedMaxAccounts
    )

    public func defaultCacheDirectoryURLs(
        homeDirectoryURL: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [URL] {
        cacheCleanupRelativePaths.map { relativePath in
            homeDirectoryURL.appendingPathComponent(relativePath, isDirectory: true)
        }
    }
}

public struct SwitcherState: Codable, Equatable, Sendable {
    public var activeSlot: String
    public var primarySlot: String
    public var pendingNewSlot: Bool
    public var updatedAt: String

    private enum CodingKeys: String, CodingKey {
        case activeSlot
        case primarySlot
        case pendingNewSlot
        case updatedAt
    }

    public init(
        activeSlot: String,
        primarySlot: String,
        pendingNewSlot: Bool = false,
        updatedAt: String = SwitcherState.makeTimestamp()
    ) {
        self.activeSlot = activeSlot
        self.primarySlot = primarySlot
        self.pendingNewSlot = pendingNewSlot
        self.updatedAt = updatedAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let pending = try container.decodeIfPresent(Bool.self, forKey: .pendingNewSlot) ?? false
        let decodedActive = try container.decodeIfPresent(String.self, forKey: .activeSlot)
        if let decodedActive, !decodedActive.isEmpty {
            self.activeSlot = decodedActive
        } else if pending {
            self.activeSlot = SwitcherConstants.pendingNewSlotSentinel
        } else {
            throw DecodingError.dataCorruptedError(
                forKey: .activeSlot,
                in: container,
                debugDescription: "activeSlot 缺失且不处于 pendingNewSlot 状态"
            )
        }
        self.primarySlot = try container.decode(String.self, forKey: .primarySlot)
        self.pendingNewSlot = pending
        self.updatedAt = try container.decodeIfPresent(String.self, forKey: .updatedAt) ?? SwitcherState.makeTimestamp()
    }

    public static func makeTimestamp(date: Date = Date()) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }
}

public struct SlotItem: Equatable, Sendable {
    public let name: String
    public let isActive: Bool
    public let isPrimary: Bool

    public init(name: String, isActive: Bool, isPrimary: Bool) {
        self.name = name
        self.isActive = isActive
        self.isPrimary = isPrimary
    }
}

public struct SwitcherSnapshot: Equatable, Sendable {
    public let profile: AppSlotProfile
    public let state: SwitcherState
    public let slots: [SlotItem]
    public let isAppRunning: Bool
    public let isConfigured: Bool
    public let conflictWarning: String?

    public init(
        profile: AppSlotProfile = .qwenWork,
        state: SwitcherState,
        slots: [SlotItem],
        isAppRunning: Bool,
        isConfigured: Bool = true,
        conflictWarning: String? = nil
    ) {
        self.profile = profile
        self.state = state
        self.slots = slots
        self.isAppRunning = isAppRunning
        self.isConfigured = isConfigured
        self.conflictWarning = conflictWarning
    }

    public var statusBarTitle: String {
        if !isConfigured {
            return "未配置"
        }
        if state.pendingNewSlot {
            return "新账号"
        }
        return state.activeSlot
    }

    public var compactStatusBarLabel: String {
        if !isConfigured {
            return "未配置"
        }
        if state.pendingNewSlot {
            return "新账号"
        }
        return MenuBarTitleFormatter.compactSlotDisplay(state.activeSlot)
    }
}

public enum MenuBarTitleFormatter {
    public static let idleSymbolName = "person.2.circle"
    public static let busySymbolName = "arrow.triangle.2.circlepath"

    /// 紧凑展示槽位名：若为纯数字且长度 >= 7（如 11 位手机号），截取后 4 位尾号。
    public static func compactSlotDisplay(_ slot: String) -> String {
        if slot.count >= 7, slot.allSatisfy(\.isNumber) {
            return String(slot.suffix(4))
        }
        return slot
    }

    /// 顶部状态栏极简纯图标模式使用的 SF Symbol 名称。
    public static func statusBarSymbolName(isBusy: Bool) -> String {
        isBusy ? busySymbolName : idleSymbolName
    }

    /// 顶部状态栏采用极简纯图标模式，始终返回空标题，避免被 MacBook 屏幕刘海挤出视野。
    public static func statusBarTitle(
        qwen: SwitcherSnapshot?,
        doubao: SwitcherSnapshot?,
        isBusy: Bool
    ) -> String {
        ""
    }

    /// 鼠标悬停在状态栏图标上时展示当前双应用状态摘要（或切号进行中提示）。
    public static func statusBarToolTip(
        qwen: SwitcherSnapshot?,
        doubao: SwitcherSnapshot?,
        isBusy: Bool,
        busyMessage: String?
    ) -> String {
        if isBusy {
            if let message = busyMessage?.trimmingCharacters(in: .whitespacesAndNewlines),
               !message.isEmpty {
                return message
            }
            return "正在切换账号…"
        }

        var lines: [String] = []
        if let qwen, qwen.isConfigured {
            let runState = qwen.isAppRunning ? "运行中" : "未运行"
            lines.append("千问办公：\(qwen.statusBarTitle)（\(runState)）")
        }
        if let doubao, doubao.isConfigured {
            let runState = doubao.isAppRunning ? "运行中" : "未运行"
            lines.append("豆包桌面端：\(doubao.statusBarTitle)（\(runState)）")
        }
        if lines.isEmpty {
            return "多账号切号小工具（千问办公 / 豆包桌面端）"
        }
        return lines.joined(separator: "\n")
    }
}

public enum DoubaoProcessMatcher {
    /// 精准匹配豆包桌面端主进程或内置浏览器进程，绝不宽泛匹配 doubao 字符串，严禁命中 doubao_cli。
    public static func isMainOrBrowserProcess(command: String) -> Bool {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        let mainPath = SwitcherConstants.doubaoMainExecutablePath
        if trimmed == mainPath || trimmed.hasPrefix(mainPath + " ") {
            return true
        }

        let browserPrefix = SwitcherConstants.doubaoBrowserAppPathPrefix + "/"
        if trimmed.hasPrefix(browserPrefix) {
            return true
        }

        return false
    }

    /// 仅精准匹配豆包菜单栏常驻助手进程 `/Applications/Doubao.app/Contents/Helpers/豆包.app`，
    /// 绝不匹配 `doubao_cli` 或其他无关进程。
    public static func isMenuBarHelperProcess(command: String) -> Bool {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        let helperPrefix = SwitcherConstants.doubaoMenuBarHelperPathPrefix
        return trimmed == helperPrefix
            || trimmed.hasPrefix(helperPrefix + "/")
            || trimmed.hasPrefix(helperPrefix + " ")
    }
}

public protocol AppControllerProtocol: Sendable {
    func isAppRunning() -> Bool
    func needsGracefulQuitBeforeMutation() -> Bool
    func gracefulQuitApp() throws
    func launchApp(activate: Bool) throws
    func activateApp() throws
    func detectSuggestedSlotName() -> String?
}

public extension AppControllerProtocol {
    func needsGracefulQuitBeforeMutation() -> Bool {
        isAppRunning()
    }
}

public enum SwitcherError: LocalizedError, Equatable, Sendable {
    case operationInProgress
    case appStillRunning(appName: String)
    case accessibilityPermissionDenied(appName: String)
    case gracefulQuitTimedOut(appName: String, timeoutSeconds: Int)
    case appleScriptFailed(appName: String, detail: String)
    case activeDirectoryMissing(appName: String, path: String)
    case archiveDirectoryMissing(appName: String, path: String)
    case destinationAlreadyExists(path: String)
    case activeSlotConflictsWithArchive(slot: String, archiveDirectoryName: String)
    case invalidSlotName(String)
    case slotAlreadyExists(String)
    case alreadyPendingNewSlot(appName: String)
    case notPendingNewSlot(appName: String)
    case noArchiveAvailableToRestore(appName: String)
    case rollbackFailed(original: String, rollback: String)
    case launchFailed(appName: String, detail: String)
    case cacheCleanupFailed(path: String, detail: String)
    case ioFailed(String)

    public var isAccessibilityDenied: Bool {
        if case .accessibilityPermissionDenied = self {
            return true
        }
        return false
    }

    public var errorDescription: String? {
        switch self {
        case .operationInProgress:
            return "当前已有切换任务正在执行，请稍候完成。"
        case let .appStillRunning(appName):
            return "\(appName)进程尚未完全退出，已中止目录切换以保护账号数据。"
        case let .accessibilityPermissionDenied(appName):
            return "缺少“辅助功能”权限，无法自动退出\(appName)。请在「系统设置 → 隐私与安全性 → 辅助功能」中重新勾选允许 QwenWorkSwitcher 后重试。"
        case let .gracefulQuitTimedOut(appName, timeoutSeconds):
            return "等待\(appName)优雅退出超时（\(timeoutSeconds) 秒），已取消切号操作且未修改任何账号目录。请确认退出弹窗或手动关闭\(appName)后重试。"
        case let .appleScriptFailed(appName, detail):
            return "触发\(appName)优雅退出失败：\(detail)"
        case let .activeDirectoryMissing(appName, path):
            return "未找到\(appName)当前活跃数据目录：\(path)"
        case let .archiveDirectoryMissing(appName, path):
            return "未找到\(appName)目标账号归档目录：\(path)"
        case let .destinationAlreadyExists(path):
            return "目标归档路径已存在（\(path)），已中止操作以防止覆盖已有账号数据。"
        case let .activeSlotConflictsWithArchive(slot, archiveDirectoryName):
            return "检测到状态冲突：当前活跃账号「\(slot)」与已存在的归档目录「\(archiveDirectoryName)」同名。为防止覆盖数据，已禁止自动改名，请先核对目录状态。"
        case let .invalidSlotName(reason):
            return "账号名称无效：\(reason)"
        case let .slotAlreadyExists(name):
            return "账号名称「\(name)」已被占用，请更换其他名称。"
        case let .alreadyPendingNewSlot(appName):
            return "\(appName)当前已处于“新增账号登录中”状态，请先保存命名或放弃新增。"
        case let .notPendingNewSlot(appName):
            return "\(appName)当前并不处于新增账号状态。"
        case let .noArchiveAvailableToRestore(appName):
            return "未找到\(appName)可恢复的已归档账号目录，无法放弃新增。"
        case let .rollbackFailed(original, rollback):
            return "目录切换失败且自动回滚失败。原始错误：\(original)；回滚错误：\(rollback)"
        case let .launchFailed(appName, detail):
            return "启动\(appName)失败：\(detail)"
        case let .cacheCleanupFailed(path, detail):
            return "清理外层缓存目录失败（\(path)）：\(detail)"
        case let .ioFailed(detail):
            return "读写状态或目录失败：\(detail)"
        }
    }
}
