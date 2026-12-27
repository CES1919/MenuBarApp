// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MenuBarApp",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "ProcexpModel", targets: ["ProcexpModel"]),
        .library(name: "ProcexpSampling", targets: ["ProcexpSampling"]),
        .library(name: "ProcexpNetwork", targets: ["ProcexpNetwork"]),
        .library(name: "ProcexpGraphs", targets: ["ProcexpGraphs"]),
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
