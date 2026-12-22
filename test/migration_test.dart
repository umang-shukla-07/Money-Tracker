import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:ledgerlens/models/transaction_model.dart';
import 'package:ledgerlens/services/database_service.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  group('Database v1 to v2 Migration & User Isolation Tests', () {
    late Database db;

    setUp(() async {
      db = await databaseFactory.openDatabase(
        inMemoryDatabasePath,
        options: OpenDatabaseOptions(singleInstance: false),
      );
      // Construct v1 schema
      await db.execute('''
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

      await db.execute('''
        CREATE TABLE categories (
          id TEXT PRIMARY KEY,
          name TEXT NOT NULL UNIQUE,
          icon TEXT NOT NULL,
          color TEXT NOT NULL,
          is_system INTEGER NOT NULL DEFAULT 0,
          description TEXT
        );
      ''');
    });

    tearDown(() async {
      await db.close();
    });

    test(
        'v1 to v2 migration preserves existing transactions and adds user_id, updated_at, deleted',
        () async {
      // 1. Seed existing transactions in v1
      await db.insert('transactions', {
        'id': 'txn_v1_001',
        'date': '2026-10-15',
        'amount': 45000,
        'direction': 'debit',
        'raw_description': 'UPI/SWIGGY/123456/PAYMENT',
        'clean_merchant_name': 'Swiggy',
        'category_name': 'Food & Dining',
        'confidence': 0.98,
        'review_status': 'confirmed',
        'hash': 'hash_v1_swiggy',
        'balance': 2500000,
        'bank_format': 'HDFC',
        'notes': 'Dinner order',
      });

      await db.insert('transactions', {
        'id': 'txn_v1_002',
        'date': '2026-10-16',
        'amount': 1200000,
        'direction': 'credit',
        'raw_description': 'NEFT/SALARY/OCTOBER',
        'clean_merchant_name': 'Employer Payroll',
        'category_name': 'Salary & Income',
        'confidence': 0.99,
        'review_status': 'confirmed',
        'hash': 'hash_v1_salary',
        'balance': 3700000,
        'bank_format': 'HDFC',
      });

      // 2. Perform v1 -> current schema upgrade migration using DatabaseService.upgradeSchema
      await DatabaseService.upgradeSchema(
          db, 1, DatabaseService.schemaVersion);

      // 3. Verify data preservation and explicit local_profile ownership
      final rows = await db.query('transactions', orderBy: 'date ASC');
      expect(rows.length, 2);

      final first = rows[0];
      expect(first['id'], 'txn_v1_001');
      expect(first['clean_merchant_name'], 'Swiggy');
      expect(first['amount'], 45000);
      expect(first['deleted'], 0);
      expect(first['sync_enabled'], 0);
      expect(first['updated_at'], '2026-10-15T00:00:00.000Z');
      expect(first['user_id'], DatabaseService.localProfileId);

      final second = rows[1];
      expect(second['id'], 'txn_v1_002');
      expect(second['clean_merchant_name'], 'Employer Payroll');
      expect(second['amount'], 1200000);
      expect(second['deleted'], 0);
      expect(second['sync_enabled'], 0);
      expect(second['updated_at'], '2026-10-16T00:00:00.000Z');
      expect(second['user_id'], DatabaseService.localProfileId);
    });

    test(
        'A4: Authenticated accounts never access local_profile rows unless explicitly imported',
        () async {
      await DatabaseService.upgradeSchema(
          db, 1, DatabaseService.schemaVersion);
      final dbService = DatabaseService.withDatabase(db);

      const accountA = 'user_sibling_alpha_111';
      const accountB = 'user_sibling_beta_222';

      // Insert unassigned / local-profile transaction (signed out)
      await dbService.insertTransaction(
        TransactionModel(
          id: 'txn_local_1',
          date: '2026-10-20',
          amount: 32000,
          direction: 'debit',
          rawDescription: 'BLINKIT/GROCERIES',
          cleanMerchantName: 'Blinkit',
          categoryName: 'Groceries',
          confidence: 0.95,
          reviewStatus: 'confirmed',
          hash: 'hash_blinkit_1',
        ),
      );

      // Insert Account A and Account B transactions
      await dbService.insertTransaction(
        TransactionModel(
          id: 'txn_acct_a',
          date: '2026-10-21',
          amount: 50000,
          direction: 'debit',
          rawDescription: 'SWIGGY/A',
          cleanMerchantName: 'Swiggy A',
          categoryName: 'Food & Dining',
          hash: 'hash_acct_a',
        ),
        userId: accountA,
      );
      await dbService.insertTransaction(
        TransactionModel(
          id: 'txn_acct_b',
          date: '2026-10-21',
          amount: 80000,
          direction: 'debit',
          rawDescription: 'ZOMATO/B',
          cleanMerchantName: 'Zomato B',
          categoryName: 'Food & Dining',
          hash: 'hash_acct_b',
        ),
        userId: accountB,
      );

      // Neither Account A nor Account B sees local_profile or the other's records
      final aRows = await dbService.getAllTransactions(userId: accountA);
      expect(aRows.map((t) => t.id).toList(), ['txn_acct_a']);

      final bRows = await dbService.getAllTransactions(userId: accountB);
      expect(bRows.map((t) => t.id).toList(), ['txn_acct_b']);

      // Signed-out local profile sees ONLY local_profile records
      final localRows = await dbService.getAllTransactions(userId: null);
      expect(localRows.map((t) => t.id).toList(), ['txn_local_1']);
      expect(localRows.first.userId, DatabaseService.localProfileId);

      // Explicit user opt-in transfers local-profile rows ONLY to chosen account
      final moved = await dbService.transferLocalProfileToUser(accountA);
      expect(moved, 1);

      expect(
          (await dbService.getAllTransactions(userId: accountA))
              .map((t) => t.id)
              .toSet(),
          {'txn_acct_a', 'txn_local_1'});
      expect(
          (await dbService.getAllTransactions(userId: accountB))
              .map((t) => t.id)
              .toList(),
          ['txn_acct_b']);
      expect(await dbService.getAllTransactions(userId: null), isEmpty);
    });

    test(
        'Multi-user isolation: User A queries never return User B transactions',
        () async {
      await DatabaseService.upgradeSchema(
          db, 1, DatabaseService.schemaVersion);

      const siblingA = 'sibling_alpha_uuid';
      const siblingB = 'sibling_beta_uuid';

      // Insert User A transactions
      final txnA1 = TransactionModel(
        id: 'txn_a_1',
        date: '2026-10-01',
        amount: 50000,
        direction: 'debit',
        rawDescription: 'AMZN/ALPHA',
        cleanMerchantName: 'Amazon Alpha',
        categoryName: 'Shopping',
        confidence: 0.95,
        reviewStatus: 'confirmed',
        hash: 'hash_a_1',
        userId: siblingA,
        updatedAt: '2026-10-01T12:00:00.000Z',
      );
      final txnA2 = TransactionModel(
        id: 'txn_a_2',
        date: '2026-10-02',
        amount: 15000,
        direction: 'debit',
        rawDescription: 'SWIGGY/ALPHA',
        cleanMerchantName: 'Swiggy Alpha',
        categoryName: 'Food & Dining',
        confidence: 0.95,
        reviewStatus: 'confirmed',
        hash: 'hash_a_2',
        userId: siblingA,
        updatedAt: '2026-10-02T12:00:00.000Z',
      );

      // Insert User B transactions
      final txnB1 = TransactionModel(
        id: 'txn_b_1',
        date: '2026-10-01',
        amount: 80000,
        direction: 'debit',
        rawDescription: 'FLIPKART/BETA',
        cleanMerchantName: 'Flipkart Beta',
        categoryName: 'Shopping',
        confidence: 0.95,
        reviewStatus: 'confirmed',
        hash: 'hash_b_1',
        userId: siblingB,
        updatedAt: '2026-10-01T14:00:00.000Z',
      );

      await db.insert('transactions', txnA1.toMap());
      await db.insert('transactions', txnA2.toMap());
      await db.insert('transactions', txnB1.toMap());

      // Query User A
      final resultsA = await db.query(
        'transactions',
        where: 'deleted = 0 AND user_id = ?',
        whereArgs: [siblingA],
      );
      expect(resultsA.length, 2);
      expect(resultsA.every((r) => r['user_id'] == siblingA), isTrue);
      expect(resultsA.any((r) => r['id'] == 'txn_b_1'), isFalse);

      // Query User B
      final resultsB = await db.query(
        'transactions',
        where: 'deleted = 0 AND user_id = ?',
        whereArgs: [siblingB],
      );
      expect(resultsB.length, 1);
      expect(resultsB.first['id'], 'txn_b_1');
      expect(resultsB.first['user_id'], siblingB);
      expect(resultsB.any((r) => r['id'] == 'txn_a_1' || r['id'] == 'txn_a_2'),
          isFalse);
    });

    test(
        'A3: v3 to v4 migration preserves auto distinctly, normalizes legacy statuses, and adds CHECK constraint',
        () async {
      // Upgrade empty v1 table to v3 (before CHECK constraint existed)
      await DatabaseService.upgradeSchema(db, 1, 3);

      Future<void> seedV3(String id, String status, String hash) async {
        await db.insert('transactions', {
          'id': id,
          'date': '2026-10-10',
          'amount': 10000,
          'direction': 'debit',
          'raw_description': 'DESC',
          'clean_merchant_name': 'Merchant',
          'category_name': 'Other',
          'confidence': 0.9,
          'review_status': status,
          'hash': hash,
          'updated_at': '2026-10-10T00:00:00.000Z',
          'deleted': 0,
          'sync_enabled': 1,
        });
      }

      await seedV3('t_auto', 'auto', 'h1');
      await seedV3('t_conf', 'confirmed', 'h2');
      await seedV3('t_rev', 'needs_review', 'h3');
      await seedV3('t_flag', 'flagged', 'h4');
      await seedV3('t_legacy_auto', 'auto_categorized', 'h5');
      await seedV3('t_legacy_conf', 'verified', 'h6');
      await seedV3('t_legacy_pend', 'pending', 'h7');
      await seedV3('t_unknown', 'mystery_status', 'h8');

      await DatabaseService.upgradeSchema(db, 3, 4);

      Future<String> statusOf(String id) async {
        final rows =
            await db.query('transactions', where: 'id = ?', whereArgs: [id]);
        return rows.first['review_status'] as String;
      }

      expect(await statusOf('t_auto'),
          'auto'); // MUST NOT convert auto -> confirmed
      expect(await statusOf('t_conf'), 'confirmed');
      expect(await statusOf('t_rev'), 'needs_review');
      expect(await statusOf('t_flag'), 'flagged');
      expect(await statusOf('t_legacy_auto'), 'auto');
      expect(await statusOf('t_legacy_conf'), 'confirmed');
      expect(await statusOf('t_legacy_pend'), 'needs_review');
      expect(await statusOf('t_unknown'), 'needs_review');

      // SQLite CHECK constraint must now reject raw invalid status writes
      await expectLater(
        db.insert('transactions', {
          'id': 't_bad_raw',
          'date': '2026-10-10',
          'amount': 10000,
          'direction': 'debit',
          'raw_description': 'DESC',
          'clean_merchant_name': 'Merchant',
          'category_name': 'Other',
          'confidence': 0.9,
          'review_status': 'invalid_status',
          'hash': 'h_bad',
          'updated_at': '2026-10-10T00:00:00.000Z',
          'deleted': 0,
          'sync_enabled': 1,
        }),
        throwsA(isA<DatabaseException>()),
      );
    });

    test(
        'Phase 3: v1 -> v7 full upgrade preserves all existing transactions and adds source column',
        () async {
      await db.insert('transactions', {
        'id': 'legacy_v1_row',
        'date': '2026-09-15',
        'amount': 99000,
        'direction': 'debit',
        'raw_description': 'UPI/998877/Zomato',
        'clean_merchant_name': 'Zomato',
        'category_name': 'Food & Dining',
        'confidence': 0.92,
        'review_status': 'auto',
        'hash': 'h_zomato_legacy',
      });

      await DatabaseService.upgradeSchema(db, 1, 7);

      final rows = await db
          .query('transactions', where: 'id = ?', whereArgs: ['legacy_v1_row']);
      expect(rows.length, 1);
      expect(rows.first['clean_merchant_name'], 'Zomato');
      expect(rows.first['amount'], 99000);
      expect(rows.first['source'], 'statement');
      expect(rows.first['user_id'], DatabaseService.localProfileId);
      expect(rows.first['fingerprint'], 'h_zomato_legacy');
    });
  });
}
