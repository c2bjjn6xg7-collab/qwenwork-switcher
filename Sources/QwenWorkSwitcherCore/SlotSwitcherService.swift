import Foundation

public final class SlotSwitcherService: @unchecked Sendable {
    public let profile: AppSlotProfile
    public let stateStore: StateStore
    public let directoryManager: SlotDirectoryManager
    public let appController: AppControllerProtocol
    private let operationLock = NSLock()
    private var isOperating = false

    public init(
        profile: AppSlotProfile? = nil,
        stateStore: StateStore,
        directoryManager: SlotDirectoryManager,
        appController: AppControllerProtocol
    ) {
        self.profile = profile ?? directoryManager.profile
        self.stateStore = stateStore
        self.directoryManager = directoryManager
        self.appController = appController
    }

    public func refreshSnapshot() throws -> SwitcherSnapshot {
        let archivedSlots = try directoryManager.listArchivedSlots()
        let hasActiveDir = directoryManager.directoryExists(at: directoryManager.activeDirectoryURL)
        let hasPersistedState = stateStore.hasPersistedState()
        let running = appController.isAppRunning()

        // 若该应用既无状态文件、也无活跃目录或归档槽位，不强行写入状态文件，标记为未配置
        if !hasPersistedState && !hasActiveDir && archivedSlots.isEmpty {
            let placeholder = SwitcherState(
                activeSlot: profile.defaultFallbackActiveSlot,
                primarySlot: profile.defaultPrimarySlot ?? profile.defaultFallbackActiveSlot,
                pendingNewSlot: false
            )
            return SwitcherSnapshot(
                profile: profile,
                state: placeholder,
                slots: [],
                isAppRunning: running,
                isConfigured: false,
                conflictWarning: nil
            )
        }

        let state = try stateStore.loadOrInitialize(existingArchiveSlots: archivedSlots)
        return buildSnapshot(state: state, archivedSlots: archivedSlots, isAppRunning: running)
    }

    public func switchToSlot(_ targetSlot: String) throws -> SwitcherSnapshot {
        try withExclusiveOperation {
            let archivedSlots = try directoryManager.listArchivedSlots()
            let currentState = try stateStore.loadOrInitialize(existingArchiveSlots: archivedSlots)

            if currentState.pendingNewSlot {
                throw SwitcherError.alreadyPendingNewSlot(appName: profile.displayName)
            }

            if targetSlot == currentState.activeSlot {
                try appController.activateApp()
                let updatedArchives = try directoryManager.listArchivedSlots()
                return buildSnapshot(
                    state: currentState,
                    archivedSlots: updatedArchives,
                    isAppRunning: appController.isAppRunning()
                )
            }

            // 退出应用前先做目录安全与冲突校验，避免无谓关闭当前会话
            try directoryManager.validateSwitchPreconditions(
                fromActive: currentState.activeSlot,
                toTarget: targetSlot
            )

            // 必须优雅退出并二次确认进程完全消失后才允许改名
            try ensureAppStoppedBeforeDirectoryMutation()

            try directoryManager.switchDirectories(
                fromActive: currentState.activeSlot,
                toTarget: targetSlot
            )

            // 进程完全退出且原子改名完成后，同步清理外层缓存防串扰（如豆包 3 个缓存目录）
            try directoryManager.clearExternalCaches()

            let nextState = SwitcherState(
                activeSlot: targetSlot,
                primarySlot: currentState.primarySlot,
                pendingNewSlot: false,
                updatedAt: SwitcherState.makeTimestamp()
            )
            try stateStore.save(nextState)

            try appController.launchApp(activate: true)

            let updatedArchives = try directoryManager.listArchivedSlots()
            return buildSnapshot(
                state: nextState,
                archivedSlots: updatedArchives,
                isAppRunning: appController.isAppRunning()
            )
        }
    }

    public func beginAddNewAccount() throws -> SwitcherSnapshot {
        try withExclusiveOperation {
            let archivedSlots = try directoryManager.listArchivedSlots()
            let currentState = try stateStore.loadOrInitialize(existingArchiveSlots: archivedSlots)

            if currentState.pendingNewSlot {
                throw SwitcherError.alreadyPendingNewSlot(appName: profile.displayName)
            }

            try directoryManager.validateArchiveForNewAccountPreconditions(activeSlot: currentState.activeSlot)
            try ensureAppStoppedBeforeDirectoryMutation()

            try directoryManager.archiveActiveForNewAccount(activeSlot: currentState.activeSlot)
            try directoryManager.clearExternalCaches()

            let nextState = SwitcherState(
                activeSlot: SwitcherConstants.pendingNewSlotSentinel,
                primarySlot: currentState.primarySlot,
                pendingNewSlot: true,
                updatedAt: SwitcherState.makeTimestamp()
            )
            try stateStore.save(nextState)

            try appController.launchApp(activate: true)

            let updatedArchives = try directoryManager.listArchivedSlots()
            return buildSnapshot(
                state: nextState,
                archivedSlots: updatedArchives,
                isAppRunning: appController.isAppRunning()
            )
        }
    }

