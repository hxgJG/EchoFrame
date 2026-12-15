"""Music discovery and staged downloads for 披头士."""

from .fallback import download_attempts, download_with_fallback
from .platforms import SOURCES, audio_input, discover, is_kugou_rank
from .quark import TASK_MARKER_PREFIX as QUARK_TASK_MARKER_PREFIX

__all__ = ["SOURCES", "QUARK_TASK_MARKER_PREFIX", "audio_input", "discover", "download_attempts",
           "download_with_fallback", "is_kugou_rank"]
