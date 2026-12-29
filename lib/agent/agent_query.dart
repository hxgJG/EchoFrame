import '../core/backup/portable_backup_format.dart';
import '../core/models/media_item.dart';

enum AgentAction {
  search,
  play,
  pause,
  resume,
  continueVideo,
  appendQueue,
  createPlaylist,
  addToPlaylist
}

enum AgentQuerySort {
  libraryOrder,
  recentlyAdded,
  mostPlayed,
  leastPlayed,
  recentlyPlayed,
}

enum AgentFavoriteFilter { any, favorite, notFavorite }

class AgentQuery {
  const AgentQuery({
    this.keyword,
    this.title,
    this.kind,
    this.artist,
    this.album,
    this.folder,
    this.favoriteFilter = AgentFavoriteFilter.any,
    this.unplayedOnly = false,
    this.minimumPlayCount,
    this.maximumPlayCount,
    this.minimumDuration,
    this.maximumDuration,
    this.minimumDurationInclusive = true,
    this.maximumDurationInclusive = true,
    this.resumableOnly = false,
    this.sort = AgentQuerySort.libraryOrder,
    this.limit = maxResults,
    this.hasExplicitLimit = false,
  });
  static const maxResults = 50;
  final String? keyword, title, artist, album, folder;
  final MediaKind? kind;
  final AgentFavoriteFilter favoriteFilter;
  final bool unplayedOnly, resumableOnly;
  final int? minimumPlayCount, maximumPlayCount;
  final Duration? minimumDuration, maximumDuration;
  final bool minimumDurationInclusive, maximumDurationInclusive;
  final AgentQuerySort sort;
  final int limit;
  final bool hasExplicitLimit;

  bool get hasTitleAndQuantity => title != null && hasExplicitLimit;

  String? get _conflict {
    final min = minimumDuration;
    final max = maximumDuration;
    if (min != null &&
        max != null &&
        (min > max ||
            (min == max &&
                (!minimumDurationInclusive || !maximumDurationInclusive)))) {
      return '时长筛选的下限和上限冲突，请调整其中一个条件。';
    }
    final minPlays = minimumPlayCount ?? 0;
    final maxPlays = maximumPlayCount;
    if ((maxPlays != null && minPlays > maxPlays) ||
        (unplayedOnly && minPlays > 0)) {
      return '播放次数筛选条件冲突，请调整播放次数或未播放条件。';
    }
    if (resumableOnly && kind == MediaKind.audio) {
      return '续播点只适用于视频。要查找歌曲，请发起一次新的查找。';
    }
    return null;
  }

  List<MediaItem> apply(Iterable<MediaItem> items,
      {Duration Function(MediaItem)? resumePosition,
      List<String> playbackHistory = const <String>[]}) {
    final count = limit.clamp(0, maxResults);
    if (count == 0) return const [];
    final keywordKey = keyword?.trim().toLowerCase();
    final minPlays = minimumPlayCount;
    final maxPlays = maximumPlayCount;
    final folderKey = folder == null ? null : _folderKey(folder!);
    final historyRanks = <String, int>{};
    for (final (index, id) in playbackHistory.indexed) {
      historyRanks.putIfAbsent(id, () => index);
    }
    final matches = <(int, MediaItem)>[];
    for (final (index, item) in items.indexed) {
      if (kind != null && item.kind != kind) continue;
      if (favoriteFilter == AgentFavoriteFilter.favorite && !item.isFavorite ||
          favoriteFilter == AgentFavoriteFilter.notFavorite &&
              item.isFavorite) {
        continue;
      }
      if (unplayedOnly && item.playCount != 0) continue;
      if (sort == AgentQuerySort.recentlyPlayed &&
          !historyRanks.containsKey(item.id)) {
        continue;
      }
      if (minPlays != null && item.playCount < minPlays) continue;
      if (maxPlays != null && item.playCount > maxPlays) continue;
      if (keywordKey != null && !item.searchText.contains(keywordKey)) continue;
      if (!_matchesText(title, item.title) ||
          !_matchesText(artist, item.artist) ||
          !_matchesText(album, item.album)) continue;
      if (folderKey != null) {
        final actual = _folderKey(item.folder);
        if (actual != folderKey && !actual.endsWith('/$folderKey')) continue;
      }
      if (!_matchesDuration(item.duration)) continue;
      // Match the player's cutoff for a video close to its end.
      if (resumableOnly) {
        final resume = resumePosition?.call(item) ?? item.lastPosition;
        if (item.kind != MediaKind.video ||
            item.sourceId == portableMediaSource ||
            item.availability != 'available' ||
            item.path.isEmpty ||
            resume <= Duration.zero ||
            resume >= item.duration - const Duration(seconds: 5)) continue;
      }
      matches.add((index, item));
      if (sort == AgentQuerySort.libraryOrder && matches.length == count) break;
    }
    if (sort != AgentQuerySort.libraryOrder) {
      matches.sort((a, b) {
        final comparison = switch (sort) {
          AgentQuerySort.libraryOrder => 0,
          AgentQuerySort.recentlyAdded => b.$2.addedAt.compareTo(a.$2.addedAt),
          AgentQuerySort.mostPlayed => b.$2.playCount.compareTo(a.$2.playCount),
          AgentQuerySort.leastPlayed =>
            a.$2.playCount.compareTo(b.$2.playCount),
          AgentQuerySort.recentlyPlayed =>
            (historyRanks[a.$2.id] ?? playbackHistory.length)
                .compareTo(historyRanks[b.$2.id] ?? playbackHistory.length),
        };
        return comparison != 0 ? comparison : a.$1.compareTo(b.$1);
      });
    }
    return List.unmodifiable(matches.take(count).map((entry) => entry.$2));
  }

