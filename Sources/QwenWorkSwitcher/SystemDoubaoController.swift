import AppKit
import Darwin
import Foundation
import QwenWorkSwitcherCore

final class SystemDoubaoController: AppControllerProtocol, @unchecked Sendable {
    private let profile: AppSlotProfile
    private let bundleIdentifier: String
    private let mainExitPollInterval: TimeInterval = 0.25
    private let mainExitTimeout: TimeInterval = 10.0
    private let helperExitWaitTimeout: TimeInterval = 1.0

    init(
        profile: AppSlotProfile = .doubao,
        bundleIdentifier: String = SwitcherConstants.doubaoBundleIdentifier
    ) {
        self.profile = profile
        self.bundleIdentifier = bundleIdentifier
    }

    /// 判断豆包主应用（或其内置浏览器进程）是否在运行，绝不宽泛匹配 doubao 字符串，绝不命中 doubao_cli
    func isAppRunning() -> Bool {
        if !NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).isEmpty {
            return true
        }
        return !runningMainOrBrowserPIDs().isEmpty
    }

    func needsGracefulQuitBeforeMutation() -> Bool {
        isAppRunning() || !runningMenuBarHelperPIDs().isEmpty
    }

    /// 豆包优雅退出流程：
    /// 1. AppleScript 优雅退出 `com.bot.pc.doubao` 主进程，轮询等待 `/Applications/Doubao.app/Contents/MacOS/Doubao` 及内置浏览器进程退出（最多 10 秒）；
    /// 2. 温和终止豆包菜单栏常驻助手：仅精准匹配 `/Applications/Doubao.app/Contents/Helpers/豆包.app` 发送 SIGTERM 并等待最多 1 秒（绝不碰 doubao_cli）；
    /// 3. 二次确认主进程完全退出后才允许执行原子目录改名。
    func gracefulQuitApp() throws {
        if isAppRunning() {
            try requestGracefulQuitViaAppleScript()

            let exitDeadline = Date().addingTimeInterval(mainExitTimeout)
            while Date() < exitDeadline {
                if !isAppRunning() {
                    break
                }
                Thread.sleep(forTimeInterval: mainExitPollInterval)
            }
        }

        // 温和终止豆包菜单栏常驻助手（严格精准匹配 Helpers/豆包.app，绝不误杀 doubao_cli）
        terminateMenuBarHelperGently()

        // 确认主进程已完全退出
        if isAppRunning() {
            throw SwitcherError.gracefulQuitTimedOut(
                appName: profile.displayName,
                timeoutSeconds: Int(mainExitTimeout)
            )
        }

        // 短暂缓冲并复检一次，确保文件锁和句柄完全释放
        Thread.sleep(forTimeInterval: 0.25)
        if isAppRunning() {
            throw SwitcherError.appStillRunning(appName: profile.displayName)
        }
    }

    /// 严禁使用 --user-data-dir，始终使用默认路径启动豆包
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
        nil
    }

    // MARK: - Private helpers

    private func requestGracefulQuitViaAppleScript() throws {
        let script = """
        if application id "\(bundleIdentifier)" is running then
            tell application id "\(bundleIdentifier)" to quit
        end if
        """
        let result = ProcessHelper.runProcess(executable: "/usr/bin/osascript", arguments: ["-e", script])
        if result.exitCode != 0 {
            let stderr = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw SwitcherError.appleScriptFailed(
                appName: profile.displayName,
                detail: stderr.isEmpty ? "exit code \(result.exitCode)" : stderr
            )
        }
    }

    private func terminateMenuBarHelperGently() {
        let helperPIDs = runningMenuBarHelperPIDs()
        guard !helperPIDs.isEmpty else {
            return
        }

        for pid in helperPIDs {
            _ = Darwin.kill(pid, SIGTERM)
        }

        let deadline = Date().addingTimeInterval(helperExitWaitTimeout)
        while Date() < deadline {
            if runningMenuBarHelperPIDs().isEmpty {
                break
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
    }

    private func runningMainOrBrowserPIDs() -> [pid_t] {
        ProcessHelper.listRunningProcesses()
            .filter { DoubaoProcessMatcher.isMainOrBrowserProcess(command: $0.command) }
            .map(\.pid)
    }

    private func runningMenuBarHelperPIDs() -> [pid_t] {
        ProcessHelper.listRunningProcesses()
            .filter { DoubaoProcessMatcher.isMenuBarHelperProcess(command: $0.command) }
            .map(\.pid)
    }
}
