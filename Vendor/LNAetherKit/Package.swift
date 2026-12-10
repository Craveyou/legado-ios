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
        // 动态库：保证 Aether 的 Swift 代码不与 App 模块编到同一个编译单元里。
        .library(name: "LNAetherKit", type: .dynamic, targets: ["LNAetherKit"]),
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
