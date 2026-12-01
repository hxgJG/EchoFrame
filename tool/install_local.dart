import 'dart:io';

import 'package:crypto/crypto.dart';

Future<void> main(List<String> args) async {
  if (args.length != 2 ||
      !const {'android-debug', 'android-release', 'ios-simulator'}
          .contains(args.first) ||
      !RegExp(r'^[a-zA-Z0-9_.:-]+$').hasMatch(args.last) ||
      args.last.startsWith('-') ||
      (args.first == 'ios-simulator' &&
          !RegExp(r'^[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$')
              .hasMatch(args.last))) {
    stderr.writeln('dart run tool/install_local.dart '
        'android-debug|android-release|ios-simulator <设备 ID>');
    exitCode = 64;
    return;
  }
  RandomAccessFile? installLock;
  try {
    final root = Directory.current.resolveSymbolicLinksSync();
    final spec = File('$root/pubspec.yaml').readAsStringSync();
    final version =
        RegExp(r'^version: (\d+\.\d+\.\d+)\+(\d+)$', multiLine: true)
            .firstMatch(spec);
    if (!RegExp(r'^name: lumio$', multiLine: true).hasMatch(spec) ||
        version == null) {
      throw StateError('请从忆光项目根目录运行。');
    }
    final lockFile = File('$root/build/.install-local.lock');
    _checkPath(lockFile);
    lockFile.parent.createSync(recursive: true);
    installLock = lockFile.openSync(mode: FileMode.append);
    installLock.lockSync();

    final device = args.last;
    if (args.first == 'ios-simulator') {
      final simctl = ['simctl'];
      await _run('xcrun', [...simctl, 'bootstatus', device]);
      await _run(
          'flutter', ['build', 'ios', '--simulator', '--debug', '--no-pub']);
      final app = Directory('$root/build/ios/iphonesimulator/Runner.app');
      _checkPath(app);
      if (!app.existsSync()) throw StateError('未找到本次构建的模拟器应用。');
      final copies = [
        for (final mode in ['Debug', 'Profile', 'Release'])
          Directory('$root/build/ios/$mode-iphonesimulator/Runner.app'),
      ];
      await _run('xcrun', [...simctl, 'install', device, app.path]);
      _clean(copies);
    } else {
      final mode = args.first == 'android-release' ? 'release' : 'debug';
      final adb = ['-s', device];
      await _run('adb', [...adb, 'get-state']);
      await _run('flutter', ['build', 'apk', '--$mode', '--no-pub']);
      final build = int.parse(version[2]!);
      final apk = File('$root/build/app/outputs/flutter-apk/app-$mode.apk');
      _checkPath(apk);
      if (!apk.existsSync()) throw StateError('未找到本次构建的 APK。');
      final gradle = Directory('$root/build/app/outputs/apk/$mode');
      final previous = _versionedApks(gradle, maximumBuild: build);
      final keep = mode == 'release'
          ? await _preparedRelease(root, apk, version[1]!, build)
          : null;
      if (mode == 'release') {
        final releases = Directory('$root/build/releases');
        _checkPath(releases);
        if (releases.existsSync()) {
          for (final release
              in releases.listSync(followLinks: false).whereType<Directory>()) {
            final tag =
                RegExp(r'/v(\d+\.\d+\.\d+)-(\d+)$').firstMatch(release.path);
            if (tag == null || int.parse(tag[2]!) >= build) continue;
            final apk = File(
                '${release.path}/Lumio-${tag[1]}-${tag[2]}-android-universal.apk');
            previous.add(apk);
          }
        }
      }
      await _run('adb', [...adb, 'install', '-r', apk.path],
          successLine: 'Success');
      _clean([...previous, if (keep != null) apk]);
    }
  } catch (error) {
    stderr.writeln(error);
    exitCode = 1;
  } finally {
    installLock?.closeSync();
  }
}

Future<void> _run(String command, List<String> args,
    {String? successLine}) async {
  if (successLine == null) {
    final process =
        await Process.start(command, args, mode: ProcessStartMode.inheritStdio);
    if (await process.exitCode == 0) return;
  } else {
    final result = await Process.run(command, args);
    stdout.write(result.stdout);
    stderr.write(result.stderr);
    if (result.exitCode == 0 &&
        (result.stdout as String)
            .split('\n')
            .any((line) => line.trim() == successLine)) {
      return;
    }
  }
  throw StateError('$command ${args.join(' ')} 执行失败。');
}

List<File> _versionedApks(Directory folder, {required int maximumBuild}) {
  _checkPath(folder);
  if (!folder.existsSync()) return [];
  final name = RegExp(r'/Lumio-\d+\.\d+\.\d+-(\d+)-android-universal\.apk$');
  return [
    for (final file in folder.listSync(followLinks: false).whereType<File>())
      if (name.firstMatch(file.path) case final match?)
        if (int.parse(match[1]!) <= maximumBuild) file,
  ];
}

Future<File?> _preparedRelease(
    String root, File built, String version, int build) async {
  final prepared = File(
      '$root/build/releases/v$version-$build/Lumio-$version-$build-android-universal.apk');
  _checkPath(prepared);
  if (!prepared.existsSync() || prepared.lengthSync() != built.lengthSync())
    return null;
  final preparedHash = await sha256.bind(prepared.openRead()).first;
  final builtHash = await sha256.bind(built.openRead()).first;
  return preparedHash == builtHash ? prepared : null;
}

void _checkPath(FileSystemEntity entity) {
  // Require an exact on-disk path for the target and every existing ancestor.
  // The caller supplies an allowlisted, absolute path under the project root.
  var path = entity.path;
  while (FileSystemEntity.typeSync(path, followLinks: false) ==
      FileSystemEntityType.notFound) {
    path = File(path).parent.path;
  }
  if (File(path).resolveSymbolicLinksSync() != path) {
    throw StateError('构建产物路径经过符号链接，已跳过 $path');
  }
}

void _clean(Iterable<FileSystemEntity> items) {
  for (final item in items) {
    try {
      _checkPath(item);
      if (!item.existsSync()) continue;
      item.deleteSync(recursive: item is Directory);
      stdout.writeln('已清理 ${item.path}');
    } on Exception catch (error) {
      stderr.writeln('已安装，清理失败 $error');
      exitCode = 1;
    } on StateError catch (error) {
      stderr.writeln('已安装，清理失败 $error');
      exitCode = 1;
    }
  }
  stdout.writeln('安装成功。');
}
