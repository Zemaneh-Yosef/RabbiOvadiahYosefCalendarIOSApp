// swift-tools-version:5.7
// Weather-, terrain- and haze-aware zmanim, ported from the ROYZmanim website (assets/js/astro, core/ROYZmanim.js).
import PackageDescription

let package = Package(
    name: "ROYZmanimKit",
    platforms: [.iOS(.v15), .watchOS(.v8), .macOS(.v12)],
    products: [.library(name: "ROYZmanimKit", targets: ["ROYZmanimKit"])],
    dependencies: [
        .package(url: "https://github.com/dentaljosh/KosherSwift.git", branch: "open-seams"),
    ],
    targets: [
        .target(name: "ROYZmanimKit", dependencies: ["KosherSwift"], resources: [.process("Resources")]),
        .testTarget(name: "ROYZmanimKitTests", dependencies: ["ROYZmanimKit"], exclude: ["Fixtures/generate"],
                    resources: [.copy("Fixtures")]),
    ]
)
