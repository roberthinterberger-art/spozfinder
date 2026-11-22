// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Spozfinder",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "Spozfinder",
            path: "Sources/Spozfinder"
        ),
        .executableTarget(
            name: "Spozfont",
            path: "Sources/Spozfont"
        ),
    ]
)
