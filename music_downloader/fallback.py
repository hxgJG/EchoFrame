"""Match alternate sources and run the ordered music download fallbacks."""

import re
from concurrent.futures import ThreadPoolExecutor
from time import monotonic, sleep

from . import myfreemp3, platforms, quark
from .audio_validation import InvalidAudio, audio_duration
from .diagnostics import safe_detail
from .matching import artist_key as _artist_key, title_aliases as _title_aliases, version_markers as _version_markers
from .platforms import MusicCommandError

FALLBACK_SOURCES = ("netease", "qq", "kugou", "kuwo", "migu", "fivesing")
FALLBACK_DURATION_TOLERANCE = 3
FALLBACK_TIMEOUT = 150
KUGOU_RETRY_DELAYS = (2, 5, 10)
GEQUBAO_RETRY_DELAYS = (3, 8)


def _matching_songs(song, candidates, source):
    titles = {re.sub(r"\s+", "", title) for title in _title_aliases(song["name"])}
    artists = _artist_key(song["artist"])
    versions = _version_markers(song)
    for candidate in candidates:
        if candidate.get("source") != source or not candidate.get("id") or candidate.get("is_invalid"):
            continue
        if candidate.get("duration", 0) <= 0:
            continue
        if artists != _artist_key(candidate.get("artist", "")) or versions != _version_markers(candidate):
            continue
        if titles.intersection(re.sub(r"\s+", "", title) for title in _title_aliases(candidate.get("name", ""))):
            yield candidate


def _no_trace(*args, **kwargs):
    pass


def _find_fallback_songs(state_dir, song, source, queries, trace):
    found = {}
    searched = False
    for index, query in enumerate(queries, 1):
        trace("alternate_search", "start", source=source, query_index=index)
        try:
            candidates = platforms.search_platform(state_dir, source, query, timeout=8)
        except (OSError, RuntimeError) as error:
            trace("alternate_search", "failure", source=source, query_index=index, detail=error)
            if not isinstance(error, MusicCommandError):
                raise
            continue
        searched = True
        matches = list(_matching_songs(song, candidates, source))
        trace("alternate_search", "success", source=source, query_index=index,
              candidates=len(candidates), matched=len(matches))
        for candidate in matches:
            found.setdefault(candidate["id"], candidate)
    if source in platforms.catalog.SOURCES and not any(
        abs(song["duration"] - candidate["duration"]) <= FALLBACK_DURATION_TOLERANCE for candidate in found.values()
    ):
        short_title = re.sub(r"\s*\([^()]+\)\s*$", "", _music_text(song["name"])).strip()
        primary = re.split(r"[,，、&;；]", song["artist"], maxsplit=1)[0].strip()
        query = f"{short_title or song['name']} {primary}"
        trace("alternate_catalog", "start", source=source)
        try:
            candidates = platforms.catalog.search(source, query)
        except (AttributeError, KeyError, OSError, TypeError, ValueError) as error:
            trace("alternate_catalog", "failure", source=source, detail=error)
        else:
            searched = True
            matches = list(_matching_songs(song, candidates, source))
            trace("alternate_catalog", "success", source=source, candidates=len(candidates), matched=len(matches))
            for candidate in matches:
                found.setdefault(candidate["id"], candidate)
    return list(found.values()), searched


def download_with_fallback(song, staging_dir, state_dir, *, status, task_marker, trace=_no_trace):
    work = download_attempts(song, staging_dir, state_dir, status=status, task_marker=task_marker, trace=trace)
    while True:
        try:
            delay = next(work)
        except StopIteration as done:
            return done.value
        sleep(delay)


