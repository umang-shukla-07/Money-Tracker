import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';
import '../models/people_models.dart';
import '../models/transaction_model.dart';
import 'categorizer.dart';

class DatabaseService {
  static const int schemaVersion = 10;
  static const String localProfileId = 'local_profile';

  /// All user-scoped synced tables in dependency-safe push order.
  static const List<String> userScopedTables = [
    'import_batches',
    'transactions',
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

  static String resolveOwnerId(String? userId) =>
      (userId != null && userId.trim().isNotEmpty)
          ? userId.trim()
          : localProfileId;

  static final DatabaseService instance = DatabaseService._init();
  static Database? _database;
  final Database? _injectedDb;

  DatabaseService._init() : _injectedDb = null;

  @visibleForTesting
  DatabaseService.withDatabase(Database db) : _injectedDb = db;

  Future<Database> get database async {
    if (_injectedDb != null) return _injectedDb;
    if (_database != null) return _database!;
    _database = await _initDB('ledgerlens.db');
    return _database!;
  }

  Future<Database> _initDB(String filePath) async {
    final dbPath = await getDatabasesPath();
    final path = p.join(dbPath, filePath);

    return await openDatabase(
      path,
      version: schemaVersion,
      onCreate: _createDB,
      onUpgrade: _onUpgradeDB,
    );
  }

  /// Resolves the on-disk SQLite database file path.
  Future<String> getDatabaseFilePath() async {
    if (_injectedDb != null) {
      return _injectedDb.path;
    }
    final dbPath = await getDatabasesPath();
    return p.join(dbPath, 'ledgerlens.db');
  }

  /// Flushes any WAL frames into the main SQLite file before reading raw bytes.
  Future<void> checkpointWal() async {
    final db = _injectedDb ?? _database;
    if (db != null && db.isOpen) {
      try {
        await db.rawQuery('PRAGMA wal_checkpoint(TRUNCATE);');
      } catch (_) {}
    }
  }

  /// Closes the cached database handle safely (used before backup/restore swaps).
  Future<void> closeDatabase() async {
    if (_injectedDb != null) return;
    if (_database != null && _database!.isOpen) {
      await _database!.close();
    }
    _database = null;
  }

  Future<void> _createDB(Database db, int version) async {
    await createSchema(db);
  }

  static Future<void> createSchema(Database db) async {
    await db.execute('''
      CREATE TABLE transactions (
        id TEXT PRIMARY KEY,
        user_id TEXT,
        date TEXT NOT NULL,
        tx_time TEXT,
        amount INTEGER NOT NULL,
        direction TEXT NOT NULL,
        raw_description TEXT NOT NULL,
        clean_merchant_name TEXT NOT NULL,
        category_id TEXT,
        category_name TEXT NOT NULL,
        confidence REAL NOT NULL DEFAULT 1.0,
        review_status TEXT NOT NULL DEFAULT 'auto' CHECK (review_status IN ('auto', 'confirmed', 'needs_review', 'flagged')),
        payment_status TEXT NOT NULL DEFAULT 'unknown' CHECK (payment_status IN ('success', 'failed', 'pending', 'unknown')),
        purpose TEXT NOT NULL DEFAULT 'ordinary' CHECK (purpose IN ('ordinary', 'loan', 'repayment', 'shared_expense', 'gift', 'refund')),
        import_batch_id TEXT,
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

    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_tx_user_fingerprint ON transactions(user_id, fingerprint);',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_tx_user_bank_ref ON transactions(user_id, bank_reference);',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_tx_import_batch ON transactions(user_id, import_batch_id);',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_tx_purpose ON transactions(user_id, purpose);',
    );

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

    await db.execute('''
      CREATE TABLE sync_meta (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
      );
    ''');

    await _createPeopleAndGroupsTables(db);
    await _createBlueprintFoundationTables(db);
    await _createStageCTables(db);
  }

  static Future<void> _createPeopleAndGroupsTables(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS people (
        id TEXT PRIMARY KEY,
        user_id TEXT,
        name TEXT NOT NULL,
        phone TEXT,
        notes TEXT,
        updated_at TEXT NOT NULL,
        deleted INTEGER NOT NULL DEFAULT 0,
        sync_enabled INTEGER NOT NULL DEFAULT 1
      );
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS person_debts (
        id TEXT PRIMARY KEY,
        user_id TEXT,
        person_id TEXT NOT NULL,
        direction TEXT NOT NULL CHECK (direction IN ('lent', 'borrowed')),
        principal_amount INTEGER NOT NULL CHECK (principal_amount > 0),
        paid_amount INTEGER NOT NULL DEFAULT 0 CHECK (paid_amount >= 0),
        date TEXT NOT NULL,
        reason TEXT,
        due_date TEXT,
        notes TEXT,
        linked_transaction_id TEXT,
        updated_at TEXT NOT NULL,
        deleted INTEGER NOT NULL DEFAULT 0,
        sync_enabled INTEGER NOT NULL DEFAULT 1
      );
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS expense_groups (
        id TEXT PRIMARY KEY,
        user_id TEXT,
        name TEXT NOT NULL,
        description TEXT,
        is_collaborative INTEGER NOT NULL DEFAULT 0,
        invite_code TEXT,
        updated_at TEXT NOT NULL,
        deleted INTEGER NOT NULL DEFAULT 0,
        sync_enabled INTEGER NOT NULL DEFAULT 1
      );
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS group_members (
        id TEXT PRIMARY KEY,
        user_id TEXT,
        group_id TEXT NOT NULL,
        person_id TEXT,
        display_name TEXT NOT NULL,
        is_self INTEGER NOT NULL DEFAULT 0,
        updated_at TEXT NOT NULL,
        deleted INTEGER NOT NULL DEFAULT 0,
        sync_enabled INTEGER NOT NULL DEFAULT 1
      );
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS group_expenses (
        id TEXT PRIMARY KEY,
        user_id TEXT,
        group_id TEXT NOT NULL,
        title TEXT NOT NULL,
        total_amount INTEGER NOT NULL CHECK (total_amount > 0),
        paid_by_member_id TEXT NOT NULL,
        paid_by_is_self INTEGER NOT NULL DEFAULT 1,
        split_mode TEXT NOT NULL DEFAULT 'equal',
        category_name TEXT NOT NULL DEFAULT 'Food & Dining',
        date TEXT NOT NULL,
        notes TEXT,
        linked_transaction_id TEXT,
        updated_at TEXT NOT NULL,
        deleted INTEGER NOT NULL DEFAULT 0,
        sync_enabled INTEGER NOT NULL DEFAULT 1
      );
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS group_expense_splits (
        id TEXT PRIMARY KEY,
        user_id TEXT,
        expense_id TEXT NOT NULL,
        group_id TEXT NOT NULL,
        member_id TEXT NOT NULL,
        person_id TEXT,
        member_name TEXT NOT NULL,
        is_self INTEGER NOT NULL DEFAULT 0,
        share_amount INTEGER NOT NULL CHECK (share_amount >= 0),
        paid_amount INTEGER NOT NULL DEFAULT 0 CHECK (paid_amount >= 0),
        updated_at TEXT NOT NULL,
        deleted INTEGER NOT NULL DEFAULT 0,
        sync_enabled INTEGER NOT NULL DEFAULT 1
      );
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS debt_repayments (
        id TEXT PRIMARY KEY,
        user_id TEXT,
        person_id TEXT NOT NULL,
        debt_id TEXT,
        group_split_id TEXT,
        amount INTEGER NOT NULL CHECK (amount > 0),
        direction TEXT NOT NULL CHECK (direction IN ('received', 'paid')),
        date TEXT NOT NULL,
        notes TEXT,
        linked_transaction_id TEXT,
        idempotency_key TEXT,
        updated_at TEXT NOT NULL,
        deleted INTEGER NOT NULL DEFAULT 0,
        sync_enabled INTEGER NOT NULL DEFAULT 1
      );
    ''');

    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_people_user ON people(user_id);',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_debts_user_person ON person_debts(user_id, person_id);',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_debts_linked_tx ON person_debts(user_id, linked_transaction_id);',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_groups_user ON expense_groups(user_id);',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_group_members_group ON group_members(user_id, group_id);',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_group_expenses_group ON group_expenses(user_id, group_id);',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_group_splits_expense ON group_expense_splits(user_id, expense_id);',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_repayments_user_person ON debt_repayments(user_id, person_id);',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_repayments_linked_tx ON debt_repayments(user_id, linked_transaction_id);',
    );
  }

