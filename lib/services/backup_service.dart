import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:cryptography/cryptography.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:sqflite/sqflite.dart';
import 'database_service.dart';

class BackupRestoreResult {
  final int totalRows;
  final String restoredAt;

  const BackupRestoreResult({
    required this.totalRows,
    required this.restoredAt,
  });
}

class BackupService {
  static final BackupService instance = BackupService._init();
  BackupService._init();

  static const List<int> _magic = [0x4C, 0x4C, 0x42, 0x41, 0x4B]; // 'LLBAK'
  static const int _formatVersion = 1;
  static const int _defaultIterations = 100000;
  static const int _saltLength = 16;
  static const int _nonceLength = 12;
  static const int _macLength = 16;
  static const int _headerLength =
      5 + 1 + 4 + _saltLength + _nonceLength; // 38 bytes

  static final List<int> _sqliteMagic =
      utf8.encode('SQLite format 3\u0000'); // 16 bytes

  static bool looksLikeSqliteHeader(Uint8List bytes) {
    if (bytes.length < _sqliteMagic.length) return false;
    for (int i = 0; i < _sqliteMagic.length; i++) {
      if (bytes[i] != _sqliteMagic[i]) return false;
    }
    return true;
  }

  static Uint8List _randomBytes(int length) {
    final rng = Random.secure();
    return Uint8List.fromList(
      List<int>.generate(length, (_) => rng.nextInt(256)),
    );
  }

  static Future<SecretKey> _deriveKey({
    required String passphrase,
    required List<int> salt,
    required int iterations,
  }) async {
    final pbkdf2 = Pbkdf2(
      macAlgorithm: Hmac.sha256(),
      iterations: iterations,
      bits: 256,
    );
    return pbkdf2.deriveKeyFromPassword(
      password: passphrase,
      nonce: salt,
    );
  }

  /// Encrypts raw database bytes using PBKDF2-HMAC-SHA256 + AES-256-GCM.
  static Future<Uint8List> encryptBytes({
    required Uint8List plainBytes,
    required String passphrase,
    int iterations = _defaultIterations,
  }) async {
    if (passphrase.isEmpty) {
      throw ArgumentError('Backup passphrase cannot be empty.');
    }
    if (iterations < 10000) {
      throw ArgumentError('PBKDF2 iterations must be at least 10,000.');
    }

    final salt = _randomBytes(_saltLength);
    final nonce = _randomBytes(_nonceLength);
    final secretKey = await _deriveKey(
      passphrase: passphrase,
      salt: salt,
      iterations: iterations,
    );

    final header = Uint8List(_headerLength);
    header.setRange(0, 5, _magic);
    header[5] = _formatVersion;
    ByteData.sublistView(header, 6, 10).setUint32(0, iterations, Endian.big);
    header.setRange(10, 10 + _saltLength, salt);
    header.setRange(10 + _saltLength, _headerLength, nonce);

    final aesGcm = AesGcm.with256bits();
    final secretBox = await aesGcm.encrypt(
      plainBytes,
      secretKey: secretKey,
      nonce: nonce,
      aad: header,
    );

    final out = BytesBuilder(copy: false);
    out.add(header);
    out.add(secretBox.cipherText);
    out.add(secretBox.mac.bytes);
    return out.toBytes();
  }

  /// Decrypts an `.llbak` payload and verifies AEAD authentication tag.
  static Future<Uint8List> decryptBytes({
    required Uint8List encryptedBytes,
    required String passphrase,
  }) async {
    if (passphrase.isEmpty) {
      throw const FormatException('Passphrase is required to decrypt backup.');
    }
    if (encryptedBytes.length <= _headerLength + _macLength) {
      throw const FormatException('Invalid or truncated backup file.');
    }
    for (int i = 0; i < _magic.length; i++) {
      if (encryptedBytes[i] != _magic[i]) {
        throw const FormatException('Not a valid LedgerLens (.llbak) backup.');
      }
    }

    final version = encryptedBytes[5];
    if (version != _formatVersion) {
      throw FormatException('Unsupported backup format version: $version.');
    }

    final header = encryptedBytes.sublist(0, _headerLength);
    final iterations =
        ByteData.sublistView(header, 6, 10).getUint32(0, Endian.big);
    if (iterations < 10000 || iterations > 2000000) {
      throw const FormatException('Corrupted backup key-derivation header.');
    }

    final salt = header.sublist(10, 10 + _saltLength);
    final nonce = header.sublist(10 + _saltLength, _headerLength);
    final macStart = encryptedBytes.length - _macLength;
    final cipherText = encryptedBytes.sublist(_headerLength, macStart);
    final macBytes = encryptedBytes.sublist(macStart);

    final secretKey = await _deriveKey(
      passphrase: passphrase,
      salt: salt,
      iterations: iterations,
    );

    final aesGcm = AesGcm.with256bits();
    try {
      final clear = await aesGcm.decrypt(
        SecretBox(cipherText, nonce: nonce, mac: Mac(macBytes)),
        secretKey: secretKey,
        aad: header,
      );
      return Uint8List.fromList(clear);
    } on SecretBoxAuthenticationError {
      throw const FormatException(
          'Incorrect passphrase or tampered backup file.');
    } catch (_) {
      throw const FormatException(
          'Failed to decrypt backup. Verify your passphrase and file.');
    }
  }

