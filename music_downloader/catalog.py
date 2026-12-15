"""Public catalog search for providers whose bridge filters by playback rights."""

import json
import re
from concurrent.futures import ThreadPoolExecutor
from unicodedata import normalize
from urllib.parse import quote, urlencode
from urllib.request import Request, urlopen
from uuid import uuid4


SOURCES = ("qq", "netease")
SODA_API = "https://api.qishui.com/luna/pc"
SODA_WEB_PARAMS = {"aid": 386088, "device_platform": "web", "channel": "pc_web"}
SODA_PLAYLIST_LIMIT = 4
SODA_TRACK_LIMIT = 20


def _get_json(url, params, referer):
    request = Request(f"{url}?{urlencode(params)}", headers={
        "Referer": referer,
        "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 Chrome/131.0.0.0 Safari/537.36",
        "Accept": "application/json",
    })
    with urlopen(request, timeout=8) as response:
        return json.loads(response.read(2 * 1024 * 1024))


def _qq_desktop(query):
    payload = {"req": {
        "module": "music.search.SearchCgiService",
        "method": "DoSearchForQQMusicDesktop",
        "param": {"query": query, "search_type": 0, "num_per_page": 20, "page_num": 1},
    }}
    data = _get_json("https://u.y.qq.com/cgi-bin/musicu.fcg", {"data": json.dumps(payload)}, "https://y.qq.com/")
    result = data["req"]
    if data.get("code") != 0 or result.get("code") != 0:
        raise ValueError("QQ 音乐目录请求失败")
    return result["data"]["body"]["song"].get("list") or []


def _qq_legacy(query):
    data = _get_json("https://c.y.qq.com/soso/fcgi-bin/search_for_qq_cp",
                     {"w": query, "format": "json", "p": 1, "n": 20}, "https://y.qq.com/")
    if data.get("code") != 0:
        raise ValueError("QQ 音乐备用目录请求失败")
    for track in ((data.get("data") or {}).get("song") or {}).get("list") or []:
        pay = track.get("pay") or {}
        yield {
            "id": track.get("songid"), "mid": track.get("songmid"), "name": track.get("songname"),
            "album": {"name": track.get("albumname")}, "interval": track.get("interval"),
            "singer": track.get("singer") or [],
            "pay": {"pay_play": pay.get("payplay"), "pay_down": pay.get("paydownload")},
        }


def _qq(query):
    try:
        tracks = _qq_desktop(query)
    except (OSError, AttributeError, KeyError, TypeError, ValueError):
        tracks = list(_qq_legacy(query))
        if not tracks:
            raise ValueError("QQ 音乐目录查询失败") from None
    else:
        if not tracks:
            tracks = list(_qq_legacy(query))
    for track in tracks:
        mid = track.get("mid")
        title = track.get("title") or track.get("name")
        if not mid or not title:
            continue
        pay = track.get("pay") or {}
        yield {
            "source": "qq", "id": mid, "name": title,
            "artist": "、".join(singer["name"] for singer in track.get("singer", []) if singer.get("name")),
            "album": (track.get("album") or {}).get("name") or "", "duration": track.get("interval") or 0,
            "link": f"https://y.qq.com/n/ryqq/songDetail/{quote(mid, safe='')}",
            "extra": {"songmid": mid, "song_id": str(track.get("id") or "")},
            "is_vip": bool(pay.get("pay_play") or pay.get("pay_down")),
        }


def _netease(query):
    data = _get_json("https://music.163.com/api/search/get/web", {"s": query, "type": 1, "limit": 20},
                     "https://music.163.com/")
    if data.get("code") != 200:
        raise ValueError("网易云音乐目录请求失败")
    for track in (data.get("result") or {}).get("songs") or []:
        if not track.get("id") or not track.get("name"):
            continue
        song_id = str(track["id"])
        yield {
            "source": "netease", "id": song_id, "name": track["name"],
            "artist": "、".join(singer["name"] for singer in track.get("artists", []) if singer.get("name")),
            "album": (track.get("album") or {}).get("name") or "", "duration": (track.get("duration") or 0) // 1000,
            "link": f"https://music.163.com/#/song?id={song_id}", "extra": {"song_id": song_id},
            "is_vip": track.get("fee") in (1, 4),
        }


def search(source, query):
    return list(_qq(query) if source == "qq" else _netease(query))


def _soda_get(path, params):
    data = _get_json(f"{SODA_API}/{path}", {**SODA_WEB_PARAMS, **params}, "https://www.qishui.com/")
    if (data.get("status_info") or {}).get("status_code", 0) != 0:
        raise ValueError("汽水音乐歌单查询失败")
    return data


def _soda_playlist_tracks(playlist_id):
    data = _soda_get("playlist/detail", {"playlist_id": playlist_id, "count": SODA_TRACK_LIMIT})
    songs = []
    for resource in data.get("media_resources") or []:
        if resource.get("type") != "track":
            continue
        track = resource["entity"]["track_wrapper"]["track"]
        track_id = str(track.get("id", ""))
        if not re.fullmatch(r"[0-9]+", track_id) or not track.get("name"):
            continue
        songs.append({
            "source": "soda", "id": track_id, "name": track["name"],
            "artist": "、".join(artist["name"] for artist in track.get("artists") or [] if artist.get("name")),
            "album": (track.get("album") or {}).get("name") or "", "duration": (track.get("duration") or 0) // 1000,
            "link": f"https://www.douyin.com/qishui/song/{track_id}",
            "catalog_detail": "来自汽水音乐歌单",
        })
    return songs


def _soda_match_rank(query, song):
    title = normalize("NFKC", song["name"]).casefold()
    artist = normalize("NFKC", song["artist"]).casefold()
    credits = {credit.strip() for credit in artist.split("、")}
    if query == title or query in credits:
        return 0
    if all(term in f"{title} {artist}" for term in query.split()):
        return 1
    # The playlist search can correct an extra letter. Require a whole artist credit for this case.
    if re.fullmatch(r"[a-z]{6,}", query):
        if any(query[:index] + query[index + 1:] in credits for index in range(len(query))):
            return 2
    return None


def search_soda_playlists(query, *, stop_path=None):
    results = _soda_get("search/playlist", {"q": query, "cursor": 0, "count": 10,
                        "search_id": str(uuid4()), "search_method": "input"})
    playlist_ids = {}
    for group in results.get("result_groups") or []:
        for item in group.get("data") or []:
            playlist = (item.get("entity") or {}).get("playlist") or {}
            playlist_id = str(playlist.get("id", ""))
            if re.fullmatch(r"[0-9]+", playlist_id):
                playlist_ids[playlist_id] = None
    if not playlist_ids or (stop_path is not None and stop_path.exists()):
        return []

    normalized_query = normalize("NFKC", query).strip().casefold()
    tracks = {}
    failed = False
    with ThreadPoolExecutor(max_workers=SODA_PLAYLIST_LIMIT) as pool:
        futures = [pool.submit(_soda_playlist_tracks, playlist_id)
                   for playlist_id in list(playlist_ids)[:SODA_PLAYLIST_LIMIT]]
        for future in futures:
            try:
                songs = future.result()
            except (OSError, AttributeError, KeyError, TypeError, ValueError):
                failed = True
                continue
            for song in songs:
                rank = _soda_match_rank(normalized_query, song)
                if rank is not None:
                    tracks.setdefault(song["id"], (rank, song))
    if not tracks and failed:
        raise ValueError("汽水音乐歌单详情查询失败")
    ranked = sorted(tracks.values(), key=lambda item: item[0])
    return [song for _, song in ranked[:SODA_TRACK_LIMIT]]
