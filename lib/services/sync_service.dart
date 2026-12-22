import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../models/people_models.dart';
import '../models/transaction_model.dart';
import 'database_service.dart';
import 'security_service.dart';

class SyncResult {
  final bool success;
  final int pushedCount;
  final int pulledCount;
  final int rejectedCount;
  final String message;
  final bool isOffline;

  const SyncResult({
    required this.success,
    this.pushedCount = 0,
    this.pulledCount = 0,
    this.rejectedCount = 0,
    required this.message,
    this.isOffline = false,
  });

  factory SyncResult.offline(String reason) => SyncResult(
        success: false,
        message: reason,
        isOffline: true,
      );
}

class CloudDeleteResult {
  final bool success;
  final bool pendingCloudRetry;
  final String message;

  const CloudDeleteResult({
    required this.success,
    this.pendingCloudRetry = false,
    required this.message,
  });
}

abstract class CloudSyncTransport {
  bool get isReady;
  String? get currentUserId;
  String? get currentUserEmail;

  Future<void> upsertTransactions(List<Map<String, dynamic>> rows);
  Future<List<Map<String, dynamic>>> fetchTransactionsUpdatedAfter({
    required String userId,
    required String afterIso,
  });
  Future<void> deleteAllUserTransactions({required String userId});
}

abstract class MultiTableCloudSyncTransport implements CloudSyncTransport {
  Future<void> upsertTableRows(String table, List<Map<String, dynamic>> rows);
  Future<List<Map<String, dynamic>>> fetchTableRowsUpdatedAfter({
    required String table,
    required String userId,
    required String afterIso,
  });
  Future<void> deleteAllUserRowsFromTable({
    required String table,
    required String userId,
  });
}

class _SupabaseCloudTransport implements MultiTableCloudSyncTransport {
  final SupabaseClient? Function() _clientGetter;

  _SupabaseCloudTransport(this._clientGetter);

  @override
  bool get isReady =>
      _clientGetter() != null && _clientGetter()!.auth.currentUser != null;

  @override
  String? get currentUserId => _clientGetter()?.auth.currentUser?.id;

  @override
  String? get currentUserEmail => _clientGetter()?.auth.currentUser?.email;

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
    final supabase = _clientGetter();
    if (supabase == null) {
      throw Exception('Supabase client is not initialized.');
    }
    await supabase.from(table).upsert(rows);
  }

  @override
  Future<List<Map<String, dynamic>>> fetchTableRowsUpdatedAfter({
    required String table,
    required String userId,
    required String afterIso,
  }) async {
    final supabase = _clientGetter();
    if (supabase == null) {
      throw Exception('Supabase client is not initialized.');
    }
    final remoteRows = await supabase
        .from(table)
        .select()
        .eq('user_id', userId)
        .gt('updated_at', afterIso);
    return (remoteRows as List).cast<Map<String, dynamic>>();
  }

  @override
  Future<void> deleteAllUserRowsFromTable({
    required String table,
    required String userId,
  }) async {
    final supabase = _clientGetter();
    if (supabase == null) {
      throw Exception('Supabase client is not initialized.');
    }
    await supabase.from(table).delete().eq('user_id', userId);
  }
}

class SyncService {
  static final SyncService instance = SyncService._init();
  bool _isInitialized = false;
  String? _activeUrl;
  String? _activeAnonKey;
  final DatabaseService _dbService;
  late final CloudSyncTransport _transport;

  SyncService._init() : _dbService = DatabaseService.instance {
    _transport = _SupabaseCloudTransport(() => client);
  }

  @visibleForTesting
  SyncService.forTest({
    required DatabaseService dbService,
    required CloudSyncTransport transport,
  })  : _dbService = dbService,
        _transport = transport,
        _isInitialized = true;

  bool get isConfigured => _isInitialized;

  SupabaseClient? get client {
    if (!_isInitialized) return null;
    try {
      return Supabase.instance.client;
    } catch (_) {
      return null;
    }
  }

