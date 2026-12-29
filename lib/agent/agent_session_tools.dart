part of 'agent_session.dart';

/// 工具定义、参数和入口集中登记；实际业务仍由状态域命令执行。
extension _AgentToolRegistration on AgentSession {
  /// 登记智能体可用的工具。
  ///
  /// 只读工具在循环里自动执行，用来在回答前查看媒体库；有副作用的动作
  /// 只登记定义，不能凭模型回复直接执行写入。
  AgentToolRegistry _buildTools() {
    final registry = AgentToolRegistry();
    registry.register(AgentToolSpec(
      name: 'search_library',
      description: '按歌名、歌手、专辑或关键词查找媒体库，可按最近播放历史筛选排序，返回匹配数量和前几条摘要。只读。',
      risk: AgentToolRisk.readOnly,
      params: const <AgentParam>[
        AgentParam(name: 'keyword', maxLength: 60),
        AgentParam(name: 'title', maxLength: 60),
        AgentParam(name: 'artist', maxLength: 60),
        AgentParam(name: 'album', maxLength: 60),
        AgentParam(
          name: 'kind',
          type: AgentParamType.enumeration,
          values: <String>['audio', 'video'],
        ),
        AgentParam(
          name: 'limit',
          type: AgentParamType.integer,
          minimum: 1,
          maximum: 20,
        ),
        AgentParam(
          name: 'sort',
          type: AgentParamType.enumeration,
          values: <String>[
            'recent',
            'mostPlayed',
            'leastPlayed',
            'recentlyPlayed',
            'library',
          ],
        ),
      ],
      execute: _searchLibraryTool,
    ));
    registry.register(AgentToolSpec(
      name: 'library_info',
      description: '查看媒体库规模、歌单名称、当前播放和睡眠定时。只读。',
      risk: AgentToolRisk.readOnly,
      execute: _libraryInfoTool,
    ));
    registry.register(AgentToolSpec(
      name: 'list_download_tasks',
      description: '查看下载任务的状态、进度和任务 ID。只读；取消或重试前先查询确认目标任务。',
      risk: AgentToolRisk.readOnly,
      execute: _listDownloadTasksTool,
    ));

    const titleArtist = <AgentParam>[
      AgentParam(name: 'title', maxLength: 60),
      AgentParam(name: 'artist', maxLength: 60),
    ];
    void sideEffect(
      String name,
      String description,
      Future<AgentReply> Function(Map<String, Object?> args) body, {
      List<AgentParam> params = const <AgentParam>[],
    }) {
      registry.register(AgentToolSpec(
        name: name,
        description: description,
        risk: AgentToolRisk.sideEffect,
        params: params,
        execute: (args) async => AgentToolResult.ok(
          const <String, Object?>{},
          payload: await body(args),
        ),
      ));
    }

    sideEffect('retry_local_storage', '重试读取本机资料，不从备份覆盖。', (_) async {
      await _state.retryLocalStorage();
      return AgentReply(_state.storageReadWarning ?? '已重新读取本机状态。');
    });
    sideEffect('retry_download_archive', '重试读取或保存下载记录，不下载媒体。', (_) async {
      await _state.retryDownloadArchive();
      return AgentReply(_state.downloadArchiveWarning ?? '下载记录已恢复正常。');
    });
    sideEffect(
      'clear_playback_history',
      '清空最近播放历史，不清除播放次数和媒体文件。',
      (_) async => AgentReply((await _state.clearPlaybackHistory()).message),
    );
    sideEffect(
      'cancel_download_task',
      '按任务 ID 取消正在执行的下载；结束后不会覆盖迟到进度。',
      (args) async {
        final result = _state.cancelDownloadTask(args['taskId'] as String);
        return AgentReply(result.message);
      },
      params: const <AgentParam>[
        AgentParam(name: 'taskId', required: true, maxLength: 100),
      ],
    );
    sideEffect(
      'retry_download_task',
      '按任务 ID 重试失败、中断或已取消的下载；不会重复执行仍在运行的任务。',
      (args) async {
        final result = await _state.retryDownloadTask(args['taskId'] as String);
        return AgentReply(result.message);
      },
      params: const <AgentParam>[
        AgentParam(name: 'taskId', required: true, maxLength: 100),
      ],
    );
    sideEffect(
      'clear_finished_downloads',
      '清理全部已完成下载记录，不删除对应媒体文件，也不影响进行中或失败任务。',
      (args) async =>
          AgentReply((await _state.clearFinishedDownloads()).message),
    );
    sideEffect(
      'sleep_timer',
      '设置或取消睡眠定时（按分钟、小时或首数）。',
      (args) async => _runSleepTimerTool(args),
      params: const <AgentParam>[
        AgentParam(
            name: 'minutes',
            type: AgentParamType.integer,
            minimum: 1,
            maximum: 1440),
        AgentParam(
            name: 'hours',
            type: AgentParamType.integer,
            minimum: 1,
            maximum: 24),
        AgentParam(
            name: 'songs',
            type: AgentParamType.integer,
            minimum: 1,
            maximum: sleepTimerMaxSongs),
        AgentParam(name: 'cancel', type: AgentParamType.boolean),
        AgentParam(name: 'finishCurrentSong', type: AgentParamType.boolean),
      ],
    );
    sideEffect(
      'app_version',
      '回答忆光当前版本。',
      (args) async => AgentReply(await _state.describeCurrentVersion()),
    );
    sideEffect(
      'upgrade_app',
      '检查并安装最新版本。',
      (args) async => AgentReply(await _state.upgradeToLatest()),
    );
    sideEffect(
      'change_cover',
      '给一首歌换一张专辑封面。',
      (args) async {
        final target = _toolTarget(args);
        if (target == null) {
          return const AgentReply('想换哪首歌的封面？先播放它，或说出歌名。');
        }
        return AgentReply(await _state.changeArtwork(target.id));
      },
      params: titleArtist,
    );
    sideEffect(
      'lyrics_script',
      '把一首歌的歌词换成繁体或简体。',
      (args) async {
        final target = _toolTarget(args);
        if (target == null) {
          return const AgentReply('想换哪首歌的歌词？先播放它，或说出歌名。');
        }
        return AgentReply(await _state.swapOnlineLyrics(target.id,
            traditional: args['traditional'] != false));
      },
      params: const <AgentParam>[
        AgentParam(name: 'title', maxLength: 60),
        AgentParam(name: 'artist', maxLength: 60),
        AgentParam(name: 'traditional', type: AgentParamType.boolean),
      ],
    );
    sideEffect(
      'calibrate_lyrics',
      '打开一首歌的歌词校正。',
      (args) async {
        final target = _toolTarget(args);
        if (target == null) {
          return const AgentReply('想校正哪首歌的歌词？先播放它，或说出歌名。');
        }
        return _calibrateBoundLyrics(target);
      },
      params: titleArtist,
    );
    sideEffect(
      'find_mv',
      '查询一首歌有没有 MV。',
      (args) async {
        final target = _toolTarget(args);
        if (target == null) {
          return const AgentReply('想查哪首歌的 MV？先播放它，或说出歌名。');
        }
        return await findMv('', target: target) ??
            const AgentReply('查不到这首的 MV。');
      },
      params: titleArtist,
    );
    sideEffect(
      'download_mv',
      '下载一首歌的 MV 并关联到歌曲。',
      (args) async {
        final target = _toolTarget(args);
        if (target == null) {
          return const AgentReply('想下载哪首歌的 MV？先播放它，或说出歌名。');
        }
        return AgentReply(await _state.downloadMv(target));
      },
      params: titleArtist,
    );
    sideEffect(
      'play_mv',
      '播放一首歌的 MV。',
      (args) async {
        final target = _toolTarget(args);
        if (target == null) {
          return const AgentReply('想播放哪首歌的 MV？先播放它，或说出歌名。');
        }
        return _playBoundMv(target);
      },
      params: titleArtist,
    );
    sideEffect(
      'batch_download_mv',
      '批量下载多首歌的 MV。scope 可选 queue / recent / favorites / library。',
      (args) async {
        final songs = args['_songs'] as List<MediaItem>? ?? const [];
        if (songs.isEmpty) {
          return const AgentReply('这些歌都已经有 MV 了，没有需要下载的。');
        }
        final summary = await _state.findMvForSongs(songs,
            onProgress: args['_progress'] as void Function(String)?);
        return AgentReply(summary);
      },
      params: const <AgentParam>[
        AgentParam(
          name: 'scope',
          type: AgentParamType.enumeration,
          values: <String>['queue', 'recent', 'favorites', 'library'],
        ),
        AgentParam(
          name: 'limit',
          type: AgentParamType.integer,
          minimum: 1,
          maximum: 8,
        ),
      ],
    );
    sideEffect(
      'search_device_files',
      '在设备上按关键词搜索音频或视频文件，返回路径与是否已入库。',
      (args) async {
        final keyword = '${args['keyword'] ?? ''}'.trim();
        if (keyword.isEmpty) return const AgentReply('要搜什么文件？给个关键词。');
        return searchDeviceFilesByKeyword(keyword);
      },
      params: const <AgentParam>[
        AgentParam(name: 'keyword', required: true, maxLength: 40),
      ],
    );
    sideEffect(
      'upgrade_mv_quality',
      '把已下载的 MV 换成更清晰的版本。',
      (args) async {
        final target = _toolTarget(args);
        if (target == null) {
          return const AgentReply('要换哪首歌的 MV？先播放它，或说出歌名。');
        }
        return AgentReply(await _state.upgradeMv(target));
      },
      params: titleArtist,
    );
    return registry;
  }