  bool _matchesDuration(Duration duration) {
    final min = minimumDuration;
    final max = maximumDuration;
    if (min == null && max == null) return true;
    if (duration <= Duration.zero) return false;
    if (min != null &&
        (duration < min || (!minimumDurationInclusive && duration == min)))
      return false;
    if (max != null &&
        (duration > max || (!maximumDurationInclusive && duration == max)))
      return false;
    return true;
  }

  static bool _matchesText(String? wanted, String actual) =>
      wanted == null ||
      wanted.trim().toLowerCase() == actual.trim().toLowerCase();
  static String _folderKey(String value) {
    final path = value.trim().toLowerCase().replaceAll('\\', '/');
    return path == '/' ? path : path.replaceFirst(RegExp(r'/+$'), '');
  }
}

class AgentIntent {
  const AgentIntent(this.action,
      {this.query, this.playlistName, this.playSelection = false});
  final AgentAction action;
  final AgentQuery? query;
  final String? playlistName;

  /// Explicit collection playback. A single title can match several entries.
  final bool playSelection;
}

class AgentParseResult {
  const AgentParseResult(this.intent) : message = null;
  const AgentParseResult.unsupported(this.message) : intent = null;
  final AgentIntent? intent;
  final String? message;
}

class AgentQueryParser {
  const AgentQueryParser();
  static const _number = r'[0-9零〇一二两三四五六七八九十]+';
  static const _token = r'\uE000[0-9]+\uE001';
  static const _media = r'歌曲|音乐|音频|视频|电影|歌';
  static const _create = r'(?:新建|创建|建)(?:一个|一张|个|张)?(?:空)?歌单';
  static const _name = r'\s*(?:名为|名称为|叫做|叫)?\s*[:：]?\s*';
  static const _append = r'加入|加到|添加到|追加到|放到|放入|放进|排入|排进';
  static const _queue = r'(?:当前(?:播放)?|播放)?队列';
  static const _durationUnit = r'分钟|小时|秒钟|分|秒';
  static const _comparator =
      r'大于等于|小于等于|超过|大于|长于|多于|至少|不低于|不少于|短于|少于|小于|低于|至多|不超过|不高于|[<>]=?|[≥≤]';
  static final _end = RegExp(r'[。！!]+$');
  static final _delimiter = RegExp(r'[,，;；。！？!?、\r\n]');
  static final _unsafe = RegExp(
    r'不要|不想|不应|不是|不用|不必|不可以|不能|不播|不加|不建|不暂停|不继续|不喜欢|不收藏|非收藏|没说|'
    r'别播|别加|别建|别暂停|别继续|禁止|取消|排除|除外|以外|除了|而不|但不|'
    r'然后|同时|或者|并且|以及|顺便|接着|并(?:听|播|放|选|加|建|删除)|之后|以前|以后|删除|清空|分享|移动|重命名|'
    r'覆盖|下载|写回|替换|随机|循环|调速|热门|最常听|'
    r'上[周月年]|这[周月年]|昨天|今天|(?:近|过去)\s*[0-9一二三四五六七八九十]+\s*[天周月年]',
  );
  static final _unknown = RegExp(
    r'曲风|风格|流派|情绪|语种|语言|性别|心情|相似|推荐|适合|华语|粤语|国语|'
    r'英语|英文|中文|日语|日文|韩语|韩文|外语|男歌手|女歌手|男声|女声|男艺人|女艺人|'
    r'爵士|摇滚|轻音乐|纯音乐|民谣|古典|流行|抒情|轻快|舒缓|伤感|说唱|蓝调|翻唱|无损|高清|bpm',
    caseSensitive: false,
  );
  static final _actionWord = RegExp(
    r'播放|暂停|继续|续播|恢复|打开|点播|播歌|放歌|开始|查找|搜索|查询|找出|筛选|'
    r'加入|添加到|加到|放进|排进|创建|新建|建歌单|歌单|队列|仅|只|别',
  );
  static const _controls = {
    '暂停': AgentAction.pause,
    '暂停播放': AgentAction.pause,
    '继续': AgentAction.resume,
    '继续播放': AgentAction.resume,
    '恢复播放': AgentAction.resume,
  };
  static final _followUpContext = RegExp(
      r'^(?:在(?:上一轮|上次|刚才)(?:的)?(?:查询|结果)?(?:的)?基础上|(?:从)?(?:上一轮|上次|刚才)(?:的)?(?:查询)?(?:结果(?:中|里)?)?)\s*[,，]?\s*');
  static final _followUpPrefix = RegExp(
      r'^(?:只(?:保留|看|要|留|筛选)|仅(?:保留|看|要|限|筛选)?|再(?:筛选|加上|加个|限定)|再(?=按)|(?:把)?(?:数量)?(?:改为|改成|调整为|调整到)|最多(?:保留)?)\s*');
  static final _followUpSeparator = RegExp(r'[,，;；]');
  static final _alternative = RegExp(r'或|还是|二选一');
  static final _historyOrContent = RegExp(
      r'歌词|字幕|上[周月年]|这[周月年]|昨天|今天|(?:近|过去)\s*(?:\d+|[几一二三四五六七八九十]+)\s*[天周月年]');
  static final _adjust = RegExp(
      '^(?:最多(?:保留)?|只(?:要|留|保留)(?:前)?|(?:把)?(?:数量)?(?:改(?:为|成)|调整(?:为|到)))\\s*($_number)\\s*(?:首(?:歌)?|项|条|部|个(?:视频)?)?\$');
  static final _newPlaylist = RegExp('^$_create$_name(.*)\$');
  static final _newWithItems = RegExp(
      '^(?:把|将)(.+?)(?:$_append)\\s*(?:一个|一张)\\s*(?:叫(?:做)?|名称为|名为)\\s*(.*?)的歌单\$');
  static final _newWithItemsAlt =
      RegExp('^(?:把|将)(.+?)(?:[,，]\\s*)?$_create$_name(.*)\$');
  static final _incompleteNewName = RegExp(r'^(?:一个|一张)\s*(?:叫|名为|名称为)');
  static final _addPlaylist = RegExp(
      '^(?:把|将)(.+?)(?:$_append)\\s*(?:歌单\\s*[:：]?\\s*(.+)|(.+?)\\s*歌单)\$');
  static final _addQueue = RegExp('^(?:把|将)(.+?)(?:$_append)$_queue\$');
  static final _queuePrefix = RegExp('^(?:$_append)$_queue\\s*[:：]?\\s*');
  static final _continue = RegExp(r'^(?:继续观看|继续看|续播)\s*');
  static final _play = RegExp(r'^(?:播放(?!次数)|点播|听(?!得|说|见|过))\s*');
  static final _search = RegExp(r'^(?:搜索|查找|找出|查一下|查询|筛选|找)\s*');
  static final _field = RegExp(
      '^(关键词|标题|歌名|片名|艺术家|歌手|专辑|文件夹|目录)\\s*[:：=]\\s*($_token|[^\\s:：=]+)');
  static final _sorts = <(RegExp, AgentQuerySort)>[
    (RegExp(r'^按媒体库顺序'), AgentQuerySort.libraryOrder),
    (
      RegExp(r'^(?:按|我)?(?:最近|新近)(?:播放|听过|观看|看过)(?:排序)?(?:的)?'),
      AgentQuerySort.recentlyPlayed
    ),
    (
      RegExp(r'^(?:按|我)?(?:播放历史|收听历史|观看历史)(?:顺序|排序)?(?:的)?'),
      AgentQuerySort.recentlyPlayed
    ),
    (
      RegExp(
          r'^(?:(?:按|我)?(?:累计)?播放次数(?:最高|最多|从多到少|降序)|(?:我)?(?:听得|播得)最多)(?:的)?'),
      AgentQuerySort.mostPlayed
    ),
    (
      RegExp(
          r'^(?:(?:按|我)?(?:累计)?播放次数(?:最低|最少|从少到多|升序)|(?:我)?(?:听得|播得)最少)(?:的)?'),
      AgentQuerySort.leastPlayed
    ),
    (
      RegExp(r'^(?:按(?:添加|导入)时间(?:从新到旧|降序)|(?:我)?(?:最近|新近)(?:添加|导入))(?:的)?'),
      AgentQuerySort.recentlyAdded
    ),
  ];
  static final _duration = RegExp(
      '^(?:时长\\s*)?(?:($_comparator)\\s*($_number)\\s*($_durationUnit)|($_number)\\s*($_durationUnit)\\s*(以上|以下))(?:的)?');
  static final _playCount = RegExp(
      '^(?:累计)?播放次数\\s*(?:($_comparator|为|是|=)\\s*($_number)\\s*次?|($_number)\\s*次\\s*(以上|以下))(?:的)?');
  static final _trailingSort = RegExp(r'[,，]\s*(按.+)$');
  static final _limit =
      RegExp('^(?:最多|前|取|选(?:择)?)?\\s*($_number)\\s*(首|项|条|部|个)(?:的)?');
  static final _favorites = RegExp(
      r'^(?:从)?(?:我(?:的)?)?(?:已)?收藏(?:夹)?(?:中挑(?:选)?|里挑(?:选)?|里面的|里的|中的|过的|的|里|中)?');
  static final _notFavorite = RegExp(r'^(?:未收藏|没有收藏|没收藏)(?:的)?');
  static final _anyFavorite = RegExp(r'^(?:收藏不限|不限收藏)(?:的)?');
  static final _unplayed = RegExp(
      r'^(?:从未播放过|从未播放|没播放过|未播放过|未播放|没听过|未听过|零次播放|播放次数(?:为|是)?(?:0|零|〇)次?)(?:的)?');
  static final _noun = RegExp('^($_media)(?:里|中|的)?');
  static final _onlyMedia = RegExp('^(?:$_media)\$');
  static final _qualifiedTitle = RegExp('^($_token)\\s*($_media)\$');
  static final _collectionPhrase =
      RegExp('^(艺术家|歌手|专辑|文件夹|目录)\\s*($_token|.+?)(?:里的|中的|的)($_media)\$');
  static final _albumPhrase =
      RegExp('^($_token|.+?)\\s*专辑(?:里的|中的|的)($_media)\$');
  static final _artistPhrase = RegExp(r'^(.+?)的(?:歌曲|歌|音乐|音频)$');
  static final _ambiguousArtist = RegExp(r'的|\d|专辑|文件夹|目录|格式|码率|分辨率');

