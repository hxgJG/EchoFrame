part of 'app_state.dart';

/// 应用自身的版本查询与自动升级。更新页与智能体共用同一套控制器。
extension AppUpdateState on LumioAppState {
  /// 当前安装版本，例如「1.0.17（build 22）」。
  Future<String> describeCurrentVersion() async {
    final controller = AppUpdateController();
    try {
      await controller.loadEnvironment();
      final environment = controller.environment;
      final version = '${environment?['version'] ?? '0.0.0'}';
      final build = '${environment?['buildNumber'] ?? ''}';
      final platform = switch ('${environment?['platform'] ?? ''}') {
        'macos' => ' macOS',
        'android' => ' Android',
        'windows' => ' Windows',
        _ => '',
      };
      final suffix = build.isEmpty ? '' : '（build $build）';
      return '当前版本 $version$suffix$platform。';
    } finally {
      controller.dispose();
    }
  }

  /// 检查并安装最新版本：检查 → 下载 → 交给系统安装。
  Future<String> upgradeToLatest({void Function(String)? onStatus}) async {
    final controller = AppUpdateController();
    var handedOff = false;
    try {
      onStatus?.call('正在检查更新');
      await controller.loadEnvironment();
      final environment = controller.environment;
      final currentVersion = '${environment?['version'] ?? '0.0.0'}';
      final currentBuild =
          int.tryParse('${environment?['buildNumber'] ?? '0'}') ?? 0;
      await controller.check();
      final manifest = controller.manifest;
      final package = controller.package;
      if (manifest == null || package == null) {
        return controller.phase == UpdatePhase.failed
            ? '检查更新失败：${controller.message}'
            : '当前已是最新版本 $currentVersion。';
      }
      if (manifest.buildNumber <= currentBuild) {
        return '当前已是最新版本 $currentVersion（build $currentBuild）。';
      }
      onStatus?.call('正在下载 ${manifest.version}');
      await controller.download();
      if (controller.downloaded == null) {
        return '下载 ${manifest.version} 失败：${controller.message}';
      }
      handedOff = true;
      // 先让回复上屏，再交给系统安装：安装过程会退出并重启应用。
      Future<void>.delayed(const Duration(milliseconds: 700), () async {
        try {
          await controller.open(prepareForApplicationUpdate);
        } on Object {
          // 安装被取消或失败时应用仍在，用户可以在设置里重试。
        } finally {
          controller.dispose();
        }
      });
      return '已下载 ${manifest.version}（build ${manifest.buildNumber}），'
          '正在安装，应用会自动重启。';
    } finally {
      if (!handedOff) controller.dispose();
    }
  }
}
