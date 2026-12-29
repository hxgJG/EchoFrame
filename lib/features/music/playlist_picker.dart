import 'package:flutter/material.dart';

import '../../app/app_command.dart';
import '../../app/app_state.dart';

/// 把媒体加入播放列表：没有歌单时先引导新建，返回被加入的歌单名。
Future<String?> showPlaylistPicker(
  BuildContext context,
  LumioAppState state,
  Iterable<String> mediaIds,
) async {
  final ids = mediaIds.toSet();
  if (ids.isEmpty) {
    return null;
  }
  final messenger = ScaffoldMessenger.of(context);
  if (state.playlists.isEmpty) {
    final name = await showPlaylistNameDialog(
      context,
      title: '新建播放列表',
      confirmLabel: '创建并加入',
    );
    if (name == null) {
      return null;
    }
    final result = await state.createPlaylist(name, mediaIds: ids);
    if (!result.ok) {
      messenger.showSnackBar(SnackBar(content: Text(result.message)));
      return null;
    }
    return name;
  }

  final playlistId = await showDialog<String>(
    context: context,
    builder: (context) => SimpleDialog(
      title: const Text('加入播放列表'),
      children: state.playlists
          .map(
            (playlist) => SimpleDialogOption(
              onPressed: () => Navigator.of(context).pop(playlist.id),
              child: Text(playlist.name),
            ),
          )
          .toList(),
    ),
  );
  if (playlistId == null) {
    return null;
  }
  final playlist =
      state.playlists.where((value) => value.id == playlistId).firstOrNull;
  if (playlist == null) {
    messenger.showSnackBar(const SnackBar(content: Text('这个歌单已经不在了。')));
    return null;
  }
  final AppCommandResult result =
      await state.addManyToPlaylist(playlist.id, ids);
  if (!result.ok) {
    messenger.showSnackBar(SnackBar(content: Text(result.message)));
    return null;
  }
  return playlist.name;
}

Future<String?> showPlaylistNameDialog(
  BuildContext context, {
  required String title,
  required String confirmLabel,
  String initialValue = '',
  String hintText = '例如：通勤歌单',
}) async {
  final controller = TextEditingController(text: initialValue);
  final value = await showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: TextField(
        controller: controller,
        autofocus: true,
        decoration: InputDecoration(hintText: hintText),
        textInputAction: TextInputAction.done,
        onSubmitted: (value) => Navigator.of(context).pop(value),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(controller.text),
          child: Text(confirmLabel),
        ),
      ],
    ),
  );
  controller.dispose();
  final trimmed = value?.trim();
  return trimmed == null || trimmed.isEmpty ? null : trimmed;
}
