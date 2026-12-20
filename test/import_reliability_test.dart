import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:ledgerlens/models/transaction_model.dart';
import 'package:ledgerlens/providers/finance_provider.dart';
import 'package:ledgerlens/screens/upload_screen.dart';
import 'package:ledgerlens/services/database_service.dart';
import 'package:ledgerlens/services/statement_parser.dart';

class _MockImportFinanceProvider extends FinanceProvider {
  _MockImportFinanceProvider() : super(autoInit: false);

  int importCalls = 0;
  String? lastImportedContent;
  BankFormat? lastFormat;

  @override
  Future<Map<String, int>> importStatement(String csvContent,
      {BankFormat? format}) async {
    importCalls++;
    lastImportedContent = csvContent;
    lastFormat = format;
    final parsed =
        StatementParserService.parseCsv(csvContent, forceFormat: format);
    if (parsed.isEmpty) {
      throw const FormatException('No valid transactions found in this file.');
    }
    return {
      'total': parsed.length,
      'imported': parsed.length,
      'duplicates': 0,
    };
  }
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  group('Phase A1 — Statement Import Reliability & No Fake Fallback Tests', () {
    late Database db;

    const validHdfcCsv =
        '''Date,Narration,Chq./Ref.No.,Value Dt,Withdrawal Amt.,Deposit Amt.,Closing Balance
01/10/24,SALARY CREDIT - OCT 2024 - ACME CORP,0001001,01/10/24,,150000.00,200000.00
02/10/24,ACH Dr-ZERODHA BROKING-MUTUAL FUND SIP 12345,ACH892182,02/10/24,10000.00,,190000.00
03/10/24,UPI/428381928391/Swiggy/swiggy@icici/Order 92831,428381928391,03/10/24,450.00,,189550.00''';

    setUp(() async {
      db = await databaseFactory.openDatabase(
        inMemoryDatabasePath,
        options: OpenDatabaseOptions(singleInstance: false),
      );
      await DatabaseService.createSchema(db);
    });

    tearDown(() async {
      await db.close();
    });

    test(
        'Valid bank statement imports atomically and returns confirmed DB counts',
        () async {
      final parsed = StatementParserService.parseCsv(validHdfcCsv,
          forceFormat: BankFormat.hdfc);
      expect(parsed.length, 3);

      final stats = await DatabaseService.insertTransactionsBatchWithDb(
        db,
        parsed,
        userId: 'user_a',
      );

      expect(stats['total'], 3);
      expect(stats['imported'], 3);
      expect(stats['duplicates'], 0);

      final saved = await db.query('transactions');
      expect(saved.length, 3);
      expect(saved.every((row) => row['user_id'] == 'user_a'), isTrue);
    });

    test(
        'Corrupted or unsupported content parses zero rows without inserting sample transactions',
        () async {
      const corruptedCsv = 'not,a,valid\x00bank\xFFbinary_blob';
      final parsedGarbage = StatementParserService.parseCsv(corruptedCsv);
      expect(parsedGarbage, isEmpty);

      final parsedEmpty = StatementParserService.parseCsv('   \n  ');
      expect(parsedEmpty, isEmpty);

      final saved = await db.query('transactions');
      expect(saved, isEmpty);
    });

    test('Duplicate statement import skips existing records accurately',
        () async {
      final parsed = StatementParserService.parseCsv(validHdfcCsv,
          forceFormat: BankFormat.hdfc);

      final firstRun =
          await DatabaseService.insertTransactionsBatchWithDb(db, parsed);
      expect(firstRun['imported'], 3);
      expect(firstRun['duplicates'], 0);

      final secondRun =
          await DatabaseService.insertTransactionsBatchWithDb(db, parsed);
      expect(secondRun['total'], 3);
      expect(secondRun['imported'], 0);
      expect(secondRun['duplicates'], 3);

      final rows = await db.query('transactions');
      expect(rows.length, 3);
    });

    test(
        'Atomic batch rollback prevents partial import when an insert fails mid-batch',
        () async {
      await db.execute('''
        CREATE TRIGGER fail_on_second_row
        BEFORE INSERT ON transactions
        WHEN NEW.id = 'txn_fail_2'
        BEGIN
          SELECT RAISE(ABORT, 'Simulated SQLite write failure');
        END;
      ''');

      final batch = [
        TransactionModel(
          id: 'txn_ok_1',
          date: '2026-10-01',
          amount: 50000,
          direction: 'debit',
          rawDescription: 'UPI/SWIGGY',
          cleanMerchantName: 'Swiggy',
          categoryName: 'Food & Dining',
          hash: 'hash_ok_1',
        ),
        TransactionModel(
          id: 'txn_fail_2',
          date: '2026-10-02',
          amount: 75000,
          direction: 'debit',
          rawDescription: 'UPI/ZOMATO',
          cleanMerchantName: 'Zomato',
          categoryName: 'Food & Dining',
          hash: 'hash_fail_2',
        ),
      ];

      await expectLater(
        DatabaseService.insertTransactionsBatchWithDb(db, batch),
        throwsA(isA<DatabaseException>()),
      );

      // First row MUST have been rolled back so zero partial data remains
      final rows = await db.query('transactions');
      expect(rows, isEmpty);
    });

    testWidgets(
        'UploadScreen requires explicit Demo Mode confirmation before loading sample data',
        (WidgetTester tester) async {
      final mockFinance = _MockImportFinanceProvider();

      await tester.pumpWidget(
        ChangeNotifierProvider<FinanceProvider>.value(
          value: mockFinance,
          child: const MaterialApp(home: UploadScreen()),
        ),
      );

      expect(
          find.text('Supported: CSV, TXT, Excel (.xlsx/.xls), PDF statements'),
          findsOneWidget);
      expect(find.text('Demo Mode'), findsOneWidget);
      expect(find.text('Load Demo Mode Transactions'), findsOneWidget);

      await tester.drag(find.byType(ListView), const Offset(0, -400));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Load Demo Mode Transactions'));
      await tester.pumpAndSettle();

      // Confirmation dialog must appear and not import until explicitly confirmed
      expect(find.text('Load Demo Mode Data?'), findsOneWidget);
      expect(mockFinance.importCalls, 0);

      // Canceling dialog imports nothing
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(mockFinance.importCalls, 0);

      // Confirming explicitly loads Demo Mode sample data
      await tester.tap(find.text('Load Demo Mode Transactions'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Load Demo Data'));
      await tester.pumpAndSettle();

      expect(mockFinance.importCalls, 1);
      expect(find.textContaining('Demo Mode: 3 sample transactions saved'),
          findsOneWidget);
    });
  });
}
