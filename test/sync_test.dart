import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:ledgerlens/models/transaction_model.dart';
import 'package:ledgerlens/services/database_service.dart';
import 'package:ledgerlens/services/sync_service.dart';

class _FakeCloudSyncTransport implements CloudSyncTransport {
  final Map<String, Map<String, dynamic>> remoteRows = {};
  String? activeUserId;
  String? activeUserEmail;
  bool online = true;
  bool failNextDelete = false;
  bool failNextUpsert = false;

  _FakeCloudSyncTransport({this.activeUserId, this.activeUserEmail});

  @override
  bool get isReady => online && activeUserId != null;

  @override
  String? get currentUserId => activeUserId;

  @override
  String? get currentUserEmail => activeUserEmail;

  static const Set<String> _postgresAllowedStatuses = {
    'auto',
    'confirmed',
    'needs_review',
    'flagged',
  };

  @override
  Future<void> upsertTransactions(List<Map<String, dynamic>> rows) async {
    if (!online || failNextUpsert) {
      failNextUpsert = false;
      throw Exception('Simulated network error during upsert');
    }
    for (final row in rows) {
      final status = row['review_status'] as String?;
      if (!_postgresAllowedStatuses.contains(status)) {
        throw Exception(
            'Postgres CHECK violation: transactions_review_status_check ($status)');
      }
      final id = row['id'] as String;
      remoteRows[id] = Map<String, dynamic>.from(row);
    }
  }

  @override
  Future<List<Map<String, dynamic>>> fetchTransactionsUpdatedAfter({
    required String userId,
    required String afterIso,
  }) async {
    if (!online) {
      throw Exception('Simulated offline error during pull');
    }
    final afterDt =
        DateTime.tryParse(afterIso) ?? DateTime.fromMillisecondsSinceEpoch(0);
    return remoteRows.values
        .where((row) {
          if (row['user_id'] != userId) return false;
          final updatedDt =
              DateTime.tryParse(row['updated_at'] as String? ?? '') ??
                  DateTime.fromMillisecondsSinceEpoch(0);
          return updatedDt.isAfter(afterDt);
        })
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
  }

