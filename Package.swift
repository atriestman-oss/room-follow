// swift-tools-version: 6.2
import PackageDescription

// The sound engine and the echo remover run in real time, also in a debug build.
let fast = "-O3"

let package = Package(
  name: "RoomFollow",
  platforms: [.macOS("26.0")],
  targets: [
    .target(name: "CEngine", cSettings: [.unsafeFlags([fast])]),
    .target(
      name: "CEcho",
      exclude: [
        "README.md", "webrtc/LICENSE", "webrtc/PATENTS", "webrtc/common_audio/third_party/ooura/LICENSE",
      ],
      cxxSettings: [.headerSearchPath("shim"), .headerSearchPath("webrtc"), .unsafeFlags([fast])]),
    .executableTarget(
      name: "RoomFollow", dependencies: ["CEngine", "CEcho"], swiftSettings: [.swiftLanguageMode(.v5)]),
    .target(
      name: "Simulations", dependencies: ["CEngine", "CEcho"], path: "Tests/Simulations",
      cSettings: [.unsafeFlags([fast])]),
    .testTarget(
      name: "RoomFollowTests", dependencies: ["RoomFollow", "CEngine", "Simulations"],
      swiftSettings: [.swiftLanguageMode(.v5)]),
  ],
  cxxLanguageStandard: .cxx20
)
