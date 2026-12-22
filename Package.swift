// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "QwenWorkSwitcher",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .library(
            name: "QwenWorkSwitcherCore",
            targets: ["QwenWorkSwitcherCore"]
        ),
        .executable(
            name: "QwenWorkSwitcher",
            targets: ["QwenWorkSwitcher"]
        ),
    ],
    targets: [
        .target(
            name: "QwenWorkSwitcherCore",
            path: "Sources/QwenWorkSwitcherCore"
        ),
        .executableTarget(
            name: "QwenWorkSwitcher",
            dependencies: ["QwenWorkSwitcherCore"],
            path: "Sources/QwenWorkSwitcher"
        ),
        .executableTarget(
            name: "QwenWorkSwitcherTests",
            dependencies: ["QwenWorkSwitcherCore"],
            path: "Tests/QwenWorkSwitcherCoreTests"
        ),
    ]
)
