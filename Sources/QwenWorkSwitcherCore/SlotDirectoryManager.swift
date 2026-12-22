import Foundation

public typealias DirectoryMoveHandler = @Sendable (URL, URL) throws -> Void
public typealias DirectoryTrashHandler = @Sendable (URL) throws -> Void
public typealias CacheRemoveHandler = @Sendable (URL) throws -> Void

public final class SlotDirectoryManager: Sendable {
    public let profile: AppSlotProfile
    public let appSupportURL: URL
    public let cacheDirectoryURLs: [URL]
    private let moveHandler: DirectoryMoveHandler
    private let trashHandler: DirectoryTrashHandler
    private let removeCacheHandler: CacheRemoveHandler

    public init(
        profile: AppSlotProfile = .qwenWork,
        appSupportURL: URL = SlotDirectoryManager.defaultAppSupportURL(),
        cacheDirectoryURLs: [URL]? = nil,
        moveHandler: @escaping DirectoryMoveHandler = { src, dst in
            try FileManager.default.moveItem(at: src, to: dst)
        },
        trashHandler: @escaping DirectoryTrashHandler = { url in
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        },
        removeCacheHandler: @escaping CacheRemoveHandler = { url in
            try FileManager.default.removeItem(at: url)
        }
    ) {
        self.profile = profile
        self.appSupportURL = appSupportURL
        self.cacheDirectoryURLs = cacheDirectoryURLs ?? profile.defaultCacheDirectoryURLs()
        self.moveHandler = moveHandler
        self.trashHandler = trashHandler
        self.removeCacheHandler = removeCacheHandler
    }

    public static func defaultAppSupportURL(homeDirectoryURL: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        homeDirectoryURL
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
    }

    public var activeDirectoryURL: URL {
        appSupportURL.appendingPathComponent(profile.activeDirectoryName, isDirectory: true)
    }

    public func archiveDirectoryName(for slot: String) -> String {
        profile.archiveDirectoryPrefix + slot
    }

    public func archiveDirectoryURL(for slot: String) -> URL {
        appSupportURL.appendingPathComponent(
            archiveDirectoryName(for: slot),
            isDirectory: true
        )
    }

    public func directoryExists(at url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
        return exists && isDirectory.boolValue
    }

