import 'package:flutter/foundation.dart';
import '../models/people_models.dart';
import '../models/transaction_model.dart';
import '../services/backup_service.dart';
import '../services/categorizer.dart';
import '../services/database_service.dart';
import '../services/gemini_service.dart';
import '../services/people_ledger_service.dart';
import '../services/person_identity_service.dart';
import '../services/query_engine.dart';
import '../services/reconciliation_service.dart';
import '../services/security_service.dart';
import '../services/sms_ingestion_service.dart';
import '../services/statement_file_reader.dart';
import '../services/statement_parser.dart';
import '../services/sync_service.dart';

class FinanceProvider extends ChangeNotifier {
  List<TransactionModel> _allTransactions = [];
  List<TransactionModel> _reviewQueue = [];
  List<PersonContact> _people = [];
  List<PersonDebtRecord> _personDebts = [];
  List<DebtRepayment> _debtRepayments = [];
  List<ExpenseGroup> _expenseGroups = [];
  List<GroupMember> _groupMembers = [];
  List<GroupExpense> _groupExpenses = [];
  List<GroupExpenseSplit> _groupSplits = [];
  List<PersonIdentifier> _personIdentifiers = [];
  List<TransactionPersonLink> _transactionPersonLinks = [];
  List<ImportBatch> _importBatches = [];
  List<TransactionRefundLink> _refundLinks = [];
  Set<String> _dismissedReminderIds = {};
  bool _isLoading = true;
  bool _hasGeminiApiKey = false;

  // Multi-user & Sync state
  String? _currentUserId;
  String? _currentUserEmail;
  int _authEpoch = 0;
  bool _isSyncing = false;
  String _lastSyncedAt = 'Never';
  int _pendingSyncCount = 0;
  int _localOnlyCount = 0;
  int _localProfileTxCount = 0;
  String? _pendingCloudWipeMode;

  // Filter state
  String _searchQuery = '';
  String _selectedCategory = 'all';
  String _selectedAmountRange = 'all';
  String _selectedPurpose = 'all';

  List<TransactionModel> get allTransactions => _allTransactions;
  bool get hasGeminiApiKey => _hasGeminiApiKey;
  String get selectedAmountRange => _selectedAmountRange;
  String get selectedCategory => _selectedCategory;
  String get selectedPurpose => _selectedPurpose;

  // Sync getters
  String? get currentUserId => _currentUserId;
  String? get currentUserEmail => _currentUserEmail;
  bool get isSignedIn => _currentUserId != null && _currentUserId!.isNotEmpty;
  bool get isSyncing => _isSyncing;
  String get lastSyncedAt => _lastSyncedAt;
  int get pendingSyncCount => _pendingSyncCount;
  int get localOnlyCount => _localOnlyCount;
  int get localProfileTransactionCount => _localProfileTxCount;
  String? get pendingCloudWipeMode => _pendingCloudWipeMode;
  bool get hasPendingCloudWipe => _pendingCloudWipeMode != null;

  List<TransactionModel> get transactions {
    return _allTransactions.where((t) {
      // 1. Search Query (merchant, narration, category, bank reference, notes)
      if (_searchQuery.isNotEmpty) {
        final q = _searchQuery.toLowerCase();
        final match = t.cleanMerchantName.toLowerCase().contains(q) ||
            t.rawDescription.toLowerCase().contains(q) ||
            t.categoryName.toLowerCase().contains(q) ||
            (t.bankReference?.toLowerCase().contains(q) ?? false) ||
            (t.notes?.toLowerCase().contains(q) ?? false);
        if (!match) return false;
      }
      // 2. Category Filter
      if (_selectedCategory != 'all' && t.categoryName != _selectedCategory) {
        return false;
      }
      // 3. Purpose Filter
      if (_selectedPurpose != 'all' && t.purpose != _selectedPurpose) {
        return false;
      }
      // 4. Amount Range
      if (_selectedAmountRange == 'under_500' && t.amount > 50000) return false;
      if (_selectedAmountRange == '500_to_5000' &&
          (t.amount <= 50000 || t.amount > 500000)) return false;
      if (_selectedAmountRange == 'over_5000' && t.amount <= 500000)
        return false;
      if (_selectedAmountRange == 'income' && !t.isCredit) return false;

      return true;
    }).toList();
  }

  List<TransactionModel> get reviewQueue => _reviewQueue;
  int get pendingReviewCount => _reviewQueue.length;
  bool get isLoading => _isLoading;

  // People & Shared Expenses getters
  List<PersonContact> get people => _people;
  List<PersonDebtRecord> get personDebts => _personDebts;
  List<DebtRepayment> get debtRepayments => _debtRepayments;
  List<ExpenseGroup> get expenseGroups => _expenseGroups;
  List<GroupMember> get groupMembers => _groupMembers;
  List<GroupExpense> get groupExpenses => _groupExpenses;
  List<GroupExpenseSplit> get groupSplits => _groupSplits;
  List<PersonIdentifier> get personIdentifiers => _personIdentifiers;
  List<TransactionPersonLink> get transactionPersonLinks =>
      _transactionPersonLinks;
  List<ImportBatch> get importBatches => _importBatches;

  List<TransactionPersonLink> get pendingPersonSuggestions =>
      transactionPersonLinks.where((l) => !l.deleted && l.isSuggested).toList();

  List<PersonIdentifier> identifiersForPerson(String personId) =>
      personIdentifiers
          .where((i) => !i.deleted && i.personId == personId)
          .toList();

