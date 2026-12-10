// swift-tools-version: 6.0
//
// LNAetherKit —— AetherEngine 的独立封装模块。
//
// 存在的唯一理由：KSPlayer 自带 FFmpegKit（Libavcodec 静态库），Aether 自带
// FFmpegBuild（AetherLibavcodec 动态库），两套 FFmpeg 的 C 头文件定义了同名类型
// （AVSampleFormat / AVPixelFormat / AVColorSpace…）。只要它们被同一个 Swift 模块
// 同时 import，clang importer 直接报 “X is not present in definition of enum Y”。
//
// 把这个包做成独立 Swift 模块后：
//   App 模块 → import KSPlayer + import LNAetherKit（纯 Swift 接口）
//   LNAetherKit 模块 → import AetherEngine（唯一见到 Aether 的 C 头的地方）
// 两者永不出现在同一个编译单元，冲突消失。
//
// 链接期不冲突的原因（已核实二进制头）：
//   Libavcodec.framework  = !<arch> 静态归档
//   AetherLibavcodec.framework = MH_DYLIB 动态库
// 静态符号进 app 主二进制、动态符号在独立 dylib，两级命名空间互不干扰。
//

import PackageDescription

let package = Package(
    name: "LNAetherKit",
    platforms: [
        .iOS("26.0"),
    ],
    products: [
        // 静态库（不要改成 .dynamic）。
        // 踩坑：本地 SPM 包产出的动态库，Xcode 只会自动嵌 binaryTarget 的 xcframework，
        // 不会给本地包产品加 Embed 阶段 → 主二进制里有 @rpath/LNAetherKit.framework
        // 但包内 Frameworks/ 没有这个文件，真机启动直接 dyld 崩。
        // 静态链接没有这个环节；Aether 自带的 9 个 FFmpeg 动态库仍由 Xcode 自动嵌入。
        .library(name: "LNAetherKit", targets: ["LNAetherKit"]),
    ],
    dependencies: [
        // 锁 exactVersion，不做浮动解析（见 reports/AetherEngine替换方案-20261210.md）
        .package(url: "https://github.com/superuser404notfound/AetherEngine.git", exact: "7.81.0"),
    ],
    targets: [
        .target(
            name: "LNAetherKit",
            dependencies: [
                .product(name: "AetherEngine", package: "AetherEngine"),
            ],
            swiftSettings: [
                .swiftLanguageMode(.v5),
            ]
        ),
    ]
)
