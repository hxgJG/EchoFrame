/// 歌名、歌手与版本标记的归一化，供各在线来源之间比对。
library;

final _space = RegExp(r'\s+');
final _creditSplit = RegExp(r'[/、&;,]');
final _versionSuffix = RegExp(r'\s*[（(][^（）()]+[）)]\s*$');
final _versionMarkers = <RegExp>[
  RegExp(r'\blive\b|现场|現場|演唱[会會]|音乐会|音樂會'),
  RegExp(r'\b(?:instrumental|karaoke)\b|伴奏|纯音乐|純音樂'),
  RegExp(r'\bremix\b|混音'),
  RegExp(r'\bcover\b|翻唱'),
  RegExp(r'\bacoustic\b|不插电|不插電'),
  RegExp(r'\bremaster(?:ed)?\b|重制|重製'),
  RegExp(r'\bdemo\b|试听|試聽|片段|剪辑|剪輯'),
];

/// 折叠全角字符、大小写与首尾空白。
String normalizeText(String value) {
  final buffer = StringBuffer();
  for (final rune in value.runes) {
    if (rune >= 0xFF01 && rune <= 0xFF5E) {
      buffer.writeCharCode(rune - 0xFEE0);
    } else if (rune == 0x3000 || rune == 0x00A0) {
      buffer.writeCharCode(0x20);
    } else {
      buffer.writeCharCode(rune);
    }
  }
  return buffer.toString().toLowerCase().trim();
}

/// 歌名比较键：忽略空白和首尾版本后缀造成的差异。
String normalizeTitle(String value) =>
    normalizeText(value).replaceAll(_space, '');

/// 去掉「(Live)」「（伴奏）」这类后缀，用于补充检索。
String shortTitle(String title) =>
    title.replaceFirst(_versionSuffix, '').trim();

/// 按常见分隔符拆出歌手署名，保持原顺序。
List<String> artistCredits(String artist) => normalizeText(artist)
    .split(_creditSplit)
    .map((name) => name.replaceAll(_space, ''))
    .where((name) => name.isNotEmpty)
    .toList(growable: false);

/// 排序后的歌手署名，用于与顺序无关的比对。
List<String> artistKey(String artist) => artistCredits(artist).toList()..sort();

bool sameArtistKey(List<String> left, List<String> right) {
  if (left.length != right.length) return false;
  for (var index = 0; index < left.length; index++) {
    if (left[index] != right[index]) return false;
  }
  return true;
}

/// 现场、伴奏、Remix 等版本标记；两边一致才视为同一版本。
List<bool> versionMarkers(String name) {
  final text = normalizeText(name);
  return [for (final marker in _versionMarkers) marker.hasMatch(text)];
}

bool sameVersion(List<bool> left, List<bool> right) {
  for (var index = 0; index < left.length; index++) {
    if (left[index] != right[index]) return false;
  }
  return true;
}
