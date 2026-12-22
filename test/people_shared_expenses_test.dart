import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ledgerlens/models/people_models.dart';
import 'package:ledgerlens/models/transaction_model.dart';
import 'package:ledgerlens/providers/finance_provider.dart';
import 'package:ledgerlens/screens/people_screen.dart';
import 'package:ledgerlens/services/database_service.dart';
import 'package:ledgerlens/services/people_ledger_service.dart';
import 'package:ledgerlens/services/sync_service.dart';
import 'package:ledgerlens/theme/app_theme.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _InMemoryMultiTableTransport implements MultiTableCloudSyncTransport {
  @override
  bool isReady = true;
  @override
  String? currentUserId;
  @override
  String? currentUserEmail;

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

  _InMemoryMultiTableTransport({this.currentUserId, this.currentUserEmail});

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

  group('People & Shared Expenses — Unit & SQLite v8 Tests', () {
    late Database db;
    late DatabaseService dbService;

    setUp(() async {
      db = await openDatabase(
        inMemoryDatabasePath,
        version: DatabaseService.schemaVersion,
        onCreate: (d, _) => DatabaseService.createSchema(d),
      );
      dbService = DatabaseService.withDatabase(db);
    });

    tearDown(() async {
      await db.close();
    });

    test(
        'Personal lending/borrowing + partial repayments update balances accurately',
        () async {
      const uid = 'user-people-1';
      final rahul = PersonContact(id: 'p-rahul', userId: uid, name: 'Rahul');
      final aman = PersonContact(id: 'p-aman', userId: uid, name: 'Aman');
      await dbService.upsertPerson(rahul, userId: uid);
      await dbService.upsertPerson(aman, userId: uid);

      // Lent ₹500 to Rahul
      await dbService.insertPersonDebt(
        PersonDebtRecord(
          id: 'd-lent-1',
          userId: uid,
          personId: rahul.id,
          direction: DebtDirections.lent,
          principalAmount: 50000,
          date: '2026-12-18',
          reason: 'Lunch split',
        ),
        userId: uid,
      );

      // Borrowed ₹300 from Aman
      await dbService.insertPersonDebt(
        PersonDebtRecord(
          id: 'd-borr-1',
          userId: uid,
          personId: aman.id,
          direction: DebtDirections.borrowed,
          principalAmount: 30000,
          date: '2026-12-18',
          reason: 'Cab fare',
        ),
        userId: uid,
      );

      // Rahul returns ₹200 partial payment
      await dbService.recordRepayment(
        DebtRepayment(
          id: 'rep-1',
          userId: uid,
          personId: rahul.id,
          debtId: 'd-lent-1',
          amount: 20000,
          direction: 'received',
          date: '2026-12-19',
          notes: 'UPI part payment',
        ),
        userId: uid,
      );

      final summary = PeopleLedgerService.computeSummary(
        people: await dbService.getPeople(userId: uid),
        debts: await dbService.getPersonDebts(userId: uid),
        repayments: await dbService.getDebtRepayments(userId: uid),
        members: await dbService.getGroupMembers(userId: uid),
        expenses: await dbService.getGroupExpenses(userId: uid),
        splits: await dbService.getGroupExpenseSplits(userId: uid),
      );

      expect(summary.totalPeopleOweYou, 30000); // ₹300 remaining from Rahul
      expect(summary.totalYouOweOthers, 30000); // ₹300 owed to Aman
      expect(summary.netBalance, 0);

      final rahulSum =
          summary.personSummaries.firstWhere((s) => s.person.id == rahul.id);
      expect(rahulSum.lentTotal, 50000);
      expect(rahulSum.lentReturned, 20000);
      expect(rahulSum.lentRemaining, 30000);
    });

    test(
        'Group expense equal/custom split enforces Accounting Rule #5 (records only personal share in transactions)',
        () async {
      const uid = 'user-group-1';
      // Non-divisible ₹100 / 3 equal split sum check
      final threeWay = PeopleLedgerService.computeEqualSplits(10000, 3);
      expect(threeWay, [3334, 3333, 3333]);
      expect(threeWay.fold<int>(0, (s, v) => s + v), 10000);

      final names = ['Rahul', 'Aman', 'Rohit', 'Mohit'];
      final people = [
        for (int i = 0; i < names.length; i++)
          PersonContact(id: 'p-$i', userId: uid, name: names[i])
      ];
      for (final p in people) {
        await dbService.upsertPerson(p, userId: uid);
      }

      const groupId = 'grp-dinner';
      final selfMember = GroupMember(
        id: 'gm-self',
        userId: uid,
        groupId: groupId,
        displayName: 'You',
        isSelf: true,
      );
      final otherMembers = [
        for (int i = 0; i < people.length; i++)
          GroupMember(
            id: 'gm-$i',
            userId: uid,
            groupId: groupId,
            personId: people[i].id,
            displayName: people[i].name,
            isSelf: false,
          )
      ];
      await dbService.createGroupWithMembers(
        group: ExpenseGroup(id: groupId, userId: uid, name: 'College Friends'),
        members: [selfMember, ...otherMembers],
        userId: uid,
      );

      // ₹2,000 dinner split 5 ways = ₹400 (40000 paise) each
      final shares = PeopleLedgerService.computeEqualSplits(200000, 5);
      expect(shares, [40000, 40000, 40000, 40000, 40000]);

      final personalTx = TransactionModel(
        id: 'tx-personal-share',
        userId: uid,
        date: '2026-12-19',
        amount: 40000, // ONLY ₹400 personal expense!
        direction: 'debit',
        rawDescription:
            'GROUP (College Friends): Dinner (Your share ₹400 of ₹2,000)',
        cleanMerchantName: 'Dinner (College Friends)',
        categoryId: 'cat_food',
        categoryName: 'Food & Dining',
        reviewStatus: ReviewStatuses.confirmed,
        hash: 'fp-dinner-self',
        source: TransactionSources.manual,
      );

      final splits = [
        GroupExpenseSplit(
          id: 'sp-self',
          userId: uid,
          expenseId: 'exp-1',
          groupId: groupId,
          memberId: selfMember.id,
          memberName: 'You',
          isSelf: true,
          shareAmount: 40000,
          paidAmount: 40000,
        ),
        for (int i = 0; i < otherMembers.length; i++)
          GroupExpenseSplit(
            id: 'sp-$i',
            userId: uid,
            expenseId: 'exp-1',
            groupId: groupId,
            memberId: otherMembers[i].id,
            personId: people[i].id,
            memberName: people[i].name,
            isSelf: false,
            shareAmount: 40000,
            paidAmount: 0,
          ),
      ];

      await dbService.createGroupExpense(
        expense: GroupExpense(
          id: 'exp-1',
          userId: uid,
          groupId: groupId,
          title: 'Dinner',
          totalAmount: 200000,
          paidByMemberId: selfMember.id,
          paidByIsSelf: true,
          splitMode: 'equal',
          categoryName: 'Food & Dining',
          date: '2026-12-19',
        ),
        splits: splits,
        personalShareTransaction: personalTx,
        userId: uid,
      );

      // Personal transactions must record strictly ₹400, NOT ₹2,000
      final userTxns = await dbService.getAllTransactions(userId: uid);
      expect(userTxns.length, 1);
      expect(userTxns.first.amount, 40000);

      // Rohit pays ₹200 partial toward his ₹400 share
      await dbService.recordRepayment(
        DebtRepayment(
          id: 'rep-rohit',
          userId: uid,
          personId: people[2].id,
          groupSplitId: 'sp-2',
          amount: 20000,
          direction: 'received',
          date: '2026-12-19',
        ),
        userId: uid,
      );

      final summary = PeopleLedgerService.computeSummary(
        people: await dbService.getPeople(userId: uid),
        debts: await dbService.getPersonDebts(userId: uid),
        repayments: await dbService.getDebtRepayments(userId: uid),
        members: await dbService.getGroupMembers(userId: uid),
        expenses: await dbService.getGroupExpenses(userId: uid),
        splits: await dbService.getGroupExpenseSplits(userId: uid),
      );

      expect(summary.sharedPersonalExpensesTotal, 40000);
      expect(summary.sharedRecoverablePaidForOthers, 140000); // ₹1,600 - ₹200
      expect(summary.totalPeopleOweYou, 140000);
    });

    test(
        'v1 -> v8 SQLite upgrade preserves transactions and creates People/Groups tables with strict user isolation',
        () async {
      final legacyDb = await databaseFactory.openDatabase(
        inMemoryDatabasePath,
        options: OpenDatabaseOptions(singleInstance: false),
      );
      await legacyDb.execute('''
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
      await legacyDb.insert('transactions', {
        'id': 'legacy-tx-8',
        'date': '2026-12-01',
        'amount': 50000,
        'direction': 'debit',
        'raw_description': 'LEGACY TX',
        'clean_merchant_name': 'Legacy Store',
        'category_name': 'Other',
        'confidence': 0.9,
        'review_status': 'confirmed',
        'hash': 'h-v8',
      });

      await DatabaseService.upgradeSchema(legacyDb, 1, 8);
      final svc = DatabaseService.withDatabase(legacyDb);

      await svc.upsertPerson(
        PersonContact(id: 'p-a', name: 'Alice Friend'),
        userId: 'user-alpha',
      );
      await svc.upsertPerson(
        PersonContact(id: 'p-b', name: 'Bob Friend'),
        userId: 'user-beta',
      );

      expect((await svc.getPeople(userId: 'user-alpha')).map((p) => p.name),
          ['Alice Friend']);
      expect((await svc.getPeople(userId: 'user-beta')).map((p) => p.name),
          ['Bob Friend']);
      expect(
          (await svc.getAllTransactions(userId: null)).first.id, 'legacy-tx-8');

      await legacyDb.close();
    });

    test(
        'Multi-table Supabase sync pushes and pulls People & Groups records scoped to user',
        () async {
      final transport = _InMemoryMultiTableTransport(
        currentUserId: 'sync-user-1',
        currentUserEmail: 'sib1@example.com',
      );
      final syncService = SyncService.forTest(
        dbService: dbService,
        transport: transport,
      );

      await dbService.upsertPerson(
        PersonContact(id: 'p-sync-1', name: 'Riya', syncEnabled: true),
        userId: 'sync-user-1',
      );
      await dbService.insertPersonDebt(
        PersonDebtRecord(
          id: 'd-sync-1',
          personId: 'p-sync-1',
          direction: DebtDirections.lent,
          principalAmount: 100000,
          date: '2026-12-19',
          syncEnabled: true,
        ),
        userId: 'sync-user-1',
      );

      // Seed a remote group belonging to sync-user-1 and another user's private row
      transport.tables['expense_groups']!.add({
        'id': 'grp-remote-1',
        'user_id': 'sync-user-1',
        'name': 'Remote Trip',
        'description': null,
        'updated_at': '2026-12-19T10:00:00.000Z',
        'deleted': false,
      });
      transport.tables['people']!.add({
        'id': 'p-other-user',
        'user_id': 'sync-user-2',
        'name': 'Secret Sibling Contact',
        'phone': null,
        'notes': null,
        'updated_at': '2026-12-19T10:00:00.000Z',
        'deleted': false,
      });

      final res = await syncService.syncNow(userId: 'sync-user-1');
      expect(res.success, isTrue);
      expect(res.pushedCount, 2); // Riya + d-sync-1 pushed
      expect(res.pulledCount, 1); // Remote Trip pulled

      final localGroups =
          await dbService.getExpenseGroups(userId: 'sync-user-1');
      expect(localGroups.map((g) => g.name), ['Remote Trip']);

      final localPeople = await dbService.getPeople(userId: 'sync-user-1');
      expect(localPeople.map((p) => p.name), ['Riya']);
    });
  });

  group('People & Shared Expenses — UI Widget Tests', () {
    testWidgets(
        'PeopleScreen renders summary, quick actions, and switches segments',
        (tester) async {
      final provider = FinanceProvider(autoInit: false);
      await tester.pumpWidget(
        ChangeNotifierProvider<FinanceProvider>.value(
          value: provider,
          child: MaterialApp(
            theme: AppTheme.darkTheme,
            home: const PeopleScreen(),
          ),
        ),
      );

      expect(find.text('PEOPLE — SUMMARY'), findsOneWidget);
      expect(find.text('People owe you'), findsOneWidget);
      expect(find.text('You owe others'), findsOneWidget);
      expect(find.text('I gave money'), findsOneWidget);
      expect(find.text('I borrowed money'), findsOneWidget);
      expect(find.text('Group expense'), findsOneWidget);

      await tester.tap(find.textContaining('Groups'));
      await tester.pump();
      expect(find.text('No expense groups yet'), findsOneWidget);

      await tester.tap(find.text('History').last);
      await tester.pump();
      expect(find.textContaining('No lending, borrowing, repayment, or shared'),
          findsOneWidget);
    });
  });
}
