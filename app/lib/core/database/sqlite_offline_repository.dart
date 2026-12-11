import 'dart:convert';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:sqlite3/sqlite3.dart';

import '../account/account_sync_models.dart';
import '../account/remote_history_outbox_repository.dart';
import '../backup/reader_backup.dart';
import '../model/reader_models.dart';
import '../offline/content_models.dart';
import '../offline/content_repository.dart';
import '../offline/offline_models.dart';
import '../offline/offline_repository.dart';
import 'app_database.dart';
import 'local_state_repository.dart';

part 'backup_repository.dart';
part 'sqlite_offline_catalog_part.dart';
part 'sqlite_offline_downloads_part.dart';
part 'sqlite_offline_state_part.dart';

abstract class _SqliteRepositoryCore {
  _SqliteRepositoryCore(this._database, this._closeDatabase);

  final Database _database;
  final bool _closeDatabase;
  bool _closed = false;

  /// An independently openable path, or null for an in-memory database.
  String? get databasePath {
    _checkOpen();
    final row = _database
        .select('PRAGMA database_list;')
        .firstWhere((row) => row['name'] == 'main');
    final path = row['file'] as String;
    return path.isEmpty ? null : path;
  }

  int get schemaVersion => _database.userVersion;

  bool get passesIntegrityCheck {
    _checkOpen();
    final rows = _database.select('PRAGMA integrity_check;');
    return rows.length == 1 && rows.single.values.single == 'ok';
  }

  void close() {
    if (_closed) return;
    _closed = true;
    if (_closeDatabase) _database.close();
  }

  void _deletePayloadIfUnreferenced(String payloadId);
  void _validateCopyPayloadReference(OfflineChapterCopy copy);
  void touchChapterCopies(String novelId, String chapterId, DateTime readAt);

  T _transaction<T>(T Function() action) {
    _database.execute('BEGIN IMMEDIATE;');
    try {
      final result = action();
      _database.execute('COMMIT;');
      return result;
    } catch (_) {
      try {
        _database.execute('ROLLBACK;');
      } on Object {
        // Ignore if SQLite already auto-rolled back; preserve the root error.
      }
      rethrow;
    }
  }

  void _checkOpen() {
    if (_closed) throw StateError('SQLite repository is closed.');
  }

  static T _enumValue<T extends Enum>(
    List<T> values,
    Object? stored,
    String column,
  ) {
    final name = _string(stored);
    for (final value in values) {
      if (value.name == name) return value;
    }
    throw StateError('Unknown $column value $name.');
  }

  static int _timestamp(DateTime value) => value.microsecondsSinceEpoch;

  static DateTime _dateTime(Object? value) {
    return DateTime.fromMicrosecondsSinceEpoch(_int(value), isUtc: true);
  }

  static DateTime? _nullableDateTime(Object? value) {
    return value == null ? null : _dateTime(value);
  }

  static int _boolean(bool value) => value ? 1 : 0;

  static String _string(Object? value) {
    if (value is String) return value;
    throw StateError('Expected persisted text, found $value.');
  }

  static int _int(Object? value) {
    if (value is int) return value;
    throw StateError('Expected persisted integer, found $value.');
  }

  static int? _nullableInt(Object? value) => value == null ? null : _int(value);

  static double _double(Object? value) {
    if (value is num) return value.toDouble();
    throw StateError('Expected persisted number, found $value.');
  }
}

/// Durable SQLite implementation of the offline, catalog, and local-state
/// storage contracts.
final class SqliteOfflineRepository extends _SqliteRepositoryCore
    with _SqliteDownloadsMixin, _SqliteCatalogMixin, _SqliteStateMixin
    implements
        OfflineRepository,
        ContentRepository,
        RemoteHistoryOutboxRepository {
  SqliteOfflineRepository._(super._database, super._closeDatabase);

  static Future<SqliteOfflineRepository> openApplicationSupport({
    String fileName = NoveliaDatabase.defaultFileName,
  }) async {
    final database = await NoveliaDatabase.openApplicationSupport(
      fileName: fileName,
    );
    return SqliteOfflineRepository._(database, true);
  }

  static SqliteOfflineRepository openFile(String filePath) {
    return SqliteOfflineRepository._(NoveliaDatabase.openFile(filePath), true);
  }

  static SqliteOfflineRepository openInMemory() {
    return SqliteOfflineRepository._(NoveliaDatabase.openInMemory(), true);
  }

  /// Owns a separate, read-only connection pinned to one committed snapshot.
  /// Readers must close it after the projection; it never runs migrations.
  static SqliteOfflineRepository openReadSnapshot(String filePath) {
    final database = sqlite3.open(filePath, mode: OpenMode.readOnly);
    try {
      database.execute('PRAGMA busy_timeout = 5000;');
      database.execute('BEGIN DEFERRED;');
      if (database.userVersion != NoveliaDatabase.currentSchemaVersion) {
        throw StateError('Initialize the database before reading a snapshot.');
      }
      return SqliteOfflineRepository._(database, true);
    } catch (_) {
      database.close();
      rethrow;
    }
  }

  /// Adopts or borrows an existing connection and migrates it to the current
  /// schema. This is primarily useful for migration and integration tests.
  static SqliteOfflineRepository fromDatabase(
    Database database, {
    bool closeOnDispose = false,
  }) {
    NoveliaDatabase.initialize(database);
    return SqliteOfflineRepository._(database, closeOnDispose);
  }

  static void _validatePosition(String novelId, ReadingPosition position) {
    if (novelId.isEmpty ||
        position.chapterId.isEmpty ||
        position.blockId.isEmpty ||
        position.intraBlockOffset < 0) {
      throw ArgumentError(
        'Reading position fields must be valid and nonempty.',
      );
    }
  }

  static String _taskId({
    required String intentId,
    required String chapterId,
    required String sourceName,
  }) {
    return [
      intentId,
      sourceName,
      chapterId,
    ].map(Uri.encodeComponent).join('::');
  }
}

T _enumValue<T extends Enum>(List<T> values, Object? stored, String column) =>
    _SqliteRepositoryCore._enumValue(values, stored, column);

int _timestamp(DateTime value) => _SqliteRepositoryCore._timestamp(value);

DateTime _dateTime(Object? value) => _SqliteRepositoryCore._dateTime(value);

DateTime? _nullableDateTime(Object? value) =>
    _SqliteRepositoryCore._nullableDateTime(value);

int _boolean(bool value) => _SqliteRepositoryCore._boolean(value);

String _string(Object? value) => _SqliteRepositoryCore._string(value);

int _int(Object? value) => _SqliteRepositoryCore._int(value);

int? _nullableInt(Object? value) => _SqliteRepositoryCore._nullableInt(value);

double _double(Object? value) => _SqliteRepositoryCore._double(value);
