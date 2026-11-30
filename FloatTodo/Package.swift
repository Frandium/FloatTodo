// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "FloatTodo",
    platforms: [
        .macOS(.v13)
    ],
    targets: [
        .executableTarget(
            name: "FloatTodo",
            path: "Sources/FloatTodo"
        )
    ]
)