  AgentParseResult parse(String input, {AgentQuery? previousQuery}) {
    final text = input.trim().replaceFirst(_end, '').trim();
    if (text.isEmpty) return const AgentParseResult.unsupported('请输入一条指令。');
    if (text.length > 240)
      return const AgentParseResult.unsupported('请将指令缩短到 240 个字符以内。');
    final words = _QuotedWords.tryParse(text);
    if (words == null)
      return const AgentParseResult.unsupported('请使用成对的引号或书名号。');
    final command = words.command;
    final context = _followUpContext.firstMatch(command);
    if (context != null || _followUpPrefix.hasMatch(command)) {
      if (previousQuery == null) {
        return const AgentParseResult.unsupported(
            '请先查找媒体，例如「找最近添加的 10 首歌」，再调整筛选条件。');
      }
      return _refine(
          words, command.substring(context?.end ?? 0), previousQuery);
    }
    if (_unsafe.hasMatch(command)) return _unsupported;

    final control = _controls[command];
    if (control != null) return AgentParseResult(AgentIntent(control));
    final newPlaylist = _newPlaylist.firstMatch(command);
    if (newPlaylist != null)
      return _playlist(words, AgentAction.createPlaylist, newPlaylist[1]!);
    final newWithItems = _newWithItems.firstMatch(command) ??
        _newWithItemsAlt.firstMatch(command);
    if (newWithItems != null)
      return _playlist(
          words, AgentAction.createPlaylist, newWithItems[2]!, newWithItems[1]);
    final playlist = _addPlaylist.firstMatch(command);
    if (playlist != null) {
      final name = (playlist[2] ?? playlist[3])!.trim();
      if (_incompleteNewName.hasMatch(name)) {
        return const AgentParseResult.unsupported(
            '请写明要创建的歌单名称，例如「加入一个叫做“通勤”的歌单」。');
      }
      return _playlist(words, AgentAction.addToPlaylist, name, playlist[1]);
    }
    final queue = _addQueue.firstMatch(command);
    if (queue != null)
      return _select(words, AgentAction.appendQueue, queue[1]!);
    final queuePrefix = _queuePrefix.firstMatch(command);
    if (queuePrefix != null)
      return _select(
          words, AgentAction.appendQueue, command.substring(queuePrefix.end));
    final continuation = _continue.firstMatch(command);
    if (continuation != null) {
      var target = command.substring(continuation.end).trim();
      if (const {'上次', '上次的视频', '没看完的视频', '还有进度的视频', '上次没看完的视频'}
          .contains(target)) target = '';
      return _select(words, AgentAction.continueVideo, target);
    }
    final playback = _play.firstMatch(command);
    if (playback != null)
      return _select(words, AgentAction.play, command.substring(playback.end));
    final search = _search.firstMatch(command);
    return _select(words, AgentAction.search,
        search == null ? command : command.substring(search.end));
  }

