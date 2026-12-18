import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:ledgerlens/models/transaction_model.dart';
import 'package:ledgerlens/services/backup_service.dart';
import 'package:ledgerlens/services/database_service.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  group('Phase 3 — Encrypted SQLite Backup & Restore Tests', () {
    test('AES-256-GCM encrypts & decrypts bytes and rejects wrong passphrase',
        () async {
      final original = Uint8List.fromList(
        'SQLite format 3\u0000 sample-payload-1234567890'.codeUnits,
      );

      final encrypted = await BackupService.encryptBytes(
        plainBytes: original,
        passphrase: 'StrongTestPassword!99',
        iterations: 10000,
      );

      expect(BackupService.looksLikeSqliteHeader(encrypted), isFalse);

      final decrypted = await BackupService.decryptBytes(
        encryptedBytes: encrypted,
        passphrase: 'StrongTestPassword!99',
      );
      expect(decrypted, equals(original));

      await expectLater(
        () => BackupService.decryptBytes(
          encryptedBytes: encrypted,
          passphrase: 'WrongPassword',
        ),
        throwsA(isA<FormatException>()),
      );

      // Tampering a ciphertext byte must fail authentication tag verification
      final tampered = Uint8List.fromList(encrypted);
      tampered[tampered.length - 20] ^= 0xFF;
      await expectLater(
        () => BackupService.decryptBytes(
          encryptedBytes: tampered,
          passphrase: 'StrongTestPassword!99',
        ),
        throwsA(isA<FormatException>()),
      );
    });

    test('Exports real SQLite DB to encrypted .llbak and restores cleanly',
        () async {
      final tempDir = await Directory.systemTemp.createTemp('ll_backup_test_');
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final sourceDbPath = p.join(tempDir.path, 'source.db');
      final targetDbPath = p.join(tempDir.path, 'target.db');

      final srcDb = await databaseFactoryFfi.openDatabase(
        sourceDbPath,
        options: OpenDatabaseOptions(
          version: 7,
          onCreate: (db, _) => DatabaseService.createSchema(db),
        ),
      );
      final srcService = DatabaseService.withDatabase(srcDb);
      await srcService.insertTransaction(
        TransactionModel(
          id: 'bak-uuid-001',
          userId: 'user-bak-1',
          date: '2026-12-18',
          amount: 145000,
          direction: 'debit',
          rawDescription: 'UPI/123456/Swiggy',
          cleanMerchantName: 'Swiggy',
          categoryId: 'cat_food',
          categoryName: 'Food & Dining',
          reviewStatus: ReviewStatuses.confirmed,
          hash: 'fp-bak-1',
          fingerprint: 'fp-bak-1',
          source: TransactionSources.manual,
        ),
        userId: 'user-bak-1',
      );
      await srcDb.close();

      final backupFile =
          await BackupService.instance.exportEncryptedBackupToFile(
        passphrase: 'BackupKey#2026',
        targetDir: tempDir,
        sourceDbPath: sourceDbPath,
        iterations: 10000,
      );
      expect(await backupFile.exists(), isTrue);
      expect(backupFile.path.endsWith('.llbak'), isTrue);

      // Seed target DB with a different transaction to prove swap replaces it cleanly
      final tgtDb = await databaseFactoryFfi.openDatabase(
        targetDbPath,
        options: OpenDatabaseOptions(
          version: 7,
          onCreate: (db, _) => DatabaseService.createSchema(db),
        ),
      );
      final tgtService = DatabaseService.withDatabase(tgtDb);
      await tgtService.insertTransaction(
        TransactionModel(
          id: 'old-target-tx',
          userId: 'user-bak-1',
          date: '2026-12-01',
          amount: 5000,
          direction: 'debit',
          rawDescription: 'OLD',
          cleanMerchantName: 'Old Row',
          categoryId: 'cat_other',
          categoryName: 'Other',
          reviewStatus: ReviewStatuses.confirmed,
          hash: 'fp-old',
          fingerprint: 'fp-old',
        ),
        userId: 'user-bak-1',
      );
      await tgtDb.close();

      final encryptedBytes = await backupFile.readAsBytes();
      final result =
          await BackupService.instance.restoreEncryptedBackupFromBytes(
        encryptedBytes: encryptedBytes,
        passphrase: 'BackupKey#2026',
        dbService: tgtService,
        targetDbPath: targetDbPath,
        factory: databaseFactoryFfi,
      );

      expect(result.totalRows, 1);

      final reopened = await databaseFactoryFfi.openDatabase(targetDbPath);
      final restoredService = DatabaseService.withDatabase(reopened);
      final rows =
          await restoredService.getAllTransactions(userId: 'user-bak-1');
      expect(rows.length, 1);
      expect(rows.first.id, 'bak-uuid-001');
      expect(rows.first.source, TransactionSources.manual);
      await reopened.close();
    });

    test('Rejects non-SQLite payload without overwriting existing live DB',
        () async {
      final tempDir = await Directory.systemTemp.createTemp('ll_badbak_test_');
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final targetDbPath = p.join(tempDir.path, 'live.db');
      final liveDb = await databaseFactoryFfi.openDatabase(
        targetDbPath,
        options: OpenDatabaseOptions(
          version: 7,
          onCreate: (db, _) => DatabaseService.createSchema(db),
        ),
      );
      final liveService = DatabaseService.withDatabase(liveDb);
      await liveService.insertTransaction(
        TransactionModel(
          id: 'keep-me-safe',
          userId: 'user-safe',
          date: '2026-12-18',
          amount: 25000,
          direction: 'debit',
          rawDescription: 'KEEP ME',
          cleanMerchantName: 'Keep Me',
          categoryId: 'cat_other',
          categoryName: 'Other',
          reviewStatus: ReviewStatuses.confirmed,
          hash: 'fp-keep',
          fingerprint: 'fp-keep',
        ),
        userId: 'user-safe',
      );
      await liveDb.close();

      final badEncrypted = await BackupService.encryptBytes(
        plainBytes: Uint8List.fromList('NOT A SQLITE FILE'.codeUnits),
        passphrase: 'ValidPass123',
        iterations: 10000,
      );

      await expectLater(
        () => BackupService.instance.restoreEncryptedBackupFromBytes(
          encryptedBytes: badEncrypted,
          passphrase: 'ValidPass123',
          dbService: liveService,
          targetDbPath: targetDbPath,
          factory: databaseFactoryFfi,
        ),
        throwsA(isA<FormatException>()),
      );

      final verifiedDb = await databaseFactoryFfi.openDatabase(targetDbPath);
      final rows = await DatabaseService.withDatabase(verifiedDb)
          .getAllTransactions(userId: 'user-safe');
      expect(rows.length, 1);
      expect(rows.first.id, 'keep-me-safe');
      await verifiedDb.close();
    });
  });
}
