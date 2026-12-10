# 更新记录

本文件记录**熊猫阅读**（本项目分支）的版本变化；上游 Aminark/legado-ios 的历史记录保留在文末折叠区。

> 版本号规则：自 0.2.1 起，版本号末位对应构建序号（0.2.1 → build 88、0.2.2 → build 89……），每次出包末位 +1，便于区分新包。

## 0.2.66（2026-12-11）· build 153

- **修复 b152 启动闪退**。`LNAetherKit` 作为本地 SPM 包的**动态库**产品时，Xcode 只会自动嵌入 `binaryTarget` 的 xcframework，不会给本地包产品加 Embed 阶段 —— 结果主二进制里带着 `@rpath/LNAetherKit.framework/LNAetherKit`，`Payload/Legado.app/Frameworks/` 里却没有这个文件，syslog 一开就崩。
  - `LNAetherKit` 改回**静态库**产品（不再需要动态隔离，KSPlayer 已移除）；
  - App target 补 `LD_RUNPATH_SEARCH_PATHS = @executable_path/Frameworks` —— 之前主二进制 `LC_RPATH` 为空，Aether 那 9 个 FFmpeg 动态库同样会找不到。
- 版本 b153 / 0.2.66。

## 0.2.65（2026-12-10）· build 152

- **播放内核正式切换：KSPlayer → AetherEngine**。两套 FFmpeg 的 C 头文件同名（`Libavcodec` 静态 / `AetherLibavcodec` 动态），同一个 App target 内必然编译冲突，实测三次确认无法并存 → 移除 KSPlayer 依赖，删除 AVPlayer 分支与「播放器内核」设置项。
- **新增 `Vendor/LNAetherKit`（本地 SPM 包，dynamic）**：工程里唯一 `import AetherEngine` 的地方，对外只暴露纯 Swift 接口。今后换内核只动这个包。
- **重写播放页 `LNVideoView`（1017 行 → 约 470 行）**，接口与调用点保持不变，保留全部踩坑经验：
  - NAS 同目录外挂字幕主动发现 + 下载挂载（引擎的目录扫描同样只认 fileURL）
  - 播放前用 `AVAssetImageGenerator` 抓一帧当封面，避免首帧黑屏
  - 续播位置按媒体路径落盘（`LNReadingTracker`），每 5 秒写一次
  - 流式失败自动回退整文件下载再播一次
  - 全屏改为「同一个画面视图搬进全屏容器」，不再新建实例 + 进度写回，退出不重播
- **控制条改为自绘**：中间 76pt 播放键、进度条拖动 seek、倍速（1.0 / 1.25 / 1.5 / 2.0）、字幕选择、全屏按钮。
- 包体预计增大（AetherEngine + FFmpegBuild 预编译库），本版用于测量真实体积与真机表现。

## 0.2.64（2026-12-10）· build 151

- **新内核 AetherEngine 接入（P-A / P-B）**。引擎锁 `7.81.0`（exactVersion），只加依赖 + 一层适配，**现有播放链路一行未改**：
  - 新增 `LNPlayerEngine` 协议：控制层只认它，不 import 任何具体内核；换内核时只改实现文件。
  - 新增 `LNAetherEngine`：AetherEngine 适配（load / play / pause / seek / 倍速 / 音量 / 轨道选择 / 外挂字幕）。
  - 新增 `LNPlayerSurface`：把引擎画面塞进 SwiftUI，零交互。
  - 新增「设置 → 其他设置 → 实验 → Aether 内核自检」：选 NAS 连接 → 浏览目录 → 点视频直接播，带状态、时间与拖动条，用于真机验证起播与 seek。
- **原有播放器完全保留**：KSPlayer 2.3.4 仍是主路径，AVPlayer 开关不变；自检页只走独立实例，出问题不影响任何现有入口。
- 包体预期增大（AetherEngine + FFmpegBuild），本版用于测量真实体积与 CI 耗时。

## 0.2.63（2026-12-09）· build 150

- **代码结构：三个巨型文件拆分（T1/T2/T3）**。纯文件级切分，逻辑零改动，便于后续维护与并行修改：
  - `JavaScriptRuleEvaluator.swift` 1929 行 → 主文件 799 行 + 运行时支撑 / 网络加载器 / JS 注入（java、cookie）/ 上下文注入（书源、书籍、章节、RSS）/ 变量存储 五个文件。
  - `ReaderView.swift` 1783 行 → 主文件 663 行 + 顶底栏与章节切换 / 样式与阅读设置面板 / 目录与全文搜索 / 点击区域动作 / 书签 五个文件。
  - `RootTabView.swift` 1548 行 → 主文件 108 行 + 书架相关 13 个视图 / 设置相关 4 个 / 书签相关 5 个，共三个文件。