  PersonInsightsReport? buildPersonInsightsReport(
    String personId, {
    String? startDate,
    String? endDate,
    String directionFilter = 'all',
    String? purposeFilter,
    String? statusFilter,
    int? minAmountPaise,
    String? searchRefQuery,
  }) {
    final matches = people.where((p) => p.id == personId && !p.deleted);
    if (matches.isEmpty) return null;
    return PersonIdentityService.buildPersonReport(
      person: matches.first,
      identifiers: personIdentifiers,
      links: transactionPersonLinks,
      transactions: allTransactions,
      debts: personDebts,
      repayments: debtRepayments,
      groupExpenses: groupExpenses,
      groupSplits: groupSplits,
      startDate: startDate,
      endDate: endDate,
      directionFilter: directionFilter,
      purposeFilter: purposeFilter,
      statusFilter: statusFilter,
      minAmountPaise: minAmountPaise,
      searchRefQuery: searchRefQuery,
    );
  }

  OverallPeopleSummary get peopleSummary => PeopleLedgerService.computeSummary(
        people: _people,
        debts: _personDebts,
        repayments: _debtRepayments,
        members: _groupMembers,
        expenses: _groupExpenses,
        splits: _groupSplits,
      );

  PersonalAccountingSummary get personalAccounting =>
      PeopleLedgerService.computePersonalAccounting(
        transactions: allTransactions,
        groupExpenses: groupExpenses,
        groupSplits: groupSplits,
        refundLinks: refundLinks,
      );

  List<TransactionRefundLink> get refundLinks => _refundLinks;

  List<ObligationMatchCandidate> get reconciliationSuggestions =>
      ReconciliationService.suggestObligationSettlements(
        transactions: allTransactions,
        people: people,
        debts: personDebts,
        groupExpenses: groupExpenses,
        groupSplits: groupSplits,
        repayments: debtRepayments,
        personLinks: transactionPersonLinks,
      );

  List<RefundMatchCandidate> get refundMatchSuggestions =>
      ReconciliationService.suggestRefundLinks(
        transactions: allTransactions,
        existingLinks: refundLinks,
      );

  List<ObligationReminder> get activeReminders =>
      ReconciliationService.computeDueReminders(
        debts: personDebts,
        people: people,
        dismissedIds: _dismissedReminderIds,
      );

  List<SimplifiedGroupTransfer> simplifiedTransfersForGroup(String groupId) {
    final gMembers =
        groupMembers.where((m) => m.groupId == groupId && !m.deleted).toList();
    final gExpenses =
        groupExpenses.where((e) => e.groupId == groupId && !e.deleted).toList();
    final gSplits =
        groupSplits.where((s) => s.groupId == groupId && !s.deleted).toList();
    return PeopleLedgerService.computeGroupDebtSimplification(
      members: gMembers,
      expenses: gExpenses,
      splits: gSplits,
    );
  }

  // Financial Computations (integer-paise backed with §4.8 purpose separation)
  double get totalIncome => personalAccounting.personalIncomeRupees;

  double get totalExpense => personalAccounting.personalExpenseRupees;

  double get netFlow => personalAccounting.netPersonalSavingsRupees;

  double get savingsRate => personalAccounting.savingsRatePercent;

  Map<String, double> get categoryBreakdown =>
      personalAccounting.categoryBreakdownRupees;

  FinanceProvider({bool autoInit = true}) {
    _isLoading = autoInit;
    if (autoInit) {
      init();
    }
  }

  Future<void> init() async {
    await initSync();
    await loadData();
    await checkSecurityConfig();
  }

  Future<void> initSync() async {
    final configured = await SyncService.instance.initialize();
    if (configured) {
      _currentUserId = SyncService.instance.currentUserId ??
          await SecurityService.instance.getCachedUserId();
      _currentUserEmail = SyncService.instance.currentUserEmail ??
          await SecurityService.instance.getCachedUserEmail();
    } else {
      _currentUserId = await SecurityService.instance.getCachedUserId();
      _currentUserEmail = await SecurityService.instance.getCachedUserEmail();
    }
    await _refreshSyncMeta();
  }

  Future<void> _refreshSyncMeta() async {
    if (_currentUserId != null && _currentUserId!.isNotEmpty) {
      final syncTime = await DatabaseService.instance
          .getLastSyncedAt(userId: _currentUserId!);
      if (syncTime == '1970-01-01T00:00:00.000Z') {
        _lastSyncedAt = 'Never';
      } else {
        final dt = DateTime.tryParse(syncTime)?.toLocal();
        if (dt != null) {
          _lastSyncedAt =
              '${dt.day.toString().padLeft(2, '0')}/${dt.month.toString().padLeft(2, '0')} ${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
        } else {
          _lastSyncedAt = syncTime;
        }
      }
      _pendingSyncCount = await DatabaseService.instance.getPendingSyncCount(
        userId: _currentUserId,
        lastSyncedAt: syncTime,
      );
      _localOnlyCount = await DatabaseService.instance
          .getLocalOnlyCount(userId: _currentUserId);
      _pendingCloudWipeMode = await DatabaseService.instance
          .getCloudWipeMode(userId: _currentUserId!);
    } else {
      _lastSyncedAt = 'Never';
      _pendingSyncCount = 0;
      _localOnlyCount = 0;
      _pendingCloudWipeMode = null;
    }
    _localProfileTxCount =
        await DatabaseService.instance.getLocalProfileTransactionCount();
    notifyListeners();
  }

  Future<bool> configureSupabase(String url, String anonKey) async {
    await SecurityService.instance.setSupabaseUrl(url);
    await SecurityService.instance.setSupabaseAnonKey(anonKey);
    final ok = await SyncService.instance
        .initialize(customUrl: url, customAnonKey: anonKey);
    await _refreshSyncMeta();
    notifyListeners();
    return ok;
  }

  Future<void> resetSupabaseConfiguration() async {
    _authEpoch++;
    await SyncService.instance.resetConfiguration();
    await SecurityService.instance.clearSupabaseCredentials();
    _currentUserId = null;
    _currentUserEmail = null;
    _isSyncing = false;
    _lastSyncedAt = 'Never';
    _pendingSyncCount = 0;
    _localOnlyCount = 0;
    _pendingCloudWipeMode = null;
    await loadData();
  }

