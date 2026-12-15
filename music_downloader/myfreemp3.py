"""Fallback MP3 download through the MyFreeMP3 catalog and Quark share pages."""

import json
import re
import shutil
from pathlib import Path
from urllib.error import HTTPError, URLError
from urllib.parse import urlencode, urlsplit
from urllib.request import Request, urlopen

from . import quark
from .audio_validation import InvalidAudio, audio_duration
from .matching import artist_key, title_aliases, title_key, version_markers

API = "https://www.myfreemp3.com.cn/api.php"
ORIGIN = "https://www.myfreemp3.com.cn/"
USER_AGENT = ("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 "
              "(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36")
MAX_CANDIDATES = 3
MAX_MATCHES = 5
TITLE_PAGES = 3
ARTIST_PAGES = 2
DURATION_TOLERANCE = quark.DURATION_TOLERANCE


class MyFreeMP3Error(RuntimeError):
    """The catalog or its Quark share could not deliver a matching MP3."""

    def __init__(self, message, *, stage="myfreemp3_catalog"):
        super().__init__(message)
        self.stage = stage


def _request(action, query=None, form=None):
    params = urlencode({"action": action, **(query or {})})
    headers = {"User-Agent": USER_AGENT, "Referer": ORIGIN}
    body = None
    if form is not None:
        # The site only accepts write actions with its own request marker.
        body = urlencode(form).encode()
        headers["X-Quark-Request"] = "1"
    try:
        with urlopen(Request(f"{API}?{params}", data=body, headers=headers), timeout=10) as response:
            return json.loads(response.read(1 << 20))
    except HTTPError as error:
        raise MyFreeMP3Error(f"myfreemp3 接口返回 HTTP {error.code}。") from error
    except (URLError, TimeoutError, ValueError) as error:
        raise MyFreeMP3Error("myfreemp3 接口暂不可用。") from error


def _title_queries(song):
    title = song["name"].strip()
    queries = [title]
    short = re.sub(r"\s*[（(][^（）()]+[）)]\s*$", "", title).strip()
    if short and short != title:
        queries.append(short)
    return queries


def _artist_queries(song):
    credits = re.split(r"[/、&;,]", song.get("artist", ""))
    return [name.strip() for name in credits if name.strip()][:2]


def candidates(song, trace=lambda *args, **kwargs: None):
    """Return catalog entries whose title and artist both match the target song."""
    wanted_titles = {title_key(title) for title in title_aliases(song["name"])}
    wanted_artist = artist_key(song.get("artist", ""))
    # Album names are catalog-specific and can carry unrelated markers such as
    # "时光音乐会", so versions are compared on the entry title only.
    wanted_version = version_markers({"name": song["name"]})
    found = {}

    def collect(query, pages):
        # The catalog matches one keyword against title and artist, so query one field and filter the other here.
        for page in range(1, pages + 1):
            data = _request("songs", {"q": query, "page": page})
            items = data.get("items")
            if not isinstance(items, list):
                raise MyFreeMP3Error("myfreemp3 搜索结果格式异常。")
            for item in items:
                item_id = str(item.get("id") or "")
                name = item.get("name") or ""
                artist = item.get("artist") or ""
                if item_id in found or not title_key(name) or item_id in {"", "0"}:
                    continue
                if title_key(name) not in wanted_titles or artist_key(artist) != wanted_artist:
                    continue
                if version_markers({"name": name}) != wanted_version:
                    continue
                found[item_id] = {"id": item_id, "name": name, "artist": artist, "album": item.get("album") or ""}
            if not data.get("has_more") or len(found) >= MAX_MATCHES:
                return

    for query in _title_queries(song):
        collect(query, TITLE_PAGES)
        if len(found) >= MAX_MATCHES:
            break
    if not found:
        # Exact titles sort to the first pages, so the artist is only a fallback for uncommon spellings.
        for query in _artist_queries(song):
            collect(query, ARTIST_PAGES)
            if found:
                break
    trace("myfreemp3_search", "success" if found else "skipped", source="myfreemp3", candidates=len(found))
    return list(found.values())