- **CI 门禁加固**：静态检查从「只查 LocalLibrary 目录」扩展到全 `App/` 与 `Sources/LegadoCore/`，新增的 `.swift` 若未登记进 Xcode 工程会直接报错（此前这类漏登记会表现为「找不到符号」，排查成本高）。
- 体积不变（21.57 MB），行为与 b149 一致；建议真机点一遍阅读页样式面板、目录、全文搜索、书签，以及书库三个 Tab。

## 0.2.62（2026-12-06）· build 149

- **P6：目录本地磁盘索引（L1）**。目录列表快照落 SQLite（按连接/分类分库）：二次进入分类页近 0ms 立即出列表，后台自动刷新更新快照（stale-while-revalidate）；断网也能看上次列表。下拉刷新强制拉最新；删除文件后对应快照立即失效；章节扫描始终拿真实数据（章末「下一章」行为不变）。快照最长可信 7 天。

## 0.2.61（2026-12-06）· build 148

- **修复 b147 内网播放一直加载**：内网直连的播放 URL 改用明文 `http:5005`。原因——播放器（AVPlayer/FFmpeg）用自己的网络栈，不吃 App 的证书信任逻辑，内网 IP + 自签 https 会被系统拒载；外网域名是正规证书所以未受影响。内网端点按 host 记忆，命中后下次直接用。
- **P5：目录首屏单层（L0）**。列书阶段每个书目录只请求一层（漫画 4 层深从每书 1+N 个请求降到 1 个），首屏请求数量级下降；章节在进书时全量扫描，章末「下一章」行为不变。
- **P5：缓存 TTL 分级 + 并发自适应（L2）**。电影/短剧列表缓存 5 分钟、漫画/整理 2 分钟（原统一 60 秒）；列书并发本地/内网 8、外网 4。

## 0.2.60（2026-12-06）· build 147

- **P4：NAS 网络层六项全落地**。
- **证书 TOFU pinning**：自签证书不再"无条件全信任"——首次连接记录叶子证书 SHA-256，之后指纹不一致即拒绝（防中间人换证）；正规 CA 证书（外网反代）交系统标准校验，续期换证不受影响。重新保存 NAS 连接可重置信任。
- **内网播放直连**：内网可达时播放自动改打局域网 IP（445 探测通过即启用，结果缓存 30s），省掉"域名 → 公网 → NAT 回环"整条绕路，在家播放起播明显变快。
- **下载缓存 LRU 15GB**：manifest 记账（不递归扫盘），超配额按最久未访问回收至 90%；7 天未访问自动清理；崩溃遗留的孤儿目录首次使用时回收。
- **下载复用**：同一文件已在缓存则直接返回，不再整片重传。
- **断点续传**（WebDAV 下载）：中断后重试自动从断点续拉，9GB 片子不再从头下载；SMB 下载不适用（内网代价小）。
- **https 默认化**：新建 NAS 连接默认 https:5006，旧连接配置不受影响。
- **AVPlayer 拖动修复**：`automaticallyWaitsToMinimizeStalling` 改为 false，拖动立即响应不再等待缓冲。

## 0.2.59（2026-12-06）· build 146

- **P2a：播放器内核并存开关**。设置 → 其他设置 → 播放 → 播放器内核，可在「兼容（KSPlayer，默认）」与「系统（AVPlayer）」之间切换；AVPlayer 走 AVFoundation，起播更快更省电，支持 mp4/mov/H.264/HEVC/AAC，不支持 mkv/AC-3。
- **流式探测修正**：Range 探测从「200 或 206 都算成功」收紧为「必须 206 且带 Content-Range 且总长有效」，防止服务端忽略 Range 时误判支持（拖动必坏）；探测改为只读响应头（`bytes(for:)` + 立即取消），服务端整包回吐时不再把大文件读进内存。
- **探测提速**：候选路径探测超时 6s → 3s（4 路并行，总耗时取最慢者）。
- **内网直连基础设施**：WebDAV 请求支持 host 覆盖参数（本轮未启用，为后续「在家播放走内网 IP、省掉公网回环」铺路）。
- 已知边界：AVPlayer 内核的控制条为系统原生样式（暂未自绘），外挂字幕暂未接入 —— 都在 P2b 计划内。

