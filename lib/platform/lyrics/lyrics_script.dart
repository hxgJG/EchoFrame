/// 粗略判断一段中文是繁体还是简体，用于挑选歌词版本。
///
/// 只统计数据里常见的繁简差异字，足够区分歌词，不追求语言学上的完备。
const _traditionalOnly = '們這愛時間話說開關誰還讓覺過現實點樣從們兒為與會來後點無歡這樣對開關'
    '裡別無謂認識語寫讀聽來東風破淚傷憶夢鄉願誰離'
    '親愛總是經過還錯後點';

const _simplifiedOnly = '们这爱时间话说开关谁还让觉过现实点样从们儿为与会来后点无欢这样对开关'
    '里别无所谓认识语写读听来东风破泪伤忆梦乡愿谁离'
    '亲爱总是经过还错后点';

/// 返回繁体字占“繁简差异字”的比例；没有差异字时返回 0。
double traditionalRatio(String text) {
  var traditional = 0;
  var simplified = 0;
  for (final rune in text.runes) {
    final char = String.fromCharCode(rune);
    if (_traditionalOnly.contains(char)) {
      traditional++;
    } else if (_simplifiedOnly.contains(char)) {
      simplified++;
    }
  }
  final total = traditional + simplified;
  if (total == 0) return 0;
  return traditional / total;
}