  Future<bool> signInWithSupabase(String email, String password) async {
    final res =
        await SyncService.instance.signIn(email: email, password: password);
    if (res?.user != null) {
      _authEpoch++;
      final uid = res!.user!.id;
      _currentUserId = uid;
      _currentUserEmail = res.user!.email;
      // Do NOT automatically claim local_profile rows; load ONLY this account's records.
      await loadData();
      // Sync ONLY this account's scoped data
      await syncNow();
      return true;
    }
    return false;
  }

  /// Explicit user decision to import local-only profile transactions into the active account.
  Future<int> importLocalProfileToCurrentAccount() async {
    if (!isSignedIn) return 0;
    final moved = await DatabaseService.instance
        .transferLocalProfileToUser(_currentUserId!);
    await loadData();
    if (moved > 0) {
      await syncNow();
    }
    return moved;
  }

  Future<void> signOutSupabase() async {
    _authEpoch++;
    await SyncService.instance.signOut();
    _currentUserId = null;
    _currentUserEmail = null;
    _isSyncing = false;
    _lastSyncedAt = 'Never';
    _pendingSyncCount = 0;
    _localOnlyCount = 0;
    _pendingCloudWipeMode = null;
    await loadData();
  }

  Future<SyncResult> syncNow() async {
    if (!isSignedIn) {
      return SyncResult.offline('Please sign in to sync with Supabase.');
    }
    final expectedUserId = _currentUserId!;
    final epoch = _authEpoch;
    _isSyncing = true;
    notifyListeners();

    try {
      final result = await SyncService.instance.syncNow(userId: expectedUserId);
      // Guard against account switch or logout while sync was in-flight
      if (epoch != _authEpoch || _currentUserId != expectedUserId) {
        return SyncResult.offline(
            'Sync canceled due to logout or account change.');
      }
      _allTransactions = await DatabaseService.instance
          .getAllTransactions(userId: expectedUserId);
      _reviewQueue =
          await DatabaseService.instance.getReviewQueue(userId: expectedUserId);
      await _loadPeopleData(expectedUserId);
      await _refreshSyncMeta();
      return result;
    } finally {
      if (epoch == _authEpoch) {
        _isSyncing = false;
        notifyListeners();
      }
    }
  }

  Future<CloudDeleteResult> deleteCloudData() async {
    if (_currentUserId == null || _currentUserId!.isEmpty) {
      return const CloudDeleteResult(
        success: false,
        message: 'Sign in required to delete cloud data.',
      );
    }
    _isSyncing = true;
    notifyListeners();
    try {
      final result =
          await SyncService.instance.deleteMyCloudData(userId: _currentUserId!);
      await loadData();
      return result;
    } finally {
      _isSyncing = false;
      notifyListeners();
    }
  }

  Future<CloudDeleteResult> deleteAllFinancialData() async {
    _isSyncing = true;
    notifyListeners();
    try {
      final result = await SyncService.instance
          .deleteAllFinancialData(userId: _currentUserId);
      await loadData();
      return result;
    } finally {
      _isSyncing = false;
      notifyListeners();
    }
  }

  Future<SyncResult> reEnableCloudSyncAndUpload() async {
    if (_currentUserId == null || _currentUserId!.isEmpty) {
      return SyncResult.offline('Please sign in to re-enable cloud sync.');
    }
    _isSyncing = true;
    notifyListeners();
    try {
      final result = await SyncService.instance
          .reEnableCloudSyncAndUpload(userId: _currentUserId!);
      _allTransactions = await DatabaseService.instance
          .getAllTransactions(userId: _currentUserId);
      _reviewQueue =
          await DatabaseService.instance.getReviewQueue(userId: _currentUserId);
      await _loadPeopleData(_currentUserId);
      await _refreshSyncMeta();
      return result;
    } finally {
      _isSyncing = false;
      notifyListeners();
    }
  }

  Future<void> checkSecurityConfig() async {
    _hasGeminiApiKey = await SecurityService.instance.hasGeminiApiKey();
    notifyListeners();
  }

  Future<void> setGeminiApiKey(String key) async {
    await SecurityService.instance.setGeminiApiKey(key);
    await checkSecurityConfig();
  }

  Future<void> deleteGeminiApiKey() async {
    await SecurityService.instance.deleteGeminiApiKey();
    await checkSecurityConfig();
  }

  Future<void> _loadPeopleData(String? userId) async {
    final db = DatabaseService.instance;
    _people = await db.getPeople(userId: userId);
    _personDebts = await db.getPersonDebts(userId: userId);
    _debtRepayments = await db.getDebtRepayments(userId: userId);
    _expenseGroups = await db.getExpenseGroups(userId: userId);
    _groupMembers = await db.getGroupMembers(userId: userId);
    _groupExpenses = await db.getGroupExpenses(userId: userId);
    _groupSplits = await db.getGroupExpenseSplits(userId: userId);
    _personIdentifiers = await db.getPersonIdentifiers(userId: userId);
    _transactionPersonLinks =
        await db.getTransactionPersonLinks(userId: userId);
    _importBatches = await db.getImportBatches(userId: userId);
    _refundLinks = await db.getRefundLinks(userId: userId);
    _dismissedReminderIds = await db.getDismissedReminderIds(userId: userId);
  }

  // --- Stage C: Reconciliation, Refund Links & Reminders ---

  Future<void> confirmReconciliation(ObligationMatchCandidate candidate) async {
    final tx = candidate.transaction;
    final repayment = DebtRepayment(
      id: UuidGenerator.v4(),
      userId: _currentUserId,
      personId: candidate.person.id,
      debtId: candidate.debt?.id,
      groupSplitId: candidate.groupSplit?.id,
      linkedTransactionId: tx.id,
      amount: candidate.suggestedApplyPaise,
      direction: tx.isCredit ? 'received' : 'paid',
      date: tx.date,
      notes: candidate.matchBasis,
      idempotencyKey: candidate.idempotencyKey,
      syncEnabled: isSignedIn,
    );

    await DatabaseService.instance.recordRepayment(
      repayment,
      userId: _currentUserId,
    );
    await DatabaseService.instance.updateTransactionClassification(
      id: tx.id,
      purpose: TransactionPurposes.repayment,
      userId: _currentUserId,
    );
    await loadData();
    if (isSignedIn) {
      syncNow();
    }
  }