  static Future<void> _createBlueprintFoundationTables(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS person_identifiers (
        id TEXT PRIMARY KEY,
        user_id TEXT,
        person_id TEXT NOT NULL,
        identifier_type TEXT NOT NULL CHECK (identifier_type IN ('upi_id', 'phone', 'account_ref', 'alias')),
        identifier_value TEXT NOT NULL,
        confirmed INTEGER NOT NULL DEFAULT 1,
        updated_at TEXT NOT NULL,
        deleted INTEGER NOT NULL DEFAULT 0,
        sync_enabled INTEGER NOT NULL DEFAULT 1
      );
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS transaction_person_links (
        id TEXT PRIMARY KEY,
        user_id TEXT,
        transaction_id TEXT NOT NULL,
        person_id TEXT NOT NULL,
        confidence REAL NOT NULL DEFAULT 1.0,
        match_basis TEXT,
        status TEXT NOT NULL DEFAULT 'suggested' CHECK (status IN ('suggested', 'confirmed', 'rejected')),
        updated_at TEXT NOT NULL,
        deleted INTEGER NOT NULL DEFAULT 0,
        sync_enabled INTEGER NOT NULL DEFAULT 1
      );
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS import_batches (
        id TEXT PRIMARY KEY,
        user_id TEXT,
        file_name TEXT NOT NULL,
        file_type TEXT NOT NULL,
        bank_format TEXT,
        source TEXT NOT NULL DEFAULT 'statement',
        imported_count INTEGER NOT NULL DEFAULT 0,
        duplicate_count INTEGER NOT NULL DEFAULT 0,
        review_count INTEGER NOT NULL DEFAULT 0,
        imported_at TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        deleted INTEGER NOT NULL DEFAULT 0,
        sync_enabled INTEGER NOT NULL DEFAULT 1
      );
    ''');

    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_person_id_user_person ON person_identifiers(user_id, person_id);',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_person_id_lookup ON person_identifiers(user_id, identifier_type, identifier_value);',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_tx_person_links_tx ON transaction_person_links(user_id, transaction_id);',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_tx_person_links_person ON transaction_person_links(user_id, person_id);',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_import_batches_user ON import_batches(user_id, imported_at);',
    );
  }

  static Future<void> _createStageCTables(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS transaction_refund_links (
        id TEXT PRIMARY KEY,
        user_id TEXT,
        refund_transaction_id TEXT NOT NULL,
        original_transaction_id TEXT NOT NULL,
        refund_amount INTEGER NOT NULL CHECK (refund_amount > 0),
        status TEXT NOT NULL DEFAULT 'suggested' CHECK (status IN ('suggested', 'confirmed', 'rejected')),
        match_basis TEXT,
        updated_at TEXT NOT NULL,
        deleted INTEGER NOT NULL DEFAULT 0,
        sync_enabled INTEGER NOT NULL DEFAULT 1
      );
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_refund_links_user ON transaction_refund_links(user_id, refund_transaction_id);',
    );
    await db.execute(
      'CREATE UNIQUE INDEX IF NOT EXISTS idx_repayments_user_idempotency ON debt_repayments(user_id, idempotency_key) WHERE idempotency_key IS NOT NULL;',
    );
  }

  Future<void> _onUpgradeDB(Database db, int oldVersion, int newVersion) async {
    await upgradeSchema(db, oldVersion, newVersion);
  }

  static Future<Set<String>> _existingTableColumns(
      Database db, String table) async {
    final info = await db.rawQuery('PRAGMA table_info($table);');
    return info.map((c) => c['name'] as String?).whereType<String>().toSet();
  }

  static Future<Set<String>> _existingTransactionColumns(Database db) =>
      _existingTableColumns(db, 'transactions');

  static Future<void> upgradeSchema(
      Database db, int oldVersion, int newVersion) async {
    if (oldVersion < 2 && newVersion >= 2) {
      final cols = await _existingTransactionColumns(db);
      if (!cols.contains('user_id')) {
        await db.execute('ALTER TABLE transactions ADD COLUMN user_id TEXT;');
      }
      if (!cols.contains('updated_at')) {
        await db
            .execute('ALTER TABLE transactions ADD COLUMN updated_at TEXT;');
      }
      if (!cols.contains('deleted')) {
        await db.execute(
            'ALTER TABLE transactions ADD COLUMN deleted INTEGER NOT NULL DEFAULT 0;');
      }
      await db.execute(
          "UPDATE transactions SET updated_at = date || 'T00:00:00.000Z', deleted = 0 WHERE updated_at IS NULL;");

      await db.execute('''
        CREATE TABLE IF NOT EXISTS sync_meta (
          key TEXT PRIMARY KEY,
          value TEXT NOT NULL
        );
      ''');
    }
    if (oldVersion < 3 && newVersion >= 3) {
      final cols = await _existingTransactionColumns(db);
      if (!cols.contains('sync_enabled')) {
        await db.execute(
            'ALTER TABLE transactions ADD COLUMN sync_enabled INTEGER NOT NULL DEFAULT 1;');
      }
    }
    if (oldVersion < 4 && newVersion >= 4) {
      // Preserve 'auto' as its own state; normalize legacy aliases & unknown values to 'needs_review'
      await db.execute('''
        UPDATE transactions
        SET review_status = CASE
          WHEN LOWER(TRIM(review_status)) IN ('auto', 'confirmed', 'needs_review', 'flagged') THEN LOWER(TRIM(review_status))
          WHEN LOWER(TRIM(review_status)) IN ('auto_categorized', 'automatic') THEN 'auto'
          WHEN LOWER(TRIM(review_status)) IN ('approved', 'verified', 'manual') THEN 'confirmed'
          WHEN LOWER(TRIM(review_status)) IN ('flag', 'suspicious') THEN 'flagged'
          ELSE 'needs_review'
        END
        WHERE review_status IS NULL
           OR review_status NOT IN ('auto', 'confirmed', 'needs_review', 'flagged');
      ''');

      // Rebuild transactions table with SQLite CHECK constraint matching Supabase PostgreSQL
      await db.execute('''
        CREATE TABLE transactions_v4 (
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

      await db.execute('''
        INSERT INTO transactions_v4 (
          id, user_id, date, amount, direction, raw_description,
          clean_merchant_name, category_id, category_name, confidence,
          review_status, hash, balance, bank_format, notes,
          updated_at, deleted, sync_enabled
        )
        SELECT
          id, user_id, date, amount, direction, raw_description,
          clean_merchant_name, category_id, category_name, confidence,
          review_status, hash, balance, bank_format, notes,
          COALESCE(updated_at, date || 'T00:00:00.000Z'),
          COALESCE(deleted, 0),
          COALESCE(sync_enabled, 1)
        FROM transactions;
      ''');

      await db.execute('DROP TABLE transactions;');
      await db.execute('ALTER TABLE transactions_v4 RENAME TO transactions;');
    }
    if (oldVersion < 5 && newVersion >= 5) {
      await db.execute(
        "UPDATE transactions SET user_id = '$localProfileId', sync_enabled = 0 WHERE user_id IS NULL OR TRIM(user_id) = '';",
      );
    }
    if (oldVersion < 6 && newVersion >= 6) {
      // Rebuild table to add fingerprint + bank_reference and drop global UNIQUE on hash
      // so duplicate detection is scoped strictly per user/profile while preserving all IDs.
      await db.execute('''
        CREATE TABLE transactions_v6 (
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
          hash TEXT NOT NULL,
          fingerprint TEXT NOT NULL,
          bank_reference TEXT,
          balance INTEGER,
          bank_format TEXT,
          notes TEXT,
          updated_at TEXT NOT NULL,
          deleted INTEGER NOT NULL DEFAULT 0,
          sync_enabled INTEGER NOT NULL DEFAULT 1
        );
      ''');

      await db.execute('''
        INSERT INTO transactions_v6 (
          id, user_id, date, amount, direction, raw_description,
          clean_merchant_name, category_id, category_name, confidence,
          review_status, hash, fingerprint, bank_reference, balance,
          bank_format, notes, updated_at, deleted, sync_enabled
        )
        SELECT
          id, user_id, date, amount, direction, raw_description,
          clean_merchant_name, category_id, category_name, confidence,
          review_status, hash, hash, NULL, balance,
          bank_format, notes, updated_at, deleted, sync_enabled
        FROM transactions;
      ''');

      await db.execute('DROP TABLE transactions;');
      await db.execute('ALTER TABLE transactions_v6 RENAME TO transactions;');
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_tx_user_fingerprint ON transactions(user_id, fingerprint);',
      );
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_tx_user_bank_ref ON transactions(user_id, bank_reference);',
      );
    }
    if (oldVersion < 7 && newVersion >= 7) {
      final cols = await db.rawQuery('PRAGMA table_info(transactions);');
      final hasSource = cols.any((c) => c['name'] == 'source');
      if (!hasSource) {
        await db.execute(
          "ALTER TABLE transactions ADD COLUMN source TEXT NOT NULL DEFAULT 'statement';",
        );
      }
    }
    if (oldVersion < 8 && newVersion >= 8) {
      await _createPeopleAndGroupsTables(db);
    }
    if (oldVersion < 9 && newVersion >= 9) {
      final txCols = await _existingTableColumns(db, 'transactions');
      if (!txCols.contains('tx_time')) {
        await db.execute('ALTER TABLE transactions ADD COLUMN tx_time TEXT;');
      }
      if (!txCols.contains('payment_status')) {
        await db.execute(
          "ALTER TABLE transactions ADD COLUMN payment_status TEXT NOT NULL DEFAULT 'unknown';",
        );
      }
      if (!txCols.contains('purpose')) {
        await db.execute(
          "ALTER TABLE transactions ADD COLUMN purpose TEXT NOT NULL DEFAULT 'ordinary';",
        );
      }
      if (!txCols.contains('import_batch_id')) {
        await db.execute(
          'ALTER TABLE transactions ADD COLUMN import_batch_id TEXT;',
        );
      }
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_tx_import_batch ON transactions(user_id, import_batch_id);',
      );
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_tx_purpose ON transactions(user_id, purpose);',
      );

      final debtCols = await _existingTableColumns(db, 'person_debts');
      if (debtCols.isNotEmpty && !debtCols.contains('linked_transaction_id')) {
        await db.execute(
          'ALTER TABLE person_debts ADD COLUMN linked_transaction_id TEXT;',
        );
      }
      final repayCols = await _existingTableColumns(db, 'debt_repayments');
      if (repayCols.isNotEmpty && !repayCols.contains('linked_transaction_id')) {
        await db.execute(
          'ALTER TABLE debt_repayments ADD COLUMN linked_transaction_id TEXT;',
        );
      }
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_debts_linked_tx ON person_debts(user_id, linked_transaction_id);',
      );
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_repayments_linked_tx ON debt_repayments(user_id, linked_transaction_id);',
      );

      await _createBlueprintFoundationTables(db);
    }
    if (oldVersion < 10 && newVersion >= 10) {
      final groupCols = await _existingTableColumns(db, 'expense_groups');
      if (groupCols.isNotEmpty && !groupCols.contains('is_collaborative')) {
        await db.execute(
          'ALTER TABLE expense_groups ADD COLUMN is_collaborative INTEGER NOT NULL DEFAULT 0;',
        );
      }
      if (groupCols.isNotEmpty && !groupCols.contains('invite_code')) {
        await db.execute(
          'ALTER TABLE expense_groups ADD COLUMN invite_code TEXT;',
        );
      }
      final repayCols = await _existingTableColumns(db, 'debt_repayments');
      if (repayCols.isNotEmpty && !repayCols.contains('idempotency_key')) {
        await db.execute(
          'ALTER TABLE debt_repayments ADD COLUMN idempotency_key TEXT;',
        );
      }
      await _createStageCTables(db);
    }
  }

  /// Strictly scopes queries to the active account [userId], or [localProfileId] when signed out.
  /// Authenticated accounts never see unassigned or local-profile records.
  Future<List<TransactionModel>> getAllTransactions({String? userId}) async {
    final db = await database;
    final ownerId = resolveOwnerId(userId);

    final result = await db.query(
      'transactions',
      where: 'deleted = 0 AND user_id = ?',
      whereArgs: [ownerId],
      orderBy: 'date DESC',
    );
    return result.map((m) => TransactionModel.fromMap(m)).toList();
  }

  Future<List<TransactionModel>> getReviewQueue({String? userId}) async {
    final db = await database;
    final ownerId = resolveOwnerId(userId);

    final result = await db.query(
      'transactions',
      where: 'review_status = ? AND deleted = 0 AND user_id = ?',
      whereArgs: [ReviewStatuses.needsReview, ownerId],
      orderBy: 'date DESC',
    );
    return result.map((m) => TransactionModel.fromMap(m)).toList();
  }

  Future<void> confirmReview(String id,
      {String? categoryName, String? userId}) async {
    final db = await database;
    final ownerId = resolveOwnerId(userId);
    final values = <String, dynamic>{
      'review_status': ReviewStatuses.confirmed,
      'confidence': 1.0,
      'updated_at': DateTime.now().toUtc().toIso8601String(),
    };
    if (categoryName != null) {
      values['category_name'] = categoryName;
      values['category_id'] =
          CategorizerService.categoryIdForName(categoryName);
      values['category_id'] =
          CategorizerService.categoryIdForName(categoryName);
    }
    await db.update(
      'transactions',
      values,
      where: 'id = ? AND user_id = ?',
      whereArgs: [id, ownerId],
    );
  }

  Future<void> updateReviewStatus(String id, String reviewStatus,
      {String? userId}) async {
    final validated = ReviewStatuses.requireValid(reviewStatus);
    final db = await database;
    final ownerId = resolveOwnerId(userId);
    await db.update(
      'transactions',
      {
        'review_status': validated,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      },
      where: 'id = ? AND user_id = ?',
      whereArgs: [id, ownerId],
    );
  }

  static Future<bool> _isConfirmedDuplicate(
    DatabaseExecutor exec,
    TransactionModel txn,
    String ownerId,
  ) async {
    final ref = txn.bankReference?.trim();
    if (ref != null && ref.isNotEmpty) {
      final refMatch = await exec.query(
        'transactions',
        columns: ['id'],
        where:
            'user_id = ? AND deleted = 0 AND bank_reference = ? AND amount = ? AND direction = ?',
        whereArgs: [ownerId, ref, txn.amount, txn.direction],
        limit: 1,
      );
      if (refMatch.isNotEmpty) return true;
    }

    final fpMatch = await exec.query(
      'transactions',
      columns: ['id'],
      where: 'user_id = ? AND deleted = 0 AND fingerprint = ?',
      whereArgs: [ownerId, txn.fingerprint],
      limit: 1,
    );
    return fpMatch.isNotEmpty;
  }

  /// Normalizes merchant labels across SMS and statement formats for cross-source dedup.
  static Set<String> _merchantTokens(String merchant) {
    const stopWords = {
      'upi',
      'pos',
      'neft',
      'imps',
      'paytm',
      'gpay',
      'phonepe',
      'india',
      'pvt',
      'ltd',
      'private',
      'limited',
      'vpa',
      'bank',
      'card',
      'via',
      'for',
      'the',
      'and',
      'in',
      'at',
      'to',
      'from',
    };
    final cleaned =
        merchant.toLowerCase().replaceAll(RegExp(r'[^a-z0-9\s]'), ' ');
    return cleaned
        .split(RegExp(r'\s+'))
        .where((w) =>
            w.length >= 2 &&
            !stopWords.contains(w) &&
            !RegExp(r'^\d+$').hasMatch(w))
        .toSet();
  }

  static bool merchantsMatchForCrossSource(String a, String b) {
    final normA = a.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
    final normB = b.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
    if (normA.isEmpty || normB.isEmpty) return false;
    if (normA == normB) return true;
    if (normA.length >= 4 && normB.contains(normA)) return true;
    if (normB.length >= 4 && normA.contains(normB)) return true;

    final tokensA = _merchantTokens(normA);
    final tokensB = _merchantTokens(normB);
    if (tokensA.isEmpty || tokensB.isEmpty) return false;
    return tokensA.intersection(tokensB).isNotEmpty;
  }

  static bool datesWithinWindow(String isoA, String isoB,
      {int maxDaysDiff = 1}) {
    if (isoA == isoB) return true;
    final dtA = DateTime.tryParse(isoA);
    final dtB = DateTime.tryParse(isoB);
    if (dtA == null || dtB == null) return false;
    return dtA.difference(dtB).inDays.abs() <= maxDaysDiff;
  }

  static Future<Map<String, dynamic>?> _findCrossSourceMatch(
    DatabaseExecutor exec,
    TransactionModel txn,
    String ownerId,
  ) async {
    final candidates = await exec.query(
      'transactions',
      columns: [
        'id',
        'date',
        'clean_merchant_name',
        'source',
        'bank_reference'
      ],
      where: 'user_id = ? AND deleted = 0 AND amount = ? AND direction = ?',
      whereArgs: [ownerId, txn.amount, txn.direction],
    );
    final incomingRef = txn.bankReference?.trim();
    for (final row in candidates) {
      final candSource =
          row['source'] as String? ?? TransactionSources.statement;
      final candRef = (row['bank_reference'] as String?)?.trim();
      // If both have distinct bank references, they are proven separate purchases.
      if (incomingRef != null &&
          incomingRef.isNotEmpty &&
          candRef != null &&
          candRef.isNotEmpty &&
          incomingRef != candRef) {
        continue;
      }
      // Within SMS-only alerts lacking refs, keep existing unless cross-source or exact match already caught by fingerprint.
      if (txn.source == TransactionSources.sms &&
          candSource == TransactionSources.sms) {
        continue;
      }

      final candDate = row['date'] as String? ?? '';
      final candMerchant = row['clean_merchant_name'] as String? ?? '';
      if (datesWithinWindow(txn.date, candDate, maxDaysDiff: 1) &&
          merchantsMatchForCrossSource(txn.cleanMerchantName, candMerchant)) {
        return row;
      }
    }
    return null;
  }

  static Future<bool> _isUncertainDuplicate(
    DatabaseExecutor exec,
    TransactionModel txn,
    String ownerId,
    Set<String> existingPreBatchIds,
  ) async {
    if (existingPreBatchIds.isEmpty) return false;
    final candidates = await exec.query(
      'transactions',
      columns: ['id', 'bank_reference', 'balance'],
      where:
          'user_id = ? AND deleted = 0 AND date = ? AND amount = ? AND direction = ? AND LOWER(TRIM(clean_merchant_name)) = ?',
      whereArgs: [
        ownerId,
        txn.date,
        txn.amount,
        txn.direction,
        txn.cleanMerchantName.trim().toLowerCase(),
      ],
    );

    final incomingRef = txn.bankReference?.trim();
    for (final row in candidates) {
      final candId = row['id'] as String;
      if (!existingPreBatchIds.contains(candId)) continue;

      final candRef = (row['bank_reference'] as String?)?.trim();
      // If both have distinct non-empty bank references, they are proven separate transactions.
      if (incomingRef != null &&
          incomingRef.isNotEmpty &&
          candRef != null &&
          candRef.isNotEmpty &&
          incomingRef != candRef) {
        continue;
      }

      // If both have distinct non-null closing balances, they are separate purchases.
      final candBalance = (row['balance'] as num?)?.toInt();
      if (txn.balance != null &&
          candBalance != null &&
          txn.balance != candBalance) {
        continue;
      }

      return true;
    }
    return false;
  }

  Future<int> insertTransaction(TransactionModel txn, {String? userId}) async {
    ReviewStatuses.requireValid(txn.reviewStatus);
    final db = await database;
    final ownerId = resolveOwnerId(userId ?? txn.userId);
    final toInsert = txn.copyWith(
      userId: ownerId,
      syncEnabled: ownerId == localProfileId ? false : txn.syncEnabled,
      updatedAt: DateTime.now().toUtc().toIso8601String(),
    );

    if (await _isConfirmedDuplicate(db, toInsert, ownerId)) {
      return 0;
    }

    return await db.insert(
      'transactions',
      toInsert.toMap(),
      conflictAlgorithm: ConflictAlgorithm.ignore,
    );
  }

  /// Atomically inserts a batch of transactions inside a single SQLite transaction.
  /// Any failure rolls back the entire batch so no partial import is persisted.
  Future<Map<String, int>> insertTransactionsBatch(
    List<TransactionModel> txns, {
    String? userId,
    bool flagUncertainDuplicates = true,
  }) async {
    final db = await database;
    return insertTransactionsBatchWithDb(
      db,
      txns,
      userId: userId,
      flagUncertainDuplicates: flagUncertainDuplicates,
    );
  }

  static Future<Map<String, int>> insertTransactionsBatchWithDb(
    Database db,
    List<TransactionModel> txns, {
    String? userId,
    bool flagUncertainDuplicates = true,
  }) async {
    for (final item in txns) {
      ReviewStatuses.requireValid(item.reviewStatus);
    }

    int imported = 0;
    int duplicates = 0;
    int flaggedForReview = 0;
    final now = DateTime.now().toUtc().toIso8601String();

    await db.transaction((txnExecutor) async {
      // Snapshot pre-existing IDs per owner so two purchases within the same CSV
      // are never falsely treated as uncertain cross-export duplicates of each other.
      final Set<String> preExistingIds = flagUncertainDuplicates
          ? (await txnExecutor.query('transactions',
                  columns: ['id'], where: 'deleted = 0'))
              .map((r) => r['id'] as String)
              .toSet()
          : <String>{};

      for (final item in txns) {
        final ownerId = resolveOwnerId(userId ?? item.userId);
        var toInsert = item.copyWith(
          userId: ownerId,
          syncEnabled: ownerId == localProfileId ? false : item.syncEnabled,
          updatedAt: now,
        );

        if (await _isConfirmedDuplicate(txnExecutor, toInsert, ownerId)) {
          duplicates++;
          continue;
        }

        if (await _isConfirmedDuplicate(txnExecutor, toInsert, ownerId)) {
          duplicates++;
          continue;
        }

        // Cross-source deduplication between SMS alerts and bank statements
        if (toInsert.source == TransactionSources.sms) {
          final match =
              await _findCrossSourceMatch(txnExecutor, toInsert, ownerId);
          if (match != null) {
            duplicates++;
            continue;
          }
        } else if (toInsert.source == TransactionSources.statement) {
          final match =
              await _findCrossSourceMatch(txnExecutor, toInsert, ownerId);
          if (match != null && match['source'] == TransactionSources.sms) {
            await txnExecutor.update(
              'transactions',
              {
                'date': toInsert.date,
                'raw_description': toInsert.rawDescription,
                'hash': toInsert.hash,
                'fingerprint': toInsert.fingerprint,
                'bank_reference': toInsert.bankReference,
                'balance': toInsert.balance,
                'bank_format': toInsert.bankFormat,
                'source': TransactionSources.statement,
                'updated_at': now,
              },
              where: 'id = ? AND user_id = ?',
              whereArgs: [match['id'], ownerId],
            );
            duplicates++;
            continue;
          }
        }

        if (flagUncertainDuplicates &&
            await _isUncertainDuplicate(
                txnExecutor, toInsert, ownerId, preExistingIds)) {
          toInsert = toInsert.copyWith(
            reviewStatus: ReviewStatuses.needsReview,
            notes: toInsert.notes ??
                'Potential duplicate — same date, merchant, and amount without matching bank reference',
          );
          flaggedForReview++;
        }

        final rowId = await txnExecutor.insert(
          'transactions',
          toInsert.toMap(),
          conflictAlgorithm: ConflictAlgorithm.ignore,
        );
        if (rowId > 0) {
          imported++;
        } else {
          duplicates++;
        }
      }
    });

    return {
      'total': txns.length,
      'imported': imported,
      'duplicates': duplicates,
      'flaggedForReview': flaggedForReview,
    };
  }

  Future<void> softDeleteTransaction(String id, {String? userId}) async {
    final db = await database;
    final ownerId = resolveOwnerId(userId);
    await db.update(
      'transactions',
      {
        'deleted': 1,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      },
      where: 'id = ? AND user_id = ?',
      whereArgs: [id, ownerId],
    );
  }

  // --- Sync Engine Queries ---

  /// Finds sync-eligible rows updated since [lastSyncedAt] scoped strictly to [userId].
  /// Local-profile records are never eligible for cloud sync until explicitly claimed.
  Future<List<TransactionModel>> getUnsyncedTransactions({
    required String userId,
    required String lastSyncedAt,
  }) async {
    if (userId.isEmpty || userId == localProfileId) return [];
    final db = await database;
    final result = await db.query(
      'transactions',
      where: 'user_id = ? AND sync_enabled = 1 AND updated_at > ?',
      whereArgs: [userId, lastSyncedAt],
    );
    return result.map((m) => TransactionModel.fromMap(m)).toList();
  }

  Future<int> getPendingSyncCount({
    required String? userId,
    required String lastSyncedAt,
  }) async {
    if (userId == null || userId.isEmpty || userId == localProfileId) return 0;
    final db = await database;
    final count = Sqflite.firstIntValue(await db.rawQuery(
      'SELECT COUNT(*) FROM transactions WHERE user_id = ? AND sync_enabled = 1 AND updated_at > ?',
      [userId, lastSyncedAt],
    ));
    return count ?? 0;
  }

  Future<int> getLocalOnlyCount({required String? userId}) async {
    if (userId == null || userId.isEmpty || userId == localProfileId) return 0;
    final db = await database;
    final count = Sqflite.firstIntValue(await db.rawQuery(
      'SELECT COUNT(*) FROM transactions WHERE user_id = ? AND deleted = 0 AND sync_enabled = 0',
      [userId],
    ));
    return count ?? 0;
  }

  static Future<Set<String>> _existingTables(DatabaseExecutor exec) async {
    final rows = await exec.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'table';",
    );
    return rows.map((r) => r['name'] as String?).whereType<String>().toSet();
  }

  Future<void> markUserRowsLocalOnly({required String userId}) async {
    final db = await database;
    final present = await _existingTables(db);
    for (final tbl in userScopedTables) {
      if (!present.contains(tbl)) continue;
      await db.update(
        tbl,
        {'sync_enabled': 0},
        where: 'user_id = ?',
        whereArgs: [userId],
      );
    }
  }

  /// Atomically marks retained local rows local-only (`sync_enabled = 0`) and records
  /// pending `cloud_only` wipe so an interruption at any point cannot resurrect deleted cloud data.
  Future<void> beginCloudOnlyWipe({required String userId}) async {
    final db = await database;
    await db.transaction((txn) async {
      final present = await _existingTables(txn);
      for (final tbl in userScopedTables) {
        if (!present.contains(tbl)) continue;
        await txn.update(
          tbl,
          {'sync_enabled': 0},
          where: 'user_id = ?',
          whereArgs: [userId],
        );
      }
      await txn.insert(
        'sync_meta',
        {'key': 'wipe_$userId', 'value': 'cloud_only'},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    });
  }

  Future<void> markUserRowsDeletedPendingPurge({required String userId}) async {
    final db = await database;
    final present = await _existingTables(db);
    final now = DateTime.now().toUtc().toIso8601String();
    for (final tbl in userScopedTables) {
      if (!present.contains(tbl)) continue;
      await db.update(
        tbl,
        {
          'deleted': 1,
          'sync_enabled': 0,
          'updated_at': now,
        },
        where: 'user_id = ?',
        whereArgs: [userId],
      );
    }
  }

  /// Atomically hides local rows and records pending `purge_all` wipe before network delete.
  Future<void> beginPurgeAllWipe({required String userId}) async {
    final db = await database;
    final now = DateTime.now().toUtc().toIso8601String();
    await db.transaction((txn) async {
      final present = await _existingTables(txn);
      for (final tbl in userScopedTables) {
        if (!present.contains(tbl)) continue;
        await txn.update(
          tbl,
          {
            'deleted': 1,
            'sync_enabled': 0,
            'updated_at': now,
          },
          where: 'user_id = ?',
          whereArgs: [userId],
        );
      }
      await txn.insert(
        'sync_meta',
        {'key': 'wipe_$userId', 'value': 'purge_all'},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    });
  }

  Future<int> enableCloudSyncForLocalRows({required String userId}) async {
    final db = await database;
    final present = await _existingTables(db);
    final now = DateTime.now().toUtc().toIso8601String();
    int total = 0;
    for (final tbl in userScopedTables) {
      if (!present.contains(tbl)) continue;
      final count = await db.update(
        tbl,
        {
          'sync_enabled': 1,
          'updated_at': now,
        },
        where: 'user_id = ? AND deleted = 0 AND sync_enabled = 0',
        whereArgs: [userId],
      );
      if (tbl == 'transactions') total = count;
    }
    return total;
  }

  Future<TransactionModel?> getTransactionById(String id) async {
    final db = await database;
    final res =
        await db.query('transactions', where: 'id = ?', whereArgs: [id]);
    if (res.isEmpty) return null;
    return TransactionModel.fromMap(res.first);
  }

  Future<void> upsertMergedTransaction(TransactionModel txn) async {
    ReviewStatuses.requireValid(txn.reviewStatus);
    final db = await database;
    await db.insert(
      'transactions',
      txn.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<int> getLocalProfileTransactionCount() async {
    final db = await database;
    final count = Sqflite.firstIntValue(await db.rawQuery(
      'SELECT COUNT(*) FROM transactions WHERE deleted = 0 AND (user_id = ? OR user_id IS NULL OR user_id = "")',
      [localProfileId],
    ));
    return count ?? 0;
  }

  /// Explicitly transfers local-profile rows into [userId] ONLY when user opts in.
  Future<int> transferLocalProfileToUser(String userId) async {
    if (userId.isEmpty || userId == localProfileId) {
      throw ArgumentError.value(userId, 'userId',
          'Target account userId must be an authenticated user.');
    }
    final db = await database;
    final now = DateTime.now().toUtc().toIso8601String();
    int txMoved = 0;
    await db.transaction((txn) async {
      final present = await _existingTables(txn);
      for (final tbl in userScopedTables) {
        if (!present.contains(tbl)) continue;
        final count = await txn.update(
          tbl,
          {
            'user_id': userId,
            'sync_enabled': 1,
            'updated_at': now,
          },
          where:
              'deleted = 0 AND (user_id = ? OR user_id IS NULL OR user_id = "")',
          whereArgs: [localProfileId],
        );
        if (tbl == 'transactions') txMoved = count;
      }
    });
    return txMoved;
  }

  Future<void> deleteUserDataLocally({required String userId}) async {
    final db = await database;
    final present = await _existingTables(db);
    for (final tbl in userScopedTables.reversed) {
      if (!present.contains(tbl)) continue;
      await db.delete(tbl, where: 'user_id = ?', whereArgs: [userId]);
    }
  }

  Future<void> deleteUnassignedLocalData() async {
    final db = await database;
    final present = await _existingTables(db);
    for (final tbl in userScopedTables.reversed) {
      if (!present.contains(tbl)) continue;
      await db.delete(
        tbl,
        where: 'user_id = ? OR user_id IS NULL OR user_id = ""',
        whereArgs: [localProfileId],
      );
    }
  }

  // --- People & Shared Expenses Queries ---

  Future<List<PersonContact>> getPeople({String? userId}) async {
    final db = await database;
    final ownerId = resolveOwnerId(userId);
    final rows = await db.query(
      'people',
      where: 'deleted = 0 AND user_id = ?',
      whereArgs: [ownerId],
      orderBy: 'LOWER(name) ASC',
    );
    return rows.map(PersonContact.fromMap).toList();
  }

  Future<void> upsertPerson(PersonContact person, {String? userId}) async {
    final db = await database;
    final ownerId = resolveOwnerId(userId ?? person.userId);
    final scoped = person.copyWith(
      userId: ownerId,
      syncEnabled: ownerId == localProfileId ? false : person.syncEnabled,
    );
    await db.insert(
      'people',
      scoped.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<List<PersonDebtRecord>> getPersonDebts({String? userId}) async {
    final db = await database;
    final ownerId = resolveOwnerId(userId);
    final rows = await db.query(
      'person_debts',
      where: 'deleted = 0 AND user_id = ?',
      whereArgs: [ownerId],
      orderBy: 'date DESC, updated_at DESC',
    );
    return rows.map(PersonDebtRecord.fromMap).toList();
  }

  Future<void> insertPersonDebt(PersonDebtRecord debt, {String? userId}) async {
    final db = await database;
    final ownerId = resolveOwnerId(userId ?? debt.userId);
    final scoped = debt.copyWith(
      userId: ownerId,
      syncEnabled: ownerId == localProfileId ? false : debt.syncEnabled,
    );
    await db.insert(
      'person_debts',
      scoped.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<List<DebtRepayment>> getDebtRepayments({String? userId}) async {
    final db = await database;
    final ownerId = resolveOwnerId(userId);
    final rows = await db.query(
      'debt_repayments',
      where: 'deleted = 0 AND user_id = ?',
      whereArgs: [ownerId],
      orderBy: 'date DESC, updated_at DESC',
    );
    return rows.map(DebtRepayment.fromMap).toList();
  }

  /// Atomically records a partial or full repayment and updates the linked debt or split balance.
  Future<void> recordRepayment(DebtRepayment repayment,
      {String? userId}) async {
    final db = await database;
    final ownerId = resolveOwnerId(userId ?? repayment.userId);
    final now = DateTime.now().toUtc().toIso8601String();
    final scoped = repayment.copyWith(
      userId: ownerId,
      syncEnabled: ownerId == localProfileId ? false : repayment.syncEnabled,
      updatedAt: now,
    );

    await db.transaction((txn) async {
      // Idempotency guard (Blueprint §5.10): prevent duplicate settlement mutations
      if (scoped.idempotencyKey != null &&
          scoped.idempotencyKey!.trim().isNotEmpty) {
        final existing = await txn.query(
          'debt_repayments',
          columns: ['id'],
          where: 'user_id = ? AND idempotency_key = ? AND deleted = 0',
          whereArgs: [ownerId, scoped.idempotencyKey!.trim()],
          limit: 1,
        );
        if (existing.isNotEmpty) return;
      }

      await txn.insert(
        'debt_repayments',
        scoped.toMap(),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );

      if (scoped.debtId != null) {
        final rows = await txn.query(
          'person_debts',
          where: 'id = ? AND user_id = ? AND deleted = 0',
          whereArgs: [scoped.debtId, ownerId],
          limit: 1,
        );
        if (rows.isNotEmpty) {
          final debt = PersonDebtRecord.fromMap(rows.first);
          final nextPaid =
              (debt.paidAmount + scoped.amount).clamp(0, debt.principalAmount);
          await txn.update(
            'person_debts',
            {'paid_amount': nextPaid, 'updated_at': now},
            where: 'id = ? AND user_id = ?',
            whereArgs: [debt.id, ownerId],
          );
        }
      }

      if (scoped.groupSplitId != null) {
        final rows = await txn.query(
          'group_expense_splits',
          where: 'id = ? AND user_id = ? AND deleted = 0',
          whereArgs: [scoped.groupSplitId, ownerId],
          limit: 1,
        );
        if (rows.isNotEmpty) {
          final split = GroupExpenseSplit.fromMap(rows.first);
          final nextPaid =
              (split.paidAmount + scoped.amount).clamp(0, split.shareAmount);
          await txn.update(
            'group_expense_splits',
            {'paid_amount': nextPaid, 'updated_at': now},
            where: 'id = ? AND user_id = ?',
            whereArgs: [split.id, ownerId],
          );
        }
      }
    });
  }

  Future<List<ExpenseGroup>> getExpenseGroups({String? userId}) async {
    final db = await database;
    final ownerId = resolveOwnerId(userId);
    final rows = await db.query(
      'expense_groups',
      where: 'deleted = 0 AND user_id = ?',
      whereArgs: [ownerId],
      orderBy: 'updated_at DESC',
    );
    return rows.map(ExpenseGroup.fromMap).toList();
  }

  Future<List<GroupMember>> getGroupMembers({String? userId}) async {
    final db = await database;
    final ownerId = resolveOwnerId(userId);
    final rows = await db.query(
      'group_members',
      where: 'deleted = 0 AND user_id = ?',
      whereArgs: [ownerId],
      orderBy: 'is_self DESC, LOWER(display_name) ASC',
    );
    return rows.map(GroupMember.fromMap).toList();
  }

  Future<void> createGroupWithMembers({
    required ExpenseGroup group,
    required List<GroupMember> members,
    String? userId,
  }) async {
    final db = await database;
    final ownerId = resolveOwnerId(userId ?? group.userId);
    final syncFlag = ownerId != localProfileId;
    await db.transaction((txn) async {
      await txn.insert(
        'expense_groups',
        group.copyWith(userId: ownerId, syncEnabled: syncFlag).toMap(),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      for (final m in members) {
        await txn.insert(
          'group_members',
          m.copyWith(userId: ownerId, syncEnabled: syncFlag).toMap(),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
    });
  }

  Future<void> upsertGroupMember(GroupMember member, {String? userId}) async {
    final db = await database;
    final ownerId = resolveOwnerId(userId ?? member.userId);
    final scoped = member.copyWith(
      userId: ownerId,
      syncEnabled: ownerId != localProfileId,
    );
    await db.insert(
      'group_members',
      scoped.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> softDeleteGroupMember(String memberId, {String? userId}) async {
    final db = await database;
    final ownerId = resolveOwnerId(userId);
    await db.update(
      'group_members',
      {
        'deleted': 1,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      },
      where: 'id = ? AND user_id = ? AND is_self = 0',
      whereArgs: [memberId, ownerId],
    );
  }

  Future<List<GroupExpense>> getGroupExpenses({String? userId}) async {
    final db = await database;
    final ownerId = resolveOwnerId(userId);
    final rows = await db.query(
      'group_expenses',
      where: 'deleted = 0 AND user_id = ?',
      whereArgs: [ownerId],
      orderBy: 'date DESC, updated_at DESC',
    );
    return rows.map(GroupExpense.fromMap).toList();
  }

  Future<List<GroupExpenseSplit>> getGroupExpenseSplits(
      {String? userId}) async {
    final db = await database;
    final ownerId = resolveOwnerId(userId);
    final rows = await db.query(
      'group_expense_splits',
      where: 'deleted = 0 AND user_id = ?',
      whereArgs: [ownerId],
    );
    return rows.map(GroupExpenseSplit.fromMap).toList();
  }

  /// Atomically records a shared group expense, its member splits, and—when You paid—
  /// records strictly YOUR personal share in `transactions` (never inflating personal expenses
  /// with recoverable amounts paid on behalf of others).
  Future<void> createGroupExpense({
    required GroupExpense expense,
    required List<GroupExpenseSplit> splits,
    TransactionModel? personalShareTransaction,
    String? userId,
  }) async {
    final db = await database;
    final ownerId = resolveOwnerId(userId ?? expense.userId);
    final syncFlag = ownerId != localProfileId;

    await db.transaction((txn) async {
      String? linkedTxId = expense.linkedTransactionId;
      if (personalShareTransaction != null) {
        final scopedTx = personalShareTransaction.copyWith(
          userId: ownerId,
          syncEnabled: syncFlag,
        );
        await txn.insert(
          'transactions',
          scopedTx.toMap(),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
        linkedTxId = scopedTx.id;
      }

      await txn.insert(
        'group_expenses',
        expense
            .copyWith(
              userId: ownerId,
              linkedTransactionId: linkedTxId,
              syncEnabled: syncFlag,
            )
            .toMap(),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );

      for (final split in splits) {
        await txn.insert(
          'group_expense_splits',
          split.copyWith(userId: ownerId, syncEnabled: syncFlag).toMap(),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
    });
  }

  // --- Stage A: Person Identifiers, Transaction-Person Links & Import Batches ---

  Future<void> updateTransactionClassification({
    required String id,
    String? purpose,
    String? paymentStatus,
    String? txTime,
    String? notes,
    String? userId,
  }) async {
    final db = await database;
    final ownerId = resolveOwnerId(userId);
    final updates = <String, dynamic>{
      'updated_at': DateTime.now().toUtc().toIso8601String(),
    };
    if (purpose != null) {
      updates['purpose'] = TransactionPurposes.normalizeOrFallback(purpose);
    }
    if (paymentStatus != null) {
      updates['payment_status'] =
          PaymentStatuses.normalizeOrFallback(paymentStatus);
    }
    if (txTime != null) {
      updates['tx_time'] = txTime;
    }
    if (notes != null) {
      updates['notes'] = notes;
    }
    await db.update(
      'transactions',
      updates,
      where: 'id = ? AND user_id = ? AND deleted = 0',
      whereArgs: [id, ownerId],
    );
  }

  Future<List<PersonIdentifier>> getPersonIdentifiers({
    String? userId,
    String? personId,
  }) async {
    final db = await database;
    final ownerId = resolveOwnerId(userId);
    final where = personId != null
        ? 'deleted = 0 AND user_id = ? AND person_id = ?'
        : 'deleted = 0 AND user_id = ?';
    final args = personId != null ? [ownerId, personId] : [ownerId];
    final rows = await db.query(
      'person_identifiers',
      where: where,
      whereArgs: args,
      orderBy: 'updated_at DESC',
    );
    return rows.map(PersonIdentifier.fromMap).toList();
  }

  Future<void> upsertPersonIdentifier(
    PersonIdentifier identifier, {
    String? userId,
  }) async {
    final db = await database;
    final ownerId = resolveOwnerId(userId ?? identifier.userId);
    final scoped = identifier.copyWith(
      userId: ownerId,
      syncEnabled: ownerId != localProfileId,
    );
    await db.insert(
      'person_identifiers',
      scoped.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> softDeletePersonIdentifier(
    String identifierId, {
    String? userId,
  }) async {
    final db = await database;
    final ownerId = resolveOwnerId(userId);
    await db.update(
      'person_identifiers',
      {
        'deleted': 1,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      },
      where: 'id = ? AND user_id = ?',
      whereArgs: [identifierId, ownerId],
    );
  }

  Future<List<TransactionPersonLink>> getTransactionPersonLinks({
    String? userId,
    String? transactionId,
    String? personId,
  }) async {
    final db = await database;
    final ownerId = resolveOwnerId(userId);
    final clauses = <String>['deleted = 0', 'user_id = ?'];
    final args = <dynamic>[ownerId];
    if (transactionId != null) {
      clauses.add('transaction_id = ?');
      args.add(transactionId);
    }
    if (personId != null) {
      clauses.add('person_id = ?');
      args.add(personId);
    }
    final rows = await db.query(
      'transaction_person_links',
      where: clauses.join(' AND '),
      whereArgs: args,
      orderBy: 'updated_at DESC',
    );
    return rows.map(TransactionPersonLink.fromMap).toList();
  }

  Future<void> upsertTransactionPersonLink(
    TransactionPersonLink link, {
    String? userId,
  }) async {
    final db = await database;
    final ownerId = resolveOwnerId(userId ?? link.userId);
    final scoped = link.copyWith(
      userId: ownerId,
      syncEnabled: ownerId != localProfileId,
    );
    await db.insert(
      'transaction_person_links',
      scoped.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> updateTransactionPersonLinkStatus({
    required String linkId,
    required String status,
    String? userId,
  }) async {
    final db = await database;
    final ownerId = resolveOwnerId(userId);
    await db.update(
      'transaction_person_links',
      {
        'status': PersonLinkStatuses.normalizeOrFallback(status),
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      },
      where: 'id = ? AND user_id = ? AND deleted = 0',
      whereArgs: [linkId, ownerId],
    );
  }

  Future<List<ImportBatch>> getImportBatches({String? userId}) async {
    final db = await database;
    final ownerId = resolveOwnerId(userId);
    final rows = await db.query(
      'import_batches',
      where: 'deleted = 0 AND user_id = ?',
      whereArgs: [ownerId],
      orderBy: 'imported_at DESC',
    );
    return rows.map(ImportBatch.fromMap).toList();
  }

  Future<void> insertImportBatch(
    ImportBatch batch, {
    String? userId,
  }) async {
    final db = await database;
    final ownerId = resolveOwnerId(userId ?? batch.userId);
    final scoped = batch.copyWith(
      userId: ownerId,
      syncEnabled: ownerId != localProfileId,
    );
    await db.insert(
      'import_batches',
      scoped.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> linkDebtToTransaction({
    required String debtId,
    required String? transactionId,
    String? userId,
  }) async {
    final db = await database;
    final ownerId = resolveOwnerId(userId);
    await db.update(
      'person_debts',
      {
        'linked_transaction_id': transactionId,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      },
      where: 'id = ? AND user_id = ? AND deleted = 0',
      whereArgs: [debtId, ownerId],
    );
  }

  Future<void> linkRepaymentToTransaction({
    required String repaymentId,
    required String? transactionId,
    String? userId,
  }) async {
    final db = await database;
    final ownerId = resolveOwnerId(userId);
    await db.update(
      'debt_repayments',
      {
        'linked_transaction_id': transactionId,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      },
      where: 'id = ? AND user_id = ? AND deleted = 0',
      whereArgs: [repaymentId, ownerId],
    );
  }

  // --- Stage C: Refund Links & Reminder Dismissals ---

  Future<List<TransactionRefundLink>> getRefundLinks({String? userId}) async {
    final db = await database;
    final ownerId = resolveOwnerId(userId);
    final rows = await db.query(
      'transaction_refund_links',
      where: 'deleted = 0 AND user_id = ?',
      whereArgs: [ownerId],
      orderBy: 'updated_at DESC',
    );
    return rows.map(TransactionRefundLink.fromMap).toList();
  }

  Future<void> upsertRefundLink(
    TransactionRefundLink link, {
    String? userId,
  }) async {
    final db = await database;
    final ownerId = resolveOwnerId(userId ?? link.userId);
    final scoped = link.copyWith(
      userId: ownerId,
      syncEnabled: ownerId != localProfileId,
    );
    await db.insert(
      'transaction_refund_links',
      scoped.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<Set<String>> getDismissedReminderIds({String? userId}) async {
    final db = await database;
    final ownerId = resolveOwnerId(userId);
    final prefix = 'rem_${ownerId}_';
    final rows = await db.query(
      'sync_meta',
      where: 'key LIKE ?',
      whereArgs: ['$prefix%'],
    );
    return rows
        .map((r) => (r['key'] as String).substring(prefix.length))
        .toSet();
  }

  Future<void> dismissReminder(String reminderId, {String? userId}) async {
    final db = await database;
    final ownerId = resolveOwnerId(userId);
    await db.insert(
      'sync_meta',
      {
        'key': 'rem_${ownerId}_$reminderId',
        'value': DateTime.now().toUtc().toIso8601String(),
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  // --- Generic Table Helpers for Multi-Table Cloud Sync ---

  Future<List<Map<String, dynamic>>> getUnsyncedRowsForTable({
    required String table,
    required String userId,
    required String lastSyncedAt,
  }) async {
    if (userId.isEmpty || userId == localProfileId) return [];
    final db = await database;
    return await db.query(
      table,
      where: 'user_id = ? AND sync_enabled = 1 AND updated_at > ?',
      whereArgs: [userId, lastSyncedAt],
    );
  }

  Future<Map<String, dynamic>?> getRowById(String table, String id) async {
    final db = await database;
    final rows = await db.query(table, where: 'id = ?', whereArgs: [id]);
    return rows.isEmpty ? null : rows.first;
  }

  Future<void> upsertMergedRowForTable(
    String table,
    Map<String, dynamic> row,
  ) async {
    final db = await database;
    await db.insert(table, row, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<String?> getCloudWipeMode({required String userId}) async {
    final db = await database;
    final res = await db
        .query('sync_meta', where: 'key = ?', whereArgs: ['wipe_$userId']);
    if (res.isEmpty) return null;
    return res.first['value'] as String;
  }

  Future<void> setCloudWipeMode({required String userId, String? mode}) async {
    final db = await database;
    if (mode == null) {
      await db
          .delete('sync_meta', where: 'key = ?', whereArgs: ['wipe_$userId']);
    } else {
      await db.insert(
        'sync_meta',
        {'key': 'wipe_$userId', 'value': mode},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
  }

  Future<void> clearSyncMeta({required String userId}) async {
    final db = await database;
    await db.delete('sync_meta',
        where: 'key IN (?, ?)', whereArgs: ['sync_$userId', 'wipe_$userId']);
  }

  Future<String> getLastSyncedAt({required String userId}) async {
    final db = await database;
    final res = await db
        .query('sync_meta', where: 'key = ?', whereArgs: ['sync_$userId']);
    if (res.isEmpty) return '1970-01-01T00:00:00.000Z';
    return res.first['value'] as String;
  }

  Future<void> setLastSyncedAt(
      {required String userId, required String timestamp}) async {
    final db = await database;
    await db.insert(
      'sync_meta',
      {'key': 'sync_$userId', 'value': timestamp},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }
}