  /// Initializes Supabase using stored or provided credentials
  Future<bool> initialize({String? customUrl, String? customAnonKey}) async {
    final url = customUrl ?? await SecurityService.instance.getSupabaseUrl();
    final anonKey =
        customAnonKey ?? await SecurityService.instance.getSupabaseAnonKey();

    if (url == null || url.isEmpty || anonKey == null || anonKey.isEmpty) {
      _isInitialized = false;
      return false;
    }

    final trimmedUrl = url.trim();
    final trimmedKey = anonKey.trim();

    try {
      if (Supabase.instance.isInitialized) {
        if (_activeUrl == trimmedUrl && _activeAnonKey == trimmedKey) {
          _isInitialized = true;
          return true;
        }
        await Supabase.instance.dispose();
      }

      // ignore: deprecated_member_use
      await Supabase.initialize(
        url: trimmedUrl,
        // ignore: deprecated_member_use
        anonKey: trimmedKey,
        authOptions: const FlutterAuthClientOptions(
          authFlowType: AuthFlowType.pkce,
        ),
      );
      _activeUrl = trimmedUrl;
      _activeAnonKey = trimmedKey;
      _isInitialized = true;
      return true;
    } catch (e) {
      _activeUrl = null;
      _activeAnonKey = null;
      _isInitialized = false;
      return false;
    }
  }

  /// Disposes the active Supabase instance and resets configuration flags.
  Future<void> resetConfiguration() async {
    await signOut();
    try {
      if (Supabase.instance.isInitialized) {
        await Supabase.instance.dispose();
      }
    } catch (_) {}
    _activeUrl = null;
    _activeAnonKey = null;
    _isInitialized = false;
  }

  /// Sign in with Email and Password
  Future<AuthResponse?> signIn({
    required String email,
    required String password,
  }) async {
    final supabase = client;
    if (supabase == null) {
      throw Exception(
          'Supabase is not configured. Please enter your project URL and Anon Key in Settings.');
    }

    final response = await supabase.auth.signInWithPassword(
      email: email.trim(),
      password: password,
    );

    if (response.user != null) {
      await SecurityService.instance.setCachedUserId(response.user!.id);
      await SecurityService.instance.setCachedUserEmail(response.user!.email);
    }
    return response;
  }

  /// Sign out
  Future<void> signOut() async {
    final supabase = client;
    if (supabase != null) {
      try {
        await supabase.auth.signOut();
      } catch (_) {}
    }
    await SecurityService.instance.setCachedUserId(null);
    await SecurityService.instance.setCachedUserEmail(null);
  }

  String? get currentUserId => _transport.currentUserId;

  String? get currentUserEmail => _transport.currentUserEmail;

  /// Validates outgoing Supabase transaction payloads so invalid statuses/purposes
  /// are safely rejected instead of failing the entire sync batch.
  static ({List<Map<String, dynamic>> valid, int rejectedCount})
      validateOutgoingPayloads(
    List<Map<String, dynamic>> rows,
  ) {
    final valid = <Map<String, dynamic>>[];
    int rejected = 0;
    for (final row in rows) {
      final status = row['review_status'] as String?;
      final payStatus = row['payment_status'] as String?;
      final purpose = row['purpose'] as String?;
      final payValid =
          payStatus == null || PaymentStatuses.isValid(payStatus);
      final purposeValid =
          purpose == null || TransactionPurposes.isValid(purpose);
      if (ReviewStatuses.isValid(status) && payValid && purposeValid) {
        valid.add(row);
      } else {
        rejected++;
      }
    }
    return (valid: valid, rejectedCount: rejected);
  }

