import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:music_downloader/music_downloader.dart' show DownloadCancelled;

import '../../agent/agent_ai.dart';
import '../../agent/agent_query.dart';
import '../../agent/agent_session.dart';
import '../../app/app_state.dart';
import '../../app/theme.dart';
import '../../core/charts/chart_models.dart';
import '../../core/models/lumio_settings.dart';
import '../../core/models/media_item.dart';
import '../../platform/assistant/assistant_history_store.dart';
import '../../platform/attachments/attachment_picker.dart';
import '../../shared/widgets/content_width.dart';
import '../music/lyric_calibration_dialog.dart';
import '../music/now_playing_page.dart';
import 'home_mode_button.dart';

void openAssistant(BuildContext context, LumioAppState state) {
  final route = ModalRoute.of(context);
  if (state.settings.homeMode == HomeMode.agent &&
      route != null &&
      route.isFirst &&
      route.isCurrent) {
    state.selectSection(AppSection.home);
    return;
  }
  Navigator.of(context).push(MaterialPageRoute<void>(
    builder: (_) => ListenableBuilder(
      listenable: state,
      builder: (context, _) => AssistantPage(state: state),
    ),
  ));
}

class AssistantButton extends StatelessWidget {
  const AssistantButton({super.key, required this.state});

  final LumioAppState state;

  @override
  Widget build(BuildContext context) => IconButton(
        tooltip: '忆光助手',
        onPressed: () => openAssistant(context, state),
        icon: const Icon(Icons.auto_awesome_outlined),
      );
}

class AssistantPage extends StatefulWidget {
  const AssistantPage({super.key, required this.state, this.isHome = false});

  final LumioAppState state;
  final bool isHome;

  @override
  State<AssistantPage> createState() => _AssistantPageState();
}

class _AssistantPageState extends State<AssistantPage> {
  static const _examples = [
    (Icons.music_note_outlined, '找最近添加的 10 首歌'),
    (Icons.favorite_border_rounded, '查找收藏的歌曲'),
    (Icons.leaderboard_outlined, '看看今天的热歌榜'),
    (Icons.download_rounded, '下载 晴天 周杰伦'),
  ];

  final _input = TextEditingController();
  final _focus = FocusNode();

  /// 输入框与发送按钮共用一个点击区域：软键盘弹出时点按钮不会先被当成
  /// 「点了输入框外面」，避免收键盘导致的布局位移把这次点击吞掉。
  static const _composerGroup = Object();
  final _scroll = ScrollController();
  final _messages = <({String text, bool fromUser})>[];
  late final _session = AgentSession(widget.state);
  AgentReply? _reply;
  String _lastRequest = '';
  ({int revision, String id})? _playbackRequest;
  final _attachments = <PickedAttachment>[];
  String? _attachmentStatus;
  bool _thinking = false;
  bool _submitting = false;
  String? _operationStatus;
  int _turn = 0;
  bool _activeTurn(int turn) => mounted && _turn == turn;
  final _history = const AssistantHistoryStore();
  List<AssistantMessageRecord> _previousSession = const [];

  @override
  void initState() {
    super.initState();
    unawaited(_loadHistory());
  }

  /// 启动时把上次的会话归档，本次从空会话开始，但可以回看上次内容。
  Future<void> _loadHistory() async {
    await _history.archiveCurrent();
    final previous = await _history.loadPrevious();
    if (mounted) setState(() => _previousSession = previous);
  }

  void _persistHistory() {
    if (_messages.isEmpty) return;
    final now = DateTime.now();
    unawaited(_history.saveCurrent([
      for (final message in _messages)
        AssistantMessageRecord(
            text: message.text, fromUser: message.fromUser, at: now),
    ]));
  }