  AgentParseResult _refine(
      _QuotedWords words, String source, AgentQuery previousQuery) {
    if (_historyOrContent.hasMatch(source)) {
      return const AgentParseResult.unsupported(
          '暂不支持按日期范围、播放历史、歌词或字幕筛选。可使用最近添加排序或累计播放次数。');
    }
    if (_alternative.hasMatch(source)) {
      return const AgentParseResult.unsupported(
          '请明确每项筛选条件，暂不支持「或」；如果名称含有这些字，请用引号标出。');
    }
    if (_unsafe.hasMatch(source)) return _unclearRefinement;

    // A fresh reader records only the conditions stated in this turn.
    final reader = _QueryReader(resumable: false);
    for (final part in source.split(_followUpSeparator)) {
      final clause = part.trim();
      final adjustment = _adjust.firstMatch(clause);
      if (adjustment != null) {
        if (reader.limit != null) return _duplicateLimit;
        final amount = _parseNumber(adjustment[1]!);
        if (!_validLimit(amount)) return _invalidLimit;
        reader.limit = amount;
        continue;
      }
      final filter = clause.replaceFirst(_followUpPrefix, '').trim();
      if (filter.isEmpty || _delimiter.hasMatch(filter))
        return _unclearRefinement;
      final failure = _readSelection(words, AgentAction.search, filter, reader,
          refining: true);
      if (failure != null) return failure;
    }
    final query = reader.build(previousQuery: previousQuery);
    if (query._conflict case final message?) {
      return AgentParseResult.unsupported(message);
    }
    return AgentParseResult(AgentIntent(AgentAction.search, query: query));
  }

