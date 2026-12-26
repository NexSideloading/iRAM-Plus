// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SideSign",
    platforms: [
        .iOS(.v15),
        .macOS(.v12),
        .tvOS(.v15),
        .watchOS(.v8),
        .visionOS(.v1)
    ],
    products: [
        .library(name: "SideSign", type: .static, targets: ["SideSign"])
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-crypto.git", exact: "4.3.1"),
        .package(url: "https://github.com/mahee96/CodeSignKit.git", branch: "main"),
        .package(url: "https://github.com/mahee96/GSACryptoKit.git", branch: "main"),
        .package(url: "https://github.com/SideStore/libdeflate", branch: "master"),
        .package(url: "https://github.com/mahee96/AnisetteKit.git", branch: "main")
    ],
    targets: [
        .target(
            name: "SideSign",
            dependencies: [
                .product(name: "libdeflate", package: "libdeflate"),
                .product(name: "Crypto", package: "swift-crypto"),
                "AnisetteKit",
                "CodeSignKit",
                "GSACryptoKit"
            ],
            path: "Sources"
        )
    ],
    swiftLanguageModes: [.v6],
    cLanguageStandard: .gnu11
)
