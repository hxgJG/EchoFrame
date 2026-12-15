"""Music discovery and download via the bundled Go bridge."""

import ipaddress
import json
import os
import re
import subprocess
from concurrent.futures import ThreadPoolExecutor, as_completed
from pathlib import Path
from time import monotonic
from urllib.parse import quote, urlsplit

from . import catalog


COMMAND = Path(__file__).resolve().parent / "go-music-dl" / "bin" / "ppc-music"
SOURCES = {
    "netease": ("网易云音乐", ("music.163.com", "163cn.tv")),
    "qq": ("QQ 音乐", ("y.qq.com", "c.y.qq.com", "i.y.qq.com", "url.cn")),
    "fivesing": ("5sing", ("5sing.com", "5sing.kugou.com")),
    "kugou": ("酷狗音乐", ("kugou.com",)),
    "kuwo": ("酷我音乐", ("kuwo.cn",)),
    "migu": ("咪咕音乐", ("migu.cn",)),
    "soda": ("汽水音乐", ("qishui.com", "qishui.douyin.com", "music.douyin.com")),
    "apple": ("Apple Music", ("music.apple.com", "itunes.apple.com")),
    "spotify": ("Spotify", ("open.spotify.com",)),
    "qianqian": ("千千音乐", ("91q.com",)),
    "joox": ("JOOX", ("joox.com",)),
    "bilibili": ("Bilibili", ("bilibili.com", "b23.tv")),
    "jamendo": ("Jamendo", ("jamendo.com",)),
}


KEYWORD_SOURCES = tuple(source for source in SOURCES if source != "bilibili")
PRIMARY_SEARCH_SOURCES = ("qq", "netease", "soda", "kugou", "kuwo", "migu")


class MusicCommandError(RuntimeError):
    """A provider operation failed or exceeded its timeout."""


class KugouDownloadAddressUnavailable(MusicCommandError):
    """KuGou returned no download address for a paid track."""


def is_kugou_rank(url):
    parts = urlsplit(url)
    return parts.hostname in {"www.kugou.com", "kugou.com"} and (
        parts.path == "/yy/html/rank.html" or bool(re.fullmatch(r"/yy/rank/home/\d+-\d+\.html", parts.path))
    )


def audio_input(value):
    """Keep keywords and music fragments such as NetEase's #/song intact."""
    value = value.strip()
    if not value:
        raise ValueError("请输入歌曲名、歌手或音频网址。")
    if value.startswith("spotify:"):
        return value, "spotify"
    if "://" not in value:
        if value.startswith("//"):
            value = "https:" + value
        else:
            authority = re.split(r"[/#?]", value, maxsplit=1)[0]
            host = authority.rsplit(":", 1)[0]
            try:
                ipaddress.ip_address(host.strip("[]"))
                is_host = True
            except ValueError:
                is_host = (host.lower() == "localhost" or
                           re.fullmatch(r"(?:[\w-]+\.)+[a-zA-Z]{2,63}", host))
            if not is_host:
                return value, "search"
            value = "https://" + value
    parts = urlsplit(value)
    host = parts.hostname
    if (parts.scheme not in {"http", "https"} or not host or parts.username is not None
            or any(character.isspace() for character in parts.netloc)):
        raise ValueError("请输入歌曲关键词或有效的 HTTP / HTTPS 网址。")
    _ = parts.port
    if Path(parts.path).suffix.lower() in {".mp3", ".m4a", ".aac", ".wav", ".flac", ".ogg", ".opus",
                                         ".aiff", ".aif", ".m4b", ".rss", ".atom", ".xml"}:
        return value, None
    if host in {"douyin.com", "www.douyin.com"} and re.fullmatch(r"/qishui/song/\d+/?", parts.path):
        return value, "soda"
    for source, (_, domains) in SOURCES.items():
        if any(host == domain or host.endswith("." + domain) for domain in domains):
            return value, source
    return value, None


def _call(state_dir, *arguments, song=None, stop_path=None, timeout=None):
    if not COMMAND.is_file():
        raise RuntimeError("缺少内置音乐命令，请在 go-music-dl 目录构建 ./cmd/ppc-music 到 bin/ppc-music。")
    if stop_path is not None and stop_path.exists():
        return {}
    state_dir = state_dir / "music"
    env = dict(os.environ, MUSIC_DL_CONFIG_DB=str(state_dir / "config.db"),
               MUSIC_DL_COOKIE_FILE=str(state_dir / "cookies.json"))
    payload = json.dumps(song, ensure_ascii=False) if song is not None else None
    wait = {"search": 25, "resolve": 45, "download": 180}.get(arguments[0], 10)
    if timeout is not None:
        wait = min(wait, timeout)
    deadline = monotonic() + wait
    with subprocess.Popen([str(COMMAND), *arguments], env=env, encoding="utf-8", errors="replace",
                          stdin=subprocess.PIPE if song is not None else subprocess.DEVNULL,
                          stdout=subprocess.PIPE, stderr=subprocess.DEVNULL) as worker:
        while True:
            try:
                output, _ = worker.communicate(payload, timeout=wait if stop_path is None else 0.2)
                break
            except subprocess.TimeoutExpired:
                payload = None
                stopped = stop_path is not None and stop_path.exists()
                if stopped or monotonic() >= deadline:
                    worker.kill()
                    worker.communicate()
                    if stopped:
                        return {}
                    raise MusicCommandError("音乐平台响应超时。") from None
        for line in reversed(output.splitlines()):
            try:
                result = json.loads(line)
            except ValueError:
                continue
            if isinstance(result, dict) and (not worker.returncode or result.get("error")):
                if message := result.get("error"):
                    raise MusicCommandError(message)
                return result
    raise RuntimeError("内置音乐命令未返回有效结果。")


