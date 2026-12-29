<div align="center">

<img src="App/Assets.xcassets/BrandIcon.imageset/BrandIcon.png" width="128" height="128" alt="熊猫阅读" />

# 熊猫阅读

**本地阅读，简单纯粹。**

一款以本地文件与 NAS 为主的 iOS 阅读器：TXT / EPUB、本地漫画与短剧、飞牛 NAS 书库，外加一个带油猴脚本的内嵌浏览器

![iOS 26+](https://img.shields.io/badge/iOS-26%2B-315C50)
![Swift](https://img.shields.io/badge/Swift-F05138?logo=swift&logoColor=white)
[![GPL v3](https://img.shields.io/badge/License-GPL%20v3-blue)](LICENSE)
[![GitHub Release](https://img.shields.io/badge/Release-b169-315C50?logo=github)](https://github.com/Craveyou/legado-ios/releases)

[下载安装](#下载安装) · [主要功能](#主要功能) · [应用截图](#应用截图) · [开始使用](#开始使用) · [问题反馈](https://github.com/Craveyou/legado-ios/issues)

</div>

熊猫阅读是一款 iOS 阅读器，围绕「自己的书自己看」来做：书架放本地 TXT / EPUB，合集放本地漫画 / 整理 / 短剧，NAS 直接连自己的飞牛存储看漫画、短剧和电影，浏览器用于网页阅读和油猴脚本增强。

本项目是 [Aminark/legado-ios](https://github.com/Aminark/legado-ios) 的个人定制分支。相比上游，这一版移除了网络书源链路，专注本地与自有 NAS 内容，并补充了 AetherEngine 全格式视频播放、漫画 / 短剧书库、以及带油猴脚本的内嵌浏览器。

**熊猫阅读不提供书源、在线书库或任何内容源。** 书要自己导入，内容来自你的本地文件或你自己的 NAS，请确保你有权使用。

## 下载安装

支持 **iOS / iPadOS 26.0 及以上**（与工程部署目标一致，低版本系统无法安装）。

**[前往 GitHub Releases 下载](https://github.com/Craveyou/legado-ios/releases)** — 当前版本 **b169**（0.2.82 build 169）。请下载附件中的 `.ipa` 文件；`Source code` 是源码压缩包。**未签名 IPA 无法在 iOS 上点击直装**，需经以下任一方式安装：

### 方式一：AltStore 订阅源（推荐，安装后可直接在手机端更新）

1. 在 iPhone 上安装 **AltStore（Classic）**，并在电脑上运行 AltServer（见 [AltStore 文档](https://faq.altstore.io/)）。
2. 在 AltStore 的 **Sources → Add Source** 中填入源地址（二选一）：
   - 主源：`https://raw.githubusercontent.com/Craveyou/legado-ios/main/altstore.json`
   - 备用镜像：`https://cdn.jsdelivr.net/gh/Craveyou/legado-ios@main/altstore.json`
     （国内网络访问 raw 不稳定时用；jsDelivr 对分支内容有最长约 12 小时缓存，新版本可能延迟出现）
3. 添加后即可在 AltStore 中找到「熊猫阅读」并安装；后续 Releases 发新版本时，在 AltStore 里点更新即可，无需再到这里下载 IPA。刷新看不到新版时：完全退出 AltStore 重开再刷；仍不行就左滑删除该源后重新添加（强制重建缓存）。

> 免费 Apple 账号签发的 App 通常 7 天到期，AltStore 会在与 AltServer 同 WiFi 时自动后台刷新。订阅源只是分发入口，签名仍走你自己的 Apple 账号。

### 方式二：手动侧载

下载 Release 里的 `.ipa` 后，用 **Sideloadly** 或 **AltStore** 从电脑刷入；免费 Apple 账号自签有效期通常 7 天，到期需重新签名，见 [Apple 说明](https://developer.apple.com/help/account/basics/about-your-developer-account#enable-a-personal-team-in-xcode)。

- **巨魔安装**：当前版本要求 iOS / iPadOS 26.0 及以上，[TrollStore](https://github.com/opa334/TrollStore) 设备无法安装当前版本；该方式仅可能适用于更早的旧版本 IPA。
- **源码构建**：有 macOS 和 Xcode 的朋友也可以自行编译，见 [开发指南](docs/DEVELOPMENT.md)。

这个项目主要是自己使用和分享，没有盈利计划。

## 主要功能

应用有五个标签：**书架 / 合集 / 浏览器 / NAS / 我的**。

| 标签 | 功能 |
| --- | --- |
| 书架 | 本地 **TXT / EPUB** 导入与阅读；书架分组、排序、继续阅读栏；书签、阅读记录；TXT 自定义目录规则；替换净化 |
| 合集 | 本地 **漫画 / 整理 / 短剧**：按「部 → 话 / 章」目录浏览，漫画支持图片与 PDF，整理与短剧支持图文混排，短剧可带视频；顶部「最近在读」保留最近 6 条、显示阅读进度，列表可排序 |
| 浏览器 | 内嵌浏览器，移动端 / 桌面版 UA 切换；**油猴脚本**支持从文件、剪贴板、文本、网址导入，提供 `GM_addStyle`、`GM_getValue/setValue`、`GM_xmlhttpRequest`、`unsafeWindow` 等接口与运行日志 |
| NAS | 连自己的**飞牛 NAS**：SMB（内网）与 WebDAV（外网）自动切换；漫画 / 整理 / 短剧 / 电影四类目录可配置、可浏览点选；电影做成海报墙（同名封面、竖版 3 列 / 横版 2 列、显示时长与大小、长按删除）；列表可排序，二次进入直接显示上次结果（扫描缓存），下拉刷新获取新内容 |
| 我的 | 阅读设置（字号、间距、边距）、外观（跟随系统 / 浅色 / 深色 / E-Ink）、书签、阅读记录；替换净化、TXT 目录规则；NAS 连接与文件管理；其他设置（网络与缓存、运行日志）|

**阅读与播放**

- EPUB 2/3 按原书排版显示：保留 XHTML、CSS、封面、内嵌插图与表格，支持目录、书签、翻页 / 滚动，并记住阅读位置。
- 视频用 AetherEngine 内核（FFmpeg 解封装 + Metal 渲染），支持 mkv 等常见格式与外挂字幕；进入即显示首帧封面，点播放自动全屏；退出后记住播放位置，下次从上次的秒数继续（正常播完自动清除）。
- 大图浏览支持双指捏合缩放、双击适应屏幕、上滑关闭、末页再左滑退出，退出后回到刚才看的那张图。

## 应用截图

<table>
  <tr>
    <td align="center"><strong>书架</strong><br /><a href="docs/images/bookshelf.png"><img src="docs/images/bookshelf.png" width="230" alt="熊猫阅读书架" /></a></td>
    <td align="center"><strong>日间阅读</strong><br /><a href="docs/images/reader.png"><img src="docs/images/reader.png" width="230" alt="熊猫阅读纸色主题" /></a></td>
    <td align="center"><strong>夜间阅读</strong><br /><a href="docs/images/reader-dark.png"><img src="docs/images/reader-dark.png" width="230" alt="熊猫阅读夜间主题" /></a></td>
  </tr>
</table>

截图使用演示书籍与正文，点击可查看大图。部分截图为较早版本，界面细节以最新构建为准。

## 开始使用

**1. 导入本地书（书架）**

在书架点右上角导入，或走「我的 → 文件管理 → 导入 TXT / EPUB」。导入后会自动识别编码与目录；分章不准时到「我的 → 规则 → TXT 目录规则」调整，可用自定义正则，编辑页自带几行样例的实时匹配测试。

**2. 放合集（漫画 / 整理 / 短剧）**

把内容按约定结构放进「文件」App 的「我的 iPhone → 熊猫阅读」目录：

```
漫画/漫画名/第1部/第1话/001.jpg
漫画/漫画名/第5话.pdf
整理/作者名/第01章/正文.txt + 插图.jpg
短剧/剧名/剧照/001.jpg
短剧/剧名/视频/第01集.mp4
```

**3. 连 NAS**

「我的 → NAS 连接」新建连接：内网填 SMB 地址与共享名，外网填 WebDAV 域名；四类目录（漫画 / 整理 / 短剧 / 电影）可手填路径，也可用浏览按钮点选。同一连接下 SMB 与 WebDAV 会自动切换。

**4. 浏览器与油猴脚本**

浏览器右上角进入油猴脚本列表，支持从文件、剪贴板、粘贴文本或网址导入 `.user.js`。想调整某个网页的显示效果（字号、夜间反色、隐藏元素），写一个只匹配该站点的脚本注入 CSS 即可，无需重新安装应用。

**5. 阅读偏好**

「我的 → 阅读设置」调整字号、行距、边距；「外观」可选跟随系统、浅色、深色或 E-Ink；「规则 → 替换净化」处理正文里的广告行与替换文本。

## 内容与版权

本项目仅提供本地文件管理与阅读功能，**不提供、内置或分发任何书源、在线书库或内容**。你阅读的书籍、漫画、短剧与影片均来自你自己的本地文件或自有 NAS，其版权归原作者或合法权利人所有。

请确保你对自己导入的内容拥有使用权，并在法律允许的范围内使用。项目不参与、也不鼓励任何侵犯版权的内容传播。

## 为什么做这个

我之前一直用香色闺阁看书，也用得挺习惯，只是搜书等待和书源可用性一直让人难受，就想着干脆自己折腾一个。

写着写着发现，真正长期好用的还是自己手里的书：本地导入的 TXT / EPUB、NAS 上的漫画和短剧、偶尔在浏览器里看网页。于是这个分支慢慢收敛成现在这样——不做在线书源，把本地与 NAS 的阅读体验做扎实，需要时用油猴脚本给网页补一点显示效果。

既然可能还有朋友有同样的需求，就把它开源出来，欢迎一起折腾。

## 反馈与贡献

遇到问题或有功能建议，欢迎提交 [Issue](https://github.com/Craveyou/legado-ios/issues)。反馈时请附上应用版本、系统版本、设备和复现步骤；目录规则或油猴脚本的问题，尽量贴出规则 / 脚本和一小段样例文本。

请先去掉日志、脚本与 NAS 配置中的账号、密码、Token 等个人信息。欢迎提交代码、兼容用例和文档改进，具体见 [贡献指南](CONTRIBUTING.md)。

## 开源许可

本项目采用 **GNU GPL v3**，详见 [LICENSE](LICENSE)。

第三方材料的版权与许可见 [第三方声明](THIRD_PARTY_NOTICES.md)。

## 友情链接

[LINUX DO](https://linux.do/) —— 真诚分享、友好讨论的技术社区，本项目的交流与反馈也发布于此
