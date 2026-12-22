import 'package:flutter_test/flutter_test.dart';
import 'package:ledgerlens/models/people_models.dart';
import 'package:ledgerlens/models/transaction_model.dart';
import 'package:ledgerlens/services/database_service.dart';
import 'package:ledgerlens/services/people_ledger_service.dart';
import 'package:ledgerlens/services/query_engine.dart';
import 'package:ledgerlens/services/sync_service.dart';
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _StageASyncTransport implements MultiTableCloudSyncTransport {
  @override
  bool isReady = true;
  @override
  String? currentUserId;
  @override
  String? currentUserEmail;

  final List<String> pushOrder = [];
  final Map<String, List<Map<String, dynamic>>> tables = {
    'import_batches': [],
    'transactions': [],
    'transaction_refund_links': [],
    'people': [],
    'person_identifiers': [],
    'transaction_person_links': [],
    'expense_groups': [],
    'group_members': [],
    'person_debts': [],
    'group_expenses': [],
    'group_expense_splits': [],
    'debt_repayments': [],
  };

  _StageASyncTransport({this.currentUserId, this.currentUserEmail});

  @override
  Future<void> upsertTransactions(List<Map<String, dynamic>> rows) =>
      upsertTableRows('transactions', rows);

  @override
  Future<List<Map<String, dynamic>>> fetchTransactionsUpdatedAfter({
    required String userId,
    required String afterIso,
  }) =>
      fetchTableRowsUpdatedAfter(
        table: 'transactions',
        userId: userId,
        afterIso: afterIso,
      );

  @override
  Future<void> deleteAllUserTransactions({required String userId}) =>
      deleteAllUserRowsFromTable(table: 'transactions', userId: userId);

  @override
  Future<void> upsertTableRows(
      String table, List<Map<String, dynamic>> rows) async {
    pushOrder.add(table);
    final store = tables[table]!;
    for (final r in rows) {
      store.removeWhere((e) => e['id'] == r['id']);
      store.add(Map<String, dynamic>.from(r));
    }
  }

  @override
  Future<List<Map<String, dynamic>>> fetchTableRowsUpdatedAfter({
    required String table,
    required String userId,
    required String afterIso,
  }) async {
    final store = tables[table] ?? const [];
    return store
        .where((r) =>
            r['user_id'] == userId &&
            (r['updated_at'] as String).compareTo(afterIso) > 0)
        .map((r) => Map<String, dynamic>.from(r))
        .toList();
  }

  @override
  Future<void> deleteAllUserRowsFromTable({
    required String table,
    required String userId,
  }) async {
    tables[table]?.removeWhere((r) => r['user_id'] == userId);
  }
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  group('Blueprint Stage A — Foundation & Accounting', () {
    test('Fresh DB starts empty with zero silently seeded mock transactions',
        () async {
      final db = await openDatabase(
        inMemoryDatabasePath,
        version: DatabaseService.schemaVersion,
        onCreate: (d, _) => DatabaseService.createSchema(d),
      );
      addTearDown(db.close);

      final dbService = DatabaseService.withDatabase(db);
      final txns = await dbService.getAllTransactions();
      expect(txns, isEmpty);

      final rawCount = Sqflite.firstIntValue(
        await db.rawQuery('SELECT COUNT(*) FROM transactions;'),
      );
      expect(rawCount, 0);
    });

    test(
        'Migration v1 -> v9 and v8 -> v9 preserve existing rows and add Stage A schema',
        () async {
      // Simulate a v8 database with existing transactions and debts
      final db = await openDatabase(
        inMemoryDatabasePath,
        version: 1,
        onCreate: (d, _) async {
          await d.execute('''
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
              review_status TEXT NOT NULL DEFAULT 'auto',
              hash TEXT NOT NULL,
              fingerprint TEXT NOT NULL,
              bank_reference TEXT,
              balance INTEGER,
              bank_format TEXT,
              source TEXT NOT NULL DEFAULT 'statement',
              notes TEXT,
              updated_at TEXT NOT NULL,
              deleted INTEGER NOT NULL DEFAULT 0,
              sync_enabled INTEGER NOT NULL DEFAULT 1
            );
          ''');
          await DatabaseService.upgradeSchema(d, 7, 8);
        },
      );
      addTearDown(db.close);

      await db.insert('transactions', {
        'id': 'tx_v8_existing',
        'user_id': 'user-a',
        'date': '2026-04-01',
        'amount': 45000,
        'direction': 'debit',
        'raw_description': 'UPI/Swiggy',
        'clean_merchant_name': 'Swiggy',
        'category_name': 'Food & Dining',
        'confidence': 0.95,
        'review_status': 'confirmed',
        'hash': 'hash_v8',
        'fingerprint': 'fp_v8',
        'source': 'statement',
        'updated_at': '2026-04-01T10:00:00.000Z',
        'deleted': 0,
        'sync_enabled': 1,
      });

      await db.insert('person_debts', {
        'id': 'debt_v8',
        'user_id': 'user-a',
        'person_id': 'person_1',
        'direction': 'lent',
        'principal_amount': 100000,
        'paid_amount': 0,
        'date': '2026-04-02',
        'updated_at': '2026-04-02T10:00:00.000Z',
        'deleted': 0,
        'sync_enabled': 1,
      });

      await DatabaseService.upgradeSchema(db, 8, DatabaseService.schemaVersion);

      final dbService = DatabaseService.withDatabase(db);
      final migratedTxns = await dbService.getAllTransactions(userId: 'user-a');
      expect(migratedTxns.length, 1);
      expect(migratedTxns.first.id, 'tx_v8_existing');
      expect(migratedTxns.first.paymentStatus, PaymentStatuses.unknown);
      expect(migratedTxns.first.purpose, TransactionPurposes.ordinary);
      expect(migratedTxns.first.importBatchId, isNull);

      final debts = await dbService.getPersonDebts(userId: 'user-a');
      expect(debts.length, 1);
      expect(debts.first.linkedTransactionId, isNull);

      // Verify new Stage A tables exist and accept writes
      await dbService.insertImportBatch(
        ImportBatch(
          id: 'batch_1',
          userId: 'user-a',
          fileName: 'april.csv',
          fileType: 'csv',
          importedCount: 1,
        ),
        userId: 'user-a',
      );
      expect((await dbService.getImportBatches(userId: 'user-a')).length, 1);
    });

    test('SQLite v9 enforces valid payment_status and purpose CHECK constraints',
        () async {
      final db = await openDatabase(
        inMemoryDatabasePath,
        version: DatabaseService.schemaVersion,
        onCreate: (d, _) => DatabaseService.createSchema(d),
      );
      addTearDown(db.close);

      await expectLater(
        db.insert('transactions', {
          'id': 'bad_purpose',
          'user_id': 'user-a',
          'date': '2026-04-10',
          'amount': 5000,
          'direction': 'debit',
          'raw_description': 'DESC',
          'clean_merchant_name': 'Merchant',
          'category_name': 'Other',
          'confidence': 0.9,
          'review_status': 'auto',
          'payment_status': 'success',
          'purpose': 'bogus_purpose',
          'hash': 'h1',
          'fingerprint': 'h1',
          'updated_at': '2026-04-10T00:00:00.000Z',
          'deleted': 0,
          'sync_enabled': 1,
        }),
        throwsA(isA<DatabaseException>()),
      );

      await expectLater(
        db.insert('transactions', {
          'id': 'bad_pay_status',
          'user_id': 'user-a',
          'date': '2026-04-10',
          'amount': 5000,
          'direction': 'debit',
          'raw_description': 'DESC',
          'clean_merchant_name': 'Merchant',
          'category_name': 'Other',
          'confidence': 0.9,
          'review_status': 'auto',
          'payment_status': 'bogus_status',
          'purpose': 'ordinary',
          'hash': 'h2',
          'fingerprint': 'h2',
          'updated_at': '2026-04-10T00:00:00.000Z',
          'deleted': 0,
          'sync_enabled': 1,
        }),
        throwsA(isA<DatabaseException>()),
      );
    });

    test(
        'Person identifiers, transaction links, and batches isolate strictly per user',
        () async {
      final db = await openDatabase(
        inMemoryDatabasePath,
        version: DatabaseService.schemaVersion,
        onCreate: (d, _) => DatabaseService.createSchema(d),
      );
      addTearDown(db.close);
      final dbService = DatabaseService.withDatabase(db);

      await dbService.upsertPersonIdentifier(
        PersonIdentifier(
          id: 'pid_a',
          userId: 'user-a',
          personId: 'person_rahul',
          identifierType: IdentifierTypes.upiId,
          identifierValue: 'rahul@okaxis',
        ),
        userId: 'user-a',
      );
      await dbService.upsertPersonIdentifier(
        PersonIdentifier(
          id: 'pid_b',
          userId: 'user-b',
          personId: 'person_other',
          identifierType: IdentifierTypes.phone,
          identifierValue: '9876543210',
        ),
        userId: 'user-b',
      );

      final userAIds = await dbService.getPersonIdentifiers(userId: 'user-a');
      final userBIds = await dbService.getPersonIdentifiers(userId: 'user-b');
      expect(userAIds.map((e) => e.id), ['pid_a']);
      expect(userBIds.map((e) => e.id), ['pid_b']);

      // Ambiguous matches remain 'suggested' until explicitly confirmed
      final suggestedLink = TransactionPersonLink(
        id: 'link_1',
        userId: 'user-a',
        transactionId: 'tx_1',
        personId: 'person_rahul',
        confidence: 0.72,
        matchBasis: 'fuzzy_name',
        status: PersonLinkStatuses.suggested,
      );
      expect(suggestedLink.isSuggested, isTrue);
      expect(suggestedLink.isConfirmed, isFalse);

      await dbService.upsertTransactionPersonLink(suggestedLink,
          userId: 'user-a');
      await dbService.updateTransactionPersonLinkStatus(
        linkId: 'link_1',
        status: PersonLinkStatuses.confirmed,
        userId: 'user-a',
      );

      final linksA =
          await dbService.getTransactionPersonLinks(userId: 'user-a');
      final linksB =
          await dbService.getTransactionPersonLinks(userId: 'user-b');
      expect(linksA.single.isConfirmed, isTrue);
      expect(linksB, isEmpty);
    });

    test(
        'Blueprint §4.8 integer-paise accounting separates personal income/expense from loans, repayments, refunds, failed, and recoverable shared shares',
        () {
      final txns = [
        // 1. Real salary income: ₹1,00,000.00
        TransactionModel(
          id: 't_salary',
          date: '2026-04-01',
          amount: 10000000,
          direction: 'credit',
          rawDescription: 'SALARY',
          cleanMerchantName: 'Employer',
          categoryName: 'Salary & Income',
          paymentStatus: PaymentStatuses.success,
          purpose: TransactionPurposes.ordinary,
          hash: 'h_sal',
        ),
        // 2. Ordinary spending: ₹1,500.00
        TransactionModel(
          id: 't_food',
          date: '2026-04-02',
          amount: 150000,
          direction: 'debit',
          rawDescription: 'UPI/SWIGGY',
          cleanMerchantName: 'Swiggy',
          categoryName: 'Food & Dining',
          paymentStatus: PaymentStatuses.success,
          purpose: TransactionPurposes.ordinary,
          hash: 'h_food',
        ),
        // 3. Loan given to Rahul: ₹5,000.00 (NOT personal spending!)
        TransactionModel(
          id: 't_loan_given',
          date: '2026-04-03',
          amount: 500000,
          direction: 'debit',
          rawDescription: 'UPI/RAHUL',
          cleanMerchantName: 'Rahul',
          categoryName: 'Transfers',
          paymentStatus: PaymentStatuses.success,
          purpose: TransactionPurposes.loan,
          hash: 'h_loan',
        ),
        // 4. Repayment received from Rahul: ₹3,000.00 (NOT new income!)
        TransactionModel(
          id: 't_repay_in',
          date: '2026-04-04',
          amount: 300000,
          direction: 'credit',
          rawDescription: 'UPI/RAHUL RETURN',
          cleanMerchantName: 'Rahul',
          categoryName: 'Transfers',
          paymentStatus: PaymentStatuses.success,
          purpose: TransactionPurposes.repayment,
          hash: 'h_repay',
        ),
        // 5. Merchant refund: ₹400.00 (NOT new salary/income!)
        TransactionModel(
          id: 't_refund',
          date: '2026-04-05',
          amount: 40000,
          direction: 'credit',
          rawDescription: 'AMAZON REFUND',
          cleanMerchantName: 'Amazon',
          categoryName: 'Shopping',
          paymentStatus: PaymentStatuses.success,
          purpose: TransactionPurposes.refund,
          hash: 'h_ref',
        ),
        // 6. Failed UPI debit: ₹2,000.00 (Completely excluded!)
        TransactionModel(
          id: 't_failed',
          date: '2026-04-06',
          amount: 200000,
          direction: 'debit',
          rawDescription: 'UPI/FAILED TXN',
          cleanMerchantName: 'Electricity',
          categoryName: 'Bills & Utilities',
          paymentStatus: PaymentStatuses.failed,
          purpose: TransactionPurposes.ordinary,
          hash: 'h_fail',
        ),
        // 7. Shared dinner paid by user: ₹2,000.00 total, where self share = ₹500.00 and recoverable = ₹1,500.00
        TransactionModel(
          id: 't_shared',
          date: '2026-04-07',
          amount: 200000,
          direction: 'debit',
          rawDescription: 'TOIT BREWPUB',
          cleanMerchantName: 'Toit',
          categoryName: 'Food & Dining',
          paymentStatus: PaymentStatuses.success,
          purpose: TransactionPurposes.sharedExpense,
          hash: 'h_shared',
        ),
      ];

      final sharedExpense = GroupExpense(
        id: 'exp_dinner',
        groupId: 'grp_1',
        title: 'Team Dinner',
        totalAmount: 200000,
        paidByMemberId: 'm_self',
        paidByIsSelf: true,
        categoryName: 'Food & Dining',
        date: '2026-04-07',
        linkedTransactionId: 't_shared',
      );
      final splits = [
        GroupExpenseSplit(
          id: 'sp_self',
          expenseId: 'exp_dinner',
          groupId: 'grp_1',
          memberId: 'm_self',
          memberName: 'You',
          isSelf: true,
          shareAmount: 50000, // ₹500 personal share
        ),
        GroupExpenseSplit(
          id: 'sp_friend',
          expenseId: 'exp_dinner',
          groupId: 'grp_1',
          memberId: 'm_friend',
          memberName: 'Aarav',
          isSelf: false,
          shareAmount: 150000, // ₹1,500 recoverable
        ),
      ];

      final summary = PeopleLedgerService.computePersonalAccounting(
        transactions: txns,
        groupExpenses: [sharedExpense],
        groupSplits: splits,
      );

      // Personal income = ₹1,00,000.00 (excludes repayment ₹3,000 and refund ₹400)
      expect(summary.personalIncomePaise, 10000000);
      // Personal expense = ₹1,500 (ordinary) + ₹500 (your share of dinner) = ₹2,000.00
      expect(summary.personalExpensePaise, 200000);
      expect(summary.netPersonalSavingsPaise, 9800000);
      expect(summary.loansGivenPaise, 500000);
      expect(summary.repaymentsReceivedPaise, 300000);
      expect(summary.refundsReceivedPaise, 40000);
      expect(summary.sharedRecoverableOutflowPaise, 150000);
      expect(summary.failedCount, 1);
      expect(summary.categoryBreakdownPaise['Food & Dining'], 200000);
      expect(summary.categoryBreakdownPaise.containsKey('Bills & Utilities'),
          isFalse);

      // QueryEngine net savings also respects §4.8 purpose separation
      final qe =
          QueryEngine.executeQuery('What is my net savings and cashflow?', txns);
      // Note: without groupSplits passed to QueryEngine standalone, unlinked shared_expense is treated as recoverable,
      // and salary ₹1,00,000 minus ₹1,500 ordinary food = ₹98,500.00 (excludes failed/loan/repayment/refund)
      expect(qe.totalAmount, 98500.0);
    });

    test(
        'SyncService pushes import_batches before transactions and syncs new identity tables',
        () async {
      final db = await openDatabase(
        inMemoryDatabasePath,
        version: DatabaseService.schemaVersion,
        onCreate: (d, _) => DatabaseService.createSchema(d),
      );
      addTearDown(db.close);
      final dbService = DatabaseService.withDatabase(db);
      final transport = _StageASyncTransport(
        currentUserId: 'user-sync',
        currentUserEmail: 'sync@example.com',
      );
      final sync = SyncService.forTest(
        transport: transport,
        dbService: dbService,
      );

      await dbService.insertImportBatch(
        ImportBatch(
          id: 'batch_sync_1',
          userId: 'user-sync',
          fileName: 'hdfc.csv',
          fileType: 'csv',
          importedCount: 1,
          syncEnabled: true,
        ),
        userId: 'user-sync',
      );
      await dbService.upsertPerson(
        PersonContact(
          id: 'p_sync',
          userId: 'user-sync',
          name: 'Priya',
          syncEnabled: true,
        ),
        userId: 'user-sync',
      );
      await dbService.insertTransaction(
        TransactionModel(
          id: 'tx_sync_1',
          userId: 'user-sync',
          date: '2026-04-12',
          amount: 125000,
          direction: 'debit',
          rawDescription: 'UPI/PRIYA',
          cleanMerchantName: 'Priya',
          categoryName: 'Other',
          purpose: TransactionPurposes.loan,
          paymentStatus: PaymentStatuses.success,
          importBatchId: 'batch_sync_1',
          hash: 'h_sync_1',
          syncEnabled: true,
        ),
        userId: 'user-sync',
      );
      await dbService.upsertPersonIdentifier(
        PersonIdentifier(
          id: 'pid_sync',
          userId: 'user-sync',
          personId: 'p_sync',
          identifierType: IdentifierTypes.upiId,
          identifierValue: 'priya@okicici',
          syncEnabled: true,
        ),
        userId: 'user-sync',
      );
      await dbService.upsertTransactionPersonLink(
        TransactionPersonLink(
          id: 'tpl_sync',
          userId: 'user-sync',
          transactionId: 'tx_sync_1',
          personId: 'p_sync',
          status: PersonLinkStatuses.confirmed,
          syncEnabled: true,
        ),
        userId: 'user-sync',
      );

      final result = await sync.syncNow(userId: 'user-sync');
      expect(result.success, isTrue);
      expect(result.pushedCount, 5);

      // FK invariant: import_batches pushed BEFORE transactions,
      // transactions pushed BEFORE transaction_person_links
      expect(
        transport.pushOrder.indexOf('import_batches'),
        lessThan(transport.pushOrder.indexOf('transactions')),
      );
      expect(
        transport.pushOrder.indexOf('transactions'),
        lessThan(transport.pushOrder.indexOf('transaction_person_links')),
      );

      expect(transport.tables['import_batches']!.length, 1);
      expect(transport.tables['transactions']!.first['purpose'], 'loan');
      expect(transport.tables['person_identifiers']!.length, 1);
      expect(transport.tables['transaction_person_links']!.length, 1);

      // deleteMyCloudData removes remote Stage A records while keeping local rows
      final wipe = await sync.deleteMyCloudData(userId: 'user-sync');
      expect(wipe.success, isTrue);
      expect(transport.tables['import_batches'], isEmpty);
      expect(transport.tables['person_identifiers'], isEmpty);
      expect(transport.tables['transaction_person_links'], isEmpty);
      expect(transport.tables['transactions'], isEmpty);
      expect(
        (await dbService.getAllTransactions(userId: 'user-sync')).length,
        1,
      );
    });
  });
}