## 0.2.58（2026-12-06）· build 145

- **素材压缩（体积优化第一步）**：三张按设计稿原尺寸直接塞进 Assets 的图改为按实际显示尺寸裁切 ——
  - `ProfileHeader` 1774×887 / 1598.6KB → **1290×645 JPEG q4 / 44.1KB**（430pt 宽 @3x 精确匹配；上方本就有黑色遮罩）
  - `BookshelfEmptyArtwork` 1536×1024 / 1339.5KB → **504×336 PNG / 141.2KB**（168×112pt @3x）
  - `BrandIcon` 1024×1024 / 1262.0KB → **240×240 PNG / 74.1KB**（80pt @3x；此前用 1024 图只为画 58/80pt 图标）
  - 资源源体积 **5699.6KB → 1759.0KB**，省 **3.85MB**
- **`AppIcon-1024` 刻意不动**：Xcode 会按槽位缩放，包内各档位合计仅 0.07MB，原图不进 `Assets.car` —— 压它对 IPA 零收益，只增图标色带风险。
- 代码零改动：全部用资源名引用（`Image("ProfileHeader")` 等），仅 `ProfileHeader.imageset/Contents.json` 的 `filename` 同步为 `.jpg`。
- 实际显示尺寸下逐张比对（430×215 / 336×224 / 240 并排）：无块状、无色带、边缘锐度无损失。
- 原图备份：`backups/assets-original-20261206/`。

## 0.2.57（2026-12-06）· build 144

- **API 升级 P6**：清除最后一批语义化薄封装 —— 20 处 `ReadingLabeledContent` → 原生 `LabeledContent`、5 处 `ReadingTextField` → `TextField(_:text:axis:)`、12 处单行 helper（`readingScrollContentBackgroundHidden` / `readingScrollDismissesKeyboard` / `readingTabBarBackground` / `readingTabBarHidden` / `readingHomeIndicatorHidden` / `readingPresentationDetents` / `readingPresentationDragIndicator`）→ 直接写原生修饰符，并删除 `ReadingSheetDetent` 枚举。
- 封装内部本就逐字转发原生实现，故**行为与视觉零变化**；`Compatibility.swift` **474 → 223 行**（只剩 `ShareLink` / `PHPicker` / `UIDocumentPicker` 三个 UIKit 桥，它们不会被 SwiftUI 原生组件等价替代）。
- **本轮 iOS 26 迁移收尾**：App/Sources 内 `#available` 为 **0**，兼容层仅剩合法 UIKit 桥；`ReadingCompatibility`、`ReadingNavigationStack`、`ReadingUnavailableView`、`ReadingLabeledContent`、`ReadingTextField`、`ReadingSheetDetent` 全部退役。

## 0.2.56（2026-12-06）· build 143

- **API 升级 P5**：36 处 `ReadingNavigationStack` 全部换成原生 `NavigationStack`，2 处 `readingNavigationDestination` 换成 `navigationDestination(isPresented:destination:)`。封装在 iOS 16+ 本就委托给原生实现，故运行时行为一致。
- **删除 `ReadingCompatibility`**：`usesLegacyUI`（DEBUG 的 `-uiLegacyCompatibility` 开关）与两个 `#available` 分支一并移除——**App/Sources 内 `#available` 归零**。
- 文档同步：`docs/DEVELOPMENT.md` 更新为 iOS 26 基线，并记录 `Package.swift` tools-version 6.0 平台枚举上限（`.v18`）这一硬约束。
- `Compatibility.swift` 322 → **289 行**。

## 0.2.55（2026-12-06）· build 142

- **API 升级 P4**：6 个中低风险封装去掉 iOS 15/16 回退分支，直连原生 API —— `scrollDismissesKeyboard(.immediately)`、`toolbarBackground(_:for:.tabBar)`、`toolbar(.hidden, for:.tabBar)`、`persistentSystemOverlays(_:)`、`presentationDetents(_:)`、`presentationDragIndicator(.visible)`。这些在 26 上本来就已走原生分支，因此**行为与视觉零变化**。
- **删除两个失效的 UIKit 桥**：`ReadingUIKitConfiguration`（`UIViewControllerRepresentable`，用于改 UINavigationBar/UISheet 外观）与 `ReadingHiddenTabBar`（靠 `viewWillAppear` 手动藏 tabBar）——随回退分支移除后已无任何引用。
- `Compatibility.swift` 424 → **322 行**；`#available` 8 → **2 处**，只剩 `ReadingNavigationStack` 与 `readingNavigationDestination`（P5 高风险导航迁移）。