def download_attempts(song, staging_dir, state_dir, *, status, task_marker, trace=_no_trace, cleanup_browser=None):
    """Yield retry delays so the batch can run other tracks between attempts."""
    source = song["source"]
    for attempt in range(1, len(KUGOU_RETRY_DELAYS) + 2):
        fields = {"source": source, "attempt": attempt}
        trace("original_download", "start", **fields)
        try:
            path, warning = platforms.download(song, staging_dir, state_dir)
        except MusicCommandError as error:
            trace("original_download", "failure", detail=error, **fields)
            if attempt <= len(KUGOU_RETRY_DELAYS) and isinstance(error, platforms.KugouDownloadAddressUnavailable):
                delay = KUGOU_RETRY_DELAYS[attempt - 1]
                trace("original_retry", "scheduled", source=source, attempt=attempt + 1, delay_seconds=delay)
                yield delay
                continue
            failures = [f"原平台：{error}"]
            if not _artist_key(song.get("artist", "")):
                detail = "缺少歌手，无法匹配其他平台的版本。"
                trace("fallback_match", "skipped", detail=detail)
                raise MusicCommandError(f"{detail}{error}") from error
            break
        except (OSError, RuntimeError, ValueError) as error:
            trace("original_download", "failure", detail=error, **fields)
            raise
        else:
            trace("original_download", "success", detail=warning, **fields)
            return path, warning

    try:
        return _download_platforms(song, staging_dir, state_dir, status=status, task_marker=task_marker, trace=trace)
    except MusicCommandError as error:
        failures.append(f"音乐平台换源：{error}")

    for attempt in range(1, len(GEQUBAO_RETRY_DELAYS) + 2):
        marker = task_marker if attempt == 1 else task_marker.with_name(f"{task_marker.stem}-retry-{attempt}.json")
        try:
            return _download_quark(song, staging_dir, state_dir, status=status, task_marker=marker,
                                   trace=trace, attempt=attempt, cleanup_browser=cleanup_browser)
        except quark.QuarkShareUnavailable as error:
            if attempt <= len(GEQUBAO_RETRY_DELAYS):
                delay = GEQUBAO_RETRY_DELAYS[attempt - 1]
                trace("gequbao_retry", "scheduled", source="quark", attempt=attempt + 1, delay_seconds=delay)
                yield delay
                continue
            failures.append(f"歌曲宝 → 夸克网盘：{error}")
        except MusicCommandError as error:
            failures.append(f"歌曲宝 → 夸克网盘：{error}")
        break

    status(f"歌曲宝未取得文件，正在尝试 myfreemp3 → 夸克网盘 · {song['name']}")
    try:
        marker = task_marker.with_name(f"{task_marker.stem}-myfreemp3.json")
        return _download_myfreemp3(song, staging_dir, status=status, task_marker=marker,
                                   trace=trace, cleanup_browser=cleanup_browser)
    except MusicCommandError as error:
        failures.append(f"myfreemp3 → 夸克网盘：{error}")
    raise MusicCommandError("\n".join(reversed(failures)))


def _download_quark(song, staging_dir, state_dir, *, status, task_marker, trace, attempt=1, cleanup_browser=None):
    if _version_markers(song) != _version_markers({"name": song["name"]}):
        detail = "原曲版本只在专辑信息中标记，无法通过歌曲宝的歌名和歌手确认。"
        trace("quark_fallback", "skipped", source="quark", detail=detail)
        raise MusicCommandError(detail)
    status(f"音乐平台均未下载成功，正在尝试歌曲宝 → 夸克网盘（第 {attempt} 次） · {song['name']}")
    folder = staging_dir / ("quark" if attempt == 1 else f"quark-{attempt}")
    folder.mkdir()
    aliases = _title_aliases(song["name"])[1:]
    # The translated KOKIA listing has no sharing link; the original title has separate listings.
    if _music_text(song["name"]) == "ありがとう... (谢谢...)" and _artist_key(song["artist"]) == ["kokia"]:
        aliases.append("ありがとう…")
    fields = {"source": "quark", "attempt": attempt}
    trace("quark_fallback", "start", **fields)
    try:
        result = quark.download(song, folder, task_marker=task_marker, aliases=aliases,
                                trace=lambda step, outcome, **event: trace(step, outcome, attempt=attempt, **event))
    except quark.QuarkDownloadError as error:
        trace(error.stage, "failure", detail=error, **fields)
        trace("quark_fallback", "failure", detail=error, failed_stage=error.stage, **fields)
        if isinstance(error, quark.QuarkShareUnavailable):
            raise
        raise MusicCommandError(str(error)) from error
    except (OSError, RuntimeError, ValueError) as error:
        trace("quark_fallback", "failure", detail=error, **fields)
        raise
    else:
        trace("quark_fallback", "success", detail=result[1], **fields)
        return result
    finally:
        if cleanup_browser is not None:
            cleanup_browser(task_marker)