  /// Syncs local SQLite database with Supabase cloud using Last-Write-Wins.
  /// Completes any interrupted pending cloud wipe before pushing/pulling,
  /// and never pushes rows marked as local-only (`sync_enabled = 0`).
  Future<SyncResult> syncNow({required String userId}) async {
    if (userId.isEmpty || userId == DatabaseService.localProfileId) {
      return SyncResult.offline('Local-only profile does not sync to cloud.');
    }
    if (!_transport.isReady || _transport.currentUserId == null) {
      return SyncResult.offline(
          'Not signed in to Supabase. Cloud sync skipped.');
    }

    final activeUserId = _transport.currentUserId!;
    if (activeUserId != userId) {
      return SyncResult.offline('User session mismatch.');
    }

    try {
      // 0. COMPLETE ANY PENDING CLOUD WIPE FROM A DISCONNECTED DELETE
      final pendingWipe =
          await _dbService.getCloudWipeMode(userId: activeUserId);
      if (pendingWipe == 'purge_all') {
        await _deleteAllRemoteUserRecords(userId: activeUserId);
        await _dbService.deleteUserDataLocally(userId: activeUserId);
        await _dbService.clearSyncMeta(userId: activeUserId);
        return const SyncResult(
          success: true,
          message: 'Completed pending local & cloud data deletion.',
        );
      } else if (pendingWipe == 'cloud_only') {
        await _deleteAllRemoteUserRecords(userId: activeUserId);
        await _dbService.setCloudWipeMode(userId: activeUserId, mode: null);
      }

      final lastSyncedAt =
          await _dbService.getLastSyncedAt(userId: activeUserId);
      final syncCycleStartTime = DateTime.now().toUtc().toIso8601String();
      final transport = _transport;

      int pushed = 0;
      int rejected = 0;

      // 1A. PRE-TRANSACTION PUSH: push import_batches before transactions for FK safety
      if (transport is MultiTableCloudSyncTransport) {
        pushed += await _pushTableRows(
          transport: transport,
          table: 'import_batches',
          userId: activeUserId,
          lastSyncedAt: lastSyncedAt,
        );
      }

      // 1B. PUSH PHASE: upload sync-eligible unsynced local rows (includes deleted=1 rows)
      final unsynced = await _dbService.getUnsyncedTransactions(
        userId: activeUserId,
        lastSyncedAt: lastSyncedAt,
      );

      if (unsynced.isNotEmpty) {
        final rawPayload = unsynced.map((t) => t.toSupabaseMap()).toList();
        final validated = validateOutgoingPayloads(rawPayload);
        rejected = validated.rejectedCount;
        if (validated.valid.isNotEmpty) {
          const int batchSize = 200;
          for (int i = 0; i < validated.valid.length; i += batchSize) {
            final end = (i + batchSize < validated.valid.length)
                ? i + batchSize
                : validated.valid.length;
            await _transport
                .upsertTransactions(validated.valid.sublist(i, end));
          }
          pushed += validated.valid.length;
        }
      }

      // 2. PULL PHASE: fetch remote changes since lastSyncedAt (pull import_batches before transactions if available)
      int pulled = 0;
      if (transport is MultiTableCloudSyncTransport) {
        final batchPulled = await _pullTableRows(
          transport: transport,
          table: 'import_batches',
          userId: activeUserId,
          lastSyncedAt: lastSyncedAt,
        );
        if (batchPulled == null) {
          return SyncResult.offline('Sync aborted: account session changed.');
        }
        pulled += batchPulled;
      }

      final remoteRows = await _transport.fetchTransactionsUpdatedAfter(
        userId: activeUserId,
        afterIso: lastSyncedAt,
      );

      // Abort immediately if the user logged out or switched accounts mid-sync
      if (!_transport.isReady || _transport.currentUserId != activeUserId) {
        return SyncResult.offline(
            'Sync aborted: user signed out or switched accounts.');
      }

      for (final raw in remoteRows) {
        final remoteTxn = TransactionModel.fromMap(raw);
        if (remoteTxn.userId != activeUserId) {
          continue; // Strict tenant isolation guard
        }
        final localTxn = await _dbService.getTransactionById(remoteTxn.id);

        if (localTxn == null) {
          await _dbService.upsertMergedTransaction(remoteTxn);
          pulled++;
        } else if (localTxn.userId == activeUserId) {
          // Last-Write-Wins Merge (never overwrite another user's record)
          final localUpdated = DateTime.tryParse(localTxn.updatedAt) ??
              DateTime.fromMillisecondsSinceEpoch(0);
          final remoteUpdated = DateTime.tryParse(remoteTxn.updatedAt) ??
              DateTime.fromMillisecondsSinceEpoch(0);

          if (remoteUpdated.isAfter(localUpdated)) {
            await _dbService.upsertMergedTransaction(remoteTxn);
            pulled++;
          }
        }
      }

      if (!_transport.isReady || _transport.currentUserId != activeUserId) {
        return SyncResult.offline('Sync aborted: account session changed.');
      }

      // Sync People & Shared Expenses tables in FK-safe dependency order when multi-table transport is active
      if (transport is MultiTableCloudSyncTransport) {
        final auxCounts = await _syncAuxiliaryTables(
          transport: transport,
          userId: activeUserId,
          lastSyncedAt: lastSyncedAt,
        );
        if (auxCounts == null) {
          return SyncResult.offline('Sync aborted: account session changed.');
        }
        pushed += auxCounts.pushed;
        pulled += auxCounts.pulled;
      }

      // 3. UPDATE SYNC TIMESTAMP
      await _dbService.setLastSyncedAt(
        userId: activeUserId,
        timestamp: syncCycleStartTime,
      );

      return SyncResult(
        success: true,
        pushedCount: pushed,
        pulledCount: pulled,
        rejectedCount: rejected,
        message: rejected > 0
            ? 'Sync complete ($pushed pushed, $pulled pulled, $rejected rejected).'
            : 'Sync complete ($pushed pushed, $pulled pulled).',
      );
    } catch (e) {
      return SyncResult.offline(
          'Network or server error during sync: ${e.toString()}');
    }
  }

