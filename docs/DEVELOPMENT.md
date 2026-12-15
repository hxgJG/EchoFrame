# 开发与发布

本文件保存 README 里省去的工程细节：技术栈、目录结构、构建、本地安装与发版流程。产品能力与使用前提见 [README](../README.md)，功能状态见 [FEATURE_STATUS](FEATURE_STATUS.md)。

## 技术栈

| 层 | 方案 |
|---|---|
| 跨端 | Flutter 3.35.8-ohos-1.0.1（OHOS 兼容分支）/ Dart 3.9.2 |
| 状态 | `ChangeNotifier`，`LumioAppState` 为业务状态唯一真源 |
| 持久化 | 分区 JSON + 轻量 KV：Android MMKV 1.3.9、HarmonyOS Preferences、macOS 应用支持目录；不引入数据库 |
| Android 播放 | Media3 1.10.1 ExoPlayer + `MediaSessionService` + Flutter Texture |
| macOS 播放 | AVFoundation / AVPlayer + `FlutterTexture` |
| 加密与网络 | Ed25519（`cryptography`）、TLS、`http`、`nsd` |
| 在线下载 | `music_downloader` 插件：Dart HTTP 抓取页面与接口，native WebView（Android WebView / iOS·macOS WKWebView）完成夸克分享下载 |

## 目录结构

```text
lib/
├─ main.dart        应用入口、Shell、快捷键、平台菜单
├─ app/             应用状态（app_state + 备份/歌词库/互传/大模型扩展）、主题
├─ core/            领域模型、歌词、字幕、备份格式、互传协议、更新清单、榜单（charts）、大模型（ai）
├─ platform/        平台仓储抽象与 MethodChannel 实现、平台能力模型
├─ features/        页面：音乐、视频、搜索、每日榜单、设置、互传、字幕工作台
└─ shared/widgets/  通用组件

android/  Kotlin：MediaStore 扫描、Media3 播放服务、互传/备份/更新插件
macos/    Swift：媒体库、播放、字幕工作台、桌面歌词、Sparkle 更新
ohos/     ArkTS：导入、播放、持久化
ios/      Swift：应用状态存储、媒体导入与扫描、AVPlayer 播放

music_downloader/  在线搜索与下载插件：歌曲宝/MyFreeMP3 适配、夸克分享下载、榜单与模型辅助的调用入口

test/     单元与集成测试；tool/ 发版与诊断脚本；docs/ 设计与状态文档
```

## 本地开发

要求：Flutter（OHOS 分支）、Android SDK 与 JDK 17（Android）、Xcode 26 + CocoaPods（macOS）。

```bash
flutter pub get
flutter run -d <device-id>
```

**已知环境问题**：在当前 OHOS 分支 Flutter 上，未设置 `HOS_SDK_HOME` 时 `flutter pub get` 会在依赖解析完成后以退出码 1 结束，并输出 `No Hmos SDK found`。这不影响已解析的依赖；设置 `HOS_SDK_HOME` 后即可消除，或对后续命令统一追加 `--no-pub`。

## 校验与测试

```bash
dart run tool/check.dart          # 格式 + 静态分析 + 单元测试
dart run tool/check.dart --build  # 再追加 Android / macOS debug 构建
```

等价的单条命令：

```bash
dart format --output=none --set-exit-if-changed lib test tool
flutter analyze --no-pub
flutter test --no-pub
cd android && ./gradlew testDebugUnitTest   # Kotlin 单测
```

CI 定义在 [.github/workflows/ci.yml](../.github/workflows/ci.yml)：格式检查、静态分析、Dart 单元测试、Android debug 构建与 Kotlin 单测。HarmonyOS HAP 与 macOS 构建不在 CI 内（分别需要 HarmonyOS SDK 与 macOS runner），由发版前的本地构建覆盖。

## HarmonyOS 命令行构建

Apple Silicon Mac 已验证使用 Command Line Tools 26.0.0.865、JDK 17 和现有调试签名生成 HAP。编译 SDK 为 API 26，目标和最低兼容版本为 API 12。

从仓库根目录运行以下命令，将工具目录替换为本机安装位置。首次解析依赖时，在设置环境变量后运行 `flutter pub get`。