## 0.2.54（2026-12-06）· build 141

- **API 升级 P3b**：26 处空状态 `ReadingUnavailableView` 全部换成原生 `ContentUnavailableView`（含 2 处 `.search(text:)`）。封装本身在 iOS 17+ 就已委托给原生实现，因此**视觉零变化**，纯代码收敛。
- **删除死代码**：`ReadingUnavailableView` + `ReadingUnavailableLabelStyle`、`readingSearchable` + `ReadingSearchModifier`（0 调用，各页面直接用 `.searchable(text:)`）、`readingNavigationBarBackground`（0 调用）。
- **门禁更新**：`Tools/check_localmerge.py` 退役 iOS 17 API 黑名单（部署目标已是 26，该名单会误报正确代码），改为校验 **pbxproj 与 CI workflow 的部署目标必须一致**——这正是“只改 pbxproj 被命令行覆盖”那个坑的自动兜底。
- `Compatibility.swift` 440 → **424 行**、`DesignSystem.swift` 507 → **374 行**；`#available` 12 → **8 处**（剩余均为 P4/P5 的导航、TabBar、分享、detent）。

## 0.2.53（2026-12-06）· build 140

- P3a 低风险 API 收敛（**零视觉改动**）：20 处 `.onChange(of:)` 单参闭包改为双参签名。
- `ReadingLabeledContent` / `ReadingTextField` / `readingScrollContentBackgroundHidden` 直接走 iOS 26 原生实现，保留调用点不变。
- 清理 15 处恒真 `#available` 分支：TabBar 15–17 兜底、旋转 KVC、TextKit 初始化、`ViewThatFits`、旋转符号、查找替换、iOS 26 键盘附件、扫码 legacy 条件等。
- 删除 2 个零调用封装（`readingNumericTransition`、`readingListTopMargin`）。

## 0.2.52（2026-12-06）· build 139

- CI：新增 SPM 依赖缓存（`$RUNNER_TEMP/SourcePackages`，key 只看 `Package.resolved` 与 `Package.swift`，不随版本号失效），降低公网解析抖动导致的偶发构建失败。
- CI：构建后导出本次真实解析的 `Package.resolved` 为 artifact，用于后续固化 KSPlayer 等工程级依赖版本。
- 功能与二进制内容同 0.2.51，仅构建链路变化。

## 0.2.51（2026-12-06）· build 138

- **部署目标 iOS 15.0 → 26.0**：打通后续 API 升级基线；本次零 API 改动，兼容层保持原样。
- CI：构建前新增 SwiftPM 单元测试与兼容性静态检查（首轮为观察态，测试失败不阻断构建，连续两轮稳定后转为强制门禁）。
- 分发源 `altstore.json` 的 11 条 `minOSVersion` 同步为 `26.0`；README 徽章同步。

## 0.2.29–0.2.50（2026-11-30 至 12-05）· build 116–137

- 进入**自动构建期**：该区间以反复构建、真机回归为主，未逐条记录功能变更；逐次内容见 git 提交（`build: legado-ios 未签名 ipa 构建` 与 `chore: altstore.json -> bNN`）。
- 功能基线停留在 0.2.28（build 115）所述内容；区间内的界面微调与修复以提交与代码为准。

## 0.2.28（2026-12-01）· build 115

- 防御性修复：目录与规则合并改为重复键安全插入；HTTP 请求 URL 缺失不再强解包；清理已失效的「更新 N 章」标记。功能与 0.2.27 一致。

## 0.2.27（2026-11-30）· build 114

- 内部结构整理：合集 / NAS 首页与最近在读相关视图拆到独立文件（`LNCollectionViews.swift`），`RootTabView` 由 1859 行降到 1565 行。功能与 0.2.26 一致。

## 0.2.26（2026-11-30）· build 113

- 合集 / NAS 的最近在读卡片新增阅读进度条与百分比（按当前章序 / 总章数，与书架卡片一致）。
- TXT 阅读器底部工具栏的「上一章 / 下一章」换章后菜单保持显示，可连续翻章。
- 清除全部 10 处 `as!` 强制类型转换，布局 / 网络异常时不再崩溃。

## 0.2.25（2026-11-30）· build 112

- 最近在读支持多条：最多 6 条，横向滑动切换；升级时旧的单条记录自动兼容。
- 漫画 / 整理 / 短剧 / 电影分类页新增名称搜索与排序（名称 A→Z / Z→A、章节数），排序方式记住。
- 继续阅读卡片封面改回分类图标，不再贴电影海报。

