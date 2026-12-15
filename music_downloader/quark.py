"""Last-resort MP3 download through SongsBao search and the signed-in Ego browser."""

import json
import shutil
import subprocess
from pathlib import Path

from .audio_validation import InvalidAudio, audio_duration


ASSETS = Path(__file__).resolve().parent / "gequbao-quark-extension"
TASK_MARKER_PREFIX = "quark-space-"
RESULT_PREFIX = "PPC_QUARK_RESULT "
STAGE_PREFIX = "PPC_QUARK_STAGE "
DURATION_TOLERANCE = 3
MAX_CANDIDATES = 5
SHARE_UNAVAILABLE = "GEQUBAO_SHARE_UNAVAILABLE"


class QuarkDownloadError(RuntimeError):
    """The browser flow could not deliver a valid MP3."""

    def __init__(self, message, *, stage="quark_browser"):
        super().__init__(message)
        self.stage = stage


class QuarkShareUnavailable(QuarkDownloadError):
    """The matched SongsBao pages did not offer a Quark link."""

    def __init__(self, message):
        super().__init__(message, stage="gequbao_share")


def _browser_stage(output, trace, source):
    if isinstance(output, bytes):
        output = output.decode("utf-8", errors="replace")
    stage = "quark_browser"
    for line in (output or "").splitlines():
        if line.startswith(STAGE_PREFIX):
            stage = line.removeprefix(STAGE_PREFIX)
            trace(stage, "start", source=source)
    return stage


def run_browser(script, trace, *, label="歌曲宝", source="quark", timeout=180):
    """Run an Ego Lite script and return the tagged result with the last reported stage."""
    try:
        # Ego can send console.log output to stderr. Parse tagged lines from either stream.
        process = subprocess.run(["ego-browser", "nodejs"], input=script, encoding="utf-8", errors="replace",
                                 stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=timeout, check=True)
    except subprocess.TimeoutExpired as error:
        stage = _browser_stage(error.stdout, trace, source)
        raise QuarkDownloadError(f"{label}或夸克网盘响应超时。", stage=stage) from error
    except subprocess.CalledProcessError as error:
        stage = _browser_stage(error.stdout, trace, source)
        raise QuarkDownloadError(f"Ego 浏览器命令异常退出（退出码 {error.returncode}）。", stage=stage) from error
    stage = _browser_stage(process.stdout, trace, source)
    for line in process.stdout.splitlines():
        if line.startswith(RESULT_PREFIX):
            try:
                return json.loads(line.removeprefix(RESULT_PREFIX)), stage
            except ValueError as error:
                raise QuarkDownloadError("Ego 浏览器返回了无效的下载结果。", stage=stage) from error
    raise QuarkDownloadError("Ego 浏览器没有返回下载结果。", stage=stage)


