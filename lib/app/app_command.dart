/// 页面与智能体共用的业务命令结果。
enum AppCommandStatus {
  succeeded,
  unchanged,
  notFound,
  invalid,
  conflict,
  unavailable,
  failed,
  cancelled,
}

class AppCommandResult {
  const AppCommandResult._(this.status, this.message);

  const AppCommandResult.succeeded(String message)
      : this._(AppCommandStatus.succeeded, message);
  const AppCommandResult.unchanged(String message)
      : this._(AppCommandStatus.unchanged, message);
  const AppCommandResult.notFound(String message)
      : this._(AppCommandStatus.notFound, message);
  const AppCommandResult.invalid(String message)
      : this._(AppCommandStatus.invalid, message);
  const AppCommandResult.conflict(String message)
      : this._(AppCommandStatus.conflict, message);
  const AppCommandResult.unavailable(String message)
      : this._(AppCommandStatus.unavailable, message);
  const AppCommandResult.failed(String message)
      : this._(AppCommandStatus.failed, message);
  const AppCommandResult.cancelled(String message)
      : this._(AppCommandStatus.cancelled, message);

  final AppCommandStatus status;
  final String message;

  bool get ok => status == AppCommandStatus.succeeded;
}