  Future<void> confirmRefundLink(RefundMatchCandidate candidate) async {
    final link = TransactionRefundLink(
      id: UuidGenerator.v4(),
      userId: _currentUserId,
      refundTransactionId: candidate.refundTransaction.id,
      originalTransactionId: candidate.originalTransaction.id,
      refundAmount: candidate.refundAmountPaise,
      status: PersonLinkStatuses.confirmed,
      matchBasis: candidate.matchBasis,
      syncEnabled: isSignedIn,
    );
    await DatabaseService.instance.upsertRefundLink(
      link,
      userId: _currentUserId,
    );
    await DatabaseService.instance.updateTransactionClassification(
      id: candidate.refundTransaction.id,
      purpose: TransactionPurposes.refund,
      userId: _currentUserId,
    );
    await loadData();
    if (isSignedIn) {
      syncNow();
    }
  }

  Future<void> rejectRefundLink(RefundMatchCandidate candidate) async {
    final link = TransactionRefundLink(
      id: UuidGenerator.v4(),
      userId: _currentUserId,
      refundTransactionId: candidate.refundTransaction.id,
      originalTransactionId: candidate.originalTransaction.id,
      refundAmount: candidate.refundAmountPaise,
      status: PersonLinkStatuses.rejected,
      matchBasis: candidate.matchBasis,
      syncEnabled: isSignedIn,
    );
    await DatabaseService.instance.upsertRefundLink(
      link,
      userId: _currentUserId,
    );
    await loadData();
    if (isSignedIn) {
      syncNow();
    }
  }

  Future<void> dismissReminder(String reminderId) async {
    await DatabaseService.instance.dismissReminder(
      reminderId,
      userId: _currentUserId,
    );
    _dismissedReminderIds.add(reminderId);
    notifyListeners();
  }

  // --- Stage A Identity & Classification Actions ---

  Future<void> updateTransactionClassification({
    required String id,
    String? purpose,
    String? paymentStatus,
    String? txTime,
    String? notes,
  }) async {
    await DatabaseService.instance.updateTransactionClassification(
      id: id,
      purpose: purpose,
      paymentStatus: paymentStatus,
      txTime: txTime,
      notes: notes,
      userId: _currentUserId,
    );
    await loadData();
    if (isSignedIn) {
      syncNow();
    }
  }

  Future<void> addPersonIdentifier({
    required String personId,
    required String identifierType,
    required String identifierValue,
    bool confirmed = true,
  }) async {
    final cleaned = identifierValue.trim().toLowerCase();
    if (cleaned.isEmpty) {
      throw ArgumentError('Identifier value cannot be empty.');
    }
    final identifier = PersonIdentifier(
      id: UuidGenerator.v4(),
      userId: _currentUserId,
      personId: personId,
      identifierType: identifierType,
      identifierValue: cleaned,
      confirmed: confirmed,
      syncEnabled: isSignedIn,
    );
    await DatabaseService.instance.upsertPersonIdentifier(
      identifier,
      userId: _currentUserId,
    );
    await loadData();
    if (isSignedIn) {
      syncNow();
    }
  }

  Future<void> removePersonIdentifier(String identifierId) async {
    await DatabaseService.instance.softDeletePersonIdentifier(
      identifierId,
      userId: _currentUserId,
    );
    await loadData();
    if (isSignedIn) {
      syncNow();
    }
  }

  Future<void> linkTransactionToPerson({
    required String transactionId,
    required String personId,
    double confidence = 1.0,
    String? matchBasis,
    bool confirmed = false,
  }) async {
    final link = TransactionPersonLink(
      id: UuidGenerator.v4(),
      userId: _currentUserId,
      transactionId: transactionId,
      personId: personId,
      confidence: confidence,
      matchBasis: matchBasis,
      status: confirmed
          ? PersonLinkStatuses.confirmed
          : PersonLinkStatuses.suggested,
      syncEnabled: isSignedIn,
    );
    await DatabaseService.instance.upsertTransactionPersonLink(
      link,
      userId: _currentUserId,
    );
    await loadData();
    if (isSignedIn) {
      syncNow();
    }
  }

  Future<void> confirmTransactionPersonLink(String linkId) async {
    await DatabaseService.instance.updateTransactionPersonLinkStatus(
      linkId: linkId,
      status: PersonLinkStatuses.confirmed,
      userId: _currentUserId,
    );
    await loadData();
    if (isSignedIn) {
      syncNow();
    }
  }

  Future<void> rejectTransactionPersonLink(String linkId) async {
    await DatabaseService.instance.updateTransactionPersonLinkStatus(
      linkId: linkId,
      status: PersonLinkStatuses.rejected,
      userId: _currentUserId,
    );
    await loadData();
    if (isSignedIn) {
      syncNow();
    }
  }

  Future<void> linkDebtToTransaction({
    required String debtId,
    required String? transactionId,
  }) async {
    await DatabaseService.instance.linkDebtToTransaction(
      debtId: debtId,
      transactionId: transactionId,
      userId: _currentUserId,
    );
    await loadData();
    if (isSignedIn) {
      syncNow();
    }
  }

