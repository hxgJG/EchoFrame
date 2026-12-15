"""Probe staged audio before accepting an automatic replacement."""

import json
import math
import subprocess


class InvalidAudio(RuntimeError):
    pass


def audio_duration(path, *, codec=None):
    try:
        result = subprocess.run(
            ["ffprobe", "-v", "error", "-show_entries", "stream=codec_name,codec_type:format=duration",
             "-of", "json", str(path)], capture_output=True, text=True, timeout=10, check=True,
        )
        data = json.loads(result.stdout)
        seconds = float(data["format"]["duration"])
        if math.isfinite(seconds) and seconds > 0 and any(
            stream.get("codec_type") == "audio" and (codec is None or stream.get("codec_name") == codec)
            for stream in data.get("streams", [])
        ):
            return seconds
    except FileNotFoundError as error:
        raise InvalidAudio("完整音频校验需要 ffprobe。") from error
    except (KeyError, OSError, TypeError, ValueError, subprocess.SubprocessError):
        pass
    raise InvalidAudio("候选文件未通过音频检查。")
