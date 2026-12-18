// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CodexAccountSwitcher",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "SwitcherCore", targets: ["SwitcherCore"]),
        .executable(name: "CodexAccountSwitcher", targets: ["CodexAccountSwitcher"]),
    ],
    targets: [
        .target(name: "SwitcherCore"),
        .executableTarget(name: "CodexAccountSwitcher", dependencies: ["SwitcherCore"]),
        .testTarget(name: "CodexAccountSwitcherTests", dependencies: ["CodexAccountSwitcher"]),
        .testTarget(name: "SwitcherCoreTests", dependencies: ["SwitcherCore"]),
    ],
    swiftLanguageModes: [.v6]
)
