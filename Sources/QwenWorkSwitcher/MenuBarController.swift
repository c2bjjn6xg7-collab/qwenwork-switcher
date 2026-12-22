import AppKit
import Foundation
import QwenWorkSwitcherCore

private final class MenuActionContext: NSObject {
    let kind: ManagedAppKind
    let slotName: String?

    init(kind: ManagedAppKind, slotName: String? = nil) {
        self.kind = kind
        self.slotName = slotName
    }
}

@MainActor
final class MenuBarController: NSObject, NSMenuDelegate {
    private let services: [ManagedAppKind: SlotSwitcherService]
    private let orderedKinds: [ManagedAppKind] = [.qwenWork, .doubao]
    private let launchAgentManager: LaunchAgentManager
    private let statusItem: NSStatusItem
    private let menu: NSMenu

    private var snapshots: [ManagedAppKind: SwitcherSnapshot] = [:]
    private var isBusy = false
    private var busyMessage: String?

    init(
        qwenService: SlotSwitcherService,
        doubaoService: SlotSwitcherService,
        launchAgentManager: LaunchAgentManager
    ) {
        self.services = [
            .qwenWork: qwenService,
            .doubao: doubaoService,
        ]
        self.launchAgentManager = launchAgentManager
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        self.menu = NSMenu()
        super.init()

        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu

        installWorkspaceObservers()
        refreshAllStatesAndUI(showAlertOnError: false)
    }

    func cleanupObservers() {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    // MARK: - NSMenuDelegate

    func menuWillOpen(_ menu: NSMenu) {
        if !isBusy {
            refreshAllStatesAndUI(showAlertOnError: false)
        } else {
            rebuildMenu()
        }
    }

    // MARK: - State & UI

    func refreshAllStatesAndUI(showAlertOnError: Bool = true) {
        var firstError: Error?
        for kind in orderedKinds {
            guard let service = services[kind] else { continue }
            do {
                snapshots[kind] = try service.refreshSnapshot()
            } catch {
                if firstError == nil {
                    firstError = error
                }
            }
        }
        updateStatusBarButton()
        rebuildMenu()
        if showAlertOnError, let firstError {
            presentError(firstError)
        }
    }

    private func updateStatusBarButton() {
        guard let button = statusItem.button else { return }

        let symbolName = MenuBarTitleFormatter.statusBarSymbolName(isBusy: isBusy)
        if let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "多账号切号小工具") {
            image.isTemplate = true
            button.image = image
        }
        button.imagePosition = .imageOnly

        let qwenSnapshot = snapshots[.qwenWork]
        let doubaoSnapshot = snapshots[.doubao]

        button.title = MenuBarTitleFormatter.statusBarTitle(
            qwen: qwenSnapshot,
            doubao: doubaoSnapshot,
            isBusy: isBusy
        )
        button.toolTip = MenuBarTitleFormatter.statusBarToolTip(
            qwen: qwenSnapshot,
            doubao: doubaoSnapshot,
            isBusy: isBusy,
            busyMessage: busyMessage
        )
    }

