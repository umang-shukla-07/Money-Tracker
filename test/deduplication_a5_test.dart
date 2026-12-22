import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:ledgerlens/models/transaction_model.dart';
import 'package:ledgerlens/services/database_service.dart';
import 'package:ledgerlens/services/statement_parser.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  group(
      'Phase A5 — UUID Primary IDs, Bank Reference & Scoped Deduplication Tests',
      () {
    late Database db;
    late DatabaseService dbService;

    final uuidRegex = RegExp(
      r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
    );

    setUp(() async {
      db = await databaseFactory.openDatabase(
        inMemoryDatabasePath,
        options: OpenDatabaseOptions(singleInstance: false),
      );
      await DatabaseService.createSchema(db);
      dbService = DatabaseService.withDatabase(db);
    });

    tearDown(() async {
      await db.close();
    });

    test(
        '1. Importing the same statement twice assigns UUIDs and skips exact duplicates',
        () async {
      const hdfcCsv =
          '''Date,Narration,Chq./Ref.No.,Value Dt,Withdrawal Amt.,Deposit Amt.,Closing Balance
01/10/24,SALARY CREDIT - OCT 2024 - ACME CORP,0001001,01/10/24,,150000.00,200000.00
02/10/24,ACH Dr-ZERODHA BROKING-MUTUAL FUND SIP 12345,ACH892182,02/10/24,10000.00,,190000.00
03/10/24,UPI/428381928391/Swiggy/swiggy@icici/Order 92831,428381928391,03/10/24,642.50,,189357.50''';

      final firstParsed = StatementParserService.parseCsv(hdfcCsv);
      expect(firstParsed.length, 3);
      for (final t in firstParsed) {
        expect(uuidRegex.hasMatch(t.id), isTrue);
      }

      final run1 = await DatabaseService.insertTransactionsBatchWithDb(
          db, firstParsed,
          userId: 'acct_a');
      expect(run1['imported'], 3);
      expect(run1['duplicates'], 0);

      // Re-parse (generates new UUIDs, same fingerprints/bank references) & re-import
      final secondParsed = StatementParserService.parseCsv(hdfcCsv);
      expect(
          secondParsed
              .map((t) => t.id)
              .toSet()
              .intersection(firstParsed.map((t) => t.id).toSet()),
          isEmpty);

      final run2 = await DatabaseService.insertTransactionsBatchWithDb(
          db, secondParsed,
          userId: 'acct_a');
      expect(run2['imported'], 0);
      expect(run2['duplicates'], 3);

      expect((await dbService.getAllTransactions(userId: 'acct_a')).length, 3);
    });

    test(
        '2. Two legitimate purchases with identical date, merchant, and amount are NEVER merged or dropped',
        () async {
      // Case A: Distinct bank references (two ₹250 Starbucks UPI payments on the same day)
      const sameDayWithRefs =
          '''Date,Narration,Chq./Ref.No.,Value Dt,Withdrawal Amt.,Deposit Amt.,Closing Balance
18/10/24,UPI/428381000001/Starbucks/starbucks@axis/Morning Coffee,428381000001,18/10/24,250.00,,9750.00
18/10/24,UPI/428381000002/Starbucks/starbucks@axis/Evening Coffee,428381000002,18/10/24,250.00,,9500.00''';

      final parsedRefs = StatementParserService.parseCsv(sameDayWithRefs);
      expect(parsedRefs.length, 2);
      expect(parsedRefs[0].id, isNot(equals(parsedRefs[1].id)));
      expect(parsedRefs[0].bankReference, '428381000001');
      expect(parsedRefs[1].bankReference, '428381000002');

      final statsRefs = await DatabaseService.insertTransactionsBatchWithDb(
          db, parsedRefs,
          userId: 'acct_a');
      expect(statsRefs['imported'], 2);
      expect(statsRefs['duplicates'], 0);

      // Case B: Generic CSV without bank reference or balance — two identical rows in one statement
      const sameDayNoRefs =
          '''Transaction_Date,Details,Spent,Received,Account_Balance
2024-10-19,Starbucks Bangalore,320.00,,
2024-10-19,Starbucks Bangalore,320.00,,''';

      final parsedNoRefs = StatementParserService.parseCsv(sameDayNoRefs);
      final statsNoRefs = await DatabaseService.insertTransactionsBatchWithDb(
          db, parsedNoRefs,
          userId: 'acct_b');
      expect(statsNoRefs['imported'], 2);
      expect(statsNoRefs['duplicates'], 0);

      // Re-importing the exact same no-ref CSV deduplicates both rows cleanly
      final reimportNoRefs =
          await DatabaseService.insertTransactionsBatchWithDb(
        db,
        StatementParserService.parseCsv(sameDayNoRefs),
        userId: 'acct_b',
      );
      expect(reimportNoRefs['imported'], 0);
      expect(reimportNoRefs['duplicates'], 2);
    });

    test(
        '3. Two different accounts importing identical statements have zero cross-account ID or hash conflicts',
        () async {
      const sharedCsv =
          '''Date,Narration,Chq./Ref.No.,Value Dt,Withdrawal Amt.,Deposit Amt.,Closing Balance
05/10/24,BILLDESK*BESCOM*ELECTRICITY 492019,BD991827,05/10/24,2850.00,,50000.00''';

      final parsedA = StatementParserService.parseCsv(sharedCsv);
      final parsedB = StatementParserService.parseCsv(sharedCsv);

      final resA = await DatabaseService.insertTransactionsBatchWithDb(
          db, parsedA,
          userId: 'user_alpha');
      final resB = await DatabaseService.insertTransactionsBatchWithDb(
          db, parsedB,
          userId: 'user_beta');

      expect(resA['imported'], 1);
      expect(resB['imported'], 1);

      final txnsA = await dbService.getAllTransactions(userId: 'user_alpha');
      final txnsB = await dbService.getAllTransactions(userId: 'user_beta');

      expect(txnsA.length, 1);
      expect(txnsB.length, 1);
      expect(txnsA.first.id, isNot(equals(txnsB.first.id)));
      expect(txnsA.first.fingerprint, equals(txnsB.first.fingerprint));
    });

    test(
        '4. Slightly different statement exports: bank reference deduplicates, uncertain unreferenced match goes to Review',
        () async {
      // Export 1 with bank reference
      const export1WithRef =
          '''Date,Narration,Chq./Ref.No.,Value Dt,Withdrawal Amt.,Deposit Amt.,Closing Balance
03/10/24,UPI/428381928391/Swiggy/swiggy@icici/Order 92831,428381928391,03/10/24,642.50,,259758.00''';

      // Export 2: slightly different date format, narration wording & omitted balance, SAME bank reference
      const export2WithSameRef =
          '''Transaction_Date,Details,Spent,Received,Account_Balance,Reference
2024-10-03,UPI SWIGGY ORDER 92831,642.50,,,428381928391''';

      final r1 = await DatabaseService.insertTransactionsBatchWithDb(
        db,
        StatementParserService.parseCsv(export1WithRef),
        userId: 'acct_export',
      );
      final r2 = await DatabaseService.insertTransactionsBatchWithDb(
        db,
        StatementParserService.parseCsv(export2WithSameRef),
        userId: 'acct_export',
      );

      expect(r1['imported'], 1);
      expect(r2['imported'], 0);
      expect(r2['duplicates'], 1);

      // Export A without bank reference vs Export B slightly different narration without bank reference -> Review queue!
      const exportAUnref =
          '''Transaction_Date,Details,Spent,Received,Account_Balance
2024-10-12,Starbucks Coffee,450.00,,''';
      const exportBUnref =
          '''Transaction_Date,Details,Spent,Received,Account_Balance
2024-10-12,POS 421456XXXXXX1234 STARBUCKS COFFEE IN,450.00,,''';

      final u1 = await DatabaseService.insertTransactionsBatchWithDb(
        db,
        StatementParserService.parseCsv(exportAUnref),
        userId: 'acct_unref',
      );
      final u2 = await DatabaseService.insertTransactionsBatchWithDb(
        db,
        StatementParserService.parseCsv(exportBUnref),
        userId: 'acct_unref',
      );

      expect(u1['imported'], 1);
      // Uncertain match MUST be kept and sent to Review Queue rather than silently deleted
      expect(u2['imported'], 1);
      expect(u2['duplicates'], 0);
      expect(u2['flaggedForReview'], 1);

      final acctRows = await dbService.getAllTransactions(userId: 'acct_unref');
      expect(acctRows.length, 2);
      final flagged = acctRows
          .firstWhere((t) => t.notes?.contains('Potential duplicate') ?? false);
      expect(flagged.reviewStatus, ReviewStatuses.needsReview);
    });

    test(
        '5. Database v5 -> v6 migration preserves existing IDs and removes global hash collision',
        () async {
      final legacyDb = await databaseFactory.openDatabase(
        inMemoryDatabasePath,
        options: OpenDatabaseOptions(singleInstance: false),
      );
      await legacyDb.execute('''
        CREATE TABLE transactions (
          id TEXT PRIMARY KEY,
          user_id TEXT,
          date TEXT NOT NULL,
          amount INTEGER NOT NULL,
          direction TEXT NOT NULL,
          raw_description TEXT NOT NULL,
          clean_merchant_name TEXT NOT NULL,
          category_id TEXT,
          category_name TEXT NOT NULL,
          confidence REAL NOT NULL DEFAULT 1.0,
          review_status TEXT NOT NULL DEFAULT 'auto' CHECK (review_status IN ('auto', 'confirmed', 'needs_review', 'flagged')),
          hash TEXT NOT NULL UNIQUE,
          balance INTEGER,
          bank_format TEXT,
          notes TEXT,
          updated_at TEXT NOT NULL,
          deleted INTEGER NOT NULL DEFAULT 0,
          sync_enabled INTEGER NOT NULL DEFAULT 1
        );
      ''');

      await legacyDb.insert('transactions', {
        'id': 'legacy_tx_12char',
        'user_id': 'user_1',
        'date': '2026-10-01',
        'amount': 50000,
        'direction': 'debit',
        'raw_description': 'SWIGGY',
        'clean_merchant_name': 'Swiggy',
        'category_name': 'Food & Dining',
        'confidence': 0.95,
        'review_status': 'confirmed',
        'hash': 'shared_legacy_hash_abc',
        'updated_at': '2026-10-01T10:00:00.000Z',
        'deleted': 0,
        'sync_enabled': 1,
      });

      await DatabaseService.upgradeSchema(
          legacyDb, 5, DatabaseService.schemaVersion);

      // Existing transaction ID is preserved and fingerprint backfilled
      final migratedRows = await legacyDb.query('transactions',
          where: 'id = ?', whereArgs: ['legacy_tx_12char']);
      expect(migratedRows.length, 1);
      expect(migratedRows.first['fingerprint'], 'shared_legacy_hash_abc');
      expect(migratedRows.first['bank_reference'], isNull);

      // Different user can insert a record with the same hash/fingerprint without collision
      final legacyService = DatabaseService.withDatabase(legacyDb);
      final inserted = await legacyService.insertTransaction(
        TransactionModel(
          id: UuidGenerator.v4(),
          date: '2026-10-01',
          amount: 50000,
          direction: 'debit',
          rawDescription: 'SWIGGY',
          cleanMerchantName: 'Swiggy',
          categoryName: 'Food & Dining',
          hash: 'shared_legacy_hash_abc',
          fingerprint: 'shared_legacy_hash_abc',
        ),
        userId: 'user_2',
      );
      expect(inserted, greaterThan(0));

      await legacyDb.close();
    });
  });
}