    public func entryExists(at url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    /// 扫描归档槽位目录：严格按前缀（如 `QwenWorkCN.` / `Doubao.`，区分大小写）过滤，
    /// 绝不匹配 `doubao_cli`、无点号目录或非目录项。
    public func listArchivedSlots() throws -> [String] {
        guard directoryExists(at: appSupportURL) else {
            return []
        }
        do {
            let urls = try FileManager.default.contentsOfDirectory(
                at: appSupportURL,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            )
            let prefix = profile.archiveDirectoryPrefix
            var slots: [String] = []
            for url in urls {
                let name = url.lastPathComponent
                // 严格区分大小写前缀匹配，自动排除 doubao_cli、Doubao_cli、Doubao 等非槽位目录
                guard name.hasPrefix(prefix) else { continue }
                let values = try? url.resourceValues(forKeys: [.isDirectoryKey])
                guard values?.isDirectory == true else { continue }
                let slotName = String(name.dropFirst(prefix.count))
                guard !slotName.isEmpty,
                      !slotName.hasPrefix("."),
                      (try? SlotNameValidator.validate(slotName)) != nil else {
                    continue
                }
                slots.append(slotName)
            }
            return slots.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        } catch {
            throw SwitcherError.ioFailed("扫描\(profile.displayName)账号目录失败（\(appSupportURL.path)）：\(error.localizedDescription)")
        }
    }

    public func validateSwitchPreconditions(fromActive activeSlot: String, toTarget targetSlot: String) throws {
        guard directoryExists(at: activeDirectoryURL) else {
            throw SwitcherError.activeDirectoryMissing(appName: profile.displayName, path: activeDirectoryURL.path)
        }
        let targetArchive = archiveDirectoryURL(for: targetSlot)
        guard directoryExists(at: targetArchive) else {
            throw SwitcherError.archiveDirectoryMissing(appName: profile.displayName, path: targetArchive.path)
        }
        let activeArchive = archiveDirectoryURL(for: activeSlot)
        if entryExists(at: activeArchive) {
            throw SwitcherError.activeSlotConflictsWithArchive(
                slot: activeSlot,
                archiveDirectoryName: archiveDirectoryName(for: activeSlot)
            )
        }
    }

    public func validateArchiveForNewAccountPreconditions(activeSlot: String) throws {
        guard directoryExists(at: activeDirectoryURL) else {
            throw SwitcherError.activeDirectoryMissing(appName: profile.displayName, path: activeDirectoryURL.path)
        }
        let activeArchive = archiveDirectoryURL(for: activeSlot)
        if entryExists(at: activeArchive) {
            throw SwitcherError.activeSlotConflictsWithArchive(
                slot: activeSlot,
                archiveDirectoryName: archiveDirectoryName(for: activeSlot)
            )
        }
    }

    /// 原子切换槽位目录：<Active> -> <Prefix><activeSlot>，随后 <Prefix><targetSlot> -> <Active>。
    /// 若第二步失败，自动回滚第一步，确保不覆盖任何已有槽位。
    public func switchDirectories(fromActive activeSlot: String, toTarget targetSlot: String) throws {
        try validateSwitchPreconditions(fromActive: activeSlot, toTarget: targetSlot)

        let activeDir = activeDirectoryURL
        let activeArchive = archiveDirectoryURL(for: activeSlot)
        let targetArchive = archiveDirectoryURL(for: targetSlot)

        do {
            try moveHandler(activeDir, activeArchive)
        } catch {
            throw SwitcherError.ioFailed("归档\(profile.displayName)当前账号「\(activeSlot)」目录失败：\(error.localizedDescription)")
        }

        do {
            try moveHandler(targetArchive, activeDir)
        } catch let secondError {
            do {
                try moveHandler(activeArchive, activeDir)
            } catch let rollbackError {
                throw SwitcherError.rollbackFailed(
                    original: secondError.localizedDescription,
                    rollback: rollbackError.localizedDescription
                )
            }
            throw SwitcherError.ioFailed("恢复\(profile.displayName)目标账号「\(targetSlot)」目录失败（已自动回滚原账号）：\(secondError.localizedDescription)")
        }
    }

    /// 新增账号前将当前活跃目录原子归档，保留默认目录为空状态以便弹出全新登录界面
    public func archiveActiveForNewAccount(activeSlot: String) throws {
        try validateArchiveForNewAccountPreconditions(activeSlot: activeSlot)
        let activeDir = activeDirectoryURL
        let activeArchive = archiveDirectoryURL(for: activeSlot)
        do {
            try moveHandler(activeDir, activeArchive)
        } catch {
            throw SwitcherError.ioFailed("归档\(profile.displayName)当前账号「\(activeSlot)」失败：\(error.localizedDescription)")
        }
    }

    /// 放弃待命名新账号：将临时未命名活跃目录移入回收站，再原子恢复指定归档槽位
    public func discardPendingNewAndRestore(targetSlot: String) throws {
        let targetArchive = archiveDirectoryURL(for: targetSlot)
        guard directoryExists(at: targetArchive) else {
            throw SwitcherError.archiveDirectoryMissing(appName: profile.displayName, path: targetArchive.path)
        }

        let activeDir = activeDirectoryURL
        if entryExists(at: activeDir) {
            do {
                try trashHandler(activeDir)
            } catch {
                throw SwitcherError.ioFailed("清理\(profile.displayName)未命名新账号目录失败：\(error.localizedDescription)")
            }
        }

        guard !entryExists(at: activeDir) else {
            throw SwitcherError.destinationAlreadyExists(path: activeDir.path)
        }

        do {
            try moveHandler(targetArchive, activeDir)
        } catch {
            throw SwitcherError.ioFailed("恢复\(profile.displayName)账号「\(targetSlot)」目录失败：\(error.localizedDescription)")
        }
    }

    /// 在应用完全退出且目录切换/新建完成后，清理配置的外层缓存目录以防账号串扰。
    /// 严禁触碰 Application Support 下任何账号目录或 doubao_cli。
    @discardableResult
    public func clearExternalCaches() throws -> [URL] {
        var removed: [URL] = []
        let standardizedSupportPath = appSupportURL.standardizedFileURL.path

        for cacheURL in cacheDirectoryURLs {
            let standardizedCachePath = cacheURL.standardizedFileURL.path
            let lastComponent = cacheURL.lastPathComponent

            // 红线护栏：绝不允许删除 Application Support 内任何目录或 doubao_cli / ~/.doubao
            if standardizedCachePath == standardizedSupportPath
                || standardizedCachePath.hasPrefix(standardizedSupportPath + "/")
                || lastComponent == "doubao_cli"
                || lastComponent == ".doubao" {
                throw SwitcherError.cacheCleanupFailed(
                    path: cacheURL.path,
                    detail: "触发安全护栏：禁止清理受保护目录"
                )
            }

            guard entryExists(at: cacheURL) else { continue }
            do {
                try removeCacheHandler(cacheURL)
                removed.append(cacheURL)
            } catch {
                throw SwitcherError.cacheCleanupFailed(
                    path: cacheURL.path,
                    detail: error.localizedDescription
                )
            }
        }
        return removed
    }
}