    private func rebuildMenu() {
        menu.removeAllItems()

        if isBusy {
            let busyItem = NSMenuItem(
                title: busyMessage ?? "正在执行切换操作…",
                action: nil,
                keyEquivalent: ""
            )
            busyItem.isEnabled = false
            menu.addItem(busyItem)
            menu.addItem(.separator())
        }

        for (index, kind) in orderedKinds.enumerated() {
            if index > 0 {
                menu.addItem(.separator())
            }
            if let service = services[kind] {
                appendAppSection(for: kind, service: service)
            }
        }

        menu.addItem(.separator())

        let refreshItem = NSMenuItem(
            title: "刷新全部账号列表",
            action: #selector(handleRefresh(_:)),
            keyEquivalent: "r"
        )
        refreshItem.target = self
        refreshItem.isEnabled = !isBusy
        menu.addItem(refreshItem)

        let launchAtLoginItem = NSMenuItem(
            title: "开机自启",
            action: #selector(handleToggleLaunchAtLogin(_:)),
            keyEquivalent: ""
        )
        launchAtLoginItem.target = self
        launchAtLoginItem.state = launchAgentManager.isEnabled() ? .on : .off
        launchAtLoginItem.isEnabled = !isBusy
        menu.addItem(launchAtLoginItem)

        let quitItem = NSMenuItem(
            title: "退出小工具",
            action: #selector(handleQuit(_:)),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)
    }

    private func appendAppSection(for kind: ManagedAppKind, service: SlotSwitcherService) {
        let profile = service.profile
        let snapshot = snapshots[kind]

        // 1. 应用分区标题（disabled，展示当前账号与运行状态）
        let sectionTitle: String
        if let snapshot {
            let runState = snapshot.isAppRunning ? "运行中" : "未运行"
            if !snapshot.isConfigured {
                sectionTitle = "【\(profile.displayName)】未配置（\(runState)）"
            } else if snapshot.state.pendingNewSlot {
                sectionTitle = "【\(profile.displayName)】新账号（待命名 · \(runState)）"
            } else {
                sectionTitle = "【\(profile.displayName)】\(snapshot.state.activeSlot)（\(runState)）"
            }
        } else {
            sectionTitle = "【\(profile.displayName)】状态读取失败"
        }

        let headerItem = NSMenuItem(title: sectionTitle, action: nil, keyEquivalent: "")
        headerItem.isEnabled = false
        menu.addItem(headerItem)

        if let warning = snapshot?.conflictWarning {
            let warnItem = NSMenuItem(
                title: "⚠️ \(profile.shortDisplayName)检测到目录命名冲突，请先核对",
                action: nil,
                keyEquivalent: ""
            )
            warnItem.isEnabled = false
            warnItem.toolTip = warning
            menu.addItem(warnItem)
        }

        // 2. 账号槽位列表（主力置顶、当前打勾 ✓）
        let slots = snapshot?.slots ?? []
        if slots.isEmpty {
            let emptyItem = NSMenuItem(title: "  暂无已保存\(profile.shortDisplayName)账号", action: nil, keyEquivalent: "")
            emptyItem.isEnabled = false
            menu.addItem(emptyItem)
        } else {
            let pending = snapshot?.state.pendingNewSlot ?? false
            for slot in slots {
                let title = slot.isPrimary ? "\(slot.name)（主力）" : slot.name
                let item = NSMenuItem(
                    title: title,
                    action: #selector(handleSelectSlot(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.representedObject = MenuActionContext(kind: kind, slotName: slot.name)
                item.state = slot.isActive ? .on : .off
                // 处于待命名新账号状态下禁止直接切其他槽位，防止未保存新账号被遗落
                item.isEnabled = !isBusy && !pending
                menu.addItem(item)
            }
        }

        // 3. 新增账号 / 保存命名 / 放弃新增
        if snapshot?.state.pendingNewSlot == true {
            let saveItem = NSMenuItem(
                title: "保存当前\(profile.shortDisplayName)新账号…",
                action: #selector(handleSavePendingNewAccount(_:)),
                keyEquivalent: ""
            )
            saveItem.target = self
            saveItem.representedObject = MenuActionContext(kind: kind)
            saveItem.isEnabled = !isBusy
            menu.addItem(saveItem)

            let discardItem = NSMenuItem(
                title: "放弃\(profile.shortDisplayName)新增并切回主力",
                action: #selector(handleDiscardPendingNewAccount(_:)),
                keyEquivalent: ""
            )
            discardItem.target = self
            discardItem.representedObject = MenuActionContext(kind: kind)
            discardItem.isEnabled = !isBusy
            menu.addItem(discardItem)
        } else {
            let addItem = NSMenuItem(
                title: "+ \(profile.shortDisplayName)新增账号登录…",
                action: #selector(handleBeginAddNewAccount(_:)),
                keyEquivalent: ""
            )
            addItem.target = self
            addItem.representedObject = MenuActionContext(kind: kind)
            addItem.isEnabled = !isBusy && (snapshot?.isConfigured == true)
            if let maxRecommended = profile.recommendedMaxAccounts {
                addItem.toolTip = "\(profile.shortDisplayName)单机建议不超过 \(maxRecommended) 个账号"
            }
            menu.addItem(addItem)
        }

        // 4. 应用便捷入口（例如豆包每日签到页）
        if let quickLinkTitle = profile.quickLinkTitle,
           profile.quickLinkURLString != nil {
            let linkItem = NSMenuItem(
                title: quickLinkTitle,
                action: #selector(handleOpenQuickLink(_:)),
                keyEquivalent: ""
            )
            linkItem.target = self
            linkItem.representedObject = MenuActionContext(kind: kind)
            linkItem.isEnabled = !isBusy
            menu.addItem(linkItem)
        }
    }

    // MARK: - Actions

    @objc private func handleSelectSlot(_ sender: NSMenuItem) {
        guard let context = sender.representedObject as? MenuActionContext,
              let targetSlot = context.slotName,
              let service = services[context.kind] else {
            return
        }
        let snapshot = snapshots[context.kind]
        let isSameActive = (snapshot?.state.pendingNewSlot == false && snapshot?.state.activeSlot == targetSlot)
        let message = isSameActive
            ? "正在打开\(service.profile.displayName)…"
            : "正在切换\(service.profile.displayName)到账号 \(targetSlot)…"

        runAsyncOperation(for: context.kind, busyMessage: message) { svc in
            try svc.switchToSlot(targetSlot)
        }
    }

    @objc private func handleBeginAddNewAccount(_ sender: NSMenuItem) {
        guard let context = sender.representedObject as? MenuActionContext,
              let service = services[context.kind] else {
            return
        }

        if let maxRecommended = service.profile.recommendedMaxAccounts,
           let currentCount = snapshots[context.kind]?.slots.count,
           currentCount >= maxRecommended {
            NSApp.activate(ignoringOtherApps: true)
            let confirm = NSAlert()
            confirm.messageText = "\(service.profile.shortDisplayName)单机建议不超过 \(maxRecommended) 个账号"
            confirm.informativeText = "当前已保存 \(currentCount) 个\(service.profile.shortDisplayName)账号。为降低账号风控或登录态异常风险，建议单台 Mac 不超过 \(maxRecommended) 个账号，是否仍继续新增登录？"
            confirm.alertStyle = .informational
            confirm.addButton(withTitle: "继续新增")
            confirm.addButton(withTitle: "取消")
            guard confirm.runModal() == .alertFirstButtonReturn else {
                return
            }
        }

        let message = "正在归档当前\(service.profile.shortDisplayName)账号并打开登录页…"
        runAsyncOperation(for: context.kind, busyMessage: message) { svc in
            try svc.beginAddNewAccount()
        }
    }

    @objc private func handleSavePendingNewAccount(_ sender: NSMenuItem) {
        guard let context = sender.representedObject as? MenuActionContext,
              let service = services[context.kind] else {
            return
        }
        let profile = service.profile
        let suggested = service.suggestNewSlotName() ?? ""

        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "保存当前\(profile.shortDisplayName)新账号"
        alert.informativeText = profile.slotNamePromptHint
        alert.alertStyle = .informational
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")

        let inputField = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        inputField.placeholderString = profile.slotNamePlaceholder
        inputField.stringValue = suggested
        alert.accessoryView = inputField
        alert.window.initialFirstResponder = inputField

        let response = alert.runModal()
        guard response == .alertFirstButtonReturn else {
            return
        }

        let name = inputField.stringValue
        runAsyncOperation(for: context.kind, busyMessage: "正在保存\(profile.shortDisplayName)新账号命名…") { svc in
            try svc.savePendingNewAccount(named: name)
        }
    }

    @objc private func handleDiscardPendingNewAccount(_ sender: NSMenuItem) {
        guard let context = sender.representedObject as? MenuActionContext,
              let service = services[context.kind] else {
            return
        }
        let profile = service.profile

        NSApp.activate(ignoringOtherApps: true)
        let confirm = NSAlert()
        confirm.messageText = "放弃\(profile.shortDisplayName)新增并切回主力账号？"
        confirm.informativeText = "此操作会先优雅退出\(profile.displayName)，将当前未命名的新账号临时目录移入废纸篓，并恢复主力账号。"
        confirm.alertStyle = .warning
        confirm.addButton(withTitle: "放弃并恢复主力")
        confirm.addButton(withTitle: "取消")

        guard confirm.runModal() == .alertFirstButtonReturn else {
            return
        }

        runAsyncOperation(for: context.kind, busyMessage: "正在清理并切回\(profile.shortDisplayName)主力账号…") { svc in
            try svc.discardPendingNewAccount()
        }
    }

    @objc private func handleOpenQuickLink(_ sender: NSMenuItem) {
        guard let context = sender.representedObject as? MenuActionContext,
              let service = services[context.kind],
              let urlString = service.profile.quickLinkURLString,
              let url = URL(string: urlString) else {
            return
        }

        if !NSWorkspace.shared.open(url) {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.alertStyle = .informational
            alert.messageText = service.profile.quickLinkTitle ?? "打开网页"
            alert.informativeText = "无法自动拉起浏览器，请手动访问以下网址：\n\(urlString)"
            alert.addButton(withTitle: "复制网址")
            alert.addButton(withTitle: "好")
            if alert.runModal() == .alertFirstButtonReturn {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(urlString, forType: .string)
            }
        }
    }

    @objc private func handleRefresh(_ sender: Any?) {
        refreshAllStatesAndUI(showAlertOnError: true)
    }

    @objc private func handleToggleLaunchAtLogin(_ sender: Any?) {
        let targetEnabled = !launchAgentManager.isEnabled()
        do {
            try launchAgentManager.setEnabled(targetEnabled)
            rebuildMenu()
        } catch {
            presentError(error)
        }
    }

    @objc private func handleQuit(_ sender: Any?) {
        NSApp.terminate(nil)
    }

    // MARK: - Async execution & alerts

    private func runAsyncOperation(
        for kind: ManagedAppKind,
        busyMessage: String,
        work: @escaping @Sendable (SlotSwitcherService) throws -> SwitcherSnapshot
    ) {
        guard !isBusy, let serviceRef = services[kind] else { return }
        self.isBusy = true
        self.busyMessage = busyMessage
        updateStatusBarButton()
        rebuildMenu()

        Task.detached(priority: .userInitiated) {
            let result: Result<SwitcherSnapshot, Error>
            do {
                let nextSnapshot = try work(serviceRef)
                result = .success(nextSnapshot)
            } catch {
                result = .failure(error)
            }

            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isBusy = false
                self.busyMessage = nil
                switch result {
                case let .success(nextSnapshot):
                    self.snapshots[kind] = nextSnapshot
                case let .failure(error):
                    self.presentError(error)
                    if let refreshed = try? serviceRef.refreshSnapshot() {
                        self.snapshots[kind] = refreshed
                    }
                }
                self.updateStatusBarButton()
                self.rebuildMenu()
            }
        }
    }

    private func presentError(_ error: Error) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning

        if let switcherError = error as? SwitcherError, switcherError.isAccessibilityDenied {
            alert.messageText = "需要“辅助功能”权限"
            alert.informativeText = switcherError.localizedDescription
            alert.addButton(withTitle: "打开系统设置")
            alert.addButton(withTitle: "稍后")
            let response = alert.runModal()
            if response == .alertFirstButtonReturn,
               let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                NSWorkspace.shared.open(url)
            }
            return
        }

        alert.messageText = "操作未完成"
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: "好")
        alert.runModal()
    }

    private func installWorkspaceObservers() {
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(
            self,
            selector: #selector(handleWorkspaceAppNotification(_:)),
            name: NSWorkspace.didLaunchApplicationNotification,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(handleWorkspaceAppNotification(_:)),
            name: NSWorkspace.didTerminateApplicationNotification,
            object: nil
        )
    }

    @objc private func handleWorkspaceAppNotification(_ notification: Notification) {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              let bundleID = app.bundleIdentifier,
              bundleID == SwitcherConstants.qwenWorkBundleIdentifier || bundleID == SwitcherConstants.doubaoBundleIdentifier else {
            return
        }
        guard !isBusy else { return }
        refreshAllStatesAndUI(showAlertOnError: false)
    }
}