  Future<void> confirmPersonMatchAndSaveIdentifier(
    TransactionPersonLink link, {
    String? identifierType,
    String? identifierValue,
  }) async {
    await DatabaseService.instance.updateTransactionPersonLinkStatus(
      linkId: link.id,
      status: PersonLinkStatuses.confirmed,
      userId: _currentUserId,
    );
    if (identifierType != null &&
        identifierValue != null &&
        identifierValue.trim().isNotEmpty) {
      final cleanVal = identifierValue.trim().toLowerCase();
      final exists = _personIdentifiers.any((i) =>
          !i.deleted &&
          i.personId == link.personId &&
          i.identifierType == identifierType &&
          i.identifierValue.toLowerCase() == cleanVal);
      if (!exists) {
        await DatabaseService.instance.upsertPersonIdentifier(
          PersonIdentifier(
            id: UuidGenerator.v4(),
            userId: _currentUserId,
            personId: link.personId,
            identifierType: identifierType,
            identifierValue: cleanVal,
            confirmed: true,
            syncEnabled: isSignedIn,
          ),
          userId: _currentUserId,
        );
      }
    }
    await loadData();
    if (isSignedIn) {
      syncNow();
    }
  }

  Future<int> refreshPersonMatchSuggestions() async {
    final candidates = PersonIdentityService.suggestMatches(
      transactions: _allTransactions,
      people: _people,
      identifiers: _personIdentifiers,
      existingLinks: _transactionPersonLinks,
    );
    if (candidates.isEmpty) return 0;
    for (final c in candidates) {
      final link = c.toSuggestedLink(
        userId: _currentUserId,
        syncEnabled: isSignedIn,
      );
      await DatabaseService.instance.upsertTransactionPersonLink(
        link,
        userId: _currentUserId,
      );
    }
    await _loadPeopleData(_currentUserId);
    notifyListeners();
    return candidates.length;
  }

  Future<void> linkRepaymentToTransaction({
    required String repaymentId,
    required String? transactionId,
  }) async {
    await DatabaseService.instance.linkRepaymentToTransaction(
      repaymentId: repaymentId,
      transactionId: transactionId,
      userId: _currentUserId,
    );
    await loadData();
    if (isSignedIn) {
      syncNow();
    }
  }

  Future<void> loadData() async {
    _isLoading = true;
    notifyListeners();

    _allTransactions = await DatabaseService.instance
        .getAllTransactions(userId: _currentUserId);
    _reviewQueue =
        await DatabaseService.instance.getReviewQueue(userId: _currentUserId);
    await _loadPeopleData(_currentUserId);
    await _refreshSyncMeta();

    _isLoading = false;
    notifyListeners();
  }

  // --- People & Shared Expenses Actions ---

  Future<PersonContact> findOrCreatePerson(String rawName,
      {String? phone}) async {
    final cleaned = rawName.trim();
    if (cleaned.isEmpty) {
      throw ArgumentError('Person name cannot be empty.');
    }
    final existing = _people.where(
      (p) => !p.deleted && p.name.trim().toLowerCase() == cleaned.toLowerCase(),
    );
    if (existing.isNotEmpty) {
      return existing.first;
    }

    final person = PersonContact(
      id: UuidGenerator.v4(),
      userId: _currentUserId,
      name: cleaned,
      phone: phone?.trim().isEmpty == true ? null : phone?.trim(),
      syncEnabled: isSignedIn,
    );
    await DatabaseService.instance.upsertPerson(person, userId: _currentUserId);
    await _loadPeopleData(_currentUserId);
    notifyListeners();
    return person;
  }

  Future<void> recordPersonDebt({
    required String personName,
    required String direction, // 'lent' | 'borrowed'
    required int amountPaise,
    required String dateIso,
    String? reason,
    String? dueDate,
    String? notes,
    String? linkedTransactionId,
  }) async {
    if (amountPaise <= 0) {
      throw ArgumentError('Amount must be greater than ₹0.');
    }
    final person = await findOrCreatePerson(personName);
    final debt = PersonDebtRecord(
      id: UuidGenerator.v4(),
      userId: _currentUserId,
      personId: person.id,
      direction: direction,
      principalAmount: amountPaise,
      paidAmount: 0,
      date: dateIso,
      reason: reason?.trim().isEmpty == true ? null : reason?.trim(),
      dueDate: dueDate?.trim().isEmpty == true ? null : dueDate?.trim(),
      linkedTransactionId: linkedTransactionId,
      notes: notes?.trim().isEmpty == true ? null : notes?.trim(),
      syncEnabled: isSignedIn,
    );
    await DatabaseService.instance
        .insertPersonDebt(debt, userId: _currentUserId);
    await loadData();
    if (isSignedIn) {
      syncNow();
    }
  }

  /// Creates a confirmed person link + loan/debt obligation directly from an existing bank transaction
  /// so the same payment is never double-counted or manually re-entered (Spec §6).
  Future<PersonDebtRecord> createDebtFromTransaction({
    required TransactionModel transaction,
    required String personName,
    required String direction, // 'lent' | 'borrowed'
    String? reason,
    String? dueDate,
  }) async {
    final person = await findOrCreatePerson(personName);
    final debt = PersonDebtRecord(
      id: UuidGenerator.v4(),
      userId: _currentUserId,
      personId: person.id,
      direction: direction,
      principalAmount: transaction.amount,
      paidAmount: 0,
      date: transaction.date,
      reason: reason?.trim().isNotEmpty == true
          ? reason!.trim()
          : transaction.cleanMerchantName,
      dueDate: dueDate?.trim().isEmpty == true ? null : dueDate?.trim(),
      linkedTransactionId: transaction.id,
      syncEnabled: isSignedIn,
    );
    await DatabaseService.instance
        .insertPersonDebt(debt, userId: _currentUserId);
    await DatabaseService.instance.upsertTransactionPersonLink(
      TransactionPersonLink(
        id: UuidGenerator.v4(),
        userId: _currentUserId,
        transactionId: transaction.id,
        personId: person.id,
        confidence: 1.0,
        matchBasis: 'loan_from_tx',
        status: PersonLinkStatuses.confirmed,
        syncEnabled: isSignedIn,
      ),
      userId: _currentUserId,
    );
    await DatabaseService.instance.updateTransactionClassification(
      id: transaction.id,
      purpose: TransactionPurposes.loan,
      userId: _currentUserId,
    );
    await loadData();
    if (isSignedIn) {
      syncNow();
    }
    return debt;
  }