def download(song, staging_dir, *, task_marker, aliases, trace=lambda *args, **kwargs: None):
    for executable in ("ego-browser", "ffprobe"):
        if not shutil.which(executable):
            raise QuarkDownloadError(f"歌曲宝兜底需要 {executable}，当前未找到。")
    original_duration = song.get("duration", 0)
    staging_dir = staging_dir.resolve()
    options = {"title": song["name"].strip(), "artist": song["artist"].strip(),
               "out": str(staging_dir), "taskMarker": str(task_marker.resolve()), "aliases": aliases,
               "allowPrimaryArtistMatch": original_duration > 0,
               "maxCandidates": MAX_CANDIDATES if original_duration > 0 else 1}
    script = "\n".join((
        (ASSETS / "links.js").read_text(encoding="utf-8"),
        (ASSETS / "download-browser.js").read_text(encoding="utf-8"),
        f"const options = {json.dumps(options, ensure_ascii=False)};",
        f"const report = (data) => console.log({json.dumps(RESULT_PREFIX)} + JSON.stringify(data));",
        f"const stage = (value) => console.log({json.dumps(STAGE_PREFIX)} + value);",
        "try { report(await downloadSong(options, stage)); } catch (error) {",
        "  report({ error: error.message, code: error.code });",
        "}",
    ))
    result, stage = run_browser(script, trace)
    if result.get("error"):
        if result.get("code") == SHARE_UNAVAILABLE:
            raise QuarkShareUnavailable(result["error"])
        raise QuarkDownloadError(result["error"], stage=stage)
    if "candidates" in result:
        return _select_candidate(result, staging_dir, original_duration, trace)
    trace("quark_validation", "start", source="quark")
    audio, duration = _validate_candidate(result, staging_dir)
    detail = "已换源至 歌曲宝 → 夸克网盘"
    difference = abs(original_duration - duration)
    if (original_duration > 0 and difference > DURATION_TOLERANCE
            or original_duration <= 0 and result.get("matchedPrimaryArtist")):
        raise QuarkDownloadError(f"歌曲宝候选时长不符（原曲 {original_duration:g} 秒，候选 {duration:.1f} 秒）。",
                                 stage="quark_validation")
    if result.get("matchedPrimaryArtist"):
        detail += " · 歌名及版本一致，按主歌手匹配"
    if original_duration > 0:
        detail += f" · 时长差约 {difference:.1f} 秒"
    return audio, detail


def _validate_candidate(result, staging_dir):
    audio = Path(result.get("file", ""))
    if (audio.parent != staging_dir or audio.suffix.lower() != ".mp3" or audio.is_symlink()
            or not audio.is_file() or not audio.stat().st_size):
        raise QuarkDownloadError("歌曲宝兜底没有生成有效的 MP3 文件。", stage="quark_validation")
    return audio, _mp3_duration(audio)


def _select_candidate(result, staging_dir, original_duration, trace):
    candidates = result["candidates"]
    failures = result["failures"]
    summary = f"找到 {result['candidateCount']} 个同名同歌手候选，尝试 {len(candidates) + len(failures)} 个"
    for failure in failures:
        trace(failure["stage"], "failure", source="quark", candidate=failure["index"], detail=failure["error"])
    if not candidates:
        last = failures[-1]
        if failures and all(failure.get("code") == SHARE_UNAVAILABLE for failure in failures):
            raise QuarkShareUnavailable(f"{summary}，均未下载成功。{last['error']}")
        raise QuarkDownloadError(f"{summary}，均未下载成功。{last['error']}", stage=last["stage"])

    best = None
    for candidate in candidates:
        index = candidate["index"]
        trace("quark_validation", "start", source="quark", candidate=index)
        folder = staging_dir / f"candidate-{index}"
        try:
            audio, duration = _validate_candidate(candidate, folder)
        except QuarkDownloadError as error:
            trace(error.stage, "failure", source="quark", candidate=index, detail=error)
            continue
        difference = abs(original_duration - duration)
        in_range = original_duration > 0 and difference <= DURATION_TOLERANCE
        trace("quark_validation", "success" if in_range else "failure", source="quark", candidate=index,
              detail=f"时长差约 {difference:.1f} 秒")
        if in_range and (best is None or difference < best[0]):
            best = difference, index, audio, candidate.get("matchedPrimaryArtist")
    if best is None:
        raise QuarkDownloadError(f"{summary}，没有通过音频检查且时长差在 {DURATION_TOLERANCE} 秒内的候选。",
                                 stage="quark_validation")
    difference, index, audio, primary = best
    detail = f"已换源至 歌曲宝 → 夸克网盘 · {summary}，采用第 {index} 个 · 时长差约 {difference:.1f} 秒"
    if primary:
        detail += " · 歌名及版本一致，按主歌手匹配"
    return audio, detail


def _mp3_duration(audio):
    try:
        return audio_duration(audio, codec="mp3")
    except InvalidAudio as error:
        raise QuarkDownloadError("夸克下载的文件未通过 MP3 音频检查。", stage="quark_validation") from error
