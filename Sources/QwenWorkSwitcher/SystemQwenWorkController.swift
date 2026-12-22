import AppKit
import ApplicationServices
import Foundation
import QwenWorkSwitcherCore

final class SystemQwenWorkController: AppControllerProtocol, @unchecked Sendable {
    private let profile: AppSlotProfile
    private let bundleIdentifier: String
    private let appPathPrefix: String
    private let confirmDialogPollInterval: TimeInterval = 0.25
    private let confirmDialogTimeout: TimeInterval = 4.0
    private let exitPollInterval: TimeInterval = 0.25
    private let exitTimeout: TimeInterval = 12.0

    init(
        profile: AppSlotProfile = .qwenWork,
        bundleIdentifier: String = SwitcherConstants.qwenWorkBundleIdentifier,
        appPathPrefix: String = SwitcherConstants.qwenWorkAppPath + "/"
    ) {
        self.profile = profile
        self.bundleIdentifier = bundleIdentifier
        self.appPathPrefix = appPathPrefix
    }

    func isAppRunning() -> Bool {
        if !NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).isEmpty {
            return true
        }
        return !runningQwenWorkPIDsFromPS().isEmpty
    }

    /// 优雅退出千问办公：严禁发送 SIGTERM，严格通过菜单栏“退出”项 + 自动点击确认窗 + 等待全进程退出
    func gracefulQuitApp() throws {
        guard isAppRunning() else {
            return
        }

        guard AXIsProcessTrusted() else {
            throw SwitcherError.accessibilityPermissionDenied(appName: profile.displayName)
        }

        let scriptResult = try triggerQuitMenuViaAppleScript()
        if scriptResult == "not_running" && !isAppRunning() {
            return
        }

        var confirmed = false
        let confirmDeadline = Date().addingTimeInterval(confirmDialogTimeout)
        while Date() < confirmDeadline {
            if !isAppRunning() {
                return
            }
            if clickQuitConfirmationDialogIfPresent() {
                confirmed = true
                break
            }
            Thread.sleep(forTimeInterval: confirmDialogPollInterval)
        }

        let exitDeadline = Date().addingTimeInterval(exitTimeout)
        var retryConfirmAttempts = 0
        while Date() < exitDeadline {
            if !isAppRunning() {
                // 等待文件锁和子进程句柄完全释放后再复检一次
                Thread.sleep(forTimeInterval: 0.25)
                if !isAppRunning() {
                    return
                }
            }
            if !confirmed && retryConfirmAttempts < 6 {
                retryConfirmAttempts += 1
                if clickQuitConfirmationDialogIfPresent() {
                    confirmed = true
                }
            }
            Thread.sleep(forTimeInterval: exitPollInterval)
        }

        throw SwitcherError.gracefulQuitTimedOut(
            appName: profile.displayName,
            timeoutSeconds: Int(exitTimeout)
        )
    }

    /// 始终通过默认路径启动千问办公，严禁传入 --user-data-dir
    func launchApp(activate: Bool) throws {
        var arguments: [String] = []
        if !activate {
            arguments.append("-g")
        }
        arguments.append(contentsOf: [
            "-b",
            bundleIdentifier,
            "--args",
            "--force-renderer-accessibility",
        ])

        let result = ProcessHelper.runProcess(executable: "/usr/bin/open", arguments: arguments)
        if result.exitCode != 0 {
            let detail = result.stderr.isEmpty ? "exit code \(result.exitCode)" : result.stderr
            throw SwitcherError.launchFailed(appName: profile.displayName, detail: detail)
        }
    }

    func activateApp() throws {
        let runningApps = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
        if let app = runningApps.first {
            app.activate(options: [.activateAllWindows])
            let result = ProcessHelper.runProcess(executable: "/usr/bin/open", arguments: ["-b", bundleIdentifier])
            if result.exitCode != 0 {
                let detail = result.stderr.isEmpty ? "exit code \(result.exitCode)" : result.stderr
                throw SwitcherError.launchFailed(appName: profile.displayName, detail: detail)
            }
        } else {
            try launchApp(activate: true)
        }
    }

    func detectSuggestedSlotName() -> String? {
        guard AXIsProcessTrusted() else {
            return nil
        }
        guard let pid = primaryRunningPID() else {
            return nil
        }
        let appElement = AXUIElementCreateApplication(pid)
        guard let windows = copyElementArrayAttribute(appElement, attribute: kAXWindowsAttribute as CFString) else {
            return nil
        }

        var collectedTexts: [String] = []
        var visited = 0
        let maxNodes = 500
        var queue: [AXUIElement] = windows

        while !queue.isEmpty && visited < maxNodes {
            let current = queue.removeFirst()
            visited += 1

            for attr in [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute] {
                if let text = copyStringAttribute(current, attribute: attr as CFString), !text.isEmpty {
                    collectedTexts.append(text)
                }
            }

            if let children = copyElementArrayAttribute(current, attribute: kAXChildrenAttribute as CFString) {
                queue.append(contentsOf: children)
            }
        }

        return SlotsMarkdownParser.extractSuggestedSlotName(from: collectedTexts)
    }

    // MARK: - Private helpers

    private func triggerQuitMenuViaAppleScript() throws -> String {
        let script = """
        tell application "System Events"
            set targetProcs to (every process whose bundle identifier is "\(bundleIdentifier)")
            if (count of targetProcs) is 0 then
                if exists process "QwenWorkCN" then
                    set targetProcs to {process "QwenWorkCN"}
                else
                    return "not_running"
                end if
            end if
            tell item 1 of targetProcs
                click (first menu item of menu 1 of menu bar item 2 of menu bar 1 whose name starts with "退出")
            end tell
            return "clicked"
        end tell
        """

        let result = ProcessHelper.runProcess(executable: "/usr/bin/osascript", arguments: ["-e", script])
        if result.exitCode != 0 {
            let stderr = result.stderr
            if ProcessHelper.isAccessibilityOrAutomationError(stderr) {
                throw SwitcherError.accessibilityPermissionDenied(appName: profile.displayName)
            }
            throw SwitcherError.appleScriptFailed(
                appName: profile.displayName,
                detail: stderr.isEmpty ? "exit code \(result.exitCode)" : stderr
            )
        }
        return result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 双通道点击退出确认弹窗：先检查 AX 弹窗，同时支持 System Events 遍历 `windows of process "QwenWorkCN"` 点击 `button "退出"`
    private func clickQuitConfirmationDialogIfPresent() -> Bool {
        if clickConfirmButtonViaAX() {
            return true
        }
        return clickConfirmButtonViaAppleScript()
    }

    private func clickConfirmButtonViaAX() -> Bool {
        guard let pid = primaryRunningPID() else {
            return false
        }
        let appElement = AXUIElementCreateApplication(pid)
        guard let windows = copyElementArrayAttribute(appElement, attribute: kAXWindowsAttribute as CFString) else {
            return false
        }

        for window in windows {
            let size = copySizeAttribute(window)
            let title = copyStringAttribute(window, attribute: kAXTitleAttribute as CFString) ?? ""
            let isNarrowDialog = (size != nil && size!.width > 0 && size!.width < 520)
            let isUntitledModal = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if !isNarrowDialog && !isUntitledModal && !windowContainsQuitPromptText(window) {
                continue
            }
            if let quitButton = findQuitButton(in: window) {
                let status = AXUIElementPerformAction(quitButton, kAXPressAction as CFString)
                if status == .success {
                    return true
                }
            }
        }
        return false
    }

    /// 实测千问办公退出确认窗为无标题模态窗，直接通过 System Events 遍历 `windows of process "QwenWorkCN"` 查找并点击 `button "退出"` 100% 稳定命中
    private func clickConfirmButtonViaAppleScript() -> Bool {
        let script = """
        tell application "System Events"
            set targetProcs to (every process whose bundle identifier is "\(bundleIdentifier)")
            if (count of targetProcs) is 0 then
                if exists process "QwenWorkCN" then
                    set targetProcs to {process "QwenWorkCN"}
                else
                    return "none"
                end if
            end if
            tell item 1 of targetProcs
                repeat with w in windows
                    try
                        if exists button "退出" of w then
                            click button "退出" of w
                            return "clicked"
                        end if
                    end try
                    try
                        if exists (first button of w whose name is "退出") then
                            click (first button of w whose name is "退出")
                            return "clicked"
                        end if
                    end try
                    try
                        if (count of sheets of w) > 0 then
                            repeat with sh in sheets of w
                                if exists button "退出" of sh then
                                    click button "退出" of sh
                                    return "clicked"
                                end if
                            end repeat
                        end if
                    end try
                end repeat
            end tell
            return "none"
        end tell
        """
        let result = ProcessHelper.runProcess(executable: "/usr/bin/osascript", arguments: ["-e", script])
        return result.exitCode == 0 && result.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "clicked"
    }

    private func windowContainsQuitPromptText(_ window: AXUIElement) -> Bool {
        var queue: [AXUIElement] = [window]
        var visited = 0
        while !queue.isEmpty && visited < 120 {
            let element = queue.removeFirst()
            visited += 1
            for attr in [kAXTitleAttribute, kAXValueAttribute, kAXDescriptionAttribute] {
                if let text = copyStringAttribute(element, attribute: attr as CFString),
                   text.contains("确定要退出") {
                    return true
                }
            }
            if let children = copyElementArrayAttribute(element, attribute: kAXChildrenAttribute as CFString) {
                queue.append(contentsOf: children)
            }
        }
        return false
    }

    private func findQuitButton(in root: AXUIElement) -> AXUIElement? {
        var queue: [AXUIElement] = [root]
        var visited = 0
        while !queue.isEmpty && visited < 200 {
            let element = queue.removeFirst()
            visited += 1
            let role = copyStringAttribute(element, attribute: kAXRoleAttribute as CFString)
            if role == (kAXButtonRole as String) {
                let title = copyStringAttribute(element, attribute: kAXTitleAttribute as CFString) ?? ""
                let desc = copyStringAttribute(element, attribute: kAXDescriptionAttribute as CFString) ?? ""
                let label = title.isEmpty ? desc : title
                if label == "退出" || (label.hasPrefix("退出") && !label.contains("取消")) {
                    return element
                }
            }
            if let children = copyElementArrayAttribute(element, attribute: kAXChildrenAttribute as CFString) {
                queue.append(contentsOf: children)
            }
        }
        return nil
    }

    private func primaryRunningPID() -> pid_t? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).first?.processIdentifier
    }

    private func runningQwenWorkPIDsFromPS() -> [pid_t] {
        ProcessHelper.listRunningProcesses()
            .filter { $0.command.contains(appPathPrefix) }
            .map(\.pid)
    }

    private func copyStringAttribute(_ element: AXUIElement, attribute: CFString) -> String? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute, &value)
        guard status == .success, let str = value as? String else {
            return nil
        }
        return str
    }

    private func copyElementArrayAttribute(_ element: AXUIElement, attribute: CFString) -> [AXUIElement]? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute, &value)
        guard status == .success, let array = value as? [AXUIElement] else {
            return nil
        }
        return array
    }

    private func copySizeAttribute(_ element: AXUIElement) -> CGSize? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &value)
        guard status == .success, let cfValue = value, CFGetTypeID(cfValue) == AXValueGetTypeID() else {
            return nil
        }
        let axValue = cfValue as! AXValue
        guard AXValueGetType(axValue) == .cgSize else {
            return nil
        }
        var size = CGSize.zero
        return AXValueGetValue(axValue, .cgSize, &size) ? size : nil
    }
}