  AgentParseResult _playlist(
      _QuotedWords words, AgentAction action, String name,
      [String? selection]) {
    final raw = name.trim();
    final value = words.literal(raw);
    if (value == null ||
        value.isEmpty ||
        value.length > 80 ||
        (!words.isQuoted(raw) &&
            (const {'叫', '叫做', '名称为', '名为'}.contains(raw) ||
                _delimiter.hasMatch(raw) ||
                _actionWord.hasMatch(raw) ||
                RegExp(r'[:：=]|还是').hasMatch(raw)))) {
      return const AgentParseResult.unsupported('请明确歌单名称，必要时用引号标出名称。');
    }
    if (selection == null)
      return AgentParseResult(AgentIntent(action, playlistName: value));
    return _select(words, action, selection, playlistName: value);
  }

  AgentParseResult _select(
      _QuotedWords words, AgentAction action, String source,
      {String? playlistName}) {
    var rest = source.trim();
    final reader = _QueryReader(resumable: action == AgentAction.continueVideo);
    // A comma may introduce a single explicit sort, never a second action.
    final trailingSort = _trailingSort.firstMatch(rest);
    if (trailingSort != null) {
      final clause = trailingSort[1]!;
      final sort = _sortPrefix(clause);
      if (sort == null || sort.$1.end != clause.length) return _unsupported;
      reader.sort = sort.$2;
      rest = rest.substring(0, trailingSort.start).trim();
    }
    if (_delimiter.hasMatch(rest)) return _unsupported;
    if (action != AgentAction.search &&
        !reader.resumable &&
        reader.sort == null &&
        _onlyMedia.hasMatch(rest)) {
      return const AgentParseResult.unsupported('请指定媒体名称、数量或更具体的筛选条件。');
    }
    if (rest.isEmpty && !reader.resumable)
      return const AgentParseResult.unsupported('请指定媒体名称或筛选条件。');

    final failure = _readSelection(words, action, rest, reader);
    if (failure != null) return failure;
    final query = reader.build();
    if (query._conflict case final message?) {
      return AgentParseResult.unsupported(message);
    }
    if (action != AgentAction.search && query.hasTitleAndQuantity) {
      return const AgentParseResult.unsupported('按标题操作时请省略数量，以便选择同名媒体。');
    }
    return AgentParseResult(AgentIntent(action,
        query: query,
        playlistName: playlistName,
        playSelection: action == AgentAction.play &&
            query.title == null &&
            query.limit != 1));
  }