def _rows(songs):
    for song in songs:
        source, song_id = song["source"], song["id"]
        if source not in SOURCES or not song_id or not song["name"]:
            continue
        site = SOURCES[source][0]
        if source in {"apple", "spotify"}:
            site += "（试听）"
        duration = song["duration"]
        parts = [site, song.get("catalog_detail", ""), "可能需要会员" if song.get("is_vip") else "", song["album"],
                 f"{duration // 60}:{duration % 60:02d}" if duration > 0 else ""]
        link = song["link"]
        if urlsplit(link).scheme in {"http", "https"}:
            parts.append(link)
        else:
            link = ""
        title = " - ".join(filter(None, (song["name"], song["artist"])))
        yield {"kind": "music", "title": title, "url": f"music://{source}/{quote(song_id, safe='')}",
               "song": song, "source_name": site, "link": link,
               "metadata": " · ".join(filter(None, parts))}


def _search_catalog(state_dir, source, query, stop_path):
    if source == "soda":
        direct_error = None
        try:
            songs = _call(state_dir, "search", source, query, stop_path=stop_path).get("songs", [])
        except MusicCommandError as error:
            if "empty response" not in str(error):
                raise
            direct_error = error
            songs = []
        if songs or (stop_path is not None and stop_path.exists()):
            return songs
        try:
            songs = catalog.search_soda_playlists(query, stop_path=stop_path)
        except (OSError, AttributeError, KeyError, TypeError, ValueError) as error:
            raise MusicCommandError("汽水音乐歌单查询失败。") from error
        if not songs and direct_error is not None:
            raise MusicCommandError("汽水音乐单曲搜索暂不可用，相关歌单未找到匹配曲目。") from direct_error
        return songs
    if source in catalog.SOURCES and (stop_path is None or not stop_path.exists()):
        try:
            return catalog.search(source, query)
        except (OSError, KeyError, TypeError, ValueError):
            # Keep the existing provider as a fallback if the public catalog endpoint changes.
            songs = _call(state_dir, "search", source, query, stop_path=stop_path).get("songs", [])
            if not songs and (stop_path is None or not stop_path.exists()):
                raise MusicCommandError("歌曲目录查询失败。") from None
            return songs
    return _call(state_dir, "search", source, query, stop_path=stop_path).get("songs", [])


def discover(query, route, *, state_dir, stop_path, publish, status, target=None, on_sources=None):
    if route != "search":
        status(f"正在读取 {SOURCES[route][0]} 歌曲信息…")
        batch = list(_rows(_call(state_dir, "resolve", route, query, stop_path=stop_path).get("songs", [])))
        if batch:
            publish(batch)
        elif route == "kugou" and is_kugou_rank(query) and (stop_path is None or not stop_path.exists()):
            raise RuntimeError("酷狗榜单接口未返回曲目")
        return
    status("正在搜索各音乐平台…")
    # Initialize the isolated config before starting several provider processes.
    _call(state_dir, "check", stop_path=stop_path)
    errors = {}
    batches = {}
    with ThreadPoolExecutor(max_workers=len(KEYWORD_SOURCES)) as pool:
        pending = {pool.submit(_search_catalog, state_dir, source, query, stop_path): source
                   for source in KEYWORD_SOURCES}
        for future in as_completed(pending):
            if stop_path is not None and stop_path.exists():
                break
            source = pending[future]
            try:
                batches[source] = list(_rows(future.result()))
            except (OSError, RuntimeError, ValueError) as error:
                errors[source] = error
    order = (*PRIMARY_SEARCH_SOURCES, *(source for source in KEYWORD_SOURCES if source not in PRIMARY_SEARCH_SOURCES))
    if target is None:
        rows = [row for source in order for row in batches.get(source, ())]
    else:
        groups = [batches[source] for source in order if batches.get(source)]
        rows = [group[index] for index in range(max(map(len, groups), default=0))
                for group in groups if index < len(group)]
    if rows:
        publish(rows)
    if stop_path is not None and stop_path.exists():
        return
    if on_sources is not None:
        on_sources({source: None if source in errors else len(batches.get(source, ())) for source in PRIMARY_SEARCH_SOURCES})
    if errors and not rows:
        source, error = next(iter(errors.items()))
        raise RuntimeError(f"未找到歌曲，{len(errors)} 个音乐平台查询失败。{SOURCES[source][0]} · {error}")


def search_platform(state_dir, source, query, *, timeout):
    return _call(state_dir, "search", source, query, timeout=timeout).get("songs", [])


def download(song, staging_dir, state_dir, *, timeout=None):
    try:
        result = _call(state_dir, "download", str(staging_dir.resolve()), song=song, timeout=timeout)
    except MusicCommandError as error:
        if (song.get("source") == "kugou" and (song.get("extra") or {}).get("privilege") == "10"
                and str(error).endswith("kugou song info unavailable, errcode=0")):
            raise KugouDownloadAddressUnavailable(
                f"酷狗付费曲目，当前未获得下载地址。请在酷狗确认下载权限。{error}"
            ) from error
        raise
    path = Path(result.get("path", ""))
    if path.parent != staging_dir.resolve() or not path.is_file() or path.is_symlink() or not path.stat().st_size:
        raise RuntimeError("内置音乐命令未生成有效的音频文件。")
    return path, result.get("warning", "")