## 0.2.24（2026-11-30）· build 111

- 分类页扫描缓存：再次进入漫画 / 整理 / 短剧 / 电影先用上次结果秒开，60 秒内不重复扫目录（NAS 上提升最明显）；下拉刷新强制重扫。

## 0.2.23（2026-11-30）· build 110

- 修复：章内「下一章」翻章后继续阅读记录同步到当前章（原来会停回进入时那一章）。
- 滚动位置落盘改为 0.5 秒节流并合并写入，长章节滚动更顺、更省电。
- 删除书 / 章节失败时弹窗提示原因，不再静默失败。

## 0.2.19–0.2.22（2026-11-29/30）· build 106–109

- 继续阅读卡片封面尺寸与横向配比的连续调整（82×104 → 113×104 等），最终停在 113 宽版本，0.2.25 起改回图标。

## 0.2.14–0.2.18（2026-11-30）· build 101–105

- 继续阅读电影海报的显示方式反复调整（等比缩放、左移、还原 b97 观感等），期间多次按反馈回退。

## 0.2.11–0.2.13（2026-11-30）· build 98–100

- 漫画 / 整理继续阅读改为记录精确滚动像素，并在内容布局稳定后分次恢复，修正位置不准。
- 修复「恢复位置后不滑动直接退出，下次回到第一张图」的问题。
- 电影继续阅读海报按原图比例显示；海报恢复撑满标签尺寸；漫画（图片 / PDF）阅读页移除字号设置入口。

## 0.2.9–0.2.10（2026-11-29）· build 96–97

- 继续阅读定位更精确：漫画恢复到上次章内滚动位置；短剧 / 电影 / 整理音视频记住播放秒数并自动续播（播完自动清除）。
- 电影点海报、短剧章节列表点某集直接全屏播放；电影播放中间页删除。
- 修复漫画 / 整理章内滚动位置恢复；短剧「单视频文件」点书名直接播放。

## 0.2.7–0.2.8（2026-11-29）· build 94–95

- 目录结构支持增强：短剧支持「剧名单视频文件」直接成剧；漫画图片文件夹内按话命名的图片支持拆分（0.2.8 按反馈回滚为整目录一话）。

## 0.2.5–0.2.6（2026-11-26）· build 92–93

- 性能优化：加速 TXT 导入与目录解析、替换净化 / 段落重排移到后台线程、阅读器布局刷新减少内存分配、章节缓存清理更高效。
- 彻底移除网络书源与换源链路的残留代码。

<details>
<summary>上游历史（Aminark/legado-ios，0.1.15 及更早）——部分功能在本分支已移除</summary>

## 0.1.15（2026-11-13）

- 更新发现页、书架空状态、书源管理、阅读记录和阅读统计的布局及插画，保留原生导航。
- 书源多选支持批量删除和数量确认，改善小屏工具栏排版。
- 支持漫画图片按顺序阅读、失败重试、上下章和位置恢复，兼容常见懒加载图片及请求头规则。
- 完善搜索与发现的分页、登录请求头、过期请求隔离和详情回退，支持 `yuedu` 导入链接。
- 完善书架分组排序、追更过滤和自定义顺序；修复换源、目录和阅读进度在保存失败或并发操作时互相覆盖的问题。
- 改善目录、正文、更新前脚本及嵌套 JavaScript 规则兼容，保留图片地址和副文内容。
- 支持 TXT 重新分章和单书段落重排，完善编码识别、目录规则与阅读位置恢复。
- 完善 RSS 文章变量、规则桥接、分页和持久化处理。
- 更新贡献指南和 PR 模板，明确贡献说明与实际验证要求。
- 应用版本为 `0.1.15`，构建号为 `21`。

## 0.1.14（2026-10-30）

