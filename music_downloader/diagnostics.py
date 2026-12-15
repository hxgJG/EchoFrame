"""Persistent diagnostics for a batch of audio downloads."""

import json
import re
from collections import Counter
from datetime import datetime
from tempfile import NamedTemporaryFile
from threading import Lock
from time import monotonic
from urllib.parse import urlsplit

_URL = re.compile(r"https?://[^\s\"'<>]+", re.I)


def host(url):
    try:
        return urlsplit(url).hostname or "未知域名"
    except ValueError:
        return "未知域名"


def safe_detail(detail):
    # Provider errors can contain signed CDN URLs. Keep only the host.
    return _URL.sub(lambda match: f"[{host(match[0])}]", str(detail))[:2000]


class AudioBatchLog:
    def __init__(self, directory, rows, *, on_error, music_concurrency=None):
        folder = directory / "download-logs"
        folder.mkdir(parents=True, exist_ok=True)
        prefix = datetime.now().strftime("audio-%Y%m%d-%H%M%S-")
        self.file = NamedTemporaryFile(mode="w", encoding="utf-8", dir=folder, prefix=prefix,
                                       suffix=".jsonl", delete=False)
        self.on_error = on_error
        self.lock = Lock()
        self.indices = {id(row): index for index, row in enumerate(rows, 1)}
        self.started = monotonic()
        self.successes = Counter()
        self.failures = Counter()
        self.write("batch_start", total=len(rows), music_concurrency=music_concurrency)

    def write(self, event, **fields):
        with self.lock:
            if self.file.closed:
                return
            try:
                time = datetime.now().astimezone().isoformat(timespec="milliseconds")
                self.file.write(json.dumps(dict(time=time, event=event, **fields), ensure_ascii=False) + "\n")
                self.file.flush()
            except OSError as error:
                try:
                    self.file.close()
                except OSError:
                    pass
                self.on_error(f"音频日志写入失败 · {error}")

    def start(self, row):
        song = row.get("song") or {}
        index = self.indices[id(row)]
        self.write("track_start", index=index, title=safe_detail(row["title"]), kind=row["kind"],
                   source=song.get("source") or host(row["url"]), song_id=song.get("id"))
        return AudioTrackLog(self, index)

    def close(self):
        success, failed = sum(self.successes.values()), sum(self.failures.values())
        self.write("batch_end", total=len(self.indices), success=success, failed=failed,
                   unfinished=len(self.indices) - success - failed, success_by_source=self.successes,
                   failed_by_stage=self.failures, seconds=round(monotonic() - self.started, 2))
        self.file.close()


class AudioTrackLog:
    def __init__(self, batch, index):
        self.batch = batch
        self.index = index
        self.started = monotonic()

    def trace(self, stage, outcome, *, detail="", **fields):
        self.batch.write("step", index=self.index, stage=stage, outcome=outcome,
                         detail=safe_detail(detail), **fields)

    def finish(self, stage, record, *, source):
        success = record["status"] == "完成"
        counts = self.batch.successes if success else self.batch.failures
        with self.batch.lock:
            counts[source if success else stage] += 1
        self.batch.write("track_end", index=self.index, outcome="success" if success else "failure",
                         stage=stage, source=source, path=record["path"], size=record["size"],
                         detail=safe_detail(record["detail"]), seconds=round(monotonic() - self.started, 2))