```bash
harmony_tools="$HOME/Library/Huawei/CommandLineTools/26.0.0.865"
export DEVECO_SDK_HOME="$harmony_tools/sdk"
export DEVECO_NODE_HOME="$harmony_tools/tool/node"
export JAVA_HOME="$(/usr/libexec/java_home -v 17)"
export PATH="$harmony_tools/bin:$DEVECO_NODE_HOME/bin:$JAVA_HOME/bin:$PATH"
unset OHOS_SDK_HOME OHOS_HOME
flutter build hap --debug --no-pub
```

签名产物位于 `ohos/entry/build/default/outputs/default/entry-default-signed.hap`。

## 本地覆盖安装与产物清理

使用以下命令构建并覆盖安装到指定设备。安装成功后才清理本仓库的旧安装包。

```bash
dart run tool/install_local.dart android-debug <ADB_SERIAL>
dart run tool/install_local.dart android-release <ADB_SERIAL>
dart run tool/install_local.dart ios-simulator <SIMULATOR_UDID>
```

- Android 清理对应构建模式的 Gradle APK 副本，保留本次安装包。同版本正式发布目录已有字节完全相同的 APK 时，只保留发布目录中的一份。Release 安装成功后还会清理 `build/releases/v<版本>-<构建号>/` 中构建号较旧的本地 APK。需要保留本地历史 APK 时，可以先移出该目录。
- iOS 模拟器清理 Xcode 的模拟器构建副本，保留本次安装用的应用包。设备采用覆盖安装，应用数据随原应用保留。
- macOS 本地验证：`flutter build macos --no-pub` 后用 `tool/sign_macos.dart` 的 `sealMacBundle` 做临时签名，再 `ditto` 覆盖到 `/Applications/Lumio.app` 并启动。

### Android Release 签名

Release 构建必须使用仓库外的正式签名，缺配置会直接构建失败（不允许回退 debug 签名）：

```properties
# ~/.lumio-release/android-signing.properties
storeFile=/绝对路径/android-release.p12
storePassword=...
keyPassword=...
keyAlias=lumio
```

可通过 `LUMIO_RELEASE_CONFIG` 指向其他路径。更新清单的私钥与 Android 签名密钥相互独立，均由 `tool/release_keys.dart` 一次性生成到 `~/.lumio-release`，不得提交到仓库。

## 构建与发布

1. 更新 `pubspec.yaml` 的 `version: x.y.z+n`，并在 `tool/release_notes/x.y.z.md` 写更新说明。
2. 提交源码，保证工作区干净（正式发布脚本会校验）。
3. 生成发布附件（脚本会重新构建 apk 与 macos，校验签名、写入 SHA-256 与 Sparkle 签名）：

   ```bash
   dart run tool/prepare_release.dart tool/release_notes/x.y.z.md
   ```

   仅本地验收可用 `--local-preview`（不重新构建，也不能上传）。

4. 上传草稿 → 校验 → 公开发布：

   ```bash
   dart run tool/publish_release.dart draft   build/releases/vx.y.z-n
   dart run tool/publish_release.dart verify  build/releases/vx.y.z-n
   dart run tool/publish_release.dart publish build/releases/vx.y.z-n
   ```

产物位于 `build/releases/v<版本>-<构建号>/`：Android universal APK、macOS universal ZIP、`update-manifest.json` 与 `.sig`、`RELEASE_NOTES.md`、`INSTALL.md`。

发布构建使用当前检出即可，不需要额外复制一份仓库。`publish release publish` 成功后会自动删除本地发布目录（`build/releases/v版本-构建号`）并清理 `EchoFrame-release-*` 临时 worktree，只保留一份检出；需要留档本地副本时加 `--keep-local`。`prepare_release.dart` 会在存在额外 worktree 时提示，也可以手动运行 `dart run tool/clean_worktrees.dart`。

`prepare_release.dart` 需要通过 `ANDROID_SDK_ROOT` 或 `ANDROID_HOME` 找到 build-tools 来校验 APK 签名，`publish_release.dart` 需要已登录的 `gh` CLI。二者都会校验源码提交与工作区状态，失败即中止，不会覆盖已有发布附件。