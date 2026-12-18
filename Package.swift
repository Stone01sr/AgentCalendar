// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AgentCalendar",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "AgentCalendarCore",
            targets: ["AgentCalendarCore"]
        ),
        .executable(
            name: "AgentCalendar",
            targets: ["AgentCalendar"]
        )
    ],
    targets: [
        .target(
            name: "AgentCalendarCore",
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        ),
        .executableTarget(
            name: "AgentCalendar",
            dependencies: ["AgentCalendarCore"]
        ),
        .testTarget(
            name: "AgentCalendarCoreTests",
            dependencies: ["AgentCalendarCore"]
        )
    ]
)
