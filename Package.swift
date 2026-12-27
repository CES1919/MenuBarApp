// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MenuBarApp",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "ProcexpModel", type: .static, targets: ["ProcexpModel"]),
        .library(name: "ProcexpSampling", type: .static, targets: ["ProcexpSampling"]),
        .library(name: "ProcexpNetwork", type: .static, targets: ["ProcexpNetwork"]),
        .library(name: "ProcexpGraphs", type: .static, targets: ["ProcexpGraphs"]),
        .executable(name: "MonitorSmoke", targets: ["MonitorSmoke"]),
    ],
    targets: [
        .target(name: "ProcexpModel"),
        .target(name: "ProcexpSampling", dependencies: ["ProcexpModel"]),
        .target(name: "ProcexpNetwork", dependencies: ["ProcexpModel"]),
        .target(name: "ProcexpGraphs", dependencies: ["ProcexpModel"]),
        .executableTarget(
            name: "MonitorSmoke",
            dependencies: [
                "ProcexpModel",
                "ProcexpSampling",
                "ProcexpNetwork",
                "ProcexpGraphs",
            ]
        ),
    ]
)