  Future<void> recordDebtRepayment({
    required String personId,
    String? debtId,
    String? groupSplitId,
    required int amountPaise,
    required String direction, // 'received' | 'paid'
    required String dateIso,
    String? notes,
  }) async {
    if (amountPaise <= 0) {
      throw ArgumentError('Repayment amount must be greater than ₹0.');
    }
    final repayment = DebtRepayment(
      id: UuidGenerator.v4(),
      userId: _currentUserId,
      personId: personId,
      debtId: debtId,
      groupSplitId: groupSplitId,
      amount: amountPaise,
      direction: direction,
      date: dateIso,
      notes: notes?.trim().isEmpty == true ? null : notes?.trim(),
      syncEnabled: isSignedIn,
    );
    await DatabaseService.instance
        .recordRepayment(repayment, userId: _currentUserId);
    await loadData();
    if (isSignedIn) {
      syncNow();
    }
  }

  Future<ExpenseGroup> createExpenseGroup({
    required String name,
    String? description,
    required List<String> memberNames,
    bool isCollaborative = false,
  }) async {
    final cleanedName = name.trim();
    if (cleanedName.isEmpty) {
      throw ArgumentError('Group name cannot be empty.');
    }
    final groupId = UuidGenerator.v4();
    final inviteCode = isCollaborative
        ? UuidGenerator.v4().substring(0, 8).toUpperCase()
        : null;
    final group = ExpenseGroup(
      id: groupId,
      userId: _currentUserId,
      name: cleanedName,
      description:
          description?.trim().isEmpty == true ? null : description?.trim(),
      isCollaborative: isCollaborative,
      inviteCode: inviteCode,
      syncEnabled: isSignedIn,
    );

    final members = <GroupMember>[
      GroupMember(
        id: UuidGenerator.v4(),
        userId: _currentUserId,
        groupId: groupId,
        displayName: 'You',
        isSelf: true,
        syncEnabled: isSignedIn,
      ),
    ];

    final seenNames = <String>{'you'};
    for (final rawMember in memberNames) {
      final cleanMember = rawMember.trim();
      if (cleanMember.isEmpty ||
          seenNames.contains(cleanMember.toLowerCase())) {
        continue;
      }
      seenNames.add(cleanMember.toLowerCase());
      final person = await findOrCreatePerson(cleanMember);
      members.add(GroupMember(
        id: UuidGenerator.v4(),
        userId: _currentUserId,
        groupId: groupId,
        personId: person.id,
        displayName: person.name,
        isSelf: false,
        syncEnabled: isSignedIn,
      ));
    }

    await DatabaseService.instance.createGroupWithMembers(
      group: group,
      members: members,
      userId: _currentUserId,
    );
    await loadData();
    if (isSignedIn) {
      syncNow();
    }
    return group;
  }

  Future<void> addMemberToGroup({
    required String groupId,
    required String memberName,
  }) async {
    final cleanName = memberName.trim();
    if (cleanName.isEmpty || cleanName.toLowerCase() == 'you') return;
    final alreadyExists = _groupMembers.any((m) =>
        m.groupId == groupId &&
        !m.deleted &&
        m.displayName.trim().toLowerCase() == cleanName.toLowerCase());
    if (alreadyExists) return;

    final person = await findOrCreatePerson(cleanName);
    final member = GroupMember(
      id: UuidGenerator.v4(),
      userId: _currentUserId,
      groupId: groupId,
      personId: person.id,
      displayName: person.name,
      isSelf: false,
      syncEnabled: isSignedIn,
    );
    await DatabaseService.instance
        .upsertGroupMember(member, userId: _currentUserId);
    await loadData();
    if (isSignedIn) {
      syncNow();
    }
  }

  Future<void> removeMemberFromGroup(String memberId) async {
    await DatabaseService.instance
        .softDeleteGroupMember(memberId, userId: _currentUserId);
    await loadData();
    if (isSignedIn) {
      syncNow();
    }
  }