  AgentParseResult? _readSelection(_QuotedWords words, AgentAction action,
      String source, _QueryReader reader,
      {bool refining = false}) {
    var rest = source;
    final unclear = refining ? _unclearRefinement : _unsupported;
    // Each prefix is a supported qualifier. Any remainder must name one target.
    while (rest.isNotEmpty) {
      final field = _field.firstMatch(rest);
      final sort = _sortPrefix(rest);
      final duration = _duration.firstMatch(rest);
      final playCount = _playCount.firstMatch(rest);
      final limit = _limit.firstMatch(rest);
      final favorite = _favoritePrefix(rest);
      final unplayed = _unplayed.firstMatch(rest);
      final noun = _noun.firstMatch(rest);
      final int end;
      if (field != null) {
        final raw = field[2]!;
        final value = words.literal(raw);
        if (value == null ||
            (!words.isQuoted(raw) && _actionWord.hasMatch(raw))) return unclear;
        if (!words.isQuoted(raw) && _unknown.hasMatch(raw))
          return _unknownMetadata;
        if (!reader.setField(field[1]!, value)) {
          return AgentParseResult.unsupported(
              '「${field[1]}」或媒体类型条件冲突。请在同一轮指令中各指定一个值。');
        }
        end = field.end;
      } else if (sort != null) {
        if (reader.sort != null && reader.sort != sort.$2) {
          return const AgentParseResult.unsupported('排序条件冲突，请只指定一种排序方式。');
        }
        reader.sort = sort.$2;
        end = sort.$1.end;
      } else if (duration != null) {
        if (!reader.addDuration(duration)) {
          return const AgentParseResult.unsupported(
              '请明确有效的时长，每轮最多指定一个下限和一个上限。');
        }
        end = duration.end;
      } else if (playCount != null) {
        if (!reader.addPlayCount(playCount)) {
          return const AgentParseResult.unsupported(
              '请明确有效的播放次数，每轮最多指定一个下限和一个上限。');
        }
        end = playCount.end;
      } else if (limit != null) {
        if (reader.limit != null) return _duplicateLimit;
        final amount = _parseNumber(limit[1]!);
        if (!_validLimit(amount)) return _invalidLimit;
        // Quantity classifiers in follow-ups preserve the previous media type.
        if (!refining && !reader.setKind(_kind(limit[2]!)))
          return _conflictingKind;
        reader.limit = amount;
        end = limit.end;
      } else if (favorite != null) {
        if (reader.favoriteFilter != null &&
            reader.favoriteFilter != favorite.$2) {
          return const AgentParseResult.unsupported('收藏条件冲突，请只指定一种收藏状态。');
        }
        reader.favoriteFilter = favorite.$2;
        end = favorite.$1.end;
      } else if (unplayed != null) {
        reader.unplayedOnly = true;
        end = unplayed.end;
      } else if (noun != null &&
          _qualifierOrEnd(rest.substring(noun.end).trim())) {
        if (!reader.setKind(_kind(noun[1]!))) return _conflictingKind;
        reader.sawNoun = true;
        end = noun.end;
      } else {
        break;
      }
      rest = rest.substring(end).trim();
    }
    if (rest.isNotEmpty &&
        !_target(words, action, rest, reader, allowBareTarget: !refining)) {
      return _unknown.hasMatch(rest) ? _unknownMetadata : unclear;
    }
    return null;
  }

  bool _target(
      _QuotedWords words, AgentAction action, String rest, _QueryReader reader,
      {required bool allowBareTarget}) {
    final qualifiedTitle = _qualifiedTitle.firstMatch(rest);
    if (qualifiedTitle != null) {
      return reader.setKind(_kind(qualifiedTitle[2]!)) &&
          reader.setField('标题', words.literal(qualifiedTitle[1]!)!);
    }
    if (words.isQuoted(rest)) {
      return reader.setField('标题', words.literal(rest)!);
    }
    if (_actionWord.hasMatch(rest) ||
        _unknown.hasMatch(rest) ||
        RegExp(r'[:：=]|的(?:歌曲|歌|视频).+|(?:先|再)来|之[前后]|\d+\s*(?:小时|分钟|秒)')
            .hasMatch(rest)) return false;
    final collection = _collectionPhrase.firstMatch(rest);
    if (collection != null) {
      final name = words.literal(collection[2]!.trim());
      return name != null &&
          name.isNotEmpty &&
          reader.setKind(_kind(collection[3]!)) &&
          reader.setField(collection[1]!, name);
    }
    final album = _albumPhrase.firstMatch(rest);
    if (album != null) {
      final name = words.literal(album[1]!.trim());
      return name != null &&
          name.isNotEmpty &&
          reader.setKind(_kind(album[2]!)) &&
          reader.setField('专辑', name);
    }
    final artist = _artistPhrase.firstMatch(rest);
    if (artist != null) {
      final raw = artist[1]!.trim();
      final name = words.literal(raw);
      return name != null &&
          name.isNotEmpty &&
          (words.isQuoted(raw) || !_ambiguousArtist.hasMatch(raw)) &&
          reader.setKind(MediaKind.audio) &&
          reader.setField('艺术家', name);
    }
    if (!allowBareTarget ||
        reader.hasQualifier ||
        words.literal(rest) == null) {
      return false;
    }
    if (action == AgentAction.search) return reader.setField('关键词', rest);
    return reader.setField('标题', rest);
  }

