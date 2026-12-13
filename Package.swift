// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "stew",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .executable(name: "stew", targets: ["stew"]),
        .library(name: "StewLink", targets: ["StewLink", "StewCore"]),
    ],
    targets: [
        .target(name: "StewCore"),
        .target(name: "StewLink", dependencies: ["StewCore"]),
        .executableTarget(
            name: "stew",
            dependencies: ["StewCore", "StewLink"],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [.linkedFramework("Carbon"), .linkedFramework("AppKit"), .linkedFramework("AudioToolbox")]
        ),
        // The pure parts of pam_stew.so, the PAM module for sudo approval, so the tests call
        // them. scripts/build-pam.sh compiles the module itself, with pam/pam_stew.c.
        .target(
            name: "StewSudoModule",
            path: "pam",
            exclude: ["pam_stew.c"],
            sources: ["stew_sudo.c", "stew_sudo_socket.c", "stew_sudo_peer.c"],
            publicHeadersPath: "include",
            linkerSettings: [.linkedFramework("Security"), .linkedFramework("CoreFoundation")]
        ),
        .testTarget(name: "StewCoreTests", dependencies: ["StewCore"]),
        .testTarget(name: "StewSudoModuleTests", dependencies: ["StewSudoModule", "StewCore"]),
        .testTarget(name: "StewLinkTests", dependencies: ["StewLink", "StewCore"]),
        // A stand-in iPhone for end-to-end tests against a relay: pairs, decrypts recorded pushes, answers.
        .executableTarget(name: "stew-test-phone", dependencies: ["StewLink", "StewCore"], path: "Tests/TestPhone"),
    ]
)
