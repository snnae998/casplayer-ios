// swift-tools-version:5.9
import PackageDescription

// MPVKit 1.1.1 二进制目标改名本地包：与 KSPlayer 的 FFmpegKit 同名模块冲突，
// SwiftPM 全图解析会拒。改名后仅链接，import 仍用 xcframework 内的 Libmpv 模块。
let package = Package(
    name: "MPVKitLocal",
    platforms: [.iOS(.v15)],
    products: [.library(name: "MPVKitLocal", targets: ["_MPVKitLocal"])],
    targets: [
        .target(name: "_MPVKitLocal", dependencies: ["Libmpv_GPLMPV", "LibsslMPV", "LibcryptoMPV", "MoltenVKMPV", "LibdoviMPV", "LibunibreakMPV", "Libuavs3dMPV", "LibuchardetMPV", "LibblurayMPV"],
                path: "Sources/_MPVKitLocal",
                linkerSettings: [
                    .linkedFramework("AVFoundation"), .linkedFramework("CoreAudio"),
                    .linkedFramework("AudioToolbox"), .linkedFramework("CoreVideo"),
                    .linkedFramework("CoreFoundation"), .linkedFramework("CoreMedia"),
                    .linkedFramework("Metal"), .linkedFramework("VideoToolbox"),
                    .linkedLibrary("bz2"), .linkedLibrary("iconv"), .linkedLibrary("expat"),
                    .linkedLibrary("resolv"), .linkedLibrary("xml2"), .linkedLibrary("z"),
                    .linkedLibrary("c++"),
                ]),
        .binaryTarget(name: "Libmpv_GPLMPV", url: "https://github.com/mpvkit/MPVKit/releases/download/1.1.1/Libmpv-GPL.xcframework.zip", checksum: "bc09b27cda018bde9e2e97e71427e17eef0ee716f1a07aa2b7149e4ecad88dc8"),
        .binaryTarget(name: "LibsslMPV", url: "https://github.com/mpvkit/openssl-build/releases/download/3.3.5/Libssl.xcframework.zip", checksum: "ff5ffd43d015d7285fd37e4a3145b25cbd8d2842740bd629a711c299a20e226a"),
        .binaryTarget(name: "LibcryptoMPV", url: "https://github.com/mpvkit/openssl-build/releases/download/3.3.5/Libcrypto.xcframework.zip", checksum: "593283be2a90f7fd66f6e6ed331b2f099cf403e0926fe3b4ac09a7062b793965"),
        .binaryTarget(name: "MoltenVKMPV", url: "https://github.com/mpvkit/moltenvk-build/releases/download/1.4.2/MoltenVK.xcframework.zip", checksum: "aee189c54ad7c62bf734a3dc51eb4cfad5685d1d63b0ec519ecd1b437c332418"),
        .binaryTarget(name: "LibdoviMPV", url: "https://github.com/mpvkit/libdovi-build/releases/download/3.3.2/Libdovi.xcframework.zip", checksum: "e693e239808350868e79c5448ef9f02e2716bc822dd8632a41a368a1eae5ca7d"),
        .binaryTarget(name: "LibunibreakMPV", url: "https://github.com/mpvkit/libass-build/releases/download/0.17.5/Libunibreak.xcframework.zip", checksum: "940d9833cf4477d0a260d9f2b4066125bc0ff7bbc111ac3c90e774765b77a559"),
        .binaryTarget(name: "Libuavs3dMPV", url: "https://github.com/mpvkit/libuavs3d-build/releases/download/1.2.1-fix/Libuavs3d.xcframework.zip", checksum: "bd5256081486d16c51c868d755bf70266c424b54c895269580de44ec6707f789"),
        .binaryTarget(name: "LibuchardetMPV", url: "https://github.com/mpvkit/libuchardet-build/releases/download/0.0.8/Libuchardet.xcframework.zip", checksum: "ea4f548a230a755e059144657cc9e2ff563c1cdeae03974c38f8b6e1a40303fb"),
        .binaryTarget(name: "LibblurayMPV", url: "https://github.com/mpvkit/libbluray-build/releases/download/1.4.0/Libbluray.xcframework.zip", checksum: "bc037d34e2b0b5ab7f202fb371f5fb298136cc66fdf406c2172185d06f53f18d"),
    ]
)