- 修复规则订阅自动更新时删除订阅导致的越界崩溃，忽略已删除或已修改订阅的过期下载结果。
- 修复快速添加书签时互相覆盖、清空阅读记录后旧保存任务恢复记录的问题。
- 修复 RSS 搜索混入旧查询结果、刷新失败后丢失下一页入口，以及正文刷新没有重新请求的问题。
- 修复重新导入 RSS 源后首次进入仍沿用旧规则的问题，无需重启即可使用新配置。
- RSS 按重定向后的页面地址解析文章、图片和翻页链接，保留文章规则变量；规则报错时保留原列表。
- 修复快速切换多个 RSS 源开关时保存互相覆盖的问题，删除源与缓存清理在同一事务完成。
- 修复 HTTP TTS 共用接口或修改声音配置后误用旧音频缓存的问题。
- 修复目录和正文分页失败后仍保存残缺结果的问题，刷新失败时保留完整目录、阅读进度和正文缓存。
- 换源校验排除分页失败的目录及正文；达到分页上限时明确报告未完整加载。
- 修复切换净化开关时旧请求覆盖新设置的问题，刷新、相邻章节和朗读遵循当前开关并保留阅读位置。
- 书架删除或换源保存失败时保留原目录；加入书架失败时保留临时阅读进度供重试。
- 分组保存失败时恢复已保存状态，串行保存并发修改；分组编号复用可用位，达到上限时提示。
- 修复快速切换多个书源或净化规则开关时，后一次保存覆盖前一次修改的问题。
- 导入字体先验证再原子写入，避免损坏或无效的同名文件覆盖已安装字体。

- 应用版本为 `0.1.14`，构建号为 `20`。

## 0.1.13（2026-10-28）

- EPUB 接入 Readium 原书排版阅读，保留 XHTML、CSS、SVG 封面、内嵌图片和表格。
- 支持 EPUB 目录、书签、翻页／滚动、主题与字号设置，保存并恢复原排版阅读位置。
- EPUB 阅读菜单保留「文字阅读与朗读」入口，兼容已有文字阅读进度。
- 完善 EPUB 封面识别，自动尝试补全已导入书籍缺失的封面。
- 修复本地书重名导入时的扩展名大小写冲突，补充阅读组件及依赖许可证。
- 应用版本为 `0.1.13`，构建号为 `19`。

## 0.1.12（2026-10-24）

- 增加无 DRM EPUB 2/3 导入和阅读，识别元数据、封面、NCX/nav 目录及同页章节锚点，并按书脊顺序保留未列入目录的正文。
- EPUB 沿用阅读进度、书签、朗读和阅读样式；正文中的插图可从「更多 → 本章插图」查看。
- 本地文件管理支持 EPUB 重命名、原格式导出、删除及从系统文件应用打开。

- 改善 JSON 规则模板、候选选择、组合替换和请求参数兼容，修复 JavaScript 数字类型与动态净化替换。
- 修复 RSS 翻页失败后的重试、切换订阅时的过期结果和重复翻页请求。
- 改善连续滚动中的章节插入定位，调整 iOS 26 代码编辑工具栏。
- 应用版本为 `0.1.12`，构建号为 `18`。

## 0.1.11（2026-10-22）

- 修复书架和文件管理中的本地 TXT 选择、导入确认与文件访问权限，支持大小写扩展名和多选，并排除 JSON 书源。
- 完善深色模式下的按钮、阅读菜单、统计卡片和编辑器语法高亮，改善文字与选中态对比度。
- 适配 RSS 正文、登录网页和图片查看页外观，保留书源自定义样式。
- 应用版本为 `0.1.11`，构建号为 `17`。

## 0.1.10（2026-10-20）

- 修复书源文件选择及导入流程，支持 JSON 多选，调整文件访问权限和导入预览展示时机。
- 支持进入书源分组查看书源详情及切换启用状态。
- 修复阅读背景图片与字体选择，限制背景图片解码尺寸，完善图片与预设主题切换。
- 修复重新进入阅读器后的书签状态，避免重复添加。
- 应用版本为 `0.1.10`，构建号为 `16`。

## 0.1.9（2026-10-14）

- 个人中心采用阅读静物头图、暖白圆角卡片和黑金双色图标，适配深色模式。
- 应用版本为 `0.1.9`，首次公开安装包构建号为 `13`。
- 提供未签名 IPA 和 SHA-256 校验文件，通过 GitHub Releases 下载后自行签名安装。
- 最低支持版本降至 iOS 15.0，适配导航、分享、二维码导入、阅读器及系统 API。
- 应用展示名称统一为「小浣熊阅读」，更新「我的」与「关于」页面的品牌、开发者与项目入口。
- 添加 IPA 自签安装说明、应用截图、开源许可与贡献指南。
- 提供本地无签名模拟器构建与自动测试脚本。

支持 iOS / iPadOS 15.0 及以上。安装方式与 TestFlight 公测入口见 [README](README.md#下载安装)。书源兼容仍在完善，复杂 JavaScript、登录、验证码和 WebView 规则可能存在平台差异。

</details>