  /// Records a group expense and separates personal spending from recoverable amounts
  /// paid on behalf of others (Accounting Rule #5).
  Future<void> recordGroupExpense({
    required String groupId,
    required String title,
    required int totalAmountPaise,
    required String paidByMemberId,
    required String splitMode, // 'equal' | 'custom'
    required Map<String, int> memberSharesPaise,
    required String categoryName,
    required String dateIso,
    String? notes,
  }) async {
    final cleanTitle = title.trim();
    if (cleanTitle.isEmpty) {
      throw ArgumentError('Expense title cannot be empty.');
    }
    if (totalAmountPaise <= 0) {
      throw ArgumentError('Total bill must be greater than ₹0.');
    }
    PeopleLedgerService.validateCustomSplits(
      totalAmountPaise,
      memberSharesPaise.values.toList(),
    );

    final group = _expenseGroups.firstWhere((g) => g.id == groupId);
    final membersInGroup =
        _groupMembers.where((m) => m.groupId == groupId && !m.deleted).toList();
    final payer = membersInGroup.firstWhere((m) => m.id == paidByMemberId);
    final expenseId = UuidGenerator.v4();

    int selfSharePaise = 0;
    final splits = <GroupExpenseSplit>[];
    for (final m in membersInGroup) {
      final share = memberSharesPaise[m.id] ?? 0;
      if (share == 0 && !m.isSelf) continue;
      if (m.isSelf) {
        selfSharePaise = share;
      }
      final isPayer = m.id == payer.id;
      splits.add(GroupExpenseSplit(
        id: UuidGenerator.v4(),
        userId: _currentUserId,
        expenseId: expenseId,
        groupId: groupId,
        memberId: m.id,
        personId: m.personId,
        memberName: m.displayName,
        isSelf: m.isSelf,
        shareAmount: share,
        paidAmount: isPayer ? share : 0,
        syncEnabled: isSignedIn,
      ));
    }

    // Accounting Rule #5: Record strictly YOUR share as personal expense when you pay the bill
    TransactionModel? personalTx;
    if (payer.isSelf && selfSharePaise > 0) {
      final recoverable = totalAmountPaise - selfSharePaise;
      final desc =
          'GROUP (${group.name}): $cleanTitle (Your share ${formatInrPaise(selfSharePaise)} of ${formatInrPaise(totalAmountPaise)})';
      final fp = DeduplicationService.generateFingerprint(
        date: dateIso,
        direction: 'debit',
        amount: selfSharePaise,
        cleanMerchantName: '$cleanTitle (${group.name})',
        rawDescription: '$desc|$expenseId',
      );
      personalTx = TransactionModel(
        id: UuidGenerator.v4(),
        userId: _currentUserId,
        date: dateIso,
        amount: selfSharePaise,
        direction: 'debit',
        rawDescription: desc,
        cleanMerchantName: '$cleanTitle (${group.name})',
        categoryId: CategorizerService.categoryIdForName(categoryName),
        categoryName: categoryName,
        confidence: 1.0,
        reviewStatus: ReviewStatuses.confirmed,
        hash: fp,
        fingerprint: fp,
        bankFormat: 'GROUP',
        source: TransactionSources.manual,
        notes: recoverable > 0
            ? 'Personal share only; ${formatInrPaise(recoverable)} paid on behalf of group'
            : notes?.trim(),
        syncEnabled: isSignedIn,
      );
    }

    final expense = GroupExpense(
      id: expenseId,
      userId: _currentUserId,
      groupId: groupId,
      title: cleanTitle,
      totalAmount: totalAmountPaise,
      paidByMemberId: payer.id,
      paidByIsSelf: payer.isSelf,
      splitMode: splitMode,
      categoryName: categoryName,
      date: dateIso,
      notes: notes?.trim().isEmpty == true ? null : notes?.trim(),
      linkedTransactionId: personalTx?.id,
      syncEnabled: isSignedIn,
    );

    await DatabaseService.instance.createGroupExpense(
      expense: expense,
      splits: splits,
      personalShareTransaction: personalTx,
      userId: _currentUserId,
    );
    await loadData();
    if (isSignedIn) {
      syncNow();
    }
  }

  Future<void> confirmReview(String id, {String? categoryName}) async {
    await DatabaseService.instance.confirmReview(
      id,
      categoryName: categoryName,
      userId: _currentUserId,
    );
    await loadData();
    if (isSignedIn) {
      // Auto-sync after edit
      syncNow();
    }
  }

  Future<void> deleteTransaction(String id) async {
    await DatabaseService.instance
        .softDeleteTransaction(id, userId: _currentUserId);
    await loadData();
    if (isSignedIn) {
      syncNow();
    }
  }

  /// Parses CSV statement through StatementParserService and inserts deduplicated rows atomically.
  /// Throws [FormatException] if no valid transactions can be parsed from the file.
  Future<Map<String, int>> importStatement(String csvContent,
      {BankFormat? format}) async {
    final parsed =
        StatementParserService.parseCsv(csvContent, forceFormat: format);
    if (parsed.isEmpty) {
      throw const FormatException(
        'No valid transactions found in this file. Please verify the CSV/TXT structure and selected bank format.',
      );
    }
    return _commitParsedImport(
      parsed,
      fileName: 'statement.csv',
      fileType: 'csv',
    );
  }

  /// Parses raw statement bytes (CSV, TXT, XLSX/XLS, PDF — including password-protected
  /// PDFs and Agile OOXML Excel files) and inserts deduplicated rows atomically.
  Future<Map<String, int>> importStatementBytes({
    required Uint8List bytes,
    required String extension,
    BankFormat? format,
    String? password,
  }) async {
    final parsed = await StatementFileReader.parseBytes(
      bytes: bytes,
      extension: extension,
      forceFormat: format,
      password: password,
    );
    if (parsed.isEmpty) {
      throw const FormatException(
        'No valid transactions found in this file. Please verify the statement format or bank selection.',
      );
    }
    return _commitParsedImport(
      parsed,
      fileName: 'statement.${extension.toLowerCase()}',
      fileType: extension.toLowerCase(),
    );
  }

  /// Parses raw statement bytes for preview without writing to SQLite yet.
  Future<List<TransactionModel>> previewStatementBytes({
    required Uint8List bytes,
    required String extension,
    BankFormat? format,
    String? password,
  }) async {
    final parsed = await StatementFileReader.parseBytes(
      bytes: bytes,
      extension: extension,
      forceFormat: format,
      password: password,
    );
    if (parsed.isEmpty) {
      throw const FormatException(
        'No valid transactions found in this file. Please verify the statement format or bank selection.',
      );
    }
    return parsed;
  }

  /// Commits already-previewed transactions atomically as a tracked ImportBatch.
  Future<Map<String, int>> commitPreviewedImport(
    List<TransactionModel> parsed, {
    required String fileName,
    required String fileType,
  }) {
    return _commitParsedImport(
      parsed,
      fileName: fileName,
      fileType: fileType,
    );
  }