def _download_myfreemp3(song, staging_dir, *, status, task_marker, trace, cleanup_browser=None):
    if _version_markers(song) != _version_markers({"name": song["name"]}):
        detail = "原曲版本只在专辑信息中标记，无法通过 myfreemp3 的歌名和歌手确认。"
        trace("myfreemp3_fallback", "skipped", source="myfreemp3", detail=detail)
        raise MusicCommandError(detail)
    folder = staging_dir / "myfreemp3"
    folder.mkdir()
    fields = {"source": "myfreemp3"}
    trace("myfreemp3_fallback", "start", **fields)
    try:
        result = myfreemp3.download(song, folder, task_marker=task_marker, trace=trace)
    except myfreemp3.MyFreeMP3Error as error:
        trace(error.stage, "failure", detail=error, **fields)
        trace("myfreemp3_fallback", "failure", detail=error, failed_stage=error.stage, **fields)
        raise MusicCommandError(str(error)) from error
    except (OSError, RuntimeError, ValueError) as error:
        trace("myfreemp3_fallback", "failure", detail=error, **fields)
        raise
    else:
        trace("myfreemp3_fallback", "success", detail=result[1], **fields)
        return result
    finally:
        if cleanup_browser is not None:
            cleanup_browser(task_marker)


def _download_platforms(song, staging_dir, state_dir, *, status, task_marker, trace):
    if song.get("duration", 0) <= 0:
        detail = "缺少时长，无法匹配其他音乐平台的版本。"
        trace("alternate_match", "skipped", detail=detail)
        raise MusicCommandError(detail)

    sources = [source for source in FALLBACK_SOURCES if source != song["source"]]
    aliases = _title_aliases(song["name"])
    titles = aliases[1:] if len(aliases) > 1 else [song["name"].strip()]
    queries = [query for title in titles for query in (f"{title} {song['artist']}", title)]
    status(f"原平台下载失败，正在搜索其他平台 · {song['name']}")
    with ThreadPoolExecutor(max_workers=len(sources)) as pool:
        pending = {source: pool.submit(_find_fallback_songs, state_dir, song, source, queries, trace)
                   for source in sources}
        results = {source: future.result() for source, future in pending.items()}

    def duration_difference(candidate):
        return abs(song["duration"] - candidate["duration"])

    candidates = [candidate for found, _ in results.values() for candidate in found]
    candidates.sort(key=lambda candidate: (duration_difference(candidate), candidate.get("is_vip", False)))
    deadline = monotonic() + FALLBACK_TIMEOUT
    trace("alternate_match", "success" if candidates else "skipped", candidates=len(candidates))
    source_errors = {}
    for index, candidate in enumerate(candidates, 1):
        remaining = deadline - monotonic()
        if remaining <= 0:
            trace("alternate_download", "timeout", detail="已达到换平台重试时限")
            break
        site = platforms.SOURCES[candidate["source"]][0]
        difference = duration_difference(candidate)
        fields = {"source": candidate["source"], "song_id": candidate["id"], "duration_difference": difference}
        folder = staging_dir / str(index)
        folder.mkdir()
        retry = "正在尝试时长最接近的版本" if difference > FALLBACK_DURATION_TOLERANCE else "正在跨平台重试"
        status(f"{retry} · {site} · {song['name']}（时长差 {difference} 秒）")
        trace("alternate_download", "start", **fields)
        try:
            path, warning = platforms.download(candidate, folder, state_dir, timeout=min(45, remaining))
            try:
                actual_duration = audio_duration(path)
            except InvalidAudio as error:
                raise MusicCommandError(str(error)) from error
            actual_difference = abs(song["duration"] - actual_duration)
            fields.update(audio_duration=round(actual_duration, 3), actual_duration_difference=round(actual_difference, 3))
            if actual_difference > FALLBACK_DURATION_TOLERANCE:
                raise MusicCommandError(f"换源音频时长不符（原曲 {song['duration']:g} 秒，文件 {actual_duration:.1f} 秒）。")
        except MusicCommandError as error:
            trace("alternate_download", "failure", detail=error, **fields)
            reason = safe_detail(error)
            if reason.endswith("is unavailable for this song or account"):
                reason = "当前曲目或账号无可用音源"
            source_errors[candidate["source"]] = reason[:180]
            continue
        except (OSError, RuntimeError, ValueError) as error:
            trace("alternate_download", "failure", detail=error, **fields)
            raise
        trace("alternate_download", "success", detail=warning, **fields)
        actual = f"已换源至 {site} · {candidate['name']} - {candidate['artist']} · 文件时长差 {actual_difference:.1f} 秒"
        return path, " · ".join(filter(None, (actual, warning)))

    attempts = []
    for source, (found, searched) in results.items():
        if not searched:
            outcome = "搜索失败"
        elif not found:
            outcome = "未匹配同一版本"
        elif source in source_errors:
            outcome = f"已匹配同一版本（{source_errors[source]}）"
        else:
            outcome = "已匹配，等待下载"
        attempts.append(f"{platforms.SOURCES[source][0]}{outcome}")
    if monotonic() >= deadline:
        attempts.append("已达到换平台重试时限")
    raise MusicCommandError("、".join(attempts))
