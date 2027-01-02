# 音乐搜索与下载

此目录源自披头士的音乐模块。忆光通过 Flutter 插件使用歌曲宝搜索、歌曲下载和歌词下载。目录内的独立工具还支持多平台搜索、链接解析、下载和同版本换源。

## 忆光 Flutter 接入

- [`showMusicDownloader`](lib/music_downloader.dart) 供搜索页和歌曲详情页调用，通过回调把音频文件和歌词交给音乐库保存。详情页只传歌词回调。
- [`GequbaoCatalog`](lib/src/gequbao_catalog.dart) 按[歌曲宝扩展](gequbao-quark-extension/links.js)的规则读取歌曲详情页的 MP3 下载按钮，支持直连夸克分享和 `/dp/` 编码链接。页面需动态准备链接时，[下载脚本](assets/song_download.js)在后台触发下载并等待直链通道开放。歌词单独读取 `#content-lrc`。
- Android、iOS 和 macOS 仅接受经来源校验的 MP3 直链。夸克分享复用应用内会话并自动选择唯一的 MP3；站点用脚本触发下载时，页面脚本改为读出站点签发的下载地址，由应用直接抓取，绕过 WebKit 对无用户手势下载的拦截。要求登录时才显示网页：Android/iOS 会切换到固定全屏的手机版页面，让用户在手机内用手机号/短信等方式登录；登录完成后点击“已登录，继续”切回桌面页面继续下载，登录期间不会自动关闭弹框；macOS 继续使用桌面扫码登录。音频经校验后入库，导入结束后清理临时文件。
- 歌曲宝取不到可用文件时，[`MyFreeMp3Catalog`](lib/src/myfreemp3_catalog.dart) 按歌名、歌手和版本标记在同一曲库中再找一次，命中后仍走夸克分享下载；应用内不比对时长。
- Flutter 端使用 Dart 和原生 WebView，不依赖 Python、Go、Ego 浏览器或 `ffprobe`。下面的构建和调用说明适用于独立工具。
- 搜索结果下载使用按歌曲独立的任务状态：单行显示下载/歌词进度，其他结果保持可操作；宿主搜索页可显示固定下载状态条和取消按钮。
- 手机端夸克登录页拦截“打开夸克 App”按钮并通过原生桥读取实际跳转目标，支持可信自定义协议、通用链接和按包名启动已安装的夸克/UC App；无法打开时提示使用手机号或短信登录。普通页面导航与下载地址仍按原白名单校验。

## 构建 Go 桥接器

在 EchoFrame 根目录执行以下命令。使用 Go 1.26 或更新版本，构建所需的依赖由 Go 解析。

```bash
(cd music_downloader/go-music-dl && go build -o bin/ppc-music ./cmd/ppc-music)
```

Python 接口使用标准库。换源后的音频校验需要 `ffprobe`。歌曲宝 → 夸克兜底还需要 PATH 中的 `ego-browser`，以及 Ego 浏览器里已登录的夸克会话。独立的浏览器 CLI 所需环境见各自的使用说明。

`download_with_fallback` 按顺序尝试：原平台、其他音乐平台的同版本（含 5sing）、歌曲宝 → 夸克网盘、myfreemp3 → 夸克网盘。myfreemp3 只用站点公开接口搜索并获取分享地址，随后复用同一套夸克浏览器下载与音频校验。见 [myfreemp3.py](myfreemp3.py) 与 [兜底站点实测](音乐网站下载自动化操作手册.md#兜底站点实测2026-12)。

## Python 调用

从 EchoFrame 根目录导入此包。`state_dir` 由调用方提供，实际配置保存在其下的 `music/`。`staging_dir` 应为本次任务独占的暂存目录，下载成功后由调用方将返回的音频文件放入最终位置。

```python
from pathlib import Path

from music_downloader import audio_input, discover, download_with_fallback

state_dir = Path.home() / ".echoframe"
staging_dir = Path("./staging/run-001").resolve()
staging_dir.mkdir(parents=True)

query, route = audio_input("人质宝贝 丁程鑫")
rows = []
if route is not None:
    discover(query, route, state_dir=state_dir, stop_path=None,
             publish=rows.extend, status=print)

# 让用户从 rows 选择目标版本，然后传入 selected_row["song"]。
def download_selected(selected_row):
    path, detail = download_with_fallback(
        selected_row["song"], staging_dir, state_dir,
        status=print, task_marker=staging_dir / "quark-space-001.json",
    )
    return path, detail
```

已知平台时可调用 [`platforms.search_platform`](platforms.py#L229) 搜索，或用 [`platforms.download`](platforms.py#L233) 直接下载。`download_with_fallback` 支持 `trace` 回调，便于记录原平台与换源失败的具体原因。`audio_input` 返回 `route=None` 时，输入不是此模块处理的平台链接，例如裸音频 URL，交由调用方处理。

## 从 Dart 或其他进程调用

[`ppc-music`](go-music-dl/cmd/ppc-music/main.go) 是本地子进程，提供以下命令。启动时设置 `MUSIC_DL_CONFIG_DB` 指向独立可写的 SQLite 配置路径，可选的 `MUSIC_DL_COOKIE_FILE` 用于读取旧版 Cookie 文件。

| 命令 | 输入与输出 |
| --- | --- |
| `check` | 初始化配置，成功返回 `{}` |
| `search <source> <keywords>` | 返回 `{"songs":[...]}` |
| `resolve <source> <url>` | 返回 `{"songs":[...]}` |
| `download <absolute-staging-dir>` | 从标准输入读取搜索结果中的单个歌曲 JSON，返回 `{"path":"...","warning":"..."}`，其中 `warning` 可能省略 |

失败时退出码非零，标准输出的 JSON 包含 `error`。多平台搜索、换源和浏览器兜底由 Python 层编排。需要登录的平台依赖调用方提供有效会话，搜索成功不保证有下载权限。Dart 可在支持启动本地进程的平台使用 `Process.start` 调用桥接器，移动端需要另行接入。

- [歌曲宝 → 夸克扩展及 CLI](gequbao-quark-extension/README.md)
- [MyFreeMP3 兜底适配](myfreemp3/README.md)
- [音乐网站下载自动化操作手册](音乐网站下载自动化操作手册.md)
- [Go 桥接器上游许可证](go-music-dl/LICENSE)
