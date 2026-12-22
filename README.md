# RoyM音乐 (RoyMMusic)

一款参考洛雪音乐使用体验、面向 iOS 17+ 的原生 SwiftUI 音乐播放器。  
**自签名个人使用** · 多音源聚合 · **洛雪 JS 自定义源** · 自动最优线路 · 原生硬解播放 · 每日精选 · 排行榜 · 音效 · 应用内更新 · 歌词 · 歌单 · 离线下载 · 本地音乐

> RoyM音乐与洛雪音乐（LX Music）及其作者没有关联，也不是洛雪音乐的官方 iOS 版本。应用不内置音乐内容、音乐平台账号或受版权保护的内容。从 v1.2.0 起，为了兼容洛雪 JS 自定义源，应用内置了面向酷我、酷狗、QQ音乐、网易云音乐和咪咕音乐的搜索适配；只有在你导入并启用声明支持对应平台的 JS 自定义源后，应用才会请求这些搜索接口。

GitHub: [roysion/RoyM-Music](https://github.com/roysion/RoyM-Music) · [Actions](https://github.com/roysion/RoyM-Music/actions) · [Releases](https://github.com/roysion/RoyM-Music/releases) · [MIT License](LICENSE)

[![iOS CI Build](https://github.com/roysion/RoyM-Music/actions/workflows/ios-ci.yml/badge.svg?branch=main)](https://github.com/roysion/RoyM-Music/actions/workflows/ios-ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

---

## 功能

- **原生 SwiftUI 界面**：极光背景、玻璃质感卡片、自定义浮动标签栏、迷你播放器、全屏播放器、可滚动逐行歌词、动态封面背景。首页「发现」采用封面氛围背景、沉浸式精选卡片和可连续浏览的推荐流。
- **品牌标识**：新的艺术化 **RoyM** 字标，将 `o` 设计成唱片 / 播放意象，使用青蓝 → 紫 → 粉的极光渐变；App 图标加入均衡器波形，设置页顶部使用同一字标作为应用标识。
- **内置示例音源**：8 首原创合成的演示曲目、歌词与封面，离线可用，首次启动即可完整体验界面与播放链路；可在音源页删除，并可随时恢复。
- **搜索聚合**：同时搜索所有已启用线上音源并合并重复歌曲；同一首歌保留多个音源候选，播放失败自动切换。首页的精选、推荐与新歌会跟随已启用音源自动更新。搜索框外的点击、滚动和键盘「完成」都会收起键盘，切换底部标签不会被键盘遮住。
- **封面**：内置平台搜索会读取酷我、酷狗、QQ音乐、网易云音乐与咪咕音乐的专辑/歌曲封面；合并同一首歌的多个候选时会自动补齐缺失封面。
- **洛雪 JS 自定义源**：在本地 JavaScriptCore 中加载现成的 LX 自定义源 `.js` 脚本，支持从链接、粘贴或文件导入，启用 / 停用、排序和重新初始化。歌曲搜索由内置的五平台适配完成，脚本负责实现 `musicUrl` 动作。解析播放地址失败时，脚本卡片会显示最近一次失败，并在播放错误提示中给出排查提示。
- **文件导入修复**：JS / JSON 音源与歌单导入改用通用数据文件类型，避免「文件」App 中部分 `.js` / `.json` / `.m3u` 因系统动态 UTI 而无法勾选、确认按钮不可用；选择后仍校验 UTF-8、大小与内容类型。
- **多音源 / 多线路**：JSON 音源可以配置多条线路（不同域名或端口），支持粘贴、从 URL 导入、从文件导入；洛雪 JS 音源与 JSON 音源可以同时启用并互相作为备用候选。
- **自动最优线路**：启动 / 手动测速，按延迟与失败历史排序；单次请求失败自动回退下一条线路；失败数据会持续参与后续排序。可关闭自动选路并手动指定优先线路。
- **播放地址校验与回退**：在真正交给 AVPlayer 前，先用一次小范围 Range 请求确认地址可读；遇到 HTTP 403/404/522、空响应或 HTML / JSON 错误页时，会继续尝试下一个脚本、音质或其他音源候选。
- **完整播放体验**：播放 / 暂停、上一首 / 下一首、进度拖动、随机、列表循环 / 单曲循环、队列管理、后台音频、锁屏控制与 Now Playing；播放器支持在封面 / 标题区域上滑下一首、下滑上一首，以及从左边缘或封面 / 标题区域向右滑返回。
- **原生硬解播放**：音频播放直接使用 AVFoundation / AVPlayer 原生链路，由系统按设备硬件能力解码 MP3、AAC、FLAC 等格式，不引入软件解码器或基于 WebView 的播放器。（JavaScriptCore 只用于洛雪音源解析播放地址。）
- **应用内更新**：启动或回到前台时查询 GitHub 最新 Release；检测到新版本会自动弹出顶部悬浮卡片，可直接下载最新 IPA，下载过程中显示实时进度条与百分比，下载完成后自动打开系统分享菜单，交给签名工具安装。设置中的版本号可点击手动检查并显示「已是最新版本」或错误反馈。
- **歌词**：LRC 时间轴解析、逐行高亮、点击歌词跳转、翻译歌词展示（音源提供时）。歌曲没有自带歌词时，会调用 LRCLIB 开源歌词库补全同步歌词；可在设置中关闭在线歌词。支持歌词偏移（正值提前 / 负值延后）、全屏歌词自动居中，以及封面浮层中的双语翻译。
- **浮动卡拉OK歌词**：歌词直接浮在封面上，支持 2 行 / 3 行切换；2 行模式第一句左对齐、第二句右对齐，高亮在两句间交替而不是永远停在第一句。全屏歌词支持逐字时间轴（增强 LRC 与 LRCLIB word-sync）、翻译和点击返回封面。
- **封面信息快捷切换**：封面下的音源、音质、音效胶囊标签可直接点击、无下拉小箭头；音源菜单显示候选音质范围和最近解析耗时，支持按歌记住音源 / 音质和「自动」重置，音质会按所选档位重新解析当前歌曲，音效可快速切换预设。
- **每日精选**：首页「今日精选」按本地日期每天 0 点切换主题（流行 / 经典 / 民谣 / 摇滚 / 粤语 / 治愈 / 都市），最近 7 天尽量不重复；主视觉为 **5 张封面自动轮播**，支持手动滑动并重置自动轮播计时；可通过下拉刷新。
- **丰富的为你推荐**：首页「为你推荐」改为「一张 200pt 今日主打 + 四张双列推荐卡」的组合，共 5 首；提供「换一批」在本地推荐池中轮换，不额外请求网络；热门推荐池扩展到 8 首，便于轮换。新歌速递和最近播放保持独立。
- **排行榜**：聚合热歌 / 新歌 / 飙升 / 经典榜，以及 5 个平台的官方榜（酷我 4 个、其余平台 3 个，共 16 个官方榜；没有官方经典榜的平台使用聚合回退并明确标注）。
- **音效与播放增强**：5 段 EQ 预设（标准 / 流行 / 摇滚 / 人声 / 重低音）、现场混响、3D 环绕、可调音效强度、RMS 音量均衡、真实重叠交叉淡入淡出、睡眠定时（15 / 30 / 60 分钟或本曲结束）、播放队列拖动排序、「下一首播放」。新增自定义调音台：5 段 EQ、前级、混响、3D 滑杆，A/B 原声对比，自定义预设保存，以及扬声器 / 有线耳机 / 蓝牙 / 其他输出设备分别保存的调音配置。
- **预缓存与播放会话**：当前曲目播放时自动解析并准备队列接下来的 3 首，并额外缓存上一首；队列页显示「解析中 / 已预载 / 上一首已预载 / 预载失败」。队列、当前曲目、进度、随机和循环状态会持久化，重新打开应用后显示上次会话并可点击继续；重置数据会清除会话与按歌偏好。
- **锁屏 / 灵动岛歌词**：通过 WidgetKit Live Activity 在锁屏和灵动岛显示当前 / 下一行歌词，可在设置中关闭。
- **音乐库**：收藏、歌单、最近播放、离线下载、本地音乐导入。本地音乐从「文件」App 选择音频，复制到应用文档目录后离线播放。
- **高级音乐库**：搜索可按音源 / 音质 / 时长筛选，支持按歌手 / 专辑 / 音源分组、保存多个命名筛选条件（持久化），并提供热门搜索；歌单可导入 / 导出 M3U 与 JSON；支持批量下载、本地 7 天收听报告、重复歌曲合并（重复文件移动到 DuplicateBackup）、下载 / 本地歌曲分享导出，以及本地 / 已下载歌曲的标题、歌手、专辑编辑；下载时缓存封面以便离线显示。
- **下载与存储管理**：下载队列显示进度、暂停 / 继续 / 重试；使用系统 URLSession 续传数据，进程被杀后未完成项可重试；统一存储管理页显示下载与本地音乐占用、最大文件、缺失文件警告、删除与安全清理未引用文件。
- **搜索与曲库整理**：保存筛选、分组结果、清理重复歌曲、编辑本地元数据；批量下载、分享 / 导出和每周收听报告保持可用。
- **下载**：把线上歌曲下载为本地文件；之后播放同一首歌时优先使用离线文件。
- **外观**：系统 / 浅色 / 深色；六套主题色；自动跟随系统；设置与元数据本地持久化。
- **隐私**：无账号、无广告、无第三方 SDK、无数据上报。网络请求发往你配置的 JSON 音源、洛雪 JS 脚本指定的地址、内置平台搜索接口（仅在启用对应 JS 音源时）、LRCLIB 歌词接口（可关闭），以及公开的 GitHub Releases 更新接口。音效、音量均衡与每周报告均在设备本地处理；锁屏 / 灵动岛歌词由系统 Live Activity 在本机显示。
- **性能**：播放器的时间轴不再触发全应用刷新，只驱动播放器 / 迷你播放器 / 歌词的局部视图；高频状态从全局播放控制器中隔离。首页背景由实时大面积模糊改为无模糊的径向渐变，动态封面背景也做了隔离和缓存；下一首队列预解析在后台异步进行。
- **可访问性**：应用字体接入系统动态字体（带上限保护），播放器动画和按钮缩放尊重「减少动态效果」；新增的下载、存储、搜索、调音台和播放器菜单控件补充了 VoiceOver 标签。

## 界面结构

| 标签 | 内容 |
| --- | --- |
| 首页 | 发现页、每日主题、问候、搜索入口、排行榜、今日精选（5 张封面轮播）、丰富的为你推荐（主打 + 双列推荐 + 换一批）、新歌速递、最近播放、快捷入口、音源状态 |
| 搜索 | 已启用音源聚合搜索、热门搜索、音源 / 音质 / 时长筛选、按歌手 / 专辑 / 音源分组、保存筛选、点击空白 / 滚动 /「完成」收起键盘、失败音源详情、结果列表（多源标记） |
| 音乐库 | 歌单、收藏、最近播放、下载队列（进度 / 暂停 / 续传）、本地音乐、M3U / JSON 导入导出、批量下载、本周收听报告、下载 / 本地歌曲分享导出、重复歌曲清理、本地元数据编辑、存储管理 |
| 音源 | 洛雪 JS 音源入口与管理、JSON 音源自动选路总览、线路统计、音源列表、启用 / 停用、优先级、删除、示例音源删除 / 恢复、重新测速、JS / JSON 文件导入（已修复 Files 动态 UTI 选择） |
| 播放器 | 封面 + 浮动 2/3 行歌词（首句左 / 次句右、高亮交替、双语翻译）、全屏逐字歌词、点击切回封面、上下滑切歌、从左向右滑返回、可点击的音源 / 音质 / 音效标签、音效 / 音效强度 / A-B 对比 / 睡眠定时、队列预载状态、拖动排序、收藏、添加歌单、下载 |
| 设置 | 品牌标识、默认音质、自动最优线路、外观与主题色、歌词翻译 / 封面翻译 / 行数 / 偏移、在线歌词、音效预设、自定义调音台（EQ / 前级 / 混响 / 3D / A-B / 预设 / 输出设备配置）、音量均衡、交叉淡入淡出、锁屏歌词、版本检查、缓存、下载、存储、重置、使用声明 |

## 环境要求

- macOS + **Xcode 15 或更新版本**
- **iOS 17.0+** 的 iPhone（项目按 iPhone 竖屏设计，`TARGETED_DEVICE_FAMILY = 1`）
- 一个 Apple ID（免费个人团队即可自签名）
- 如果要使用 GitHub Actions 自动构建：一个已验证邮箱的 GitHub 账号
- 可选：Node.js 18+（只用于运行仓库里的参考音源服务）
- 不需要 CocoaPods、SPM 或任何第三方依赖

## GitHub Actions 免费构建与正式发行

仓库包含两套发布相关工作流，以及七套手动诊断洛雪音源兼容层、首页推荐数据、封面、排行榜、歌词与逻辑行为的工作流：

| 工作流 | 文件 | 触发方式 | 产物 |
| --- | --- | --- | --- |
| iOS CI Build | `.github/workflows/ios-ci.yml` | 推送到 `main`、Pull Request、手动运行 | 模拟器 Debug 构建，用于验证代码可编译 |
| Build Release IPA | `.github/workflows/release.yml` | 推送 `v*` 标签、手动运行 | 未签名 `.ipa`、`.sha256`，并自动创建 GitHub Release |
| LX Search Smoke | `.github/workflows/lx-search-smoke.yml` | 手动运行 | 实际请求酷我、酷狗、QQ音乐、网易云音乐、咪咕音乐搜索接口 |
| LX Import Smoke | `.github/workflows/lx-import-smoke.yml` | 手动运行 | 下载真实洛雪 JS 源、解析元数据、初始化并验证播放地址解析链路 |
| LX Registry Smoke | `.github/workflows/lx-registry-smoke.yml` | 手动运行 | 用合成脚本验证 SourceRegistry 搜索与播放解析链路、首页推荐自动更新、示例音源删除 / 恢复 |
| LX Source Probe | `.github/workflows/lx-source-probe.yml` | 手动运行 | 导入真实洛雪自定义源，搜索、解析播放地址并用 Range 请求确认真实音频流 |
| Lyrics Smoke | `.github/workflows/lyrics-smoke.yml` | 手动运行 | 实测 LRCLIB 精确查找、标题搜索回退与旧设置迁移 |
| Chart Smoke | `.github/workflows/chart-smoke.yml` | 手动运行 | 实测 16 个平台官方榜接口 |
| Feature Logic Smoke | `.github/workflows/feature-logic-smoke.yml` | 手动运行 | 校验播放偏好 / 队列快照和保存的搜索筛选持久化 |

发布一个正式版本：

```bash
git push origin main
```

先等 `iOS CI Build` 通过，再推版本标签：

```bash
git tag v1.7.0
git push origin v1.7.0
```

工作流会在 GitHub 上完成：

1. 用 Runner 自带的 Xcode 归档 `RoyMMusic.xcodeproj`（`MARKETING_VERSION` 取自标签，例如 `v1.5.1` → `1.5.1`）。
2. 将设备版 `.app` 打包为 `RoyM-Music-1.7.0-unsigned.ipa`。
3. 生成 SHA-256 校验文件。
4. 在 GitHub Releases 中发布，并把 IPA 与校验文件作为附件。
5. 每次构建同时上传 Actions Artifact，方便在 Release 之前下载测试。

关于免费额度：

- **公开仓库**使用 GitHub 标准托管 Runner（包括 macOS）的 Actions 时间免费，适合“开放项目”的发布方式。
- **私有仓库**会消耗套餐内的免费分钟数；macOS Runner 按 10 倍倍率计费，需要留意余额。
- 费用政策以 GitHub 当前页面为准：[GitHub Actions billing](https://docs.github.com/en/billing/concepts/product-billing/github-actions)、[GitHub Actions pricing update](https://github.blog/changelog/2025-12-16-coming-soon-simpler-pricing-and-a-better-experience-for-github-actions/)。
- GitHub 要求账号完成邮箱验证后才能正常创建仓库、使用 Actions（见 [GitHub 邮箱验证说明](https://docs.github.com/en/account-and-profile/reference/email-addresses-reference)）。刚创建仓库时如果 Actions 显示需要确认，请打开 Actions 页面启用工作流。

### Release 中的 IPA 需要自签名

免费 GitHub Actions Runner 上没有你的 Apple ID 私钥，因此 Release 提供的是 **未签名 IPA**。它不能直接安装到未越狱的 iPhone，需要用你的 Apple ID（免费个人团队或付费开发者账号）重新签名后安装。免费个人团队的签名通常 7 天后过期。

从 v1.5.0 起 IPA 内含 `PlugIns/RoyMMusicWidgets.appex`（锁屏 / 灵动岛歌词的 Live Activity 扩展）。用第三方签名工具重签 IPA 时，请确认它能处理嵌套 App Extension，并同时重签主 App 与扩展；如果修改了主 App 的 Bundle ID，扩展的 Bundle ID 也必须是 `<主 App Bundle ID>.widgets`，二者保持前缀关系。

如果希望 Release 直接提供已签名 IPA，需要把 Apple 开发者证书、描述文件和密码放入 GitHub Secrets，并在工作流里增加签名步骤；这涉及账号私钥托管，默认不启用。

## 在自己的 iPhone 上签名运行

1. 双击打开 `RoyMMusic.xcodeproj`。
2. 选中项目导航器中的 **RoyMMusic** 项目 → **TARGETS: RoyMMusic** → **Signing & Capabilities**。
3. 勾选 **Automatically manage signing**，在 **Team** 中选择你的 Apple ID（Personal Team）。
4. 如果提示 Bundle ID 冲突，把 `PRODUCT_BUNDLE_IDENTIFIER` 改成一个唯一的反向域名，例如 `com.yourname.roymusic`。
5. 同时打开 **TARGETS: RoyMMusicWidgets**，把它的 Bundle ID 改成 `<新的 App Bundle ID>.widgets`（例如 `com.yourname.roymusic.widgets`），并选择同一个 Team。
6. 用数据线连接 iPhone，选择该设备作为运行目标，点击 **Run**（⌘R）。
7. 首次安装后如果提示“不受信任的开发者”，在 iPhone 的 **设置 → 通用 → VPN 与设备管理** 中信任你的开发者证书。
8. iOS 16 及以上需要在 **设置 → 隐私与安全性 → 开发者模式** 中开启开发者模式并重启手机。

说明：

- 免费个人团队的签名通常 **7 天后过期**，到期重新用 Xcode 运行一次即可。只要 Bundle ID 不变，本机数据一般会保留。
- 真机运行必须有 Team；仅模拟器通常可以直接运行。
- 后台播放、文件共享与本地网络权限已经在 `Info.plist` 中配置好，无需额外开启 Capability。
- 工程使用中文显示名「RoyM音乐」，`CFBundleDisplayName` 在 `RoyMMusic/Resources/Info.plist` 中。

## 直接体验

启动后：

1. 首次启动、还没有线上音源时，首页会展示内置的「霓虹雨夜」精选卡片；导入并启用线上音源后，首页会自动换成本次音源搜索到的今日精选与推荐，也可下拉刷新。
2. 点搜索，输入「霓虹」「海」「NOVA」「月光」等可以搜索内置示例音源。
3. 在播放器中点击歌词按钮或轻点封面可切换到歌词；点击任意歌词行可跳转。
4. 在音乐库中可新建歌单，并从搜索、收藏、最近播放里添加歌曲。
5. 设置中可切换深浅色与主题色；音质、下载、重置等功能都在设置中。

内置示例曲目、歌词和封面全部是本项目生成的无版权演示内容，来源与生成方式见 `RoyMMusic/Resources/Demo/ATTRIBUTION.md`。

## 应用内更新

从 **v1.1.0** 开始，应用会在启动时以及从后台回到前台时查询 GitHub 上的最新 Release（前台检查最多每 15 分钟一次）：

1. 请求 `https://api.github.com/repos/roysion/RoyM-Music/releases/latest`；
2. 忽略 Draft、Pre-release 以及没有 `.ipa` 附件的版本；
3. 将最新 tag 与当前 `CFBundleShortVersionString` 做语义版本比较；
4. 如果存在更新，在页面顶部弹出悬浮卡片。

卡片操作：

- **下载新版 IPA**：下载该 Release 中的未签名 IPA（优先选择文件名含 `unsigned` 的附件），下载过程中在卡片内显示实时进度条和百分比，校验文件头后自动打开系统分享菜单；可以在分享菜单中选择签名工具，由它重新签名并安装。
- **稍后**：24 小时内不再提示同一个版本。
- **⋮ → 查看更新说明**：打开 GitHub Release 页面。
- **⋮ → 忽略此版本**：该版本不再自动提示，后续新版本仍会提示。

限制：

- 应用只能下载与分享 IPA，不能自行安装。iOS 不允许第三方 App 替换自身，未签名 IPA 仍需要你的 Apple ID 和签名工具重新签名。
- App 被完全关闭时不会在后台弹窗；只会在下次启动或回到前台时检查。
- 更新检查使用匿名 GitHub API，受匿名请求频率限制，应用内已做节流。
- 更新检查代码从 v1.1.0 起才存在；更早的 v1.0.0 不会自动提示升级。

## 添加自己的音源

音源页支持两类扩展：**JSON 音源**与**洛雪 JS 自定义源**。

### JSON 音源

入口：**音源 → 右上角 + → 添加 JSON 音源**。支持三种方式：

1. **粘贴 JSON**：粘贴完整配置，实时校验并展示预览后保存。
2. **从链接导入**：填写返回 JSON 配置的 `http/https` 地址，获取后自动进入粘贴模式供检查。
3. **从文件导入**：从「文件」App 选择 `.json` / `.txt`。

保存前应用会做完整格式校验，但不会联网；保存后会自动测速。添加后可在音源详情中：

- 查看 / 手动指定优先线路；
- 重新测试全部线路；
- 调整搜索优先级（上移 / 下移）；
- 编辑、复制 JSON、启用 / 停用或删除音源。

音源配置的完整说明见 [`docs/source-format.md`](docs/source-format.md)。应用内 **音源 → JSON 音源格式与自动选路说明** 也提供相同内容与可复制的示例模板。

### 洛雪 JS 自定义源

入口：**音源 → 「洛雪 JS 音源」卡片 → 导入 JS 音源**（右上角 + 也可选择「导入洛雪 JS 音源」）。支持三种方式：

1. **从链接导入**：填写 `http/https` 的 `.js` 地址，例如 GitHub Raw 或可访问它的加速地址；下载后立即初始化并校验平台声明。
2. **粘贴脚本**：粘贴完整 JS 源码。
3. **从文件导入**：从「文件」App 选择 `.js` / `.txt`，读取后进入粘贴模式确认。

如果把 `.js` 链接误填到 JSON 音源的导入入口，应用会检测并提示改用洛雪 JS 入口，不会把脚本当作 JSON 保存。

导入时，应用会解析 `@name` / `@version` 等元数据，在本地 JavaScriptCore 中执行脚本并等待 `inited` 事件，校验脚本声明的可用平台与音质。初始化失败会在列表中显示原因，可重新初始化。初始化成功后可：

- 启用 / 停用脚本；
- 调整脚本优先级（上移 / 下移），列表顺序即播放地址解析顺序；
- 重新初始化或删除脚本。

搜索与播放流程：

- **搜索**：对于至少一个已启用脚本声明支持的平台，应用调用内置的酷我、酷狗、QQ音乐、网易云音乐和咪咕音乐适配获取歌曲，再与 JSON 音源结果合并。
- **播放**：按「首选音质 → 更低音质」和脚本优先级，依次调用启用脚本的 `musicUrl` 动作；拿到地址后先校验音频流，失败则继续尝试下一个脚本 / 音质 / 音源候选，校验通过后交给原生 AVPlayer。
- **下载与备用源**：与 JSON 音源共用候选合并、解析和失败回退逻辑。

> 2026-12-21 实测：`tfappstore/lx-music-source` 的 `doubao`（11.11）和 `fish`（1.10.0）在五个平台都能解析并返回真实音频；`changqing`（1.3.0）能解析但代理地址返回 HTTP 522，`qingliang`（2.1.0）只有部分平台 / 音质可用。第三方源随时可能失效，请以实际播放为准。

当前限制：

- 只使用洛雪自定义源协议的 `musicUrl` 动作；歌曲搜索不由脚本完成。脚本歌词动作未实现；缺少歌词时会尝试使用 LRCLIB 在线歌词（可在设置中关闭），仍未命中则显示暂无歌词。
- 仅提供官方移动版自定义源环境的部分宿主 API（Buffer、md5、AES、RSA、定时器等）；未实现 zlib（官方移动版同样未实现），也不支持本地音源。
- 内置平台搜索接口属于非官方适配，平台调整、账号限制或网络环境变化都可能使其失效。
- 脚本运行在本地 JavaScriptCore 沙箱中，但可以向其代码指定的网络地址发起请求。请只导入可信来源的脚本，并自行承担使用风险。
- 不展示脚本的 `updateAlert` 更新提示，也不支持洛雪的应用内歌单导入、Scheme URL 等外围功能。

## 自动最优线路

实现逻辑在 `RoyMMusic/Services/SourceRegistry.swift`：

1. 所有已启用线路并发测速，记录延迟、成功 / 失败、最后错误。
2. 自动选路开启时，线路按“实测延迟 + 连续失败惩罚”排序；未知线路为中等权重，确认不可用排最后。
3. 搜索 / 播放地址 / 歌词请求按当前顺序逐条尝试，失败自动切换并写入健康记录。
4. 搜索时并行请求所有已启用 JSON 音源与可用的洛雪平台搜索接口，按“歌名 + 歌手”合并同一首歌并收集备用候选。
5. 播放时先尝试首选音质，再尝试更低音质；洛雪候选会按脚本列表顺序调用 `musicUrl`，并对解析出的地址做一次 Range 校验，失败继续下一个脚本 / 音质 / 候选；只支持更高音质的音源作为后备。
6. 关闭自动选路后使用手动选择的优先线路，但仍保留失败回退。

搜索页会展示部分音源失败的原因，音源详情页会展示每条线路的状态、延迟、最近测速时间和错误信息。

## 参考音源服务（可选，JSON 音源）

`server/server.js` 是一个零依赖的 Node 服务，同时监听主线路与备用线路，用来验证 JSON 音源：

- 从链接导入音源配置；
- 自动测速；
- 多线路延迟差异；
- 主线路故障时的自动回退；
- 搜索、封面、歌词、播放与下载。

```bash
node server/server.js
```

默认端口为 `8787`（主线路，模拟 25 ms 延迟）和 `8788`（备用线路，模拟 180 ms 延迟）。服务会打印可导入的配置地址：

```text
http://<你的局域网 IP>:8787/source.json
```

在 iPhone 上：

1. 确保 iPhone 与运行服务的电脑 / NAS 在同一局域网。
2. 在 RoyM音乐 中进入 **音源 → 右上角 + → 添加 JSON 音源 → 从链接导入**。
3. 填写 `http://<你的局域网 IP>:8787/source.json`，点击「导入并校验」，确认预览后保存。
4. 搜索「霓虹」等关键词，或进入音源详情查看线路测速与优先顺序。

模拟主线路故障：

```bash
PRIMARY_DOWN=1 node server/server.js
```

此时主线路接口返回 503，测速后会自动使用备用线路。

服务支持的端点和行为说明见 `server/server.js` 顶部注释。`examples/mock-source.json` 是一份固定 IP 的示例配置（请把 `192.168.1.100` 替换成你的局域网 IP）。

## 工程结构

```text
RoyMMusic.xcodeproj
RoyMMusic/
  App/            入口、根部标签容器、Toast、玻璃标签栏
  Models/         Track、JSON 音源配置、洛雪音源模型、歌单、歌词、设置、排行榜模型
  Core/           本地 JSON 持久层、JSON 点路径、图片缓存、LX 加密辅助
  Services/       音源注册与选路、网络客户端、播放器、下载、搜索、本地导入
                  HomeFeedStore、LXSourceManager、LXScriptRuntime（JavaScriptCore）、LXPlatformSearch、
                  PlaybackStreamValidator、LRCLIBLyricsProvider、AudioEffectEngine、
                  PlatformCharts、ChartStore、LiveLyricsActivityManager、NowPlayingLyricsCoordinator、
                  PlaybackReactive（播放器高频状态隔离）
  Design/         主题、玻璃卡片、封面、按钮、进度条、流式布局
  Features/
    Home/        首页
    Search/      聚合搜索
    Library/     歌单、收藏、下载、本地音乐、歌单选择器
    Player/      全屏播放器、迷你播放器、歌词、队列
    Charts/      聚合 / 平台官方排行榜
    Sources/     JSON 音源列表、详情、添加 / 编辑、格式说明；洛雪 JS 音源列表与导入
    Settings/    设置、使用声明
    Components/  歌曲行与歌曲菜单
  Resources/     Info.plist、Assets.xcassets、内置演示音频 / 歌词
  Shared/        主 App 与 Widget Extension 共享的 Live Activity 属性
RoyMMusicWidgets/ WidgetKit Live Activity 扩展（锁屏 / 灵动岛歌词）
Scripts/
  generate_xcodeproj.py   从文件树重新生成 Xcode 工程
  generate_demo_assets.py 演示内容生成脚本（如需重建）
Tests/             macOS 冒烟测试：LX 运行时、平台搜索、真实音源导入、SourceRegistry、首页推荐数据、真实音源探测、LRCLIB 歌词、排行榜、播放偏好/队列快照与搜索筛选持久化
server/           参考音源服务（Node.js，无依赖）
examples/         示例音源配置
docs/             音源格式文档与 Instruments 性能基线说明
.github/
  workflows/      GitHub Actions 的 CI 与 Release 构建
```

## 数据与持久化

- 数据文件位于应用的 `Application Support/RoyMMusic/`：设置、JSON 音源配置、洛雪 JS 脚本（`lx-sources.json`）、歌单、收藏、历史、下载元数据。全部是普通 JSON 文件。
- 下载音频位于 `Documents/RoyMMusic/Downloads/`；本地导入的音乐位于 `Documents/RoyMMusic/LocalMusic/`。
- 应用开启了文件共享（`UIFileSharingEnabled`），可在「文件」App 的「我的 iPhone → RoyM音乐」中看到应用文档。
- 重置所有数据会清空上述内容，且不可恢复。

## 已知限制

- 只支持 **iOS 17+** 与 iPhone 竖屏。
- 音源协议包括 HTTP JSON 与洛雪 JS 自定义源；不支持 DRM 或加密音频。
- 洛雪 JS 运行时仅实现移动版协议的部分宿主 API 与 `musicUrl` 动作；不支持脚本歌词、本地音源、zlib、歌单导入、Scheme URL、脚本更新提醒等能力。内置平台搜索接口属于非官方适配，可能随时失效。
- 搜索每源最多取前 20 条（可在实现中调整），解析时最多保留前 5 个备用候选。
- 音频 URL 过期后的自动重试未实现：播放地址在每次开始播放时重新解析；若播放中途 URL 失效，需要重新点击播放。
- 封面图片加载不携带音源自定义请求头，需要鉴权的封面会显示占位图。
- 本地导入不读取内嵌封面；使用默认渐变封面。
- 下载队列展示进度并支持暂停 / 继续 / 重试；断点续传依赖 URLSession 的续传数据，未使用后台下载会话，应用进入后台或进程被强制退出后未完成项需要重试，不会自动续传。签名的临时地址过期时续传数据可能被拒绝，应用会重新解析一次。
- 首页的今日精选、为你推荐和新歌来自已启用音源对每日主题关键词的搜索，不是基于收听历史的个性化推荐；主题按本地日期每天 0 点切换，导入或启用音源后会自动刷新。
- 今日精选 5 页轮播和「为你推荐」共享每日热门池，同一首歌可能同时出现在主视觉和推荐模块；「换一批」只在本地推荐池内轮换，不会重新请求音源。
- 官方排行榜的播放需要安装支持对应平台的洛雪 JS 自定义源；聚合榜使用当前已启用音源。缺少官方经典榜或官方接口失败时，应用会用聚合结果回退并在界面上标注。
- 音效（EQ / 混响 / 3D / 均衡）依赖 `AVPlayerItem.audioMix` 与 `MTAudioProcessingTap`；如果某个音源不支持音频处理，会回退为未处理播放。交叉淡入淡出需要预加载下一首；若预加载来不及，会回退为普通切换并可能出现短暂加载。以上音频链路仍需在真机上验证。
- 上下滑动切歌手势作用在封面 / 标题区域；全屏歌词中的纵向滑动仍用于滚动歌词。
- 预缓存只保留当前队列接下来的 3 首和上一首，不下载完整音频到磁盘；切换来源 / 音质 / 音效或修改队列会重新预解析，缓存不跨重启保留。队列持久化恢复后不会自动播放，需要点击继续。
- 已下载歌曲的「分享 / 导出」使用系统分享面板；如果下载文件已被系统清理或手动删除，会提示找不到文件。
- Live Activity 需要系统允许「实时活动」；灵动岛界面仅支持 iPhone Pro 机型，锁屏实时活动需要 iOS 16.1+。关闭「锁屏歌词」会结束活动。
- 每周收听报告基于本地播放日志与歌曲时长估算，只统计升级后记录的播放；升级前的历史记录没有时间戳，不会纳入报告。
- 搜索筛选（含命名保存）只在本地持久化，不跨设备同步；M3U 导入依赖本地音频路径，跨设备 / 重装后可能失效；第三方 M3U 远程 URL 不会直接流式播放；JSON 播放列表只保存引用，需要源配置与文件仍然存在。
- 重复歌曲按标题 + 歌手的折叠身份识别，不按音频指纹；重复文件会移动到 `Documents/RoyMMusic/DuplicateBackup` 而非删除。本地元数据编辑只更新应用内引用，不改写音频文件内嵌标签。
- 自定义调音台、输出设备配置、下载续传、队列恢复和 Live Activity 的真机听感 / 运行时仍需实际设备确认；A/B 对比会同时绕过固定预设，均衡 / 响度处理仍受软限幅保护。
- 洛雪 JS 音源如果可搜索却无法播放，可能是脚本自己的远程解析服务已失效，或它返回的代理地址本身不可用。应用会在播放前校验播放地址，遇到失败时继续尝试下一个脚本 / 音源候选；全部失败时会在播放提示和脚本卡片中给出解析 / 校验失败信息，但不能修复第三方服务。
- LRCLIB 是外部歌词服务，可能缺少部分歌曲、版本不一致或被限流；应用会缓存命中与未命中结果，遇到 429 会遵守 `Retry-After` 并暂时停止请求。可在「设置 → 歌词」中关闭在线歌词。
- 没有 iCloud 同步或跨设备同步。
- 应用内更新只能检测、下载并分享 IPA，不能自行安装；需要自行重新签名。
- App 完全退出后无法弹出更新提示，只能在下一次启动或回到前台时检查。
- v1.0.0 还没有更新检查代码；该功能从 v1.1.0 开始生效。

## 验证状态

本工程最初在 **Linux（无 Xcode）** 环境中编写，现已通过 GitHub Actions 在 macOS / Xcode 上实际编译：

- 已通过 Swift 5.9 语法解析检查全部 79 个应用 Swift 文件（另含 2 个 Widget Extension Swift 文件）；
- GitHub Actions 的 `iOS CI Build` 在 macOS 15 Intel Runner、Xcode 16.4、iOS Simulator 18.5 SDK 上，以 iOS 17.0 为部署目标完成完整 Debug 编译（包含全部 SwiftUI 视图、JavaScriptCore 运行时、CommonCrypto 加密辅助、五平台搜索适配与 WidgetKit Live Activity 扩展）；音频 Tap 的返回类型通过条件编译同时兼容 Xcode 15/16 与 Xcode 26 SDK；
- v1.7.0 的 `iOS CI Build` 与 `Release IPA` 已通过；Release 工作流完成未签名 device archive、IPA 打包、扩展嵌入检查（`PlugIns/RoyMMusicWidgets.appex`）与发布；
- v1.7.0 的 `Lyrics Smoke`、`Feature Logic Smoke`、`iOS CI Build` 与 `Release IPA` 全部通过；`Chart Smoke` 已在 v1.5.2 通过；`LX Registry Smoke` 在 v1.5.2 重跑通过（首次运行被 GitHub Actions 取消）；
- `iOS CI Build` 还会运行 `Tests/LXRuntimeSmoke.swift`，在本地 JavaScriptCore 中验证 JS 桥接、Buffer / MD5、`lx.request` / `lx.on` / `lx.send`、定时器以及 `musicUrl` 解析路径；
- 手动工作流 `LX Search Smoke` 已实际验证五个平台的搜索接口；`LX Import Smoke` 已用真实洛雪自定义源验证下载、元数据解析、初始化与五平台声明，并用测试脚本验证管理器搜索与播放地址解析；
- 手动工作流 `LX Registry Smoke` 已用合成洛雪脚本验证 SourceRegistry 的搜索与播放解析、坏播放地址自动回退到下一个脚本、首页推荐从导入音源自动更新、示例音源的删除 / 恢复与持久化；
- 手动工作流 `LX Source Probe` 已用真实洛雪脚本验证：`doubao` 11.11 与 `fish` 1.10.0 可在五个平台解析并通过 Range 请求拿到真实音频；`changqing` 1.3.0 解析出的代理地址返回 HTTP 522，`qingliang` 2.1.0 部分平台返回 403 / 超时；
- 手动工作流 `Lyrics Smoke` 已实测 LRCLIB 精确查找（`晴天`）与标题搜索回退（`屋顶` / 周杰伦、温岚、吴宗宪），并验证旧 `settings.json` 迁移、在线歌词开关、音频工作台范围钳制、自定义预设与歌词新设置的往返；
- 手动工作流 `Feature Logic Smoke` 已通过：已验证按歌音源 / 音质偏好持久化与「自动」清除、队列 / 候选 / 随机 / 循环快照往返，以及保存搜索筛选的创建、同名替换、重载和删除；
- 手动工作流 `Chart Smoke` 已实测 16 个平台官方榜接口（含封面与 LX 播放载荷）；聚合榜使用已通过 `LX Registry Smoke` 覆盖的注册表搜索链路；音频层通过 Linux DSP 运行时套件验证 5 段 EQ、混响、3D、音量均衡、限幅与格式通过 / 旁路；
- 音乐库的 M3U / JSON 编解码、歌单导入导出、批量下载与周报数据通过独立运行时测试；音效、歌词逐字、锁屏活动等 SwiftUI / AVFoundation 行为仍以真机验证为准；
- 封面：`LX Search Smoke` 会检查酷我搜索结果封面，`LX Import Smoke` 会检查管理器搜索映射中的酷我封面，`LX Registry Smoke` 覆盖缺失封面从备用候选补齐与旧数据回退读取；
- 已编译并运行独立的 Swift 逻辑测试，覆盖音源 JSON 解析与校验、请求模板与 URL 编码、LRC 解析、内置示例搜索、跨音源身份合并、更新版本比较与 GitHub Release 解析；
- `project.pbxproj` 已生成并通过 plist / OpenStep 解析与目标检查（主 App、WidgetKit 扩展与嵌入关系）；
- 参考音源服务的搜索、配置、歌词、封面、流媒体 Range 请求、两条线路均已用 `curl` 实测；
- 音频时长、封面分辨率与 App Icon 透明度已用 ffmpeg / ImageMagick 检查；
- **尚未在真机上运行验证，也没有做性能、后台播放、锁屏 / 灵动岛活动、音频 Tap、交叉淡入淡出、自定义调音台与输出设备配置、队列恢复、下载续传、新 logo 的桌面 / 启动观感、首页 5 页轮播与「换一批」交互、左滑返回手势、文件选择器、更新卡片、IPA 下载、分享菜单或洛雪 JS 自定义源的运行时的真机测试。**

可在 [GitHub Actions](https://github.com/roysion/RoyM-Music/actions) 查看每次编译记录。如果本地 Xcode 出现与 CI 不同的编译或链接问题，请附上具体报错继续排查。

## 许可证与使用声明

本项目采用 **MIT License**，详见 [`LICENSE`](LICENSE)。本项目面向个人自签名使用与学习交流，不用于 App Store 分发。应用本身不提供或托管任何音乐内容。使用者需自行确保所添加的线上音源、洛雪 JS 自定义源、内置平台搜索适配、下载内容与使用行为符合当地法律、服务条款与版权规定。

内置演示曲目、歌词、封面与图标由项目生成，详见 `RoyMMusic/Resources/Demo/ATTRIBUTION.md`。洛雪 JS 运行时与五平台搜索兼容层在实现时参考了 LX Music（Apache-2.0）、lx_music-for-dsh（Apache-2.0）和 Beans Music（MIT），相关许可与声明见 [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md)。项目不包含第三方二进制 SDK 或第三方媒体文件。