    public func savePendingNewAccount(named rawName: String) throws -> SwitcherSnapshot {
        try withExclusiveOperation {
            let archivedSlots = try directoryManager.listArchivedSlots()
            let currentState = try stateStore.loadOrInitialize(existingArchiveSlots: archivedSlots)

            guard currentState.pendingNewSlot else {
                throw SwitcherError.notPendingNewSlot(appName: profile.displayName)
            }

            let validName = try SlotNameValidator.validate(rawName)
            let conflictURL = directoryManager.archiveDirectoryURL(for: validName)
            if directoryManager.entryExists(at: conflictURL) {
                throw SwitcherError.slotAlreadyExists(validName)
            }
            guard directoryManager.directoryExists(at: directoryManager.activeDirectoryURL) else {
                throw SwitcherError.activeDirectoryMissing(
                    appName: profile.displayName,
                    path: directoryManager.activeDirectoryURL.path
                )
            }

            let nextState = SwitcherState(
                activeSlot: validName,
                primarySlot: currentState.primarySlot,
                pendingNewSlot: false,
                updatedAt: SwitcherState.makeTimestamp()
            )
            try stateStore.save(nextState)

            let updatedArchives = try directoryManager.listArchivedSlots()
            return buildSnapshot(
                state: nextState,
                archivedSlots: updatedArchives,
                isAppRunning: appController.isAppRunning()
            )
        }
    }

    public func discardPendingNewAccount() throws -> SwitcherSnapshot {
        try withExclusiveOperation {
            let archivedSlots = try directoryManager.listArchivedSlots()
            let currentState = try stateStore.loadOrInitialize(existingArchiveSlots: archivedSlots)

            guard currentState.pendingNewSlot else {
                throw SwitcherError.notPendingNewSlot(appName: profile.displayName)
            }

            let restoreSlot: String
            if archivedSlots.contains(currentState.primarySlot) {
                restoreSlot = currentState.primarySlot
            } else if let firstArchive = archivedSlots.first {
                restoreSlot = firstArchive
            } else {
                throw SwitcherError.noArchiveAvailableToRestore(appName: profile.displayName)
            }

            try ensureAppStoppedBeforeDirectoryMutation()
            try directoryManager.discardPendingNewAndRestore(targetSlot: restoreSlot)
            try directoryManager.clearExternalCaches()

            let nextState = SwitcherState(
                activeSlot: restoreSlot,
                primarySlot: currentState.primarySlot,
                pendingNewSlot: false,
                updatedAt: SwitcherState.makeTimestamp()
            )
            try stateStore.save(nextState)

            try appController.launchApp(activate: true)

            let updatedArchives = try directoryManager.listArchivedSlots()
            return buildSnapshot(
                state: nextState,
                archivedSlots: updatedArchives,
                isAppRunning: appController.isAppRunning()
            )
        }
    }

    public func suggestNewSlotName() -> String? {
        appController.detectSuggestedSlotName()
    }

    private func ensureAppStoppedBeforeDirectoryMutation() throws {
        if appController.needsGracefulQuitBeforeMutation() {
            try appController.gracefulQuitApp()
        }
        // 红线二次校验：严禁在目标应用进程仍在运行时改名目录
        if appController.isAppRunning() {
            throw SwitcherError.appStillRunning(appName: profile.displayName)
        }
    }

    private func buildSnapshot(
        state: SwitcherState,
        archivedSlots: [String],
        isAppRunning: Bool
    ) -> SwitcherSnapshot {
        var names = Set(archivedSlots)
        var conflictWarning: String?

        if !state.pendingNewSlot {
            if names.contains(state.activeSlot) {
                conflictWarning = SwitcherError.activeSlotConflictsWithArchive(
                    slot: state.activeSlot,
                    archiveDirectoryName: directoryManager.archiveDirectoryName(for: state.activeSlot)
                ).localizedDescription
            }
            names.insert(state.activeSlot)
        }

        let sortedNames = names.sorted { lhs, rhs in
            if lhs == state.primarySlot && rhs != state.primarySlot {
                return true
            }
            if rhs == state.primarySlot && lhs != state.primarySlot {
                return false
            }
            return lhs.localizedStandardCompare(rhs) == .orderedAscending
        }

        let items = sortedNames.map { name in
            SlotItem(
                name: name,
                isActive: !state.pendingNewSlot && name == state.activeSlot,
                isPrimary: name == state.primarySlot
            )
        }

        return SwitcherSnapshot(
            profile: profile,
            state: state,
            slots: items,
            isAppRunning: isAppRunning,
            isConfigured: true,
            conflictWarning: conflictWarning
        )
    }

    private func withExclusiveOperation<T>(_ block: () throws -> T) throws -> T {
        operationLock.lock()
        if isOperating {
            operationLock.unlock()
            throw SwitcherError.operationInProgress
        }
        isOperating = true
        operationLock.unlock()

        defer {
            operationLock.lock()
            isOperating = false
            operationLock.unlock()
        }
        return try block()
    }
}
