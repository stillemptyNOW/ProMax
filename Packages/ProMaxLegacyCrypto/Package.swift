// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ProMaxLegacyCrypto",
    platforms: [.iOS(.v17), .macOS(.v13)],
    products: [.library(name: "ProMaxLegacyCrypto", targets: ["ProMaxLegacyCrypto"])],
    targets: [
        .target(
            name: "ProMaxLegacyCryptoCore",
            path: "Vendor",
            exclude: [
                "src/kc_all.c",
                "README.md", "LICENSE", "Makefile", "CMakeLists.txt",
                "docs", "tests", "tools",
                "third_party/monocypher/LICENCE.md", "third_party/monocypher/SOURCE"
            ],
            sources: ["src", "third_party/monocypher"],
            publicHeadersPath: "include",
            cSettings: [
                .headerSearchPath("src"),
                .headerSearchPath("third_party/monocypher"),
                .define("KC_BUILDING")
            ]
        ),
        .target(name: "ProMaxLegacyCrypto", dependencies: ["ProMaxLegacyCryptoCore"]),
        .testTarget(name: "ProMaxLegacyCryptoTests", dependencies: ["ProMaxLegacyCrypto", "ProMaxLegacyCryptoCore"])
    ],
    cLanguageStandard: .c99
)
