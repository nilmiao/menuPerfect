// swift-tools-version:5.10
import PackageDescription

let package = Package(
  name: "MenuPerfect",
  platforms: [.macOS(.v14)],
  targets: [
    .executableTarget(name: "MenuPerfect", path: "Sources/MenuPerfect"),
    .executableTarget(name: "mp-drag", path: "Sources/mp-drag"),
  ]
)