def _share_url(item_id, trace):
    state = _request("download-state", form={})
    form = {"id": item_id}
    proof = state.get("proof") if isinstance(state, dict) else None
    if isinstance(proof, str) and proof:
        form["proof"] = proof
    data = _request("share", form=form)
    if data.get("error"):
        raise MyFreeMP3Error(f"myfreemp3 分享请求失败：{data['error']}", stage="myfreemp3_share")
    url = data.get("url")
    if not isinstance(url, str):
        raise MyFreeMP3Error("myfreemp3 没有返回夸克分享链接。", stage="myfreemp3_share")
    parts = urlsplit(url)
    if parts.scheme != "https" or parts.netloc != "pan.quark.cn" or not re.fullmatch(r"/s/[\da-z]+/?", parts.path, re.I):
        raise MyFreeMP3Error("myfreemp3 返回的分享地址不可用。", stage="myfreemp3_share")
    trace("myfreemp3_share", "success", source="myfreemp3", detail=url)
    return url


def _script(share_url, song, folder, task_marker):
    options = {"title": song["name"].strip(), "artist": song["artist"].strip(), "out": str(folder),
               "shareUrl": share_url, "taskMarker": str(task_marker.resolve())}
    return "\n".join((
        (quark.ASSETS / "links.js").read_text(encoding="utf-8"),
        (quark.ASSETS / "download-browser.js").read_text(encoding="utf-8"),
        f"const options = {json.dumps(options, ensure_ascii=False)};",
        f"const report = (data) => console.log({json.dumps(quark.RESULT_PREFIX)} + JSON.stringify(data));",
        f"const stage = (value) => console.log({json.dumps(quark.STAGE_PREFIX)} + value);",
        "try { report(await downloadShareSong(options, stage)); } catch (error) {",
        "  report({ error: error.message, code: error.code });",
        "}",
    ))


def _validate(result, folder):
    audio = Path(result.get("file", ""))
    if (audio.parent != folder or audio.suffix.lower() != ".mp3" or audio.is_symlink()
            or not audio.is_file() or not audio.stat().st_size):
        raise MyFreeMP3Error("myfreemp3 兜底没有生成有效的 MP3 文件。", stage="myfreemp3_validation")
    try:
        return audio, audio_duration(audio, codec="mp3")
    except InvalidAudio as error:
        raise MyFreeMP3Error("myfreemp3 下载的文件未通过 MP3 音频检查。", stage="myfreemp3_validation") from error


def download(song, staging_dir, *, task_marker, trace=lambda *args, **kwargs: None):
    for executable in ("ego-browser", "ffprobe"):
        if not shutil.which(executable):
            raise MyFreeMP3Error(f"myfreemp3 兜底需要 {executable}，当前未找到。", stage="myfreemp3_browser")
    original_duration = song.get("duration", 0)
    staging_dir = staging_dir.resolve()
    matches = candidates(song, trace)
    if not matches:
        raise MyFreeMP3Error("myfreemp3 没有歌名和歌手同时匹配的收录曲目。", stage="myfreemp3_search")
    failures = []
    for index, candidate in enumerate(matches[:MAX_CANDIDATES], 1):
        folder = staging_dir / f"myfreemp3-{index}"
        folder.mkdir()
        try:
            share_url = _share_url(candidate["id"], trace)
            try:
                result, stage = quark.run_browser(_script(share_url, song, folder, task_marker), trace,
                                                  label="myfreemp3", source="myfreemp3")
            except quark.QuarkDownloadError as error:
                raise MyFreeMP3Error(str(error), stage=error.stage) from error
            if result.get("error"):
                raise MyFreeMP3Error(result["error"], stage=stage)
            audio, duration = _validate(result, folder)
            difference = abs(original_duration - duration)
            if original_duration > 0 and difference > DURATION_TOLERANCE:
                raise MyFreeMP3Error(
                    f"myfreemp3 候选时长不符（原曲 {original_duration:g} 秒，文件 {duration:.1f} 秒）。",
                    stage="myfreemp3_validation")
        except MyFreeMP3Error as error:
            trace(error.stage, "failure", source="myfreemp3", candidate=index, detail=error)
            failures.append(str(error))
            # Every further candidate would hit the same login prompt; the browser was handed back.
            if error.stage == "quark_login":
                break
            continue
        detail = f"已换源至 myfreemp3 → 夸克网盘 · {candidate['name']} - {candidate['artist']}"
        if original_duration > 0:
            detail += f" · 时长差约 {difference:.1f} 秒"
        trace("myfreemp3_validation", "success", source="myfreemp3", candidate=index, detail=detail)
        return audio, detail
    raise MyFreeMP3Error(f"myfreemp3 共 {len(matches)} 个匹配曲目均未下载成功。{failures[-1]}",
                         stage="myfreemp3_validation")