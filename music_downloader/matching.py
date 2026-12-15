"""Normalize song metadata so results from different sites can be compared."""

import re
from unicodedata import normalize

VERSION_MARKERS = (
    r"\blive\b|现场|現場|演唱[会會]|音乐会|音樂會",
    r"\b(?:instrumental|karaoke)\b|伴奏|纯音乐|純音樂",
    r"\bremix\b|混音",
    r"\bcover\b|翻唱",
    r"\bacoustic\b|不插电|不插電",
    r"\bremaster(?:ed)?\b|重制|重製",
    r"\bdemo\b|试听|試聽|片段|剪辑|剪輯",
)


def music_text(value):
    return normalize("NFKC", value).casefold().strip()


def title_aliases(title):
    title = music_text(title)
    aliases = [title]
    # Kugou can append a Chinese title to a Korean title. Keep other suffixes, including version names.
    bilingual = re.fullmatch(r"([가-힣\s]+)\s*\(([一-龥\s]+)\)", title)
    if bilingual:
        aliases.extend((bilingual[2].strip(), bilingual[1].strip()))
    return aliases


def title_key(value):
    return re.sub(r"\s+", "", music_text(value))


def artist_key(artist):
    return sorted(re.sub(r"\s+", "", name) for name in re.split(r"[/、&;,]", music_text(artist)) if name.strip())


def version_markers(song):
    text = music_text(f"{song.get('name', '')} {song.get('album', '')}")
    return tuple(bool(re.search(pattern, text)) for pattern in VERSION_MARKERS)