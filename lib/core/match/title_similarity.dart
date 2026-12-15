/// 判断两个标题是否指同一首歌/同一个视频。
///
/// 去掉 MV、官方、现场、Live 等版本后缀和标点后按字符比较：长度接近且
/// 重合度足够高才算命中，避免把「稻香村」当成「稻香」。
bool titlesMatch(String a, String b, {double threshold = 0.8}) {
  String clean(String value) => value
      .toLowerCase()
      .replaceAll(
          RegExp(r'(官方|高清|完整版|正式版|mv|m/v|music video|现场|live|歌词版|版)'), '')
      .replaceAll(RegExp(r'''[\s·・，,。\.\-_()（）\[\]【】<>《》"“”'!！?？]'''), '');
  final left = clean(a);
  final right = clean(b);
  if (left.isEmpty || right.isEmpty) return false;
  if (left == right) return true;
  final longer = left.length >= right.length ? left : right;
  final shorter = left.length >= right.length ? right : left;
  if (longer.length - shorter.length > 1) return false;
  final used = List<bool>.filled(longer.length, false);
  var matched = 0;
  for (final char in shorter.split('')) {
    for (var index = 0; index < longer.length; index++) {
      if (!used[index] && longer[index] == char) {
        used[index] = true;
        matched++;
        break;
      }
    }
  }
  return matched / longer.length >= threshold;
}