  static bool _qualifierOrEnd(String text) =>
      text.isEmpty ||
      _field.hasMatch(text) ||
      _sortPrefix(text) != null ||
      _duration.hasMatch(text) ||
      _playCount.hasMatch(text) ||
      _limit.hasMatch(text) ||
      _favoritePrefix(text) != null ||
      _unplayed.hasMatch(text);

  static (RegExpMatch, AgentFavoriteFilter)? _favoritePrefix(String text) {
    if (_anyFavorite.firstMatch(text) case final match?) {
      return (match, AgentFavoriteFilter.any);
    }
    if (_notFavorite.firstMatch(text) case final match?) {
      return (match, AgentFavoriteFilter.notFavorite);
    }
    if (_favorites.firstMatch(text) case final match?) {
      return (match, AgentFavoriteFilter.favorite);
    }
    return null;
  }

  static (RegExpMatch, AgentQuerySort)? _sortPrefix(String value) {
    for (final (pattern, sort) in _sorts) {
      final match = pattern.firstMatch(value);
      if (match != null) return (match, sort);
    }
    return null;
  }

  static MediaKind? _kind(String value) => switch (value) {
        '歌' || '歌曲' || '音乐' || '音频' || '首' => MediaKind.audio,
        '视频' || '电影' || '部' => MediaKind.video,
        _ => null,
      };
  static bool _validLimit(int? value) =>
      value != null && value >= 1 && value <= AgentQuery.maxResults;
  static const _invalidLimit =
      AgentParseResult.unsupported('请输入 1 到 50 之间的数量。');
  static const _duplicateLimit =
      AgentParseResult.unsupported('数量条件冲突，请只指定一个上限。');
  static const _conflictingKind =
      AgentParseResult.unsupported('媒体类型条件冲突，请只指定歌曲或视频。');
  static const _unknownMetadata =
      AgentParseResult.unsupported('本地媒体库暂不能按曲风、语种、性别或心情筛选。请改用艺术家、专辑、文件夹或时长。');
  static const _unclearRefinement = AgentParseResult.unsupported(
      '无法确定要调整的条件。请用逗号分隔，试试「只保留收藏的，最多 5 首」或「只看时长超过 5 分钟的」。');
  static const _unsupported =
      AgentParseResult.unsupported('暂不支持这条指令。请一次指定一个动作，并使用明确的本地筛选条件。');
}

class _QueryReader {
  _QueryReader({required this.resumable})
      : kind = resumable ? MediaKind.video : null;
  final bool resumable;
  final fields = <String, String>{};
  MediaKind? kind;
  AgentFavoriteFilter? favoriteFilter;
  bool unplayedOnly = false;
  int? minimumPlayCount, maximumPlayCount;
  Duration? minimumDuration, maximumDuration;
  bool minimumDurationInclusive = true;
  bool maximumDurationInclusive = true;
  bool sawNoun = false;
  AgentQuerySort? sort;
  int? limit;

  bool get hasQualifier =>
      fields.isNotEmpty ||
      favoriteFilter != null ||
      unplayedOnly ||
      minimumPlayCount != null ||
      maximumPlayCount != null ||
      minimumDuration != null ||
      maximumDuration != null ||
      sawNoun ||
      sort != null ||
      limit != null;

  bool addPlayCount(RegExpMatch match) {
    final amount = _parseNumber((match[2] ?? match[3])!);
    if (amount == null || amount > 1000000000) return false;
    final (minimum, maximum) = switch (match[1] ?? match[4]) {
      '超过' || '大于' || '长于' || '多于' || '>' => (amount + 1, null),
      '大于等于' || '至少' || '不低于' || '不少于' || '以上' || '>=' || '≥' => (amount, null),
      '短于' || '少于' || '小于' || '低于' || '<' => (null, amount - 1),
      '小于等于' || '至多' || '不超过' || '不高于' || '以下' || '<=' || '≤' => (null, amount),
      '为' || '是' || '=' => (amount, amount),
      _ => (null, null),
    };
    if (minimum == null && maximum == null) return false;
    if (minimum != null && minimumPlayCount != null) return false;
    if (maximum != null && maximumPlayCount != null) return false;
    minimumPlayCount ??= minimum;
    maximumPlayCount ??= maximum;
    return true;
  }

  bool setKind(MediaKind? value) {
    if (value == null) return true;
    if (kind != null && kind != value) return false;
    kind = value;
    return true;
  }

  bool setField(String field, String value) {
    if (field == '歌名' && !setKind(MediaKind.audio)) return false;
    if (field == '片名' && !setKind(MediaKind.video)) return false;
    final key = switch (field) {
      '歌名' || '片名' => '标题',
      '歌手' => '艺术家',
      '目录' => '文件夹',
      _ => field,
    };
    if (fields.containsKey(key)) return false;
    fields[key] = value;
    return true;
  }