  void _showPreviousSession() {
    final records = _previousSession;
    showDialog<void>(
      context: context,
      builder: (context) {
        final theme = Theme.of(context);
        return AlertDialog(
          title: const Text('上次会话'),
          content: SizedBox(
            width: 520,
            height: 420,
            child: ListView.separated(
              itemCount: records.length,
              separatorBuilder: (_, __) => const SizedBox(height: 8),
              itemBuilder: (context, index) {
                final record = records[index];
                return Align(
                  alignment: record.fromUser
                      ? AlignmentDirectional.centerEnd
                      : AlignmentDirectional.centerStart,
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(
                      color: record.fromUser
                          ? theme.colorScheme.primaryContainer
                          : theme.colorScheme.surfaceContainerLow,
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(record.text),
                        const SizedBox(height: 4),
                        Text(
                          '${record.fromUser ? '你' : '忆光'} · '
                          '${record.at.hour.toString().padLeft(2, '0')}:'
                          '${record.at.minute.toString().padLeft(2, '0')}',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('关闭'),
            ),
          ],
        );
      },
    );
  }

  @override
  void dispose() {
    _turn++;
    _session.invalidatePending();
    _input.dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _recordReply(AgentReply reply) {
    if (_reply case final previous?) {
      _messages.add((
        text: previous.confirmationSummary ?? previous.text,
        fromUser: false
      ));
    }
    _reply = reply;
    if (_messages.length > 40) {
      _messages.removeRange(0, _messages.length - 40);
    }
  }

  void _showReply(AgentReply reply) {
    setState(() => _recordReply(reply));
    _scrollToLatest();
    _persistHistory();
  }

  void _scrollToLatest() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      _scroll.animateTo(
        _scroll.position.maxScrollExtent,
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOut,
      );
    });
  }

  /// 任何一步失败都要给用户一句话，不能点了没反应。
  Future<void> _guardSubmit(String text) async {
    if (_submitting) return;
    if (text.trim().isEmpty && _attachments.isEmpty) return;
    final turn = ++_turn;
    _submitting = true;
    try {
      await _submit(text, turn);
    } on Object catch (error) {
      if (!_activeTurn(turn)) return;
      _setThinking(false);
      _appendMessage('处理这条指令时出错：${_describeError(error)}');
    } finally {
      if (_activeTurn(turn)) {
        _submitting = false;
        if (_operationStatus != null) {
          setState(() => _operationStatus = null);
        }
      }
    }
  }

  Future<void> _submit(String text, int turn) async {
    // 主动收键盘：软键盘不挡回复，也避免它自己收起时再动一次布局。
    _focus.unfocus();
    final request = text.trim();
    if (request.isEmpty && _attachments.isEmpty) return;
    _session.invalidatePending();
    if (_attachments.isNotEmpty && await _handleAttachments(request, turn))
      return;
    if (!_activeTurn(turn) || request.isEmpty) return;
    // 先交给模型：理解不了再退回关键词分支。
    final client = widget.state.aiClient;
    if (client != null) {
      _setThinking(true);
      // 发送后立即清空，避免输入框还留着文字让人以为没发出去。
      _input.clear();
      AgentModelResult result;
      try {
        result = await _session.runAi(request, client);
      } finally {
        // 模型层抛异常时也要收起等待状态，不能让按钮一直卡在「正在处理」。
        if (_activeTurn(turn)) _setThinking(false);
      }
      if (!_activeTurn(turn)) return;
      if (result case AgentModelReply(:final reply)) {
        await _commitReply(request, reply);
        return;
      }
    } else if (mounted) {
      setState(() => _operationStatus = '正在理解你的指令…');
    }
    final deviceReply = await _session.searchDeviceFiles(request);
    if (!_activeTurn(turn)) return;
    if (deviceReply != null) {
      _appendLocalReply(request, deviceReply);
      return;
    }
    final scriptReply = await _session.convertLyricsScript(request);
    if (!_activeTurn(turn)) return;
    if (scriptReply != null) {
      _appendLocalReply(request, scriptReply);
      return;
    }
    final timerReply = await _session.sleepTimer(request);
    if (!_activeTurn(turn)) return;
    if (timerReply != null) {
      _appendLocalReply(request, timerReply);
      return;
    }
    final appUpdateReply = await _session.upgradeApp(request);
    if (!_activeTurn(turn)) return;
    if (appUpdateReply != null) {
      _appendLocalReply(request, appUpdateReply);
      return;
    }
    final versionReply = await _session.currentVersion(request);
    if (!_activeTurn(turn)) return;
    if (versionReply != null) {
      _appendLocalReply(request, versionReply);
      return;
    }
    final coverReply = await _session.changeCover(request);
    if (!_activeTurn(turn)) return;
    if (coverReply != null) {
      _appendLocalReply(request, coverReply);
      return;
    }
    final batchSongs = _session.batchMvSongs(request);
    if (batchSongs != null) {
      await _commitReply(request, _session.previewBatchMv(batchSongs));
      return;
    }
    final backReply = _session.backToSong(request);
    if (backReply != null) {
      _appendLocalReply(request, backReply);
      return;
    }
    final upgradeReply = await _session.upgradeMv(request);
    if (!_activeTurn(turn)) return;
    if (upgradeReply != null) {
      _appendLocalReply(request, upgradeReply);
      return;
    }
    final downloadMvReply = await _session.downloadMv(request);
    if (!_activeTurn(turn)) return;
    if (downloadMvReply != null) {
      _appendLocalReply(request, downloadMvReply);
      return;
    }
    final playMvReply = _session.playMv(request);
    if (playMvReply != null) {
      _appendLocalReply(request, playMvReply);
      return;
    }
    final mvReply = await _session.findMv(request);
    if (!_activeTurn(turn)) return;
    if (mvReply != null) {
      _appendLocalReply(request, mvReply);
      return;
    }
    final calibrateReply = await _session.calibrateLyrics(request);
    if (!_activeTurn(turn)) return;
    if (calibrateReply != null) {
      await _commitReply(request, calibrateReply);
      return;
    }
    final reply = _session.submit(request);
    if (!_activeTurn(turn)) return;
    await _commitReply(request, reply);
    if (!_activeTurn(turn)) return;
    if (client == null && reply.text.startsWith('暂不支持')) {
      _appendMessage('当前没有接入大模型，只能用固定句式。到「设置 → 智能辅助」配置模型后，'
          '可以说得更随意，例如「把这首歌的 MV 换成更清晰的」。');
    }
  }

  /// 统一的落盘动作：写入对话、清空输入、执行附带动作。
  /// 模型首轮可能要等十几秒，先给一条占位消息，避免用户以为没反应而重复发送。
  static const _thinkingText = '正在理解你的指令…';

  void _setThinking(bool value) {
    if (!mounted || _thinking == value) return;
    setState(() {
      _thinking = value;
      if (value) {
        if (_messages.isNotEmpty && _messages.last.text == _thinkingText)
          return;
        _messages.add((text: _thinkingText, fromUser: false));
      } else if (_messages.isNotEmpty && _messages.last.text == _thinkingText) {
        _messages.removeLast();
      }
    });
    if (value) _scrollToLatest();
  }

  Future<void> _commitReply(String request, AgentReply reply) async {
    if (!mounted) return;
    setState(() {
      _recordReply(reply);
      _messages.add((text: request, fromUser: true));
      _lastRequest = request;
      _input.clear();
      _playbackRequest = null;
    });
    _focus.unfocus();
    _scrollToLatest();
    _persistHistory();
    if (reply.sideAction case final side?) await _runSideAction(side);
  }

  /// 执行助手解析出的一次性动作：打开榜单、在线下载。
  /// 处理输入框里的附件：图片设封面或问模型，歌词应用到当前歌曲，媒体入库。
  Future<bool> _handleAttachments(String request, int turn) async {
    final state = widget.state;
    final attachments = List<PickedAttachment>.of(_attachments);
    final lines = <String>[];
    final asksCover = request.contains('封面');
    final images = <PickedAttachment>[];
    setState(() => _attachmentStatus = '正在处理附件…');
    try {
      for (final attachment in attachments) {
        if (!_activeTurn(turn)) return true;
        if (attachment.error case final error?) {
          lines.add('${attachment.name}：$error');
          continue;
        }
        switch (attachment.kind) {
          case AttachmentKind.lyrics:
            final bytes = attachment.bytes;
            final item = state.currentItem;
            if (item == null) {
              lines.add('${attachment.name}：当前没有正在播放的歌曲，先播放一首再导入歌词。');
            } else if (bytes == null) {
              lines.add('${attachment.name}：没有读到文件内容。');
            } else {
              final result = await state.importOnlineLyrics(
                mediaId: item.id,
                lyricsText: utf8.decode(bytes, allowMalformed: true),
              );
              lines.add(result.message);
            }
          case AttachmentKind.media:
            final path = attachment.path;
            if (path == null || attachment.duration <= Duration.zero) {
              lines.add('${attachment.name}：无法读取音视频时长，换一个文件试试。');
              break;
            }
            try {
              final item = await state.importOnlineAudio(
                source: File(path),
                gequbaoId: 'upload',
                title: _titleFromName(attachment.name),
                artist: '未知艺术家',
                extension: attachment.extension,
                duration: attachment.duration,
                folder: '本地导入',
              );
              lines.add('已加入音乐库：${item.title}');
            } on Object catch (error) {
              lines.add('${attachment.name}：导入失败，${_describeError(error)}');
            }
          case AttachmentKind.image:
            final bytes = attachment.bytes;
            if (bytes == null) {
              lines.add('${attachment.name}：没有读到图片内容。');
            } else if (asksCover) {
              final item = state.currentItem;
              if (item == null) {
                lines.add('${attachment.name}：当前没有正在播放的歌曲，先播放一首再设封面。');
              } else {
                lines.add(await state.applyCustomArtwork(item.id, bytes));
              }
            } else {
              images.add(attachment);
            }
        }
      }
      if (images.isNotEmpty) {
        final client = state.aiClient;
        if (client == null) {
          lines.add('未接入模型，图片暂时只能设为封面：可以说「用这张图做封面」。');
        } else {
          for (final image in images) {
            if (!_activeTurn(turn)) return true;
            final answer = await client.describeImage(
              request.isEmpty ? '请描述这张图片，并说明它和音乐是否有关。' : request,
              image.bytes!,
              mime: _imageMime(image),
            );
            lines.add(answer ?? '模型没有返回结果，可能不支持图片输入。');
          }
        }
      }
    } finally {
      if (_activeTurn(turn)) setState(() => _attachmentStatus = null);
    }
    if (!_activeTurn(turn)) return true;
    setState(() {
      _messages
          .add((text: request.isEmpty ? '（上传了附件）' : request, fromUser: true));
      for (final line in lines) {
        _messages.add((text: line, fromUser: false));
      }
      _attachments.clear();
      _input.clear();
      _reply = null;
    });
    _scrollToLatest();
    _persistHistory();
    return true;
  }

  String _titleFromName(String name) {
    final dot = name.lastIndexOf('.');
    final stem = dot > 0 ? name.substring(0, dot) : name;
    return stem.trim().isEmpty ? '导入的媒体' : stem.trim();
  }

  String _imageMime(PickedAttachment attachment) =>
      switch (attachment.extension) {
        'jpg' || 'jpeg' => 'image/jpeg',
        'webp' => 'image/webp',
        'gif' => 'image/gif',
        _ => 'image/png',
      };

  String _describeError(Object error) => switch (error) {
        DownloadCancelled() => '已取消下载。',
        FormatException(:final message) => message,
        StateError(:final message) => message,
        _ => '$error',
      };

  Future<void> _showAttachMenu() async {
    if (!AttachmentPicker.supported) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('当前平台暂不支持选择附件。')));
      return;
    }
    final imagesOnly = await showModalBottomSheet<bool>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.image_outlined),
              title: const Text('选择图片'),
              subtitle: const Text('设为当前歌曲封面，或交给模型识别'),
              onTap: () => Navigator.pop(context, true),
            ),
            ListTile(
              leading: const Icon(Icons.attach_file_rounded),
              title: const Text('选择文件'),
              subtitle: const Text('LRC/TXT 歌词、音频或视频'),
              onTap: () => Navigator.pop(context, false),
            ),
          ],
        ),
      ),
    );
    if (imagesOnly == null || !mounted) return;
    await _pickAttachments(imagesOnly: imagesOnly);
  }

  Future<void> _pickAttachments({required bool imagesOnly}) async {
    try {
      final picked = await AttachmentPicker.pick(imagesOnly: imagesOnly);
      if (!mounted || picked.isEmpty) return;
      setState(() {
        for (final attachment in picked) {
          if (_attachments.length >= 6) break;
          _attachments.add(attachment);
        }
      });
    } on Object catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('选择附件失败：${_describeError(error)}')));
    }
  }

  Future<void> _runSideAction(AgentSideAction action) async {
    final state = widget.state;
    switch (action) {
      case AgentOpenCharts(:final kind):
        if (!widget.isHome && mounted) {
          await Navigator.of(context).maybePop();
        }
        state.openCharts(switch (kind) {
          ChartKindFilter.hot => ChartKind.hot,
          ChartKindFilter.fresh => ChartKind.fresh,
          ChartKindFilter.rising => ChartKind.rising,
          null => null,
        });
      case AgentCalibrateLyrics(:final mediaId, :final title):
        final item = state.mediaForId(mediaId);
        if (item == null) {
          _appendMessage('《$title》已不在音乐库，无法校正。');
          return;
        }
        if (!widget.isHome && mounted) {
          await Navigator.of(context).maybePop();
        }
        if (!mounted) return;
        // 校正面板针对当前播放的歌曲，指向别的歌时先切过去。
        if (state.currentItem?.id != item.id) state.play(item);
        await showLyricCalibration(context, state);
      case AgentToolCall():
        _appendMessage('工具操作需要先生成确认预览。');
      case AgentDownloadOnline():
        _appendMessage('下载需要先生成确认预览。');
    }
  }

  /// 本地规则直接完成的一问一答：立即上屏并落盘。
  void _appendLocalReply(String request, AgentReply reply) {
    setState(() {
      _messages.add((text: request, fromUser: true));
      if (reply.confirmationSummary == null) {
        _messages.add((text: reply.text, fromUser: false));
      }
      _lastRequest = request;
      _input.clear();
      _reply = reply.confirmationSummary == null ? null : reply;
    });
    _focus.unfocus();
    _scrollToLatest();
    _persistHistory();
  }

  void _appendMessage(String text) {
    if (!mounted) return;
    setState(() => _messages.add((text: text, fromUser: false)));
    _scrollToLatest();
  }

  void _cancel({bool edit = false}) {
    ++_turn;
    _submitting = false;
    _setThinking(false);
    _operationStatus = null;
    final reply = _session.cancel(edit: edit);
    _showReply(reply);
    if (edit) {
      _input.value = TextEditingValue(
        text: _lastRequest,
        selection: TextSelection.collapsed(offset: _lastRequest.length),
      );
      _focus.requestFocus();
    }
  }

  void _clear() {
    ++_turn;
    _submitting = false;
    _session.clear();
    setState(() {
      _messages.clear();
      _thinking = false;
      _operationStatus = null;
      _attachments.clear();
      _attachmentStatus = null;
      _reply = null;
      _lastRequest = '';
      _playbackRequest = null;
      _input.clear();
    });
    // 新会话也落盘，避免重启后又被当成上次会话。
    unawaited(_history.saveCurrent(const []));
  }

  Future<void> _confirm(AgentActionPlan plan) async {
    if (_submitting || !identical(_reply?.plan, plan)) return;
    final state = widget.state;
    final turn = _turn;
    final previousRevision = state.playbackStartRevision;
    setState(() {
      _reply = null;
      _submitting = true;
      _operationStatus = '正在处理，请稍候…';
    });
    try {
      final reply = await _session.confirm(plan);
      if (!_activeTurn(turn)) return;
      final item = state.currentItem;
      if (state.playbackStartRevision != previousRevision && item != null) {
        _playbackRequest = (revision: state.playbackStartRevision, id: item.id);
      }
      _showReply(reply);
      if (reply.openVideo && state.playbackError == null) _openPlayer();
    } on Object catch (error) {
      if (_activeTurn(turn)) {
        _appendMessage('操作失败：${_describeError(error)}');
      }
    } finally {
      if (_activeTurn(turn)) {
        setState(() {
          _submitting = false;
          _operationStatus = null;
        });
      }
    }
  }

  Future<void> _confirmSide(AgentSidePlan plan) async {
    if (_submitting || !identical(_reply?.sidePlan, plan)) return;
    final turn = _turn;
    setState(() {
      _reply = null;
      _submitting = true;
      _operationStatus = '正在处理，请稍候…';
    });
    try {
      final reply = await _session.confirmSide(plan, onProgress: (message) {
        if (_activeTurn(turn) && mounted) {
          setState(() => _operationStatus = message);
        }
      });
      if (!_activeTurn(turn)) return;
      _showReply(reply);
      if (reply.sideAction case final side?) await _runSideAction(side);
      _persistHistory();
    } on Object catch (error) {
      if (_activeTurn(turn)) _appendMessage('操作失败：${_describeError(error)}');
    } finally {
      if (_activeTurn(turn)) {
        setState(() {
          _submitting = false;
          _operationStatus = null;
        });
      }
    }
  }

  void _openPlayer() {
    Navigator.of(context).push(NowPlayingPage.route(widget.state));
  }

  @override
  Widget build(BuildContext context) {
    final reply = _reply;
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.isHome ? '智能体模式' : '忆光助手'),
        actions: [
          if (_previousSession.isNotEmpty)
            IconButton(
              tooltip: '上次会话',
              onPressed: _showPreviousSession,
              icon: const Icon(Icons.history_rounded),
            ),
          if (reply != null ||
              _messages.isNotEmpty ||
              _attachmentStatus != null)
            IconButton(
              tooltip: '新会话',
              onPressed: _submitting ? null : _clear,
              icon: const Icon(Icons.add_comment_outlined),
            ),
          if (widget.isHome) HomeModeButton(state: widget.state),
        ],
      ),
      body: SafeArea(
        top: false,
        child: CenteredPageContent(
          maxWidth: 820,
          child: reply == null && _messages.isEmpty
              ? _buildWelcome(context)
              : _buildConversation(context, reply),
        ),
      ),
    );
  }

  Widget _buildWelcome(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final state = widget.state;
    final canAdd = state.platformCapabilities.supportsFileImport ||
        state.platformCapabilities.supportsFolderPicker;
    return LayoutBuilder(builder: (context, constraints) {
      const padding = EdgeInsets.symmetric(horizontal: 20, vertical: 20);
      return SingleChildScrollView(
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: padding,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minHeight: (constraints.maxHeight - padding.vertical)
                .clamp(0, double.infinity),
          ),
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Align(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(15),
                    child: Image.asset('assets/branding/lumio_logo_128.png',
                        width: 52, height: 52),
                  ),
                ),
                const SizedBox(height: 14),
                Text('问忆光',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.headlineMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                    )),
                const SizedBox(height: 8),
                Text(
                    state.aiClient == null
                        ? '查找本地音乐和视频，接续播放或整理歌单。'
                        : '查找本地音乐和视频，也能搜索下载在线歌曲、打开榜单。',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: colors.onSurfaceVariant,
                    )),
                const SizedBox(height: 8),
                Text(
                  state.aiClient == null
                      ? '开启 设置 → 智能辅助 后，支持「下载 晴天 周杰伦」「打开飙升榜」等更自由的说法。'
                      : '已接入智能辅助：可以直接说「下载 晴天 周杰伦」「打开飙升榜」，也可以描述得随意一些。',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 24),
                _buildComposer(context),
                const SizedBox(height: 12),
                Wrap(
                  alignment: WrapAlignment.center,
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    for (final (icon, example) in _examples)
                      ActionChip(
                        avatar: Icon(icon, size: 16),
                        label: Text(example),
                        onPressed: () => _guardSubmit(example),
                      ),
                  ],
                ),
                if (state.audioCount + state.videoCount == 0)
                  Center(
                    child: TextButton.icon(
                      onPressed: state.isScanningLibrary ||
                              state.isUpdatingMediaSources
                          ? null
                          : canAdd
                              ? state.addMediaSources
                              : state.scanMediaLibrary,
                      icon: const Icon(Icons.add_rounded),
                      label: Text(canAdd ? '添加本地媒体' : '扫描本地媒体'),
                    ),
                  ),
              ],
            ),
          ),
        ),
      );
    });
  }

  Widget _buildConversation(BuildContext context, AgentReply? reply) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Column(
      children: [
        Expanded(
          child: ListView(
            controller: _scroll,
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
            children: [
              for (final message in _messages)
                Align(
                  alignment: message.fromUser
                      ? AlignmentDirectional.centerEnd
                      : AlignmentDirectional.centerStart,
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: message.fromUser
                            ? colors.primaryContainer
                            : colors.surfaceContainerLow,
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 14, vertical: 9),
                        child: Text(message.text),
                      ),
                    ),
                  ),
                ),
              if (reply != null) _buildReply(context, reply),
            ],
          ),
        ),
        if (_playbackRequest case final request?)
          ListenableBuilder(
            listenable: widget.state,
            builder: (context, _) {
              final state = widget.state;
              if (state.playbackStartRevision != request.revision ||
                  state.currentItem?.id != request.id) {
                return const SizedBox.shrink();
              }
              if (state.playbackError != null) {
                return const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                  child: Text('播放失败，请检查本地媒体是否存在、可访问，并确认系统支持该格式。'),
                );
              }
              return TextButton.icon(
                onPressed: _openPlayer,
                icon: const Icon(Icons.play_circle_outline),
                label: const Text('打开播放器'),
              );
            },
          ),
        if (_operationStatus case final status?)
          Semantics(
            liveRegion: true,
            label: status,
            excludeSemantics: true,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: Row(
                children: [
                  const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      status,
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 12),
          child: _buildComposer(context, inConversation: true),
        ),
      ],
    );
  }

  Widget _buildComposer(BuildContext context, {bool inConversation = false}) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Material(
      color: colors.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(22),
        side: BorderSide(color: colors.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 6, 8, 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_attachments.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    for (var index = 0; index < _attachments.length; index++)
                      _buildAttachmentChip(index),
                  ],
                ),
              ),
            TextField(
              controller: _input,
              focusNode: _focus,
              groupId: _composerGroup,
              maxLength: 240,
              minLines: inConversation ? 1 : 2,
              maxLines: 3,
              textInputAction: TextInputAction.send,
              onSubmitted: _guardSubmit,
              decoration: InputDecoration(
                hintText: inConversation ? '继续提问或下达指令' : '想听什么，或想找哪段视频？',
                counterText: '',
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                filled: false,
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
              ),
            ),
            Row(
              children: [
                TextFieldTapRegion(
                  groupId: _composerGroup,
                  child: IconButton(
                    tooltip: '添加图片或文件',
                    onPressed:
                        _attachmentStatus == null ? _showAttachMenu : null,
                    icon: const Icon(Icons.add_rounded),
                  ),
                ),
                Expanded(
                  child: _attachmentStatus != null || _attachments.isNotEmpty
                      ? Text(
                          _attachmentStatus ??
                              '发送时会处理这 ${_attachments.length} 个附件',
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: colors.onSurfaceVariant,
                          ))
                      // 没有附件时保持安静，避免常驻无信息的标签。
                      : const SizedBox.shrink(),
                ),
                ValueListenableBuilder(
                  valueListenable: _input,
                  builder: (context, value, _) {
                    final canSend = !_thinking &&
                        !_submitting &&
                        (value.text.trim().isNotEmpty ||
                            _attachments.isNotEmpty) &&
                        _attachmentStatus == null;
                    return TextFieldTapRegion(
                      groupId: _composerGroup,
                      child: IconButton(
                        tooltip: _thinking ? '正在处理' : '发送',
                        onPressed:
                            canSend ? () => _guardSubmit(value.text) : null,
                        // 用淡底代替实心主色：可发送时只是轻微高亮，不会突然变成一块纯色。
                        // 处理中也保留箭头，只把颜色压淡，按钮位置和形状不要跳变。
                        style: IconButton.styleFrom(
                          backgroundColor: canSend
                              ? colors.primary.withValues(alpha: 0.16)
                              : null,
                          foregroundColor: canSend ? colors.primary : null,
                          disabledForegroundColor:
                              colors.primary.withValues(alpha: 0.45),
                        ),
                        icon: const Icon(Icons.arrow_upward_rounded),
                      ),
                    );
                  },
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildAttachmentChip(int index) {
    final attachment = _attachments[index];
    final bytes = attachment.bytes;
    final icon = switch (attachment.kind) {
      AttachmentKind.image => Icons.image_outlined,
      AttachmentKind.lyrics => Icons.lyrics_outlined,
      AttachmentKind.media => Icons.audio_file_outlined,
    };
    return InputChip(
      avatar: attachment.kind == AttachmentKind.image && bytes != null
          ? ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: Image.memory(bytes,
                  width: 18, height: 18, fit: BoxFit.cover, cacheWidth: 36),
            )
          : Icon(icon, size: 18),
      label: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 160),
        child: Text(attachment.name, overflow: TextOverflow.ellipsis),
      ),
      onDeleted: _attachmentStatus == null
          ? () => setState(() => _attachments.removeAt(index))
          : null,
    );
  }

  Widget _buildReply(BuildContext context, AgentReply reply) {
    final theme = Theme.of(context);
    final plan = reply.plan;
    final sidePlan = reply.sidePlan;
    final summary = reply.confirmationSummary;
    final query = reply.query;
    final items = reply.items;
    final titleCounts = <String, int>{};
    for (final item in items) {
      titleCounts.update(_titleKey(item), (count) => count + 1,
          ifAbsent: () => 1);
    }
    final canSelect = summary == null;
    final canQueue = canSelect &&
        query?.title == null &&
        items.isNotEmpty &&
        items.every(AgentSession.isAvailable);
    return Card.outlined(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(summary ?? reply.text, style: theme.textTheme.titleMedium),
            if (summary != null) ...[
              const SizedBox(height: 6),
              Text(reply.text),
            ],
            if (query != null) ...[
              const SizedBox(height: 6),
              Text('筛选条件 · ${_describe(query)}',
                  style: theme.textTheme.bodySmall),
            ],
            if (items.isNotEmpty) ...[
              const SizedBox(height: 6),
              for (final item in items)
                _AssistantMediaRow(
                  item: item,
                  resumePosition: widget.state.resumePositionFor(item),
                  showLocation: titleCounts[_titleKey(item)]! > 1 ||
                      query?.hasTitleAndQuantity == true ||
                      summary != null && items.length == 1,
                  onTap: canSelect && AgentSession.isAvailable(item)
                      ? () => _showReply(_session.preview(
                            reply.selectionAction ??
                                (query?.resumableOnly == true
                                    ? AgentAction.continueVideo
                                    : AgentAction.play),
                            [item],
                            playlistName: reply.selectionPlaylistName,
                            query: query,
                          ))
                      : null,
                ),
            ],
            if (summary != null) ...[
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  FilledButton(
                      onPressed: _thinking
                          ? null
                          : () {
                              if (plan != null) {
                                unawaited(_confirm(plan));
                              } else if (sidePlan != null) {
                                unawaited(_confirmSide(sidePlan));
                              }
                            },
                      child: const Text('确认执行')),
                  OutlinedButton(
                      onPressed: () => _cancel(edit: true),
                      child: const Text('修改条件')),
                  TextButton(onPressed: _cancel, child: const Text('取消')),
                ],
              ),
            ] else if (canQueue &&
                query?.resumableOnly != true &&
                reply.selectionAction == null) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  OutlinedButton(
                    onPressed: () => _showReply(_session
                        .preview(AgentAction.appendQueue, items, query: query)),
                    child: const Text('加入队列…'),
                  ),
                  if (items.length > 1 &&
                      items.every((item) => item.kind == items.first.kind))
                    OutlinedButton(
                      onPressed: () => _showReply(_session.preview(
                          AgentAction.play, items,
                          replaceQueue: true, query: query)),
                      child: const Text('播放整组…'),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  static String _titleKey(MediaItem item) => item.title.trim().toLowerCase();

  String _describe(AgentQuery query) {
    final filters = [
      if (query.kind != null) query.kind == MediaKind.audio ? '歌曲' : '视频',
      if (query.keyword case final value?) '关键词「$value」',
      if (query.title case final value?) '标题「$value」',
      if (query.artist case final value?) '艺术家「$value」',
      if (query.album case final value?) '专辑「$value」',
      if (query.folder case final value?) '文件夹「$value」',
      if (query.favoriteFilter == AgentFavoriteFilter.favorite) '已收藏',
      if (query.favoriteFilter == AgentFavoriteFilter.notFavorite) '未收藏',
      if (query.unplayedOnly) '未播放',
      if (query.minimumPlayCount case final value?) '播放次数 ≥ $value',
      if (query.maximumPlayCount case final value?) '播放次数 ≤ $value',
      if (query.resumableOnly) '有续播点',
      if (query.minimumDuration case final value?)
        '时长 ${query.minimumDurationInclusive ? '≥' : '>'} ${formatDuration(value)}',
      if (query.maximumDuration case final value?)
        '时长 ${query.maximumDurationInclusive ? '≤' : '<'} ${formatDuration(value)}',
      switch (query.sort) {
        AgentQuerySort.libraryOrder => '按媒体库顺序',
        AgentQuerySort.recentlyAdded => '最新添加优先',
        AgentQuerySort.mostPlayed => '播放次数从多到少',
        AgentQuerySort.leastPlayed => '播放次数从少到多',
        AgentQuerySort.recentlyPlayed => '最近播放优先',
      },
      '最多 ${query.limit} 项',
    ];
    return filters.join(' · ');
  }
}

