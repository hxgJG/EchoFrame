# 忆光 Lumio

离线优先的本地音视频播放器，Flutter 实现，无账号体系。核心播放、媒体库浏览和歌单管理在完全断网时可用；联网后可以直接搜索全网歌曲、下载入库，并查看每天合并 QQ 音乐、网易云音乐、酷狗音乐热歌/新歌/飙升榜的「每日榜单」。

> 仓库目录名沿用历史项目名 `EchoFrame`，产品名为「忆光 / Lumio」。Dart 包名 `lumio`，应用 ID `com.hxg.lumio`。安装包发布在独立仓库 [hxgJG/Lumio-Releases](https://github.com/hxgJG/Lumio-Releases)，本仓库只保留源码与文档。

## 平台状态

| 平台 | 状态 | 当前能力 | 主要缺口 |
|---|---|---|---|
| Android | ✅ 主发布平台 | 本地扫描与导入、后台播放、PiP、均衡器、Crossfade、标签写回、批量分享、在线搜索与下载、每日榜单、应用内更新 | 增量扫描、真机格式矩阵回归 |
| macOS | 🟡 可用 | 本地媒体库、字幕工作台、桌面歌词、WebDAV 备份、在线搜索与下载、每日榜单、Sparkle 更新 | 临时签名未公证、桌面右键/多选、真实媒体矩阵验收 |
| iOS | 🟡 可用 | 文件导入与扫描、后台音频与系统媒体控制、系统分享、歌词导入导出、在线搜索与下载 | PiP、文件改名与移动、后台与锁屏真机回归 |
| HarmonyOS | 🟡 可构建 | 主动导入、播放、分区持久化、签名 Debug HAP | 完整播放回归；在线搜索与下载尚未接入 |

功能状态的完整矩阵、决策记录和遗留问题见 [docs/FEATURE_STATUS.md](docs/FEATURE_STATUS.md)。

## 功能

### 全网搜索与歌曲下载

- **一次搜索，本地和全网一起看**：搜索结果分成本地媒体和在线歌曲两段，在线部分来自歌曲宝，只显示歌名和歌手，支持列表/网格切换。
- **一键下载入库**：点在线歌曲的下载按钮即可完成「打开夸克分享页 → 勾选唯一 MP3 → 下载 → 校验音频 → 加入音乐库」。音频默认需达到 192 kbps，低码率或音质未知需勾选「允许低音质」。
- **失败自动换源**：歌曲宝取不到文件时自动换到 MyFreeMP3（同一夸克曲库）；同名多版本按「原唱 → 包含原唱的合作版 → 录音室版优先」排序，已知时长时按 ±3 秒校验，避免下到现场或翻唱。
- **歌词一起下载**：在线歌曲的歌词可单独下载，不需要夸克登录。
- **搜索无结果时**：可由大模型改写一次关键词后重试（需开启智能辅助）。

### 每日榜单

- **每天更新一次**：打开榜单页时，如果当天还没有快照，就抓取 QQ 音乐、网易云音乐、酷狗音乐的热歌、新歌、飙升榜各前 50 首，合并成一份榜单；随时可以手动刷新。
- **跨平台去重**：先按歌名与歌手合并，同名的不同写法再做近似合并（歌手有交集且时长相差 ≤3 秒）；保留 30 天快照，标出新上榜与升降。
- **按类型查看**：综合 / 热歌 / 新歌 / 飙升四个视图，只按类型区分，不按平台区分；列表带封面。
- **试听与下载**：试听先下载到临时缓存再播放（最多保留 10 个、2 天，不进音乐库），下载则入库。

### 智能体与智能辅助（可选，默认关闭）

- **智能体模式**：用自然语言查找、播放、续播、入队和整理歌单，执行前给出确认摘要；首页可在经典模式和智能体模式间切换。
- **接入模型后**：自由说法先交给模型解析，支持「下载 晴天 周杰伦」这类在线下载，以及「打开飙升榜」直接进入每日榜单；没有模型时，这两类固定句式也能用。


- **内置模型配置**：兼容 OpenAI 的服务地址（最多 10 个，连接失败按顺序回退）、可留空的 API Key（支持匿名服务）、从服务读取模型列表后选择、一键测试连接；Key 只存本机，不写入备份。
- **三处用途**：同名候选里挑出原唱或含原唱的合作版；下载失败后决定重试同一来源 / 换源 / 停止（默认静默换源，不打扰用户）；搜索没有结果时改写一次关键词。
- **失败即降级**：未配置、超时或返回异常时全部退回固定规则，不会卡住下载。

### 本地与系统能力

- **媒体库**：本地扫描/导入、文件夹包含与排除、最短时长过滤、五种排序、列表/网格切换、隐藏与恢复（不删除源文件）。
- **播放**：队列、顺序/列表循环/单曲循环/随机加权、Gapless/Crossfade、倍速、AB 循环、睡眠定时器渐弱、均衡器、续播、PiP、系统媒体控制。
- **歌词**：同名 LRC 解析、偏移校准、逐句打轴、歌词库与歌词包、导出、macOS 桌面歌词与频谱。
- **字幕**：同名 SRT / ASS 覆盖；macOS 工作台支持导入、编辑、整体校准、预览与烧录导出 MP4。
- **数据**：分区持久化；Android 与 macOS 支持跨端备份 ZIP、WebDAV 云端备份恢复。
- **设备互传**：局域网发现、固定安全码 + Ed25519 身份、TLS 传输、接收入库（仅 Android 与 macOS）。
- **在线增强**：LRCLIB 歌词、MusicBrainz + Cover Art Archive 封面，默认关闭，失败静默降级。
- **更新**：Ed25519 签名清单、断点续传、Android 覆盖安装、macOS Sparkle 安装与重启。

## 在线能力与前提

| 能力 | 来源 | 前提 |
|---|---|---|
| 在线歌曲搜索 | 歌曲宝 | 只需联网 |
| 歌曲下载 | 歌曲宝 → 夸克网盘，失败换 MyFreeMP3 | 需在应用内登录夸克账号 |
| 歌词下载 | 歌曲宝 | 只需联网 |
| 每日榜单 | 三个平台的公开榜单接口 | 只需联网，单个平台失败不影响其他 |
| 智能辅助 | 自填的 OpenAI 兼容服务 | 在 设置 → 智能辅助 中启用并填写 |

下载与试听只处理音频文件，保存后由原生解码校验时长与音质；在线能力都可以在设置中看到当前状态与前提。

## 安装与更新

- 安装包从 [hxgJG/Lumio-Releases](https://github.com/hxgJG/Lumio-Releases) 下载；Android 覆盖安装，macOS 通过 Sparkle 应用内更新。
- 更新检查、下载与安装都在应用内完成，使用 Ed25519 签名清单与 SHA-256 校验。

## 开发

要求：Flutter（OHOS 分支）、Android SDK 与 JDK 17、Xcode 26 + CocoaPods（macOS）。

```bash
flutter pub get
flutter run -d <device-id>
dart run tool/check.dart          # 格式 + 静态分析 + 单元测试
```

构建、HarmonyOS 打包、本地覆盖安装与发布流程的技术细节见 [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md)。

## 文档

| 文档 | 内容 |
|---|---|
| [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md) | 目录结构、技术栈、构建、本地安装与发布流程 |
| [docs/FEATURE_STATUS.md](docs/FEATURE_STATUS.md) | 功能状态矩阵、决策与遗留问题 |
| [docs/Lumio_PRD_v0.5.md](docs/Lumio_PRD_v0.5.md) | 需求基线 |
| [docs/AGENT_REQUIREMENTS.md](docs/AGENT_REQUIREMENTS.md) | Agent 产品需求、工具权限与数据边界 |
| [docs/TECHNICAL_PLAN.md](docs/TECHNICAL_PLAN.md) | 总体技术方案与阶段规划 |
| [docs/MACOS_TECHNICAL_PLAN.md](docs/MACOS_TECHNICAL_PLAN.md) | macOS 端方案与验收口径 |
| [docs/CROSS_PLATFORM_BACKUP.md](docs/CROSS_PLATFORM_BACKUP.md) | 备份格式、恢复匹配与 WebDAV |
| [docs/DEVICE_TRANSFER_SAFETY_CODE_PLAN.md](docs/DEVICE_TRANSFER_SAFETY_CODE_PLAN.md) | 设备互传与固定安全码 |
| [docs/APP_UPDATE_PLAN.md](docs/APP_UPDATE_PLAN.md) | 发布、检查更新与安装边界 |
| [docs/SUBTITLE_WORKBENCH_GUIDE.md](docs/SUBTITLE_WORKBENCH_GUIDE.md) | macOS 字幕工作台 |
| [docs/IOS_SMOKE_TEST.md](docs/IOS_SMOKE_TEST.md) | iOS 冒烟清单与已知未实现项 |
| [docs/BRAND_GUIDE.md](docs/BRAND_GUIDE.md) / [docs/THEMING.md](docs/THEMING.md) | 品牌与主题 |

## 开发约定

见 [AGENTS.md](AGENTS.md)：本项目不使用 `test-driven-development` skill，前端改动默认不新增单元测试，以静态检查、现有测试、构建和真机验证为准。