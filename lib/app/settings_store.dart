import '../core/models/lumio_settings.dart';

/// 设置快照的唯一所有者。平台持久化与备份协议不读取这里的完整对象，
/// 而由设置适配器显式选择偏好字段。
class SettingsStore {
  LumioSettings _value = const LumioSettings();

  LumioSettings get value => _value;

  void replace(LumioSettings value) {
    _value = value;
  }

  void update(LumioSettings Function(LumioSettings current) change) {
    _value = change(_value);
  }
}
