import Foundation

public final class StateStore: Sendable {
    public let profile: AppSlotProfile
    public let stateFileURL: URL
    public let slotsMarkdownURL: URL?

    public init(
        profile: AppSlotProfile = .qwenWork,
        stateFileURL: URL,
        slotsMarkdownURL: URL? = nil
    ) {
        self.profile = profile
        self.stateFileURL = stateFileURL
        self.slotsMarkdownURL = slotsMarkdownURL
    }

    public static func defaultStateFileURL(
        for profile: AppSlotProfile = .qwenWork,
        homeDirectoryURL: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        homeDirectoryURL
            .appendingPathComponent(SwitcherConstants.stateDirectoryName, isDirectory: true)
            .appendingPathComponent(profile.stateFileName, isDirectory: false)
    }

    public func hasPersistedState() -> Bool {
        FileManager.default.fileExists(atPath: stateFileURL.path)
    }

    public func loadIfExists() throws -> SwitcherState? {
        guard FileManager.default.fileExists(atPath: stateFileURL.path) else {
            return nil
        }
        do {
            let data = try Data(contentsOf: stateFileURL)
            let decoder = JSONDecoder()
            return try decoder.decode(SwitcherState.self, from: data)
        } catch {
            throw SwitcherError.ioFailed("读取状态文件失败（\(stateFileURL.path)）：\(error.localizedDescription)")
        }
    }

    public func loadOrInitialize(existingArchiveSlots: [String], now: Date = Date()) throws -> SwitcherState {
        if let existing = try loadIfExists() {
            return existing
        }

        let initialState: SwitcherState
        switch profile.kind {
        case .qwenWork:
            initialState = makeInitialQwenWorkState(existingArchiveSlots: existingArchiveSlots, now: now)
        case .doubao:
            initialState = makeInitialDoubaoState(existingArchiveSlots: existingArchiveSlots, now: now)
        }
        try save(initialState)
        return initialState
    }

    public func save(_ state: SwitcherState) throws {
        let parentDir = stateFileURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            var data = try encoder.encode(state)
            data.append(0x0A)
            try data.write(to: stateFileURL, options: [.atomic])
        } catch {
            throw SwitcherError.ioFailed("写入状态文件失败（\(stateFileURL.path)）：\(error.localizedDescription)")
        }
    }

    private func makeInitialQwenWorkState(existingArchiveSlots: [String], now: Date) -> SwitcherState {
        let parsed = slotsMarkdownURL.flatMap { SlotsMarkdownParser.parseFile(at: $0) }
        let archiveSet = Set(existingArchiveSlots)

        let primarySlot: String
        if let parsedPrimary = parsed?.primarySlot,
           (try? SlotNameValidator.validate(parsedPrimary)) != nil {
            primarySlot = parsedPrimary
        } else {
            primarySlot = profile.defaultPrimarySlot ?? SwitcherConstants.defaultPrimarySlot
        }

        let activeSlot: String
        if let parsedActive = parsed?.activeSlot,
           (try? SlotNameValidator.validate(parsedActive)) != nil {
            activeSlot = parsedActive
        } else if !archiveSet.contains(profile.defaultFallbackActiveSlot) {
            activeSlot = profile.defaultFallbackActiveSlot
        } else {
            activeSlot = makeNonConflictingActiveSlot(
                avoiding: archiveSet,
                preferredCandidates: ["当前账号", "default", "current", "active"]
            )
        }

        return SwitcherState(
            activeSlot: activeSlot,
            primarySlot: primarySlot,
            pendingNewSlot: false,
            updatedAt: SwitcherState.makeTimestamp(date: now)
        )
    }

    private func makeInitialDoubaoState(existingArchiveSlots: [String], now: Date) -> SwitcherState {
        let archiveSet = Set(existingArchiveSlots)
        let primarySlot: String
        let activeSlot: String

        if existingArchiveSlots.isEmpty {
            primarySlot = profile.defaultPrimarySlot ?? profile.defaultFallbackActiveSlot
            activeSlot = primarySlot
        } else {
            primarySlot = profile.defaultPrimarySlot ?? existingArchiveSlots.first ?? profile.defaultFallbackActiveSlot
            activeSlot = makeNonConflictingActiveSlot(
                avoiding: archiveSet,
                preferredCandidates: ["当前账号", "default", "current", "active"]
            )
        }

        return SwitcherState(
            activeSlot: activeSlot,
            primarySlot: primarySlot,
            pendingNewSlot: false,
            updatedAt: SwitcherState.makeTimestamp(date: now)
        )
    }

    private func makeNonConflictingActiveSlot(
        avoiding archiveSet: Set<String>,
        preferredCandidates: [String]? = nil
    ) -> String {
        let candidates = preferredCandidates ?? [profile.defaultFallbackActiveSlot, "当前账号", "default", "current", "active"]
        for candidate in candidates where !archiveSet.contains(candidate) {
            return candidate
        }
        var index = 1
        while archiveSet.contains("account-\(index)") {
            index += 1
        }
        return "account-\(index)"
    }
}
