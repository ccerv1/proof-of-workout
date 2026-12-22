// swift-tools-version:5.9
import PackageDescription

// Everything that does not need an iPhone: packet framing, decoding, sync and
// storage. Builds on macOS and Linux so it can be tested without a ring.
let package = Package(
    name: "RingCore",
    platforms: [.iOS(.v17), .macOS(.v13)],
    products: [.library(name: "RingCore", targets: ["RingCore"])],
    targets: [
        .systemLibrary(name: "CSQLite", providers: [.apt(["libsqlite3-dev"])]),
        .target(
            name: "RingCore",
            dependencies: [.target(name: "CSQLite", condition: .when(platforms: [.linux]))]
        ),
        .testTarget(name: "RingCoreTests", dependencies: ["RingCore"]),
    ]
)
