import AppKit
import Foundation
import QwenWorkSwitcherCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var menuBarController: MenuBarController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 避免同时启动多个重复菜单栏图标
        if let bundleID = Bundle.main.bundleIdentifier {
            let sameApps = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            let currentPID = ProcessInfo.processInfo.processIdentifier
            if sameApps.contains(where: { $0.processIdentifier != currentPID }) {
                NSApp.terminate(nil)
                return
            }
        }

        NSApp.setActivationPolicy(.accessory)

        // 1. 千问办公槽位服务
        let qwenStateStore = StateStore(
            profile: .qwenWork,
            stateFileURL: StateStore.defaultStateFileURL(for: .qwenWork),
            slotsMarkdownURL: nil
        )
        let qwenDirectoryManager = SlotDirectoryManager(profile: .qwenWork)
        let qwenController = SystemQwenWorkController()
        let qwenService = SlotSwitcherService(
            profile: .qwenWork,
            stateStore: qwenStateStore,
            directoryManager: qwenDirectoryManager,
            appController: qwenController
        )

        // 2. 豆包桌面端槽位服务
        let doubaoStateStore = StateStore(
            profile: .doubao,
            stateFileURL: StateStore.defaultStateFileURL(for: .doubao),
            slotsMarkdownURL: nil
        )
        let doubaoDirectoryManager = SlotDirectoryManager(profile: .doubao)
        let doubaoController = SystemDoubaoController()
        let doubaoService = SlotSwitcherService(
            profile: .doubao,
            stateStore: doubaoStateStore,
            directoryManager: doubaoDirectoryManager,
            appController: doubaoController
        )

        let launchAgentManager = LaunchAgentManager()

        menuBarController = MenuBarController(
            qwenService: qwenService,
            doubaoService: doubaoService,
            launchAgentManager: launchAgentManager
        )
    }

    func applicationWillTerminate(_ notification: Notification) {
        menuBarController?.cleanupObservers()
    }
}