  Future<Map<String, int>> _commitParsedImport(
    List<TransactionModel> parsed, {
    required String fileName,
    required String fileType,
  }) async {
    final batchId = UuidGenerator.v4();
    final batchTagged =
        parsed.map((t) => t.copyWith(importBatchId: batchId)).toList();

    final batch = ImportBatch(
      id: batchId,
      userId: _currentUserId,
      fileName: fileName,
      fileType: fileType,
      bankFormat: batchTagged.first.bankFormat,
      source: TransactionSources.statement,
      importedCount: batchTagged.length,
      reviewCount: batchTagged
          .where((t) => t.reviewStatus == ReviewStatuses.needsReview)
          .length,
      syncEnabled: isSignedIn,
    );
    await DatabaseService.instance.insertImportBatch(
      batch,
      userId: _currentUserId,
    );

    final stats = await DatabaseService.instance.insertTransactionsBatch(
      batchTagged,
      userId: _currentUserId,
    );

    final imported = stats['imported'] ?? 0;
    final duplicates = stats['duplicates'] ?? 0;
    if (imported != batch.importedCount || duplicates != 0) {
      await DatabaseService.instance.insertImportBatch(
        ImportBatch(
          id: batchId,
          userId: _currentUserId,
          fileName: fileName,
          fileType: fileType,
          bankFormat: batchTagged.first.bankFormat,
          source: TransactionSources.statement,
          importedCount: imported,
          duplicateCount: duplicates,
          reviewCount: stats['review'] ?? batch.reviewCount,
          importedAt: batch.importedAt,
          syncEnabled: isSignedIn,
        ),
        userId: _currentUserId,
      );
    }

    await loadData();
    if (imported > 0) {
      await refreshPersonMatchSuggestions();
    }
    if (isSignedIn && imported > 0) {
      // Auto-sync after confirmed import
      syncNow();
    }
    return stats;
  }

  /// Adds a manual or cash entry (Quick-Add) scoped to the active profile/account.
  Future<TransactionModel> addManualTransaction({
    required int amountPaise,
    required String direction,
    required String merchant,
    required String categoryName,
    String? categoryId,
    required String dateIso,
    String? notes,
  }) async {
    final cleanMerchant = merchant.trim();
    final rawDesc = notes != null && notes.trim().isNotEmpty
        ? 'MANUAL: $cleanMerchant — ${notes.trim()}'
        : 'MANUAL ENTRY: $cleanMerchant';

    final fingerprint = DeduplicationService.generateFingerprint(
      date: dateIso,
      direction: direction,
      amount: amountPaise,
      cleanMerchantName: cleanMerchant,
      rawDescription: '$rawDesc|${UuidGenerator.v4()}',
    );

    final txn = TransactionModel(
      id: UuidGenerator.v4(),
      userId: _currentUserId,
      date: dateIso,
      amount: amountPaise,
      direction: direction,
      rawDescription: rawDesc,
      cleanMerchantName: cleanMerchant,
      categoryId: categoryId,
      categoryName: categoryName,
      confidence: 1.0,
      reviewStatus: ReviewStatuses.confirmed,
      hash: fingerprint,
      fingerprint: fingerprint,
      bankFormat: 'MANUAL',
      source: TransactionSources.manual,
      notes: notes?.trim().isEmpty == true ? null : notes?.trim(),
    );

    await DatabaseService.instance.insertTransaction(
      txn,
      userId: _currentUserId,
    );
    await loadData();
    if (isSignedIn) {
      syncNow();
    }
    return txn;
  }

  /// Scans recent Android SMS inbox messages on-device for HDFC/SBI/ICICI/Axis alerts.
  Future<SmsScanSummary> scanBankSms({int daysBack = 30}) async {
    final summary = await SmsIngestionService.instance.scanAndImport(
      userId: _currentUserId,
      daysBack: daysBack,
    );
    if (summary.importedCount > 0) {
      await loadData();
      if (isSignedIn) {
        syncNow();
      }
    }
    return summary;
  }

  Future<void> exportEncryptedBackup(String passphrase) async {
    await BackupService.instance.exportAndShareEncryptedBackup(
      passphrase: passphrase,
    );
  }

  Future<BackupRestoreResult> restoreEncryptedBackup({
    required Uint8List encryptedBytes,
    required String passphrase,
  }) async {
    final result = await BackupService.instance.restoreEncryptedBackupFromBytes(
      encryptedBytes: encryptedBytes,
      passphrase: passphrase,
    );
    await loadData();
    return result;
  }

  QueryResult? _lastQueryResult;
  String? _lastQueryInput;

  /// Queries local deterministic Financial Intelligence across all ledgers,
  /// optionally using Gemini AI strictly to explain verified local findings.
  Future<String> askQuery(String query) async {
    final localResult = QueryEngine.executeQuery(
      query,
      _allTransactions,
      people: people,
      personIdentifiers: personIdentifiers,
      transactionPersonLinks: transactionPersonLinks,
      personDebts: personDebts,
      debtRepayments: debtRepayments,
      expenseGroups: expenseGroups,
      groupMembers: groupMembers,
      groupExpenses: groupExpenses,
      groupSplits: groupSplits,
      refundLinks: refundLinks,
    );

    QueryResult finalResult = localResult;

    if (_hasGeminiApiKey &&
        localResult.needsAiInterpretation &&
        localResult.verifiedContextPrompt != null) {
      final aiResponse = await GeminiService.instance.askFinancialQuestion(
        question: query,
        financialContext: localResult.verifiedContextPrompt!,
      );

      if (aiResponse != null && aiResponse.trim().isNotEmpty) {
        finalResult = localResult.copyWith(answer: aiResponse.trim());
      }
    }

    _lastQueryInput = query;
    _lastQueryResult = finalResult;
    return finalResult.answer;
  }

  /// Returns full structured intelligence results including clickable transactions,
  /// people, and groups while preserving subclass overrides of [askQuery].
  Future<QueryResult> askQueryDetailed(String query) async {
    final ans = await askQuery(query);
    if (_lastQueryInput == query &&
        _lastQueryResult != null &&
        _lastQueryResult!.answer == ans) {
      return _lastQueryResult!;
    }
    return QueryResult(answer: ans);
  }

  void setSearchQuery(String query) {
    _searchQuery = query;
    notifyListeners();
  }

  void setCategoryFilter(String cat) {
    _selectedCategory = cat;
    notifyListeners();
  }

  void setAmountRange(String range) {
    _selectedAmountRange = range;
    notifyListeners();
  }

  void setPurposeFilter(String purpose) {
    _selectedPurpose = purpose;
    notifyListeners();
  }
}
