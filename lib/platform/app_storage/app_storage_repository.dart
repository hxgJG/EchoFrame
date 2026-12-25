class AppBackupInfo {
  const AppBackupInfo({
    required this.path,
    required this.updatedAt,
  });

  final String path;
  final DateTime updatedAt;
}

enum AppStoragePartition { session, library, playlists }

enum AppStorageReadStatus { present, missing, failed, malformed, unsupported }

class AppStorageRead {
  const AppStorageRead(this.status, {this.value});

  final AppStorageReadStatus status;
  final Map<String, Object?>? value;

  bool get readable =>
      status == AppStorageReadStatus.present ||
      status == AppStorageReadStatus.missing;
}

abstract interface class PartitionedAppStorageRepository {
  Future<Map<AppStoragePartition, AppStorageRead>> readPartitions();
}

abstract interface class TransactionalAppStorageRepository {
  Future<void> commitRestore(Map<String, Object?> snapshot);
}

abstract class AppStorageRepository {
  Future<Map<String, Object?>?> load();

  Future<void> save(
    Map<String, Object?> value, {
    required Set<AppStoragePartition> partitions,
  });

  Future<AppBackupInfo?> createBackup(Map<String, Object?> value);

  Future<Map<String, Object?>?> restoreLatestBackup();

  Future<AppBackupInfo?> latestBackup();
}