  /// Exports the live SQLite database into an encrypted `.llbak` file inside [targetDir].
  Future<File> exportEncryptedBackupToFile({
    required String passphrase,
    required Directory targetDir,
    DatabaseService? dbService,
    String? sourceDbPath,
    int iterations = _defaultIterations,
  }) async {
    final service = dbService ?? DatabaseService.instance;
    final dbPath = sourceDbPath ?? await service.getDatabaseFilePath();

    // Ensure pending WAL pages are flushed and database handle is cleanly closed before reading bytes.
    await service.database;
    await service.checkpointWal();
    await service.closeDatabase();

    final dbFile = File(dbPath);
    if (!await dbFile.exists()) {
      throw StateError('Local database file not found at $dbPath.');
    }

    final plainBytes = await dbFile.readAsBytes();
    if (!looksLikeSqliteHeader(plainBytes)) {
      throw const FormatException('Local SQLite file has an invalid header.');
    }

    final encrypted = await encryptBytes(
      plainBytes: plainBytes,
      passphrase: passphrase,
      iterations: iterations,
    );

    final now = DateTime.now();
    final stamp =
        '${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}_${now.hour.toString().padLeft(2, '0')}${now.minute.toString().padLeft(2, '0')}${now.second.toString().padLeft(2, '0')}';
    final outFile =
        File(p.join(targetDir.path, 'ledgerlens_backup_$stamp.llbak'));
    await outFile.writeAsBytes(encrypted, flush: true);

    // Reopen cached DB handle for continued app operation
    await service.database;
    return outFile;
  }

  /// Creates an encrypted backup in temp storage and opens the Android/system share sheet.
  Future<ShareResult> exportAndShareEncryptedBackup({
    required String passphrase,
  }) async {
    final tempDir = await getTemporaryDirectory();
    final backupFile = await exportEncryptedBackupToFile(
      passphrase: passphrase,
      targetDir: tempDir,
    );

    return Share.shareXFiles(
      [
        XFile(
          backupFile.path,
          mimeType: 'application/octet-stream',
          name: p.basename(backupFile.path),
        ),
      ],
      subject: 'LedgerLens Encrypted Backup',
      text: 'Encrypted LedgerLens SQLite database backup (.llbak)',
    );
  }

  /// Decrypts, validates SQLite integrity, swaps the DB file atomically, and upgrades schema if needed.
  Future<BackupRestoreResult> restoreEncryptedBackupFromBytes({
    required Uint8List encryptedBytes,
    required String passphrase,
    DatabaseService? dbService,
    String? targetDbPath,
    DatabaseFactory? factory,
  }) async {
    final plainBytes = await decryptBytes(
      encryptedBytes: encryptedBytes,
      passphrase: passphrase,
    );

    if (!looksLikeSqliteHeader(plainBytes)) {
      throw const FormatException(
          'Decrypted file is not a valid SQLite database.');
    }

    final service = dbService ?? DatabaseService.instance;
    final dbPath = targetDbPath ?? await service.getDatabaseFilePath();
    final dbFactoryToUse = factory ?? databaseFactory;

    // Validate in a staging file BEFORE touching the live database
    final stagingFile = File('$dbPath.restore_staging');
    int txnCount = 0;
    try {
      await stagingFile.writeAsBytes(plainBytes, flush: true);
      final testDb = await dbFactoryToUse.openDatabase(
        stagingFile.path,
        options: OpenDatabaseOptions(readOnly: true),
      );
      try {
        final tables = await testDb.rawQuery(
          "SELECT name FROM sqlite_master WHERE type='table' AND name='transactions';",
        );
        if (tables.isEmpty) {
          throw const FormatException(
              'Backup database does not contain a transactions table.');
        }
        final cols = await testDb.rawQuery('PRAGMA table_info(transactions);');
        final hasDeleted = cols.any((c) => c['name'] == 'deleted');
        final countRes = await testDb.rawQuery(
          hasDeleted
              ? 'SELECT COUNT(*) FROM transactions WHERE deleted = 0;'
              : 'SELECT COUNT(*) FROM transactions;',
        );
        txnCount = Sqflite.firstIntValue(countRes) ?? 0;
      } finally {
        await testDb.close();
      }
    } catch (e) {
      if (await stagingFile.exists()) await stagingFile.delete();
      if (e is FormatException) rethrow;
      throw FormatException('Backup SQLite validation failed: $e');
    }

    // Atomically swap live database with rollback guard
    await service.checkpointWal();
    await service.closeDatabase();

    final liveFile = File(dbPath);
    final rollbackFile = File('$dbPath.pre_restore.bak');
    final hadExisting = await liveFile.exists();
    if (hadExisting) {
      await liveFile.copy(rollbackFile.path);
    }

    try {
      // Clear any stale WAL/SHM files from previous DB handle
      for (final suffix in ['-wal', '-shm', '-journal']) {
        final sidecar = File('$dbPath$suffix');
        if (await sidecar.exists()) await sidecar.delete();
      }

      await stagingFile.rename(dbPath);

      // Reopen via DatabaseService (runs onUpgrade if backup came from older schema version)
      if (dbService == null) {
        await service.database;
      } else {
        final upgradedDb = await dbFactoryToUse.openDatabase(
          dbPath,
          options: OpenDatabaseOptions(
            version: DatabaseService.schemaVersion,
            onCreate: (db, _) => DatabaseService.createSchema(db),
            onUpgrade: (db, oldV, newV) =>
                DatabaseService.upgradeSchema(db, oldV, newV),
          ),
        );
        await upgradedDb.close();
      }

      if (await rollbackFile.exists()) {
        await rollbackFile.delete();
      }
    } catch (e) {
      if (hadExisting && await rollbackFile.exists()) {
        await rollbackFile.copy(dbPath);
        await rollbackFile.delete();
      }
      rethrow;
    } finally {
      if (await stagingFile.exists()) await stagingFile.delete();
    }

    return BackupRestoreResult(
      totalRows: txnCount,
      restoredAt: DateTime.now().toUtc().toIso8601String(),
    );
  }
}
