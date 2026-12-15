/// 应用内的榜单存储位置，单独一层便于核心逻辑在不依赖 Flutter 的环境里测试。
library;

import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'chart_store.dart';

Future<Directory?> chartsDirectory() async {
  try {
    final root = await getApplicationSupportDirectory();
    final directory = Directory('${root.path}/charts');
    if (!await directory.exists()) {
      await directory.create(recursive: true);
    }
    return directory;
  } on OSError {
    return null;
  }
}

ChartStore applicationChartStore() =>
    ChartStore(directoryProvider: chartsDirectory);
