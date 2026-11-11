// swift-tools-version:6.0
import PackageDescription

// ChargeGuard — a free, open battery charge manager for Apple Silicon Macs.
//
// Layout:
//   CSMC              C shim with the AppleSMC user-client structs (exact memory layout).
//   SMCKit            Swift SMC read/write + ChargingHardware (CHTE/CHIE/CH0B/CH0C/CH0I/ACLC).
//   ChargeGuardShared Pure models, constants, IPC wire format + socket client. No IOKit.
//   BatteryKit        Reads battery/adapter/power info (IOKit registry + SMC sensors), energy apps.
//   ChargeCore        Pure, unit-tested charging state machine (no I/O).
//   HelperKit         Root daemon logic: socket server, actuator, sleep hooks, persistence, schedules.
//   ChargeGuardHelper Thin executable for the LaunchDaemon.
//   ChargeGuardCLI    `chargeguard` command-line tool.
//   ChargeGuardUI     SwiftUI/AppKit UI library (all views + AppModel).
//   ChargeGuardApp    Thin app executable (@main).
//   UISnapshots       Renders every page offscreen to PNG for visual verification.
let package = Package(
    name: "ChargeGuard",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "ChargeGuardApp", targets: ["ChargeGuardApp"]),
        .executable(name: "chargeguard-helper", targets: ["ChargeGuardHelper"]),
        .executable(name: "chargeguard", targets: ["ChargeGuardCLI"]),
        .executable(name: "ui-snapshots", targets: ["UISnapshots"]),
    ],
    targets: [
        .target(
            name: "CSMC",
            linkerSettings: [.linkedFramework("IOKit")]
        ),
        .target(name: "ChargeGuardShared"),
        .target(
            name: "SMCKit",
            dependencies: ["CSMC", "ChargeGuardShared"],
            linkerSettings: [.linkedFramework("IOKit")]
        ),
        .target(
            name: "BatteryKit",
            dependencies: ["SMCKit", "ChargeGuardShared"],
            linkerSettings: [.linkedFramework("IOKit")]
        ),
        .target(name: "ChargeCore", dependencies: ["ChargeGuardShared"]),
        .target(
            name: "HelperKit",
            dependencies: ["SMCKit", "BatteryKit", "ChargeCore", "ChargeGuardShared"],
            linkerSettings: [.linkedFramework("IOKit")]
        ),
        .executableTarget(name: "ChargeGuardHelper", dependencies: ["HelperKit"]),
        .executableTarget(name: "ChargeGuardCLI", dependencies: ["ChargeGuardShared", "BatteryKit", "SMCKit"]),
        .target(
            name: "ChargeGuardUI",
            dependencies: ["ChargeGuardShared", "BatteryKit", "SMCKit"],
            linkerSettings: [.linkedFramework("ServiceManagement"), .linkedFramework("UserNotifications")]
        ),
        .executableTarget(name: "ChargeGuardApp", dependencies: ["ChargeGuardUI"]),
        .executableTarget(name: "UISnapshots", dependencies: ["ChargeGuardUI"]),

        .testTarget(name: "SharedTests", dependencies: ["ChargeGuardShared"]),
        .testTarget(name: "SMCKitTests", dependencies: ["SMCKit"]),
        .testTarget(name: "BatteryKitTests", dependencies: ["BatteryKit"]),
        .testTarget(name: "ChargeCoreTests", dependencies: ["ChargeCore", "ChargeGuardShared"]),
        .testTarget(name: "HelperKitTests", dependencies: ["HelperKit"]),
        // CLI logic (restore-defaults) plus the install/uninstall scripts and the LaunchDaemon
        // plist, run against a fake root with stub launchctl/codesign (never the real system).
        .testTarget(name: "PackagingTests", dependencies: ["ChargeGuardCLI", "SMCKit", "ChargeGuardShared"]),
        // App-side logic (config sync, time estimates, privileged-command building); the same
        // checks `ui-snapshots --selftest` runs. Pure: preview models only, no helper or SMC.
        .testTarget(name: "ChargeGuardUITests", dependencies: ["ChargeGuardUI", "ChargeGuardShared"]),
    ],
    swiftLanguageModes: [.v5]
)
