import 'package:flutter/foundation.dart';
import '../models/people_models.dart';
import '../models/transaction_model.dart';
import '../services/backup_service.dart';
import '../services/categorizer.dart';
import '../services/database_service.dart';
import '../services/gemini_service.dart';
import '../services/people_ledger_service.dart';
import '../services/query_engine.dart';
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

  List<TransactionModel> get allTransactions => _allTransactions;
  bool get hasGeminiApiKey => _hasGeminiApiKey;
  String get selectedAmountRange => _selectedAmountRange;
  String get selectedCategory => _selectedCategory;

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
      // 1. Search Query
      if (_searchQuery.isNotEmpty) {
        final q = _searchQuery.toLowerCase();
        final match = t.cleanMerchantName.toLowerCase().contains(q) ||
            t.rawDescription.toLowerCase().contains(q) ||
            t.categoryName.toLowerCase().contains(q);
        if (!match) return false;
      }
      // 2. Category Filter
      if (_selectedCategory != 'all' && t.categoryName != _selectedCategory) {
        return false;
      }
      // 3. Amount Range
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

  OverallPeopleSummary get peopleSummary => PeopleLedgerService.computeSummary(
        people: _people,
        debts: _personDebts,
        repayments: _debtRepayments,
        members: _groupMembers,
        expenses: _groupExpenses,
        splits: _groupSplits,
      );

  // Financial Computations
  double get totalIncome {
    final credits = _allTransactions.where((t) => t.isCredit);
    final sum = credits.fold<int>(0, (prev, t) => prev + t.amount);
    return sum / 100.0;
  }

  double get totalExpense {
    final debits = _allTransactions.where((t) => t.isDebit);
    final sum = debits.fold<int>(0, (prev, t) => prev + t.amount);
    return sum / 100.0;
  }

  double get netFlow => totalIncome - totalExpense;

  double get savingsRate {
    if (totalIncome == 0) return 0.0;
    return (netFlow / totalIncome) * 100.0;
  }

  Map<String, double> get categoryBreakdown {
    final map = <String, double>{};
    for (final t in _allTransactions.where((t) => t.isDebit)) {
      map[t.categoryName] = (map[t.categoryName] ?? 0) + (t.amount / 100.0);
    }
    return map;
  }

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
  }) async {
    final cleanedName = name.trim();
    if (cleanedName.isEmpty) {
      throw ArgumentError('Group name cannot be empty.');
    }
    final groupId = UuidGenerator.v4();
    final group = ExpenseGroup(
      id: groupId,
      userId: _currentUserId,
      name: cleanedName,
      description:
          description?.trim().isEmpty == true ? null : description?.trim(),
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
    return _commitParsedImport(parsed);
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
    return _commitParsedImport(parsed);
  }

  Future<Map<String, int>> _commitParsedImport(
      List<TransactionModel> parsed) async {
    final stats = await DatabaseService.instance.insertTransactionsBatch(
      parsed,
      userId: _currentUserId,
    );

    await loadData();
    if (isSignedIn && (stats['imported'] ?? 0) > 0) {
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

  /// Queries Gemini AI when API key is set; falls back to local QueryEngine if no key or offline
  Future<String> askQuery(String query) async {
    if (_hasGeminiApiKey) {
      final contextBuffer = StringBuffer();
      contextBuffer.writeln(
          'Total Income: ₹$totalIncome, Total Expenses: ₹$totalExpense, Net Savings: ₹$netFlow');
      contextBuffer.writeln('Recent Transactions:');
      for (final t in _allTransactions.take(25)) {
        contextBuffer.writeln(
            '${t.date} | ${t.cleanMerchantName} | ${t.formattedAmount} | ${t.categoryName}');
      }

      final aiResponse = await GeminiService.instance.askFinancialQuestion(
        question: query,
        financialContext: contextBuffer.toString(),
      );

      if (aiResponse != null && aiResponse.trim().isNotEmpty) {
        return aiResponse.trim();
      }
    }

    // Rules-only fallback execution
    final localResult = QueryEngine.executeQuery(query, _allTransactions);
    return localResult.answer;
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
}
