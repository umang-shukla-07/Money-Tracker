import 'package:flutter_test/flutter_test.dart';
import 'package:ledgerlens/models/people_models.dart';
import 'package:ledgerlens/models/transaction_model.dart';
import 'package:ledgerlens/services/database_service.dart';
import 'package:ledgerlens/services/people_ledger_service.dart';
import 'package:ledgerlens/services/reconciliation_service.dart';
import 'package:ledgerlens/services/sync_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _StageCSyncTransport implements MultiTableCloudSyncTransport {
  @override
  bool isReady = true;
  @override
  String? currentUserId = 'user-c';
  @override
  String? currentUserEmail = 'stagec@example.com';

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

  @override
  Future<void> upsertTransactions(List<Map<String, dynamic>> rows) =>
      upsertTableRows('transactions', rows);

  @override
  Future<List<Map<String, dynamic>>> fetchTransactionsUpdatedAfter({
    required String userId,
    required String afterIso,
  }) =>
      fetchTableRowsUpdatedAfter(
          table: 'transactions', userId: userId, afterIso: afterIso);

  @override
  Future<void> deleteAllUserTransactions({required String userId}) =>
      deleteAllUserRowsFromTable(table: 'transactions', userId: userId);

  @override
  Future<void> upsertTableRows(
      String table, List<Map<String, dynamic>> rows) async {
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

  group('Blueprint Stage C — Reconciliation, Refunds, Reminders & Simplification',
      () {
    test(
        'ReconciliationService suggests settlements without auto-settling and SQLite idempotency prevents duplicate repayments',
        () async {
      final db = await openDatabase(
        inMemoryDatabasePath,
        version: DatabaseService.schemaVersion,
        onCreate: (d, _) => DatabaseService.createSchema(d),
      );
      addTearDown(db.close);
      final dbService = DatabaseService.withDatabase(db);

      final rahul = PersonContact(id: 'p_r', userId: 'u1', name: 'Rahul Sharma');
      await dbService.upsertPerson(rahul, userId: 'u1');

      final debt = PersonDebtRecord(
        id: 'd_1',
        userId: 'u1',
        personId: 'p_r',
        direction: DebtDirections.lent,
        principalAmount: 50000,
        paidAmount: 0,
        date: '2026-04-01',
      );
      await dbService.insertPersonDebt(debt, userId: 'u1');

      final incomingTx = TransactionModel(
        id: 'tx_repay',
        userId: 'u1',
        date: '2026-04-10',
        amount: 30000,
        direction: 'credit',
        rawDescription: 'UPI/RAHUL/rahul@okaxis/RETURN',
        cleanMerchantName: 'Rahul Sharma',
        categoryName: 'Other',
        hash: 'h_rep',
      );
      final failedTx = TransactionModel(
        id: 'tx_fail',
        userId: 'u1',
        date: '2026-04-10',
        amount: 20000,
        direction: 'credit',
        rawDescription: 'UPI/FAILED/RAHUL',
        cleanMerchantName: 'Rahul Sharma',
        categoryName: 'Other',
        paymentStatus: PaymentStatuses.failed,
        hash: 'h_fail',
      );

      final candidates = ReconciliationService.suggestObligationSettlements(
        transactions: [incomingTx, failedTx],
        people: [rahul],
        debts: [debt],
        groupExpenses: const [],
        groupSplits: const [],
        repayments: const [],
        personLinks: [
          TransactionPersonLink(
            id: 'l_conf',
            transactionId: 'tx_repay',
            personId: 'p_r',
            status: PersonLinkStatuses.confirmed,
          ),
        ],
      );

      expect(candidates.length, 1);
      expect(candidates.single.transaction.id, 'tx_repay');
      expect(candidates.single.suggestedApplyPaise, 30000);
      expect(candidates.single.debt?.id, 'd_1');

      // Debt must remain unchanged until confirmed
      expect((await dbService.getPersonDebts(userId: 'u1')).single.paidAmount, 0);

      // Recording repayment twice with same idempotencyKey applies only ONCE
      final repay = DebtRepayment(
        id: 'rep_1',
        userId: 'u1',
        personId: 'p_r',
        debtId: 'd_1',
        linkedTransactionId: 'tx_repay',
        amount: 30000,
        direction: 'received',
        date: '2026-04-10',
        idempotencyKey: candidates.single.idempotencyKey,
      );
      await dbService.recordRepayment(repay, userId: 'u1');
      await dbService.recordRepayment(repay.copyWith(userId: 'u1'), userId: 'u1');

      final updatedDebts = await dbService.getPersonDebts(userId: 'u1');
      expect(updatedDebts.single.paidAmount, 30000);
      expect(updatedDebts.single.remainingAmount, 20000);
    });

    test(
        'Refund linking adjusts personal & category spending only after confirmation',
        () {
      final original = TransactionModel(
        id: 'tx_orig',
        date: '2026-04-05',
        amount: 100000, // ₹1,000
        direction: 'debit',
        rawDescription: 'UPI/SWIGGY/Order 101',
        cleanMerchantName: 'Swiggy',
        categoryName: 'Food & Dining',
        paymentStatus: PaymentStatuses.success,
        hash: 'h_orig',
      );
      final refundCredit = TransactionModel(
        id: 'tx_ref',
        date: '2026-04-07',
        amount: 40000, // ₹400 partial refund
        direction: 'credit',
        rawDescription: 'SWIGGY ORDER REFUND',
        cleanMerchantName: 'Swiggy Refund',
        categoryName: 'Other',
        paymentStatus: PaymentStatuses.success,
        purpose: TransactionPurposes.refund,
        hash: 'h_ref',
      );

      final matches = ReconciliationService.suggestRefundLinks(
        transactions: [original, refundCredit],
        existingLinks: const [],
      );
      expect(matches.length, 1);
      expect(matches.single.originalTransaction.id, 'tx_orig');
      expect(matches.single.refundAmountPaise, 40000);

      // Suggested (unconfirmed) link does NOT reduce spending
      final suggestedOnly = PeopleLedgerService.computePersonalAccounting(
        transactions: [original, refundCredit],
        refundLinks: [
          TransactionRefundLink(
            id: 'rl_1',
            refundTransactionId: 'tx_ref',
            originalTransactionId: 'tx_orig',
            refundAmount: 40000,
            status: PersonLinkStatuses.suggested,
          ),
        ],
      );
      expect(suggestedOnly.personalExpensePaise, 100000);

      // Confirmed refund link adjusts personalExpensePaise & category breakdown to ₹600
      final confirmed = PeopleLedgerService.computePersonalAccounting(
        transactions: [original, refundCredit],
        refundLinks: [
          TransactionRefundLink(
            id: 'rl_1',
            refundTransactionId: 'tx_ref',
            originalTransactionId: 'tx_orig',
            refundAmount: 40000,
            status: PersonLinkStatuses.confirmed,
          ),
        ],
      );
      expect(confirmed.personalExpensePaise, 60000);
      expect(confirmed.categoryBreakdownPaise['Food & Dining'], 60000);
      expect(confirmed.refundsReceivedPaise, 40000);
    });

    test('Due reminders surface overdue and upcoming debts, excluding dismissed & settled',
        () {
      final people = [
        PersonContact(id: 'p1', name: 'Aman'),
        PersonContact(id: 'p2', name: 'Priya'),
      ];
      final debts = [
        PersonDebtRecord(
          id: 'd_overdue',
          personId: 'p1',
          direction: DebtDirections.lent,
          principalAmount: 50000,
          date: '2026-04-01',
          dueDate: '2026-04-10',
        ),
        PersonDebtRecord(
          id: 'd_soon',
          personId: 'p2',
          direction: DebtDirections.borrowed,
          principalAmount: 30000,
          date: '2026-04-10',
          dueDate: '2026-04-18',
        ),
        PersonDebtRecord(
          id: 'd_far',
          personId: 'p2',
          direction: DebtDirections.borrowed,
          principalAmount: 90000,
          date: '2026-04-10',
          dueDate: '2026-05-20',
        ),
      ];

      final now = DateTime(2026, 4, 15);
      final reminders = ReconciliationService.computeDueReminders(
        debts: debts,
        people: people,
        now: now,
        dismissedIds: const {},
      );
      expect(reminders.length, 2);
      expect(reminders[0].id, 'd_overdue');
      expect(reminders[0].isOverdue, isTrue);
      expect(reminders[0].daysOverdue, 5);
      expect(reminders[1].id, 'd_soon');
      expect(reminders[1].isDueSoon, isTrue);

      final afterDismiss = ReconciliationService.computeDueReminders(
        debts: debts,
        people: people,
        now: now,
        dismissedIds: {'d_overdue'},
      );
      expect(afterDismiss.map((r) => r.id).toList(), ['d_soon']);
    });

    test(
        'Group debt simplification computes minimal exact integer-paise transfers',
        () {
      final members = [
        GroupMember(
            id: 'm_you', groupId: 'g1', displayName: 'You', isSelf: true),
        GroupMember(id: 'm_alice', groupId: 'g1', displayName: 'Alice'),
        GroupMember(id: 'm_bob', groupId: 'g1', displayName: 'Bob'),
      ];
      // Expense 1: You paid ₹1,200, equal split ₹400 each (+₹800 to You; -₹400 Alice, -₹400 Bob)
      // Expense 2: Alice paid ₹600, equal split ₹200 each (-₹200 You, +₹400 Alice, -₹200 Bob)
      // Net: You +₹600, Alice ₹0, Bob -₹600 -> Only Bob -> You ₹600 (1 transfer instead of 4!)
      final expenses = [
        GroupExpense(
          id: 'e1',
          groupId: 'g1',
          title: 'Hotel',
          totalAmount: 120000,
          paidByMemberId: 'm_you',
          paidByIsSelf: true,
          date: '2026-04-05',
        ),
        GroupExpense(
          id: 'e2',
          groupId: 'g1',
          title: 'Dinner',
          totalAmount: 60000,
          paidByMemberId: 'm_alice',
          paidByIsSelf: false,
          date: '2026-04-06',
        ),
      ];
      final splits = [
        GroupExpenseSplit(
            id: 's1',
            expenseId: 'e1',
            groupId: 'g1',
            memberId: 'm_you',
            memberName: 'You',
            isSelf: true,
            shareAmount: 40000),
        GroupExpenseSplit(
            id: 's2',
            expenseId: 'e1',
            groupId: 'g1',
            memberId: 'm_alice',
            memberName: 'Alice',
            shareAmount: 40000),
        GroupExpenseSplit(
            id: 's3',
            expenseId: 'e1',
            groupId: 'g1',
            memberId: 'm_bob',
            memberName: 'Bob',
            shareAmount: 40000),
        GroupExpenseSplit(
            id: 's4',
            expenseId: 'e2',
            groupId: 'g1',
            memberId: 'm_you',
            memberName: 'You',
            isSelf: true,
            shareAmount: 20000),
        GroupExpenseSplit(
            id: 's5',
            expenseId: 'e2',
            groupId: 'g1',
            memberId: 'm_alice',
            memberName: 'Alice',
            shareAmount: 20000),
        GroupExpenseSplit(
            id: 's6',
            expenseId: 'e2',
            groupId: 'g1',
            memberId: 'm_bob',
            memberName: 'Bob',
            shareAmount: 20000),
      ];

      final transfers = PeopleLedgerService.computeGroupDebtSimplification(
        members: members,
        expenses: expenses,
        splits: splits,
      );
      expect(transfers.length, 1);
      expect(transfers.single.fromMemberId, 'm_bob');
      expect(transfers.single.toMemberId, 'm_you');
      expect(transfers.single.amountPaise, 60000);
    });

    test(
        'Migration v9 -> v10 preserves data and SyncService syncs transaction_refund_links',
        () async {
      final db = await openDatabase(
        inMemoryDatabasePath,
        version: 1,
        onCreate: (d, _) async {
          await d.execute('''
            CREATE TABLE transactions (
              id TEXT PRIMARY KEY, user_id TEXT, date TEXT NOT NULL, amount INTEGER NOT NULL,
              direction TEXT NOT NULL, raw_description TEXT NOT NULL, clean_merchant_name TEXT NOT NULL,
              category_id TEXT, category_name TEXT NOT NULL, confidence REAL NOT NULL DEFAULT 1.0,
              review_status TEXT NOT NULL DEFAULT 'auto', hash TEXT NOT NULL,
              fingerprint TEXT NOT NULL, bank_reference TEXT, balance INTEGER, bank_format TEXT,
              source TEXT NOT NULL DEFAULT 'statement', notes TEXT, updated_at TEXT NOT NULL,
              deleted INTEGER NOT NULL DEFAULT 0, sync_enabled INTEGER NOT NULL DEFAULT 1
            );
          ''');
          await d.execute(
              'CREATE TABLE sync_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);');
          await DatabaseService.upgradeSchema(d, 7, 9);
        },
      );
      addTearDown(db.close);

      await db.insert('expense_groups', {
        'id': 'g_v9',
        'user_id': 'user-c',
        'name': 'Roommates',
        'updated_at': '2026-04-01T00:00:00.000Z',
        'deleted': 0,
        'sync_enabled': 1,
      });

      await DatabaseService.upgradeSchema(db, 9, DatabaseService.schemaVersion);

      final dbService = DatabaseService.withDatabase(db);
      final groups = await dbService.getExpenseGroups(userId: 'user-c');
      expect(groups.length, 1);
      expect(groups.single.isCollaborative, isFalse);

      await dbService.upsertRefundLink(
        TransactionRefundLink(
          id: 'rl_sync',
          userId: 'user-c',
          refundTransactionId: 't_r',
          originalTransactionId: 't_o',
          refundAmount: 15000,
          status: PersonLinkStatuses.confirmed,
          syncEnabled: true,
        ),
        userId: 'user-c',
      );

      final transport = _StageCSyncTransport();
      final sync = SyncService.forTest(dbService: dbService, transport: transport);
      final res = await sync.syncNow(userId: 'user-c');
      expect(res.success, isTrue);
      expect(transport.tables['transaction_refund_links']!.length, 1);
    });
  });
}