class _AssistantMediaRow extends StatelessWidget {
  const _AssistantMediaRow({
    required this.item,
    required this.resumePosition,
    required this.showLocation,
    required this.onTap,
  });

  final MediaItem item;
  final Duration resumePosition;
  final bool showLocation;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final video = item.kind == MediaKind.video;
    final details = [
      if (item.artist.trim().isNotEmpty) item.artist,
      if (!video && item.album.trim().isNotEmpty) item.album,
      if (item.folder.trim().isNotEmpty)
        item.folder.split(RegExp(r'[/\\]')).last,
      formatDuration(item.duration),
      if (item.isFavorite) '已收藏',
      '${item.playCount} 次播放',
      if (video && resumePosition > Duration.zero)
        '续播点 ${formatDuration(resumePosition)}',
      if (!AgentSession.isAvailable(item)) '本机不可用',
    ];
    final location =
        item.path.isNotEmpty ? item.path : item.relativePath ?? item.folder;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(
        video ? Icons.movie_outlined : Icons.music_note_rounded,
        color: LumioTheme.mediaColor(item.kind, context),
      ),
      title: Text(item.title, maxLines: 2, overflow: TextOverflow.ellipsis),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(details.join(' · '),
              maxLines: 2, overflow: TextOverflow.ellipsis),
          if (showLocation && location.isNotEmpty) Text(location),
        ],
      ),
      trailing: onTap == null ? null : const Icon(Icons.chevron_right),
      onTap: onTap,
    );
  }
}