  bool addDuration(RegExpMatch match) {
    final amount = _parseNumber((match[2] ?? match[4])!);
    if (amount == null || amount > 100000) return false;
    final duration = switch (match[3] ?? match[5]) {
      '小时' => Duration(hours: amount),
      '分钟' || '分' => Duration(minutes: amount),
      _ => Duration(seconds: amount),
    };
    switch (match[1] ?? match[6]) {
      case '超过' || '大于' || '长于' || '多于' || '>':
        if (minimumDuration != null) return false;
        minimumDuration = duration;
        minimumDurationInclusive = false;
      case '至少' || '大于等于' || '不低于' || '不少于' || '以上' || '>=' || '≥':
        if (minimumDuration != null) return false;
        minimumDuration = duration;
      case '短于' || '少于' || '小于' || '低于' || '<':
        if (maximumDuration != null) return false;
        maximumDuration = duration;
        maximumDurationInclusive = false;
      case '至多' || '小于等于' || '不超过' || '不高于' || '以下' || '<=' || '≤':
        if (maximumDuration != null) return false;
        maximumDuration = duration;
      default:
        return false;
    }
    return true;
  }

  AgentQuery build({AgentQuery? previousQuery}) {
    final base = previousQuery ?? const AgentQuery();
    return AgentQuery(
      keyword: fields['关键词'] ?? base.keyword,
      title: fields['标题'] ?? base.title,
      kind: kind ?? base.kind,
      artist: fields['艺术家'] ?? base.artist,
      album: fields['专辑'] ?? base.album,
      folder: fields['文件夹'] ?? base.folder,
      favoriteFilter: favoriteFilter ?? base.favoriteFilter,
      unplayedOnly: unplayedOnly || base.unplayedOnly,
      minimumPlayCount: minimumPlayCount ?? base.minimumPlayCount,
      maximumPlayCount: maximumPlayCount ?? base.maximumPlayCount,
      minimumDuration: minimumDuration ?? base.minimumDuration,
      maximumDuration: maximumDuration ?? base.maximumDuration,
      minimumDurationInclusive: minimumDuration == null
          ? base.minimumDurationInclusive
          : minimumDurationInclusive,
      maximumDurationInclusive: maximumDuration == null
          ? base.maximumDurationInclusive
          : maximumDurationInclusive,
      resumableOnly: resumable || base.resumableOnly,
      sort: sort ?? base.sort,
      limit: limit ?? base.limit,
      hasExplicitLimit: limit != null || base.hasExplicitLimit,
    );
  }
}

/// Quote tokens preserve names as data when they resemble instructions.
class _QuotedWords {
  _QuotedWords(this.command, this._values);
  static final _groups =
      RegExp(r'《([^《》]+)》|「([^「」]+)」|“([^“”]+)”|"([^"\r\n]+)"');
  static final _leftovers = RegExp(r'[《》「」“”"]');
  static final _token = RegExp(r'^\uE000([0-9]+)\uE001$');
  static final _tokenChars = RegExp(r'[\uE000\uE001]');
  final String command;
  final List<String> _values;

  static _QuotedWords? tryParse(String text) {
    if (_tokenChars.hasMatch(text)) return null;
    final values = <String>[];
    final command = text.replaceAllMapped(_groups, (match) {
      values.add((match[1] ?? match[2] ?? match[3] ?? match[4])!.trim());
      return '\uE000${values.length - 1}\uE001';
    });
    if (_leftovers.hasMatch(command) || values.any((value) => value.isEmpty))
      return null;
    final normalized =
        String.fromCharCodes(command.runes.map((rune) => switch (rune) {
              >= 0xff10 && <= 0xff19 => rune - 0xfee0,
              0xff1c || 0xff1d || 0xff1e => rune - 0xfee0,
              0x3000 => 0x20,
              _ => rune,
            }));
    return _QuotedWords(normalized, values);
  }

  bool isQuoted(String value) => _token.hasMatch(value);
  String? literal(String value) {
    final token = _token.firstMatch(value);
    if (token != null) return _values[int.parse(token[1]!)];
    return _tokenChars.hasMatch(value) ? null : value;
  }
}

int? _parseNumber(String value) {
  final arabic = int.tryParse(value);
  if (arabic != null && arabic >= 0) return arabic;
  const digits = {
    '零': 0,
    '〇': 0,
    '一': 1,
    '二': 2,
    '两': 2,
    '三': 3,
    '四': 4,
    '五': 5,
    '六': 6,
    '七': 7,
    '八': 8,
    '九': 9
  };
  final digit = digits[value];
  if (digit != null) return digit;
  final match = RegExp(r'^([一二两三四五六七八九])?十([一二三四五六七八九])?$').firstMatch(value);
  return match == null
      ? null
      : (digits[match[1]] ?? 1) * 10 + (digits[match[2]] ?? 0);
}
