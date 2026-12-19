import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:ledgerlens/models/transaction_model.dart';
import 'package:ledgerlens/providers/finance_provider.dart';
import 'package:ledgerlens/screens/main_shell.dart';
import 'package:ledgerlens/services/backup_service.dart';
import 'package:ledgerlens/services/database_service.dart';
import 'package:ledgerlens/services/sms_ingestion_service.dart';
import 'package:ledgerlens/services/sms_parser.dart';
import 'package:ledgerlens/services/statement_parser.dart';
import 'package:ledgerlens/theme/app_theme.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';
import 'package:sqflite/sqflite.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  group('On-Device Android Hardware Integration Suite', () {
    testWidgets(
        'Native SQLite v1->v7 migration, AES-256-GCM backup/restore, SMS channel & cross-source dedup',
        (tester) async {
      final tempBase = await getTemporaryDirectory();
      final sandbox = await Directory(
        p.join(
            tempBase.path, 'll_e2e_${DateTime.now().millisecondsSinceEpoch}'),
      ).create(recursive: true);

      try {
        final dbPath = p.join(sandbox.path, 'e2e_v1.db');
        final restorePath = p.join(sandbox.path, 'e2e_restored.db');

        // 1. Create a legacy v1 SQLite database on real Android SQLite & upgrade to v7
        final db = await openDatabase(
          dbPath,
          version: 1,
          onCreate: (d, _) async {
            await d.execute('''
              CREATE TABLE transactions (
                id TEXT PRIMARY KEY,
                date TEXT NOT NULL,
                amount INTEGER NOT NULL,
                direction TEXT NOT NULL,
                raw_description TEXT NOT NULL,
                clean_merchant_name TEXT NOT NULL,
                category_name TEXT NOT NULL,
                category_id TEXT,
                confidence REAL NOT NULL,
                review_status TEXT NOT NULL,
                hash TEXT NOT NULL,
                balance INTEGER,
                bank_format TEXT,
                notes TEXT
              );
            ''');
          },
        );
        await db.insert('transactions', {
          'id': 'legacy-device-1',
          'date': '2026-12-10',
          'amount': 45000,
          'direction': 'debit',
          'raw_description': 'UPI/998811/Swiggy',
          'clean_merchant_name': 'Swiggy',
          'category_name': 'Food & Dining',
          'confidence': 0.95,
          'review_status': 'confirmed',
          'hash': 'hash-legacy-dev-1',
        });
        await DatabaseService.upgradeSchema(
            db, 1, DatabaseService.schemaVersion);
        await db.setVersion(DatabaseService.schemaVersion);

        final dbService = DatabaseService.withDatabase(db);
        final rowsAfterUpgrade =
            await dbService.getAllTransactions(userId: null);
        expect(rowsAfterUpgrade.length, 1);
        expect(rowsAfterUpgrade.first.source, TransactionSources.statement);

        // 2. Test Statement import + cross-source SMS dedup on real Android SQLite
        final csvRows = StatementParserService.parseCsv(
          'Date,Narration,Chq./Ref.No.,Value Dt,Withdrawal Amt.,Deposit Amt.,Closing Balance\n'
          '15/12/26,UPI/428381928391/Zomato/zomato@icici,428381928391,15/12/26,320.00,,10000.00',
          forceFormat: BankFormat.hdfc,
        );
        final stmtStats = await dbService.insertTransactionsBatch(
          csvRows,
          userId: 'device-test-user',
        );
        expect(stmtStats['imported'], 1);

        final parsedSms = SmsParserService.parseBatch([
          SmsMessageData(
            sender: 'VM-HDFCBK',
            body:
                'Amt Sent Rs.320.00 From HDFC Bank A/C *1234 To ZOMATO On 15-12-26',
            receivedAt: DateTime(2026, 12, 15),
          ),
          SmsMessageData(
            sender: 'AX-AXISBK',
            body:
                'INR 250.00 debited from Axis Bank A/c XX9876 on 16-12-26 at SRI SAI STORE Ref 55667788',
            receivedAt: DateTime(2026, 12, 16),
          ),
        ]);
        final smsStats = await dbService.insertTransactionsBatch(
          parsedSms,
          userId: 'device-test-user',
          flagUncertainDuplicates: false,
        );
        expect(smsStats['duplicates'], 1); // Zomato deduped against statement
        expect(smsStats['imported'], 1); // Unknown merchant SMS imported
        await db.close();

        // 3. Test AES-256-GCM encrypted backup export + validated restore on real device
        final backupFile =
            await BackupService.instance.exportEncryptedBackupToFile(
          passphrase: 'OnDevicePass!2026',
          targetDir: sandbox,
          sourceDbPath: dbPath,
          iterations: 10000,
        );
        expect(await backupFile.exists(), isTrue);

        final encBytes = await backupFile.readAsBytes();
        await expectLater(
          () => BackupService.decryptBytes(
            encryptedBytes: encBytes,
            passphrase: 'WrongPassphrase',
          ),
          throwsA(isA<FormatException>()),
        );

        final dummyTarget = await openDatabase(
          restorePath,
          version: DatabaseService.schemaVersion,
          onCreate: (d, _) => DatabaseService.createSchema(d),
        );
        final dummyService = DatabaseService.withDatabase(dummyTarget);
        await dummyTarget.close();

        final restoreRes =
            await BackupService.instance.restoreEncryptedBackupFromBytes(
          encryptedBytes: encBytes,
          passphrase: 'OnDevicePass!2026',
          dbService: dummyService,
          targetDbPath: restorePath,
        );
        expect(restoreRes.totalRows, 3);

        final reopened = await openDatabase(restorePath);
        final restoredUserRows = await DatabaseService.withDatabase(reopened)
            .getAllTransactions(userId: 'device-test-user');
        expect(restoredUserRows.length, 2);
        await reopened.close();

        // 4. Test real Android Kotlin MethodChannel ('com.ledgerlens.app/sms')
        final smsReader = AndroidMethodChannelSmsReader();
        expect(smsReader.isSupportedPlatform, isTrue);
        final hasPerm = await smsReader.hasPermission();
        expect(hasPerm, isA<bool>());
        if (hasPerm) {
          final inbox = await smsReader.readRecentInboxMessages(daysBack: 1);
          expect(inbox, isA<List<SmsMessageData>>());
        }
      } finally {
        if (await sandbox.exists()) {
          await sandbox.delete(recursive: true);
        }
      }
    });

    testWidgets(
        'UI stress test: exercises MainShell 5-tab nav, Dash actions, Quick-Add, Upload, People, Review, Txns, Insights, Ask & Settings 3x on device',
        (tester) async {
      final provider = FinanceProvider(autoInit: false);

      await tester.pumpWidget(
        ChangeNotifierProvider<FinanceProvider>.value(
          value: provider,
          child: MaterialApp(
            theme: AppTheme.darkTheme,
            home: const MainShell(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Verify bottom navigation has exactly 5 clean tabs (no Upload, People, Review)
      final nav =
          tester.widget<BottomNavigationBar>(find.byType(BottomNavigationBar));
      expect(nav.items.length, 5);
      expect(
        nav.items.map((e) => e.label).toList(),
        ['Dash', 'Txns', 'Insights', 'Ask', 'Settings'],
      );

      // Exercise every screen and interactive option 3 full rounds on hardware
      for (var round = 0; round < 3; round++) {
        // 1. Dash Quick Actions -> Upload (test bank chips), People (segments), Review, Ask AI
        await tester.tap(find.text('Upload'));
        await tester.pumpAndSettle();
        expect(find.text('Import Bank Statement'), findsOneWidget);
        for (final bank in [
          'SBI',
          'ICICI',
          'Axis',
          'Kotak',
          'Generic',
          'HDFC'
        ]) {
          await tester.tap(find.text(bank));
          await tester.pump();
        }
        await tester.pageBack();
        await tester.pumpAndSettle();

        await tester.tap(find.text('People'));
        await tester.pumpAndSettle();
        expect(find.text('People & Shared'), findsOneWidget);
        await tester.tap(find.textContaining('Groups'));
        await tester.pump();
        await tester.tap(find.text('History').last);
        await tester.pump();
        await tester.tap(find.textContaining('People ('));
        await tester.pump();
        await tester.pageBack();
        await tester.pumpAndSettle();

        await tester.tap(find.text('Review'));
        await tester.pumpAndSettle();
        expect(find.text('Review Queue'), findsOneWidget);
        await tester.pageBack();
        await tester.pumpAndSettle();

        await tester.tap(find.text('Ask AI'));
        await tester.pumpAndSettle();
        expect(find.text('Ask Your Money'), findsOneWidget);

        // 2. Tap Ask prompt chips
        await tester.tap(find.text('Did I receive salary?').first);
        await tester.pumpAndSettle();

        // 3. Return to Dash via bottom nav and test Details -> & All -> links
        await tester.tap(
          find.descendant(
            of: find.byType(BottomNavigationBar),
            matching: find.text('Dash'),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Details →'));
        await tester.pumpAndSettle();
        expect(find.text('Spending Insights'), findsOneWidget);

        await tester.tap(
          find.descendant(
            of: find.byType(BottomNavigationBar),
            matching: find.text('Dash'),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('All →'));
        await tester.pumpAndSettle();
        expect(find.text('Transactions'), findsOneWidget);

        // 4. Exercise Txns filter chips
        for (final chip in [
          'Under ₹500',
          '₹500–₹5k',
          'Over ₹5k',
          'Income Only',
          'All',
        ]) {
          await tester.tap(find.text(chip));
          await tester.pump();
        }

        // 5. Visit Settings tab
        await tester.tap(
          find.descendant(
            of: find.byType(BottomNavigationBar),
            matching: find.text('Settings'),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('CLOUD SYNC (SUPABASE)'), findsOneWidget);

        // 6. Back to Dash & test Quick-Add FAB open/dismiss
        await tester.tap(
          find.descendant(
            of: find.byType(BottomNavigationBar),
            matching: find.text('Dash'),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byIcon(Icons.add));
        await tester.pumpAndSettle();
        expect(find.text('Quick-Add Entry'), findsOneWidget);
        expect(find.text('Save Transaction'), findsOneWidget);
        Navigator.of(tester.element(find.text('Quick-Add Entry'))).pop();
        await tester.pumpAndSettle();
      }

      expect(tester.takeException(), isNull);
    });
  });
}
