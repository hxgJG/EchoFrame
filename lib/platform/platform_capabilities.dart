import 'dart:io' show Platform;

class PlatformCapabilities {
  const PlatformCapabilities({
    this.supportsSubtitlePreview = false,
    this.supportsSubtitleEditing = false,
    this.supportsSubtitleExport = false,
    this.supportsFileImport = false,
    this.supportsScanCancel = false,
    this.supportsMediaPermissionSettings = false,
    required this.supportsFolderPicker,
    required this.supportsPersistentFolderAccess,
    required this.supportsFileRename,
    required this.supportsFileMove,
    required this.supportsTagWrite,
    required this.supportsShare,
    required this.supportsVideoTexture,
    required this.supportsPictureInPicture,
    required this.supportsBrightnessAdjustment,
    required this.supportsEqualizer,
    required this.supportsCrossfade,
    required this.supportsSystemMediaControls,
    required this.supportsPortableBackup,
    required this.supportsDeviceTransfer,
    required this.supportsAppUpdate,
  });

  factory PlatformCapabilities.current() {
    if (Platform.isMacOS) {
      return const PlatformCapabilities(
        supportsScanCancel: true,
        supportsSubtitlePreview: true,
        supportsSubtitleEditing: true,
        supportsSubtitleExport: true,
        supportsFolderPicker: true,
        supportsPersistentFolderAccess: true,
        supportsFileRename: true,
        supportsFileMove: true,
        supportsTagWrite: false,
        supportsShare: true,
        supportsVideoTexture: true,
        supportsPictureInPicture: false,
        supportsBrightnessAdjustment: false,
        supportsEqualizer: false,
        supportsCrossfade: false,
        supportsSystemMediaControls: true,
        supportsPortableBackup: true,
        supportsDeviceTransfer: true,
        supportsAppUpdate: true,
      );
    }
    if (Platform.isIOS) {
      // iOS 通过系统文件选择器主动导入，并提供系统媒体控制。
      return const PlatformCapabilities(
        supportsFileImport: true,
        supportsFolderPicker: false,
        supportsPersistentFolderAccess: false,
        supportsFileRename: false,
        supportsFileMove: false,
        supportsTagWrite: false,
        supportsShare: true,
        supportsVideoTexture: true,
        supportsPictureInPicture: false,
        supportsBrightnessAdjustment: false,
        supportsEqualizer: false,
        supportsCrossfade: false,
        supportsSystemMediaControls: true,
        supportsPortableBackup: false,
        supportsDeviceTransfer: false,
        supportsAppUpdate: false,
      );
    }
    if (Platform.isAndroid) {
      return const PlatformCapabilities(
        supportsScanCancel: true,
        supportsMediaPermissionSettings: true,
        supportsFolderPicker: false,
        supportsPersistentFolderAccess: false,
        supportsFileRename: true,
        supportsFileMove: true,
        supportsTagWrite: true,
        supportsShare: true,
        supportsVideoTexture: true,
        supportsPictureInPicture: true,
        supportsBrightnessAdjustment: true,
        supportsEqualizer: true,
        supportsCrossfade: true,
        supportsSystemMediaControls: true,
        supportsPortableBackup: true,
        supportsDeviceTransfer: true,
        supportsAppUpdate: true,
      );
    }
    return const PlatformCapabilities(
      supportsFolderPicker: false,
      supportsPersistentFolderAccess: false,
      supportsFileRename: false,
      supportsFileMove: false,
      supportsTagWrite: false,
      supportsShare: false,
      supportsVideoTexture: false,
      supportsPictureInPicture: false,
      supportsBrightnessAdjustment: false,
      supportsEqualizer: false,
      supportsCrossfade: false,
      supportsSystemMediaControls: false,
      supportsPortableBackup: false,
      supportsDeviceTransfer: false,
      supportsAppUpdate: false,
    );
  }

  final bool supportsFileImport;
  final bool supportsScanCancel;
  final bool supportsMediaPermissionSettings;
  final bool supportsFolderPicker;
  final bool supportsSubtitlePreview;
  final bool supportsSubtitleEditing;
  final bool supportsSubtitleExport;
  final bool supportsPersistentFolderAccess;
  final bool supportsFileRename;
  final bool supportsFileMove;
  final bool supportsTagWrite;
  final bool supportsShare;
  final bool supportsVideoTexture;
  final bool supportsPictureInPicture;
  final bool supportsBrightnessAdjustment;
  final bool supportsEqualizer;
  final bool supportsCrossfade;
  final bool supportsSystemMediaControls;

  /// 分区数据备份与云备份（`lumio/portable_backup`）是否可用。
  final bool supportsPortableBackup;

  /// 局域网设备互传（`lumio/device_transfer`）是否可用。
  final bool supportsDeviceTransfer;

  /// 应用内检查与安装更新（`lumio/app_update`）是否可用。
  final bool supportsAppUpdate;
}
