# iOS 模拟器实际验收（2026-12-27）

设备：`Lumio QA`，iPhone 17 Pro，iOS 26.5（Xcode 26.6）。被测源码为 `1.0.23（28）` 发布提交 `d307272` 加本轮两处 iOS 修复，随后以 `1.0.24（29）` 发布。媒体和音频均由本机 `ffmpeg` 生成，不包含用户媒体、受保护音乐或外部下载。

## 实际交互结果

| 步骤 | 实际结果 |
| --- | --- |
| 构建并安装模拟器 App | 初始构建在 `MusicDownloaderPlugin.swift` 报 `DownloadedAudio` 仅支持 iOS 14.5+；修复后 `flutter build ios --simulator --debug --no-pub` 成功，`simctl install` 保留旧数据并覆盖到 `CFBundleVersion=28` |
| 从首页点击“导入媒体文件” | 打开系统文件选择器；从“我的 iPhone”选择合成的 `lumio-ios-tone.m4a` 与 `lumio-ios-color.mp4` 后返回，首页显示 1 首本地歌曲，视频库显示合成的 6 秒视频和 320x240 分辨率 |
| 音乐库 | 显示带有音频标签标题、歌手和专辑的合成音频；切换歌曲、专辑、艺术家、文件夹四个标签均正常，专辑显示“模拟器实测 · 1 首 · 合成验收” |
| 音频播放 | 点击播放后按钮变为暂停，首页与播放详情同步；播放到约 5.17 秒时暂停，会话分区保存 `positionMs=5852`，并保留该曲的续播 ID |
| 音频拖动 | 在播放详情点击进度条约中段，显示 `0:26 / 0:49`，滑块无障碍值 53%，会话分区 `positionMs=26277` 与 `resumePositionsMs` 同步 |
| 视频播放 | 点击合成 MP4 后进入视频页，AVPlayer 输出真实彩条画面、320x240 分辨率、6 秒进度；播放结束后按顺序自动连播到下一条 2 秒合成的 `sample` 视频，未崩溃 |
| 正常重启 | `simctl terminate` 后重新 `launch`，首页仍显示 1 首本地音频，底部播放条显示 53% 续播位置；视频条目仍在 |
| 设置平台边界 | 打开设置与音频页；交叉淡入淡出显示为禁用并说明当前平台不支持，均衡器切换不可操作，设备互传和应用更新未显示 |
| 本机备份 | 备份页只显示“创建本机备份”“恢复最近备份”；点击创建成功，页面显示备份文件已生成，实际生成 4595 字节的 schemaVersion 2 备份 JSON |
| 备份说明修正 | 修正前设置首页仍写“导出、导入、本机备份与云端备份”；修复为按平台显示“创建与恢复本机备份”，重装后在可见区域确认文案正确 |

验证生成的截图：

![导入后首页](images/ios-simulator-2026-12-27/01-imported-library.webp)

![音轨拖动到 26 秒](images/ios-simulator-2026-12-27/02-audio-seek.webp)

![合成视频真实出图](images/ios-simulator-2026-12-27/03-video-playback.webp)

![iOS 备份说明按平台修正](images/ios-simulator-2026-12-27/04-settings-backup-caption.webp)

## 本轮修复

- `music_downloader/darwin/Classes/MusicDownloaderPlugin.swift`：`startSignedDownload` 使用 `DownloadedAudio`，补上 `@available(iOS 14.5, macOS 11.3, *)`，并在 `inspectPage` 的调用处补同样的可用性检查。入口本身早已对 iOS < 14.5 返回“不支持歌曲下载”，修复不改变高版本行为。
- `lib/features/settings/settings_page.dart`：备份入口说明按 `portableBackupSupported` 区分平台，iOS 只描述本机备份。

修复后验证：`dart run tool/check.dart` 通过（格式、静态分析、189 项测试），`flutter build ios --simulator --debug --no-pub`、`flutter build ios --no-codesign --no-pub` 均成功。运行日志未发现 Dart 异常；只有系统自带 `UIScene` 未来弃用和 UIKit focus 提示。

## 范围与残留

- 本次实际运行覆盖 iPhone 17 Pro 的 iOS 26.5 模拟器，未在 iOS 真机运行。
- 未实测后台音频、锁屏/控制中心、音频中断与恢复、系统分享、真实文件选择器的取消后重开、歌词文件导入导出、画中画（当前不支持）、真实网络下载。
- 模拟器输入法把计算机工具的文本注入变成了拼音候选，因此搜索结果未作为通过项；这一功能的共享 Dart 逻辑已有自动化覆盖，但没有冒充实机验收。
- 系统文件选择器只服务导入；测试用模拟器实例保留合成媒体和测试备份，不涉及用户真实媒体。