  Future<AgentToolResult> _searchLibraryTool(Map<String, Object?> args) async {
    final kind = switch (args['kind']) {
      'audio' => MediaKind.audio,
      'video' => MediaKind.video,
      _ => null,
    };
    final query = AgentQuery(
      keyword: args['keyword'] as String?,
      title: args['title'] as String?,
      artist: args['artist'] as String?,
      album: args['album'] as String?,
      kind: kind,
      limit: (args['limit'] as int?) ?? 10,
      sort: switch ('${args['sort'] ?? ''}') {
        'recent' => AgentQuerySort.recentlyAdded,
        'mostPlayed' => AgentQuerySort.mostPlayed,
        'leastPlayed' => AgentQuerySort.leastPlayed,
        'recentlyPlayed' => AgentQuerySort.recentlyPlayed,
        _ => AgentQuerySort.libraryOrder,
      },
    );
    final items = query.apply(_state.audioItems.followedBy(_state.videoItems),
        resumePosition: _state.resumePositionFor,
        playbackHistory: _state.playbackHistoryIds);
    return AgentToolResult.ok(<String, Object?>{
      'total': items.length,
      'items': <Map<String, Object?>>[
        for (final item in items.take(8))
          <String, Object?>{
            'title': item.title,
            'artist': item.artist,
            'album': item.album,
            'kind': item.kind.name,
            'minutes': (item.duration.inSeconds / 60).round(),
            'favorite': item.isFavorite,
            'playCount': item.playCount,
            'hasMv': (item.mvVideoId ?? '').isNotEmpty,
            'available': AgentSession.isAvailable(item),
          },
      ],
    });
  }