  /// Explicitly deletes ONLY cloud copies belonging to [userId], while retaining
  /// local records marked as local-only (`sync_enabled = 0`) so they are not re-uploaded.
  Future<CloudDeleteResult> deleteMyCloudData({required String userId}) async {
    if (!_transport.isReady || _transport.currentUserId != userId) {
      return const CloudDeleteResult(
        success: false,
        message: 'Sign in required to delete cloud data.',
      );
    }

    // Atomically mark local rows local-only and persist pending cloud wipe BEFORE network call
    // so an interrupted connection cannot cause retained local rows to re-upload later.
    await _dbService.beginCloudOnlyWipe(userId: userId);

    try {
      await _deleteAllRemoteUserRecords(userId: userId);
      await _dbService.setCloudWipeMode(userId: userId, mode: null);
      return const CloudDeleteResult(
        success: true,
        message: 'Cloud data deleted. Local records retained as local-only.',
      );
    } catch (e) {
      return CloudDeleteResult(
        success: false,
        pendingCloudRetry: true,
        message:
            'Network interrupted while deleting cloud data. Local records are retained as local-only and cloud wipe will finish on retry (${e.toString()}).',
      );
    }
  }

  /// Permanently deletes BOTH local and cloud financial data for [userId] (or local unassigned rows if offline-only).
  /// Safe against mid-flight network disconnects: hides local rows immediately and retries cloud purge on next sync.
  Future<CloudDeleteResult> deleteAllFinancialData({String? userId}) async {
    if (userId == null || userId.isEmpty) {
      await _dbService.deleteUnassignedLocalData();
      return const CloudDeleteResult(
        success: true,
        message: 'All local financial data deleted.',
      );
    }

    if (!_isInitialized) {
      await _dbService.deleteUserDataLocally(userId: userId);
      await _dbService.clearSyncMeta(userId: userId);
      return const CloudDeleteResult(
        success: true,
        message: 'All local financial data deleted.',
      );
    }

    await _dbService.beginPurgeAllWipe(userId: userId);

    if (!_transport.isReady || _transport.currentUserId != userId) {
      return const CloudDeleteResult(
        success: false,
        pendingCloudRetry: true,
        message:
            'Local records cleared. Sign in online to finish deleting cloud copies.',
      );
    }

    try {
      await _deleteAllRemoteUserRecords(userId: userId);
      await _dbService.deleteUserDataLocally(userId: userId);
      await _dbService.clearSyncMeta(userId: userId);
      return const CloudDeleteResult(
        success: true,
        message: 'All local and cloud financial data permanently deleted.',
      );
    } catch (e) {
      return CloudDeleteResult(
        success: false,
        pendingCloudRetry: true,
        message:
            'Local records cleared; network interrupted deleting cloud copy. Cloud wipe will finish on next sync (${e.toString()}).',
      );
    }
  }

  /// Explicitly re-enables cloud sync on retained active local-only rows and uploads them.
  Future<SyncResult> reEnableCloudSyncAndUpload(
      {required String userId}) async {
    await _dbService.enableCloudSyncForLocalRows(userId: userId);
    return syncNow(userId: userId);
  }

  static const List<String> _peopleTablesInPushOrder = [
    'transaction_refund_links',
    'people',
    'person_identifiers',
    'transaction_person_links',
    'expense_groups',
    'group_members',
    'person_debts',
    'group_expenses',
    'group_expense_splits',
    'debt_repayments',
  ];

  static Map<String, dynamic> _toSupabaseRow(
      String table, Map<String, dynamic> sqliteRow) {
    switch (table) {
      case 'import_batches':
        return ImportBatch.fromMap(sqliteRow).toSupabaseMap();
      case 'transaction_refund_links':
        return TransactionRefundLink.fromMap(sqliteRow).toSupabaseMap();
      case 'people':
        return PersonContact.fromMap(sqliteRow).toSupabaseMap();
      case 'person_identifiers':
        return PersonIdentifier.fromMap(sqliteRow).toSupabaseMap();
      case 'transaction_person_links':
        return TransactionPersonLink.fromMap(sqliteRow).toSupabaseMap();
      case 'expense_groups':
        return ExpenseGroup.fromMap(sqliteRow).toSupabaseMap();
      case 'group_members':
        return GroupMember.fromMap(sqliteRow).toSupabaseMap();
      case 'person_debts':
        return PersonDebtRecord.fromMap(sqliteRow).toSupabaseMap();
      case 'group_expenses':
        return GroupExpense.fromMap(sqliteRow).toSupabaseMap();
      case 'group_expense_splits':
        return GroupExpenseSplit.fromMap(sqliteRow).toSupabaseMap();
      case 'debt_repayments':
        return DebtRepayment.fromMap(sqliteRow).toSupabaseMap();
      default:
        return sqliteRow;
    }
  }

