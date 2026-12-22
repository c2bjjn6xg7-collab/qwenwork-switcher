import Foundation

public typealias LaunchctlRunner = @Sendable ([String]) -> Int32

public final class LaunchAgentManager: Sendable {
    public let label: String
    public let plistURL: URL
    public let executablePath: String
    private let uid: uid_t
    private let runLaunchctl: LaunchctlRunner

    public init(
        label: String = SwitcherConstants.launchAgentLabel,
        plistURL: URL = LaunchAgentManager.defaultPlistURL(),
        executablePath: String = SwitcherConstants.installedAppExecutablePath,
        uid: uid_t = getuid(),
        runLaunchctl: @escaping LaunchctlRunner = LaunchAgentManager.systemLaunchctlRunner
    ) {
        self.label = label
        self.plistURL = plistURL
        self.executablePath = executablePath
        self.uid = uid
        self.runLaunchctl = runLaunchctl
    }

    public static func defaultPlistURL(homeDirectoryURL: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        homeDirectoryURL
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("LaunchAgents", isDirectory: true)
            .appendingPathComponent("\(SwitcherConstants.launchAgentLabel).plist", isDirectory: false)
    }

    public func isEnabled() -> Bool {
        FileManager.default.fileExists(atPath: plistURL.path)
    }

    public func setEnabled(_ enabled: Bool) throws {
        if enabled {
            try enable()
        } else {
            try disable()
        }
    }

    public func enable() throws {
        let parent = plistURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            let plistObject: [String: Any] = [
                "Label": label,
                "ProgramArguments": [executablePath],
                "RunAtLoad": true,
                "KeepAlive": false,
                "ProcessType": "Interactive",
            ]
            let data = try PropertyListSerialization.data(
                fromPropertyList: plistObject,
                format: .xml,
                options: 0
            )
            try data.write(to: plistURL, options: [.atomic])
        } catch {
            throw SwitcherError.ioFailed("写入开机自启配置失败（\(plistURL.path)）：\(error.localizedDescription)")
        }

        // 先尝试清理旧注册再 bootstrap，忽略重复加载时的非致命返回码
        _ = runLaunchctl(["bootout", "gui/\(uid)/\(label)"])
        _ = runLaunchctl(["bootstrap", "gui/\(uid)", plistURL.path])
        _ = runLaunchctl(["enable", "gui/\(uid)/\(label)"])
    }

    public func disable() throws {
        _ = runLaunchctl(["bootout", "gui/\(uid)/\(label)"])
        if FileManager.default.fileExists(atPath: plistURL.path) {
            do {
                try FileManager.default.removeItem(at: plistURL)
            } catch {
                throw SwitcherError.ioFailed("移除开机自启配置失败（\(plistURL.path)）：\(error.localizedDescription)")
            }
        }
    }

    public static func systemLaunchctlRunner(_ arguments: [String]) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus
        } catch {
            return -1
        }
    }
}