  Future<AgentToolResult> _libraryInfoTool(Map<String, Object?> args) async {
    final current = _state.currentItem;
    return AgentToolResult.ok(<String, Object?>{
      'audioCount': _state.audioItems.length,
      'videoCount': _state.videoItems.length,
      'playlists': <Map<String, Object?>>[
        for (final playlist in _state.playlists)
          <String, Object?>{
            'name': playlist.name,
            'count': playlist.mediaIds.length,
          },
      ],
      'nowPlaying': current == null
          ? null
          : <String, Object?>{
              'title': current.title,
              'artist': current.artist,
              'kind': current.kind.name,
              'playing': _state.isPlaying,
            },
      if (_state.sleepTimerActive) 'sleepTimer': _state.sleepTimerLabel,
    });
  }

  Future<AgentToolResult> _listDownloadTasksTool(
      Map<String, Object?> args) async {
    final tasks = _state.downloadTasks;
    return AgentToolResult.ok(<String, Object?>{
      'total': tasks.length,
      'archiveReadable': _state.canClearFinishedDownloads,
      'tasks': <Map<String, Object?>>[
        for (final task in tasks)
          <String, Object?>{
            'taskId': task.id,
            'title': task.title,
            'kind': task.kind.name,
            'status': task.status.name,
            'received': task.received,
            'total': task.total,
            'canCancel': _state.canCancelDownload(task),
            'canRetry': _state.canRetryDownload(task),
          },
      ],
    });
  }
}