  @override
  Future<void> deleteAllUserTransactions({required String userId}) async {
    if (!online || failNextDelete) {
      failNextDelete = false;
      throw Exception('Simulated network disconnect during delete');
    }
    remoteRows.removeWhere((_, row) => row['user_id'] == userId);
  }
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  group('Sync Engine & Phase A2 Cloud Deletion / Resync Tests', () {
    late Database db;
    late DatabaseService dbService;
    late _FakeCloudSyncTransport cloud;
    late SyncService syncService;
    const testUserId = 'test_user_sibling_1';

    setUp(() async {
      db = await databaseFactory.openDatabase(
        inMemoryDatabasePath,
        options: OpenDatabaseOptions(singleInstance: false),
      );
      await DatabaseService.createSchema(db);
      dbService = DatabaseService.withDatabase(db);
      cloud = _FakeCloudSyncTransport(
        activeUserId: testUserId,
        activeUserEmail: 'sibling1@example.com',
      );
      syncService = SyncService.forTest(dbService: dbService, transport: cloud);
    });

    tearDown(() async {
      await db.close();
    });

    TransactionModel makeTxn({
      required String id,
      String merchant = 'Swiggy',
      int amount = 45000,
      String updatedAt = '2026-10-18T10:00:00.000Z',
      String reviewStatus = 'confirmed',
    }) {
      return TransactionModel(
        id: id,
        userId: testUserId,
        date: '2026-10-18',
        amount: amount,
        direction: 'debit',
        rawDescription: 'UPI/$merchant',
        cleanMerchantName: merchant,
        categoryName: 'Food & Dining',
        confidence: 0.95,
        reviewStatus: reviewStatus,
        hash: 'hash_$id',
        updatedAt: updatedAt,
      );
    }

    test(
        'LWW Conflict Resolution: Remote newer than local updates local SQLite',
        () async {
      await dbService.setLastSyncedAt(
          userId: testUserId, timestamp: '2026-10-18T09:00:00.000Z');
      final localTxn = makeTxn(
        id: 'txn_sync_001',
        merchant: 'Swiggy',
        updatedAt: '2026-10-18T09:00:00.000Z',
        reviewStatus: 'needs_review',
      );
      await db.insert('transactions', localTxn.toMap());

      final remoteTxn = TransactionModel(
        id: 'txn_sync_001',
        userId: testUserId,
        date: '2026-10-18',
        amount: 45000,
        direction: 'debit',
        rawDescription: 'UPI/SWIGGY',
        cleanMerchantName: 'Swiggy Biryani',
        categoryName: 'Food & Dining',
        confidence: 1.0,
        reviewStatus: 'confirmed',
        notes: 'Lunch with team',
        hash: 'hash_txn_sync_001',
        updatedAt: '2026-10-18T11:30:00.000Z',
      );
      cloud.remoteRows['txn_sync_001'] = remoteTxn.toSupabaseMap();

      final result = await syncService.syncNow(userId: testUserId);
      expect(result.success, isTrue);
      expect(result.pulledCount, 1);

      final merged = await dbService.getTransactionById('txn_sync_001');
      expect(merged, isNotNull);
      expect(merged!.cleanMerchantName, 'Swiggy Biryani');
      expect(merged.reviewStatus, 'confirmed');
      expect(merged.notes, 'Lunch with team');
    });

    test(
        'LWW Conflict Resolution: Local newer than remote rejects stale remote row',
        () async {
      await dbService.setLastSyncedAt(
          userId: testUserId, timestamp: '2026-10-18T09:00:00.000Z');
      final localTxn = makeTxn(
        id: 'txn_sync_002',
        merchant: 'Amazon India (Local edit)',
        amount: 120000,
        updatedAt: '2026-10-18T14:00:00.000Z',
      );
      await db.insert('transactions', localTxn.toMap());

      final staleRemote = makeTxn(
        id: 'txn_sync_002',
        merchant: 'Amazon Old',
        amount: 120000,
        updatedAt: '2026-10-18T11:00:00.000Z',
        reviewStatus: 'needs_review',
      );
      cloud.remoteRows['txn_sync_002'] = staleRemote.toSupabaseMap();

      await syncService.syncNow(userId: testUserId);

      final preserved = await dbService.getTransactionById('txn_sync_002');
      expect(preserved!.cleanMerchantName, 'Amazon India (Local edit)');
      expect(preserved.updatedAt, '2026-10-18T14:00:00.000Z');
    });

    test(
        'Offline Queueing: modified sync-enabled rows are queued and scoped to user',
        () async {
      const lastSyncedAt = '2026-10-18T00:00:00.000Z';

      await db.insert(
          'transactions',
          makeTxn(id: 'old_synced', updatedAt: '2026-10-17T18:00:00.000Z')
              .toMap());
      await db.insert('transactions',
          makeTxn(id: 'new_1', updatedAt: '2026-10-18T12:00:00.000Z').toMap());
      await db.insert('transactions',
          makeTxn(id: 'new_2', updatedAt: '2026-10-18T15:00:00.000Z').toMap());

      // Local-only row (syncEnabled = false) must NOT be counted as pending sync
      await db.insert(
        'transactions',
        makeTxn(id: 'local_only', updatedAt: '2026-10-18T15:30:00.000Z')
            .copyWith(syncEnabled: false, updatedAt: '2026-10-18T15:30:00.000Z')
            .toMap(),
      );

      // Another user's row must NOT appear
      await db.insert(
        'transactions',
        TransactionModel(
          id: 'other_user',
          userId: 'other_sibling_uuid',
          date: '2026-10-18',
          amount: 99000,
          direction: 'debit',
          rawDescription: 'OTHER',
          cleanMerchantName: 'Other',
          categoryName: 'Other',
          hash: 'h4',
          updatedAt: '2026-10-18T16:00:00.000Z',
        ).toMap(),
      );

      final unsynced = await dbService.getUnsyncedTransactions(
          userId: testUserId, lastSyncedAt: lastSyncedAt);
      expect(unsynced.map((e) => e.id).toSet(), {'new_1', 'new_2'});

      final count = await dbService.getPendingSyncCount(
          userId: testUserId, lastSyncedAt: lastSyncedAt);
      expect(count, 2);
    });

    test(
        'A2: Cloud delete removes cloud data, keeps local data readable, and prevents re-upload across repeated syncs',
        () async {
      await dbService.insertTransaction(
          makeTxn(id: 'tx_a2_1', merchant: 'Swiggy'),
          userId: testUserId);
      await dbService.insertTransaction(
          makeTxn(id: 'tx_a2_2', merchant: 'Uber'),
          userId: testUserId);

      // 1. Initial sync uploads both rows to cloud
      final sync1 = await syncService.syncNow(userId: testUserId);
      expect(sync1.success, isTrue);
      expect(sync1.pushedCount, 2);
      expect(cloud.remoteRows.length, 2);

      // 2. Delete cloud data ONLY
      final deleteRes = await syncService.deleteMyCloudData(userId: testUserId);
      expect(deleteRes.success, isTrue);
      expect(deleteRes.pendingCloudRetry, isFalse);
      expect(cloud.remoteRows, isEmpty);

      // Local records remain readable and marked local-only
      final localRows = await dbService.getAllTransactions(userId: testUserId);
      expect(localRows.length, 2);
      expect(localRows.every((t) => !t.syncEnabled), isTrue);
      expect(await dbService.getLocalOnlyCount(userId: testUserId), 2);

      // 3. Run syncNow several times — deleted cloud records must NOT reappear
      for (int i = 0; i < 3; i++) {
        final repeatSync = await syncService.syncNow(userId: testUserId);
        expect(repeatSync.success, isTrue);
        expect(repeatSync.pushedCount, 0);
        expect(repeatSync.pulledCount, 0);
        expect(cloud.remoteRows, isEmpty);
      }

      // 4. Local records remain readable
      expect(
          (await dbService.getAllTransactions(userId: testUserId)).length, 2);

      // 5. Explicitly re-enable cloud sync -> retained records upload again
      final reuploadRes =
          await syncService.reEnableCloudSyncAndUpload(userId: testUserId);
      expect(reuploadRes.success, isTrue);
      expect(reuploadRes.pushedCount, 2);
      expect(cloud.remoteRows.length, 2);
      expect(await dbService.getLocalOnlyCount(userId: testUserId), 0);
    });

    test(
        'A2: Individual soft deletion propagates to cloud and stays deleted on future syncs',
        () async {
      await dbService.insertTransaction(makeTxn(id: 'tx_ind_1'),
          userId: testUserId);
      await syncService.syncNow(userId: testUserId);
      expect(cloud.remoteRows['tx_ind_1']?['deleted'], isFalse);

      // Soft delete locally scoped to testUserId
      await dbService.softDeleteTransaction('tx_ind_1', userId: testUserId);
      expect(await dbService.getAllTransactions(userId: testUserId), isEmpty);

      // Sync pushes deletion tombstone
      final syncAfterDelete = await syncService.syncNow(userId: testUserId);
      expect(syncAfterDelete.success, isTrue);
      expect(syncAfterDelete.pushedCount, 1);
      expect(cloud.remoteRows['tx_ind_1']?['deleted'], isTrue);

      // Repeated syncs keep it deleted locally and do not re-push
      final syncAgain = await syncService.syncNow(userId: testUserId);
      expect(syncAgain.pushedCount, 0);
      expect(await dbService.getAllTransactions(userId: testUserId), isEmpty);
    });

    test(
        'A2: Network disconnect halfway through deleteMyCloudData stays safe and completes on retry',
        () async {
      await dbService.insertTransaction(makeTxn(id: 'tx_net_1'),
          userId: testUserId);
      await syncService.syncNow(userId: testUserId);
      expect(cloud.remoteRows.length, 1);

      // Simulate network drop during cloud wipe
      cloud.failNextDelete = true;
      final interrupted =
          await syncService.deleteMyCloudData(userId: testUserId);
      expect(interrupted.success, isFalse);
      expect(interrupted.pendingCloudRetry, isTrue);

      // Local record MUST still be readable and local-only (not re-uploaded!)
      final localAfterDrop =
          await dbService.getAllTransactions(userId: testUserId);
      expect(localAfterDrop.length, 1);
      expect(localAfterDrop.first.syncEnabled, isFalse);
      expect(
          await dbService.getCloudWipeMode(userId: testUserId), 'cloud_only');

      // Next sync finishes the pending cloud wipe without re-uploading local record
      final recoveredSync = await syncService.syncNow(userId: testUserId);
      expect(recoveredSync.success, isTrue);
      expect(recoveredSync.pushedCount, 0);
      expect(cloud.remoteRows, isEmpty);
      expect(await dbService.getCloudWipeMode(userId: testUserId), isNull);
      expect(
          (await dbService.getAllTransactions(userId: testUserId)).length, 1);
    });

    test(
        'A2: deleteAllFinancialData removes BOTH local and cloud data and recovers from disconnect',
        () async {
      await dbService.insertTransaction(makeTxn(id: 'tx_all_1'),
          userId: testUserId);
      await syncService.syncNow(userId: testUserId);
      expect(cloud.remoteRows.length, 1);

      // 1. Happy path full delete
      final fullRes =
          await syncService.deleteAllFinancialData(userId: testUserId);
      expect(fullRes.success, isTrue);
      expect(cloud.remoteRows, isEmpty);
      expect(
          await db.query('transactions',
              where: 'user_id = ?', whereArgs: [testUserId]),
          isEmpty);

      // 2. Network disconnect during full delete
      await dbService.insertTransaction(makeTxn(id: 'tx_all_2'),
          userId: testUserId);
      await syncService.syncNow(userId: testUserId);
      expect(cloud.remoteRows.length, 1);

      cloud.failNextDelete = true;
      final dropRes =
          await syncService.deleteAllFinancialData(userId: testUserId);
      expect(dropRes.success, isFalse);
      expect(dropRes.pendingCloudRetry, isTrue);
      // Local active view is immediately cleared
      expect(await dbService.getAllTransactions(userId: testUserId), isEmpty);
      expect(await dbService.getCloudWipeMode(userId: testUserId), 'purge_all');

      // Next sync completes remote wipe & physically purges local tombstone
      final recoverRes = await syncService.syncNow(userId: testUserId);
      expect(recoverRes.success, isTrue);
      expect(cloud.remoteRows, isEmpty);
      expect(
          await db.query('transactions',
              where: 'user_id = ?', whereArgs: [testUserId]),
          isEmpty);
      expect(await dbService.getCloudWipeMode(userId: testUserId), isNull);
    });

    test(
        'TransactionModel.fromMap handles numeric types and reviewStatus safely',
        () {
      final txn = TransactionModel.fromMap({
        'id': 'txn_num_1',
        'user_id': testUserId,
        'date': '2026-10-21',
        'amount': 150000.0,
        'direction': 'debit',
        'raw_description': 'UPI/ZOMATO',
        'clean_merchant_name': 'Zomato',
        'category_id': 'cat_food',
        'category_name': 'Food & Dining',
        'confidence': 1,
        'review_status': 'auto',
        'hash': 'h_num_1',
        'balance': 500000.0,
        'deleted': false,
      });

      expect(txn.amount, 150000);
      expect(txn.balance, 500000);
      expect(txn.confidence, 1.0);
      expect(txn.reviewStatus, 'auto');
      expect(txn.deleted, isFalse);
      expect(txn.syncEnabled, isTrue);
    });

    test(
        'A3: Syncs all 4 permitted review statuses (auto, confirmed, needs_review, flagged) preserving auto distinctly',
        () async {
      await dbService.insertTransaction(
          makeTxn(id: 'tx_st_auto', reviewStatus: ReviewStatuses.auto),
          userId: testUserId);
      await dbService.insertTransaction(
          makeTxn(id: 'tx_st_conf', reviewStatus: ReviewStatuses.confirmed),
          userId: testUserId);
      await dbService.insertTransaction(
          makeTxn(id: 'tx_st_rev', reviewStatus: ReviewStatuses.needsReview),
          userId: testUserId);
      await dbService.insertTransaction(
          makeTxn(id: 'tx_st_flag', reviewStatus: ReviewStatuses.flagged),
          userId: testUserId);

      final res = await syncService.syncNow(userId: testUserId);
      expect(res.success, isTrue);
      expect(res.pushedCount, 4);
      expect(res.rejectedCount, 0);

      // Ensure remote preserved exact status values without converting auto -> confirmed
      expect(cloud.remoteRows['tx_st_auto']?['review_status'], 'auto');
      expect(cloud.remoteRows['tx_st_conf']?['review_status'], 'confirmed');
      expect(cloud.remoteRows['tx_st_rev']?['review_status'], 'needs_review');
      expect(cloud.remoteRows['tx_st_flag']?['review_status'], 'flagged');
    });

    test(
        'A3: Unknown status is rejected safely on writes/sync and handled via fallback on legacy deserialization',
        () async {
      // 1. Direct model construction with unknown status is rejected safely
      expect(
        () => TransactionModel(
          id: 'tx_invalid',
          date: '2026-10-18',
          amount: 1000,
          direction: 'debit',
          rawDescription: 'TEST',
          cleanMerchantName: 'Test',
          categoryName: 'Other',
          reviewStatus: 'bogus_status',
          hash: 'h_invalid',
        ),
        throwsArgumentError,
      );

      // 2. Explicit update with unknown status is rejected safely
      await dbService.insertTransaction(
          makeTxn(id: 'tx_valid_for_update', reviewStatus: 'auto'),
          userId: testUserId);
      await expectLater(
        dbService.updateReviewStatus(
            'tx_valid_for_update', 'unsupported_status'),
        throwsArgumentError,
      );

      // 3. Outgoing sync payload validator rejects invalid status rows safely without failing valid rows
      final checked = SyncService.validateOutgoingPayloads([
        {'id': 'ok_auto', 'review_status': 'auto'},
        {'id': 'ok_flag', 'review_status': 'flagged'},
        {'id': 'bad_unknown', 'review_status': 'unexpected_value'},
        {'id': 'bad_null', 'review_status': null},
      ]);
      expect(
          checked.valid.map((r) => r['id']).toList(), ['ok_auto', 'ok_flag']);
      expect(checked.rejectedCount, 2);

      // 4. Legacy/remote unknown status maps safely to 'needs_review' fallback during deserialization
      final fallbackTxn = TransactionModel.fromMap({
        'id': 'tx_remote_unknown',
        'user_id': testUserId,
        'date': '2026-10-21',
        'amount': 25000,
        'direction': 'debit',
        'raw_description': 'LEGACY',
        'clean_merchant_name': 'Legacy Merchant',
        'category_name': 'Other',
        'review_status': 'outdated_unknown_state',
        'hash': 'h_remote_unknown',
      });
      expect(fallbackTxn.reviewStatus, ReviewStatuses.needsReview);
    });

    test(
        'A4: Account switching & logout strictly isolate sync and block local-profile uploads',
        () async {
      const accountA = testUserId;
      const accountB = 'test_user_sibling_2';

      // 1. Seed a local-profile record while signed out
      await dbService.insertTransaction(
        TransactionModel(
          id: 'tx_local_only',
          date: '2026-10-18',
          amount: 12000,
          direction: 'debit',
          rawDescription: 'CASH/CHAI',
          cleanMerchantName: 'Chai Point',
          categoryName: 'Food & Dining',
          hash: 'h_local_only',
        ),
      );
      expect(await dbService.getLocalProfileTransactionCount(), 1);

      // Local profile sync is rejected
      final localSync =
          await syncService.syncNow(userId: DatabaseService.localProfileId);
      expect(localSync.success, isFalse);

      // 2. Account A adds and syncs its own transaction
      await dbService.insertTransaction(
          makeTxn(id: 'tx_a_only', merchant: 'Swiggy A'),
          userId: accountA);
      final syncA = await syncService.syncNow(userId: accountA);
      expect(syncA.success, isTrue);
      expect(syncA.pushedCount, 1);
      expect(cloud.remoteRows.keys.toSet(),
          {'tx_a_only'}); // Local-profile row NOT claimed or pushed!
      expect(await dbService.getLocalProfileTransactionCount(), 1);

      // 3. Logout stops account-specific sync
      cloud.activeUserId = null;
      final afterLogout = await syncService.syncNow(userId: accountA);
      expect(afterLogout.success, isFalse);

      // 4. Switch to Account B and add/sync Account B's own transaction
      cloud.activeUserId = accountB;
      await dbService.insertTransaction(
        makeTxn(id: 'tx_b_only', merchant: 'Zomato B')
            .copyWith(userId: accountB),
        userId: accountB,
      );
      final syncB = await syncService.syncNow(userId: accountB);
      expect(syncB.success, isTrue);
      expect(syncB.pushedCount, 1);
      expect(syncB.pulledCount, 0);

      // Verify strict isolation across Account A, Account B, and Local Profile
      expect(
          (await dbService.getAllTransactions(userId: accountA))
              .map((e) => e.id)
              .toList(),
          ['tx_a_only']);
      expect(
          (await dbService.getAllTransactions(userId: accountB))
              .map((e) => e.id)
              .toList(),
          ['tx_b_only']);
      expect(
          (await dbService.getAllTransactions(userId: null))
              .map((e) => e.id)
              .toList(),
          ['tx_local_only']);
    });

    test(
        'A2 Multi-point interruption: wipe recovers cleanly without resurrecting wiped rows, dropping new rows, or affecting sibling user',
        () async {
      const siblingB = 'test_user_sibling_2';
      // Seed sibling B remote data to confirm wipe never touches unrelated user
      cloud.remoteRows['tx_sib_b'] =
          makeTxn(id: 'tx_sib_b').copyWith(userId: siblingB).toSupabaseMap();

      // Account A syncs initial transaction
      await dbService.insertTransaction(makeTxn(id: 'tx_wiped_old'),
          userId: testUserId);
      await syncService.syncNow(userId: testUserId);
      expect(cloud.remoteRows.containsKey('tx_wiped_old'), isTrue);

      // 1. Interruption after beginCloudOnlyWipe (before/during cloud delete) + offline new row added
      await dbService.beginCloudOnlyWipe(userId: testUserId);
      // Simulate server ALREADY deleted tx_wiped_old, but client crashed BEFORE clearing wipe marker
      cloud.remoteRows.remove('tx_wiped_old');
      // User imports a brand-new transaction while offline/pending wipe
      await dbService.insertTransaction(makeTxn(id: 'tx_new_after_wipe'),
          userId: testUserId);

      // 2. Next sync completes idempotent wipe, clears marker, preserves old wiped row as local-only,
      //    uploads ONLY the newly created row, and leaves sibling B untouched!
      final recover = await syncService.syncNow(userId: testUserId);
      expect(recover.success, isTrue);
      expect(recover.pushedCount, 1);
      expect(await dbService.getCloudWipeMode(userId: testUserId), isNull);

      expect(cloud.remoteRows.containsKey('tx_wiped_old'), isFalse);
      expect(cloud.remoteRows.containsKey('tx_new_after_wipe'), isTrue);
      expect(cloud.remoteRows.containsKey('tx_sib_b'), isTrue);

      final localAll = await dbService.getAllTransactions(userId: testUserId);
      expect(localAll.map((e) => e.id).toSet(),
          {'tx_wiped_old', 'tx_new_after_wipe'});
      expect(localAll.firstWhere((e) => e.id == 'tx_wiped_old').syncEnabled,
          isFalse);
    });
  });
}
