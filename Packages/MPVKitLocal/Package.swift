// swift-tools-version:5.9
import PackageDescription

// MPVKit 1.1.1 二进制目标改名本地包：与 KSPlayer 的 FFmpegKit 同名模块冲突，
// SwiftPM 全图解析会拒。改名后仅链接，import 仍用 xcframework 内的 Libmpv 模块。
let package = Package(
    name: "MPVKitLocal",
    platforms: [.iOS(.v15)],
    products: [.library(name: "MPVKitLocal", targets: ["_MPVKitLocal"])],
    targets: [
        .target(name: "_MPVKitLocal", dependencies: ["Libmpv_GPLMPV", "Libavcodec_GPLMPV", "Libavdevice_GPLMPV", "Libavformat_GPLMPV", "Libavfilter_GPLMPV", "Libavutil_GPLMPV", "Libswresample_GPLMPV", "Libswscale_GPLMPV", "LibsslMPV", "LibcryptoMPV", "LibassMPV", "LibfreetypeMPV", "LibfribidiMPV", "LibharfbuzzMPV", "MoltenVKMPV", "Libshaderc_combinedMPV", "lcms2MPV", "LibplaceboMPV", "LibdoviMPV", "LibunibreakMPV", "LibsmbclientMPV", "gmpMPV", "nettleMPV", "hogweedMPV", "gnutlsMPV", "Libdav1dMPV", "Libuavs3dMPV", "LibuchardetMPV", "LibblurayMPV"],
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
        .binaryTarget(name: "Libavcodec_GPLMPV", url: "https://github.com/mpvkit/MPVKit/releases/download/1.1.1/Libavcodec-GPL.xcframework.zip", checksum: "3fdf4fcbb4d8747bde8d82a2c62f66c97646f7731d46e295cad0df2eab967400"),
        .binaryTarget(name: "Libavdevice_GPLMPV", url: "https://github.com/mpvkit/MPVKit/releases/download/1.1.1/Libavdevice-GPL.xcframework.zip", checksum: "6de0dda37eec5cfd389a73029e61cf8e7280d0bbeedaef42174d53e8d735f76b"),
        .binaryTarget(name: "Libavformat_GPLMPV", url: "https://github.com/mpvkit/MPVKit/releases/download/1.1.1/Libavformat-GPL.xcframework.zip", checksum: "aca8f63dd14013351e248c3ac8e6e64f9db9bb082421190500dd4194f904a8ac"),
        .binaryTarget(name: "Libavfilter_GPLMPV", url: "https://github.com/mpvkit/MPVKit/releases/download/1.1.1/Libavfilter-GPL.xcframework.zip", checksum: "f14a36b8a5595a2650ead4836bf3fa0135068731e0cd6bed97b9e69b82ba7c68"),
        .binaryTarget(name: "Libavutil_GPLMPV", url: "https://github.com/mpvkit/MPVKit/releases/download/1.1.1/Libavutil-GPL.xcframework.zip", checksum: "bbe0a36f9f17a0c508d9803d23ac8e22309f8a6997a838e38a60b5d843b62d8b"),
        .binaryTarget(name: "Libswresample_GPLMPV", url: "https://github.com/mpvkit/MPVKit/releases/download/1.1.1/Libswresample-GPL.xcframework.zip", checksum: "1cb1c656345875e6e17d7b2d35046e04bd903b7d220d4a7bae04b5670aa87364"),
        .binaryTarget(name: "Libswscale_GPLMPV", url: "https://github.com/mpvkit/MPVKit/releases/download/1.1.1/Libswscale-GPL.xcframework.zip", checksum: "5dee64d7bc6154da86bdf6510e718b744ddb8823593018d934dbd823f656a012"),
        .binaryTarget(name: "LibsslMPV", url: "https://github.com/mpvkit/openssl-build/releases/download/3.3.5/Libssl.xcframework.zip", checksum: "ff5ffd43d015d7285fd37e4a3145b25cbd8d2842740bd629a711c299a20e226a"),
        .binaryTarget(name: "LibcryptoMPV", url: "https://github.com/mpvkit/openssl-build/releases/download/3.3.5/Libcrypto.xcframework.zip", checksum: "593283be2a90f7fd66f6e6ed331b2f099cf403e0926fe3b4ac09a7062b793965"),
        .binaryTarget(name: "LibassMPV", url: "https://github.com/mpvkit/libass-build/releases/download/0.17.5/Libass.xcframework.zip", checksum: "3f4c576d2818ceb4544aa2a20e1f55846511c5e706fd19adc3ea9fd842270498"),
        .binaryTarget(name: "LibfreetypeMPV", url: "https://github.com/mpvkit/libass-build/releases/download/0.17.5/Libfreetype.xcframework.zip", checksum: "496ca62488530e14b1e4624d20ee2b237c0bd675cd70c19da578a5768302d02d"),
        .binaryTarget(name: "LibfribidiMPV", url: "https://github.com/mpvkit/libass-build/releases/download/0.17.5/Libfribidi.xcframework.zip", checksum: "bc15e097b892f2f90424e4a27ba287070cc2f98a74a4da10e6d2481d15cf5ff9"),
        .binaryTarget(name: "LibharfbuzzMPV", url: "https://github.com/mpvkit/libass-build/releases/download/0.17.5/Libharfbuzz.xcframework.zip", checksum: "aa8e0b9ca0387dac74e3e93c86e34d11982bb013b28022d0e6966a8427a35b2e"),
        .binaryTarget(name: "MoltenVKMPV", url: "https://github.com/mpvkit/moltenvk-build/releases/download/1.4.2/MoltenVK.xcframework.zip", checksum: "aee189c54ad7c62bf734a3dc51eb4cfad5685d1d63b0ec519ecd1b437c332418"),
        .binaryTarget(name: "Libshaderc_combinedMPV", url: "https://github.com/mpvkit/libshaderc-build/releases/download/2025.5.0/Libshaderc_combined.xcframework.zip", checksum: "758047b615708575b580eb960a2d083f760a29dc462d6eaa360416c946ce433b"),
        .binaryTarget(name: "lcms2MPV", url: "https://github.com/mpvkit/lcms2-build/releases/download/2.17.0/lcms2.xcframework.zip", checksum: "dc0dce0606f6ab6841a8ec5a6bd4448e2f3ef00661a050460f806c9393dc6982"),
        .binaryTarget(name: "LibplaceboMPV", url: "https://github.com/mpvkit/libplacebo-build/releases/download/7.387.0/Libplacebo.xcframework.zip", checksum: "91ac15e77a4c26e69234c0f5e6c727a900c157fdcb62504eb8ec2f800dde627f"),
        .binaryTarget(name: "LibdoviMPV", url: "https://github.com/mpvkit/libdovi-build/releases/download/3.3.2/Libdovi.xcframework.zip", checksum: "e693e239808350868e79c5448ef9f02e2716bc822dd8632a41a368a1eae5ca7d"),
        .binaryTarget(name: "LibunibreakMPV", url: "https://github.com/mpvkit/libass-build/releases/download/0.17.5/Libunibreak.xcframework.zip", checksum: "940d9833cf4477d0a260d9f2b4066125bc0ff7bbc111ac3c90e774765b77a559"),
        .binaryTarget(name: "LibsmbclientMPV", url: "https://github.com/mpvkit/libsmbclient-build/releases/download/4.15.13-2512/Libsmbclient.xcframework.zip", checksum: "3a53375fab11bc888cc553664ea5dd902208d04f0cc21ec746302bf356246b6f"),
        .binaryTarget(name: "gmpMPV", url: "https://github.com/mpvkit/gnutls-build/releases/download/3.8.11/gmp.xcframework.zip", checksum: "ad33c7a08f4cdcb9924c8f0e6d9a054dad33d7794b97667bf8b6fb2b236ae585"),
        .binaryTarget(name: "nettleMPV", url: "https://github.com/mpvkit/gnutls-build/releases/download/3.8.11/nettle.xcframework.zip", checksum: "0fdf3ebf8bd7b8bc8eee837cf27261cb4c52ae520b6576a2f468656aa1691e02"),
        .binaryTarget(name: "hogweedMPV", url: "https://github.com/mpvkit/gnutls-build/releases/download/3.8.11/hogweed.xcframework.zip", checksum: "25727c9fa67287fa0a4f4722f88bb8be669b23cd7e837e2d00870eb8a25d3f27"),
        .binaryTarget(name: "gnutlsMPV", url: "https://github.com/mpvkit/gnutls-build/releases/download/3.8.11/gnutls.xcframework.zip", checksum: "3dbec5809339189bf9679e218c6cff387ebf8fb72745927835afc2678f5c9f4d"),
        .binaryTarget(name: "Libdav1dMPV", url: "https://github.com/mpvkit/libdav1d-build/releases/download/1.5.3/Libdav1d.xcframework.zip", checksum: "d1a32ae6a1f0193e9f05c44c9176844af7f6d2a58cb33843f6f1b8dfd9224083"),
        .binaryTarget(name: "Libuavs3dMPV", url: "https://github.com/mpvkit/libuavs3d-build/releases/download/1.2.1-fix/Libuavs3d.xcframework.zip", checksum: "bd5256081486d16c51c868d755bf70266c424b54c895269580de44ec6707f789"),
        .binaryTarget(name: "LibuchardetMPV", url: "https://github.com/mpvkit/libuchardet-build/releases/download/0.0.8/Libuchardet.xcframework.zip", checksum: "ea4f548a230a755e059144657cc9e2ff563c1cdeae03974c38f8b6e1a40303fb"),
        .binaryTarget(name: "LibblurayMPV", url: "https://github.com/mpvkit/libbluray-build/releases/download/1.4.0/Libbluray.xcframework.zip", checksum: "bc037d34e2b0b5ab7f202fb371f5fb298136cc66fdf406c2172185d06f53f18d"),
    ]
)