  static Map<String, dynamic> _toSqliteRow(
      String table, Map<String, dynamic> remoteRow) {
    switch (table) {
      case 'import_batches':
        return ImportBatch.fromMap(remoteRow).toMap();
      case 'transaction_refund_links':
        return TransactionRefundLink.fromMap(remoteRow).toMap();
      case 'people':
        return PersonContact.fromMap(remoteRow).toMap();
      case 'person_identifiers':
        return PersonIdentifier.fromMap(remoteRow).toMap();
      case 'transaction_person_links':
        return TransactionPersonLink.fromMap(remoteRow).toMap();
      case 'expense_groups':
        return ExpenseGroup.fromMap(remoteRow).toMap();
      case 'group_members':
        return GroupMember.fromMap(remoteRow).toMap();
      case 'person_debts':
        return PersonDebtRecord.fromMap(remoteRow).toMap();
      case 'group_expenses':
        return GroupExpense.fromMap(remoteRow).toMap();
      case 'group_expense_splits':
        return GroupExpenseSplit.fromMap(remoteRow).toMap();
      case 'debt_repayments':
        return DebtRepayment.fromMap(remoteRow).toMap();
      default:
        return remoteRow;
    }
  }

  Future<int> _pushTableRows({
    required MultiTableCloudSyncTransport transport,
    required String table,
    required String userId,
    required String lastSyncedAt,
  }) async {
    final unsynced = await _dbService.getUnsyncedRowsForTable(
      table: table,
      userId: userId,
      lastSyncedAt: lastSyncedAt,
    );
    if (unsynced.isEmpty) return 0;
    final payload = unsynced.map((r) => _toSupabaseRow(table, r)).toList();
    await transport.upsertTableRows(table, payload);
    return payload.length;
  }

  Future<int?> _pullTableRows({
    required MultiTableCloudSyncTransport transport,
    required String table,
    required String userId,
    required String lastSyncedAt,
  }) async {
    if (!transport.isReady || transport.currentUserId != userId) {
      return null;
    }
    int pulled = 0;
    final remoteRows = await transport.fetchTableRowsUpdatedAfter(
      table: table,
      userId: userId,
      afterIso: lastSyncedAt,
    );
    for (final raw in remoteRows) {
      if (raw['user_id'] != userId) continue;
      final mapped = _toSqliteRow(table, raw);
      final id = mapped['id'] as String;
      final localRow = await _dbService.getRowById(table, id);
      if (localRow == null) {
        await _dbService.upsertMergedRowForTable(table, mapped);
        pulled++;
      } else if (localRow['user_id'] == userId) {
        final localDt = DateTime.tryParse(localRow['updated_at'] as String? ?? '') ??
            DateTime.fromMillisecondsSinceEpoch(0);
        final remoteDt = DateTime.tryParse(mapped['updated_at'] as String? ?? '') ??
            DateTime.fromMillisecondsSinceEpoch(0);
        if (remoteDt.isAfter(localDt)) {
          await _dbService.upsertMergedRowForTable(table, mapped);
          pulled++;
        }
      }
    }
    return pulled;
  }

  Future<({int pushed, int pulled})?> _syncAuxiliaryTables({
    required MultiTableCloudSyncTransport transport,
    required String userId,
    required String lastSyncedAt,
  }) async {
    int pushed = 0;
    int pulled = 0;

    // 1. Push all auxiliary tables in dependency order
    for (final tbl in _peopleTablesInPushOrder) {
      pushed += await _pushTableRows(
        transport: transport,
        table: tbl,
        userId: userId,
        lastSyncedAt: lastSyncedAt,
      );
    }

    // 2. Pull all auxiliary tables in dependency order with LWW merge
    for (final tbl in _peopleTablesInPushOrder) {
      final count = await _pullTableRows(
        transport: transport,
        table: tbl,
        userId: userId,
        lastSyncedAt: lastSyncedAt,
      );
      if (count == null) return null;
      pulled += count;
    }

    return (pushed: pushed, pulled: pulled);
  }

  Future<void> _deleteAllRemoteUserRecords({required String userId}) async {
    final transport = _transport;
    if (transport is MultiTableCloudSyncTransport) {
      for (final tbl in _peopleTablesInPushOrder.reversed) {
        await transport.deleteAllUserRowsFromTable(table: tbl, userId: userId);
      }
    }
    await _transport.deleteAllUserTransactions(userId: userId);
    if (transport is MultiTableCloudSyncTransport) {
      await transport.deleteAllUserRowsFromTable(
        table: 'import_batches',
        userId: userId,
      );
    }
  }
}
