import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';
import '../models/transaction_model.dart';
import 'categorizer.dart';

class DatabaseService {
  static const String localProfileId = 'local_profile';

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
      version: 7,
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
    // Seed Initial Transactions for offline trial
    await _seedInitialData(db);
  }

  static Future<void> createSchema(Database db) async {
    await db.execute('''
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
  }

  Future<void> _onUpgradeDB(Database db, int oldVersion, int newVersion) async {
    await upgradeSchema(db, oldVersion, newVersion);
  }

  static Future<Set<String>> _existingTransactionColumns(Database db) async {
    final info = await db.rawQuery('PRAGMA table_info(transactions);');
    return info.map((c) => c['name'] as String?).whereType<String>().toSet();
  }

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
  }

  Future<void> _seedInitialData(Database db) async {
    final now = DateTime.now().toUtc().toIso8601String();
    final sampleTxns = [
      TransactionModel(
        id: 'tx_01',
        userId: localProfileId,
        syncEnabled: false,
        date: '2024-10-01',
        amount: 21500000, // ₹2,15,000.00
        direction: 'credit',
        rawDescription: 'SALARY CREDIT - OCT 2024 - GOOGLE INDIA PVT LTD',
        cleanMerchantName: 'Google India Pvt Ltd',
        categoryName: 'Salary & Income',
        confidence: 0.99,
        reviewStatus: 'confirmed',
        hash: 'hash_google_salary_oct24',
        balance: 28540050,
        bankFormat: 'HDFC',
        updatedAt: now,
      ),
      TransactionModel(
        id: 'tx_02',
        date: '2024-10-02',
        amount: 2500000, // ₹25,000.00
        direction: 'debit',
        rawDescription: 'ACH Dr-ZERODHA BROKING-MUTUAL FUND SIP 12345',
        cleanMerchantName: 'Zerodha Mutual Fund SIP',
        categoryName: 'Investments & SIP',
        confidence: 0.98,
        reviewStatus: 'confirmed',
        hash: 'hash_zerodha_sip_oct24',
        balance: 26040050,
        bankFormat: 'HDFC',
        updatedAt: now,
      ),
      TransactionModel(
        id: 'tx_03',
        date: '2024-10-03',
        amount: 64250, // ₹642.50
        direction: 'debit',
        rawDescription: 'UPI/428381928391/Swiggy/swiggy@icici/Order 92831',
        cleanMerchantName: 'Swiggy',
        categoryName: 'Food & Dining',
        confidence: 0.95,
        reviewStatus: 'auto',
        hash: 'hash_swiggy_oct24',
        balance: 25975800,
        bankFormat: 'HDFC',
        updatedAt: now,
      ),
      TransactionModel(
        id: 'tx_04',
        date: '2024-10-04',
        amount: 42000, // ₹420.00
        direction: 'debit',
        rawDescription: 'POS 421456XXXXXX1234 STARBUCKS BANGALORE IN',
        cleanMerchantName: 'Starbucks Bangalore',
        categoryName: 'Food & Dining',
        confidence: 0.62,
        reviewStatus: 'needs_review',
        hash: 'hash_starbucks_oct24',
        balance: 25933800,
        bankFormat: 'HDFC',
        updatedAt: now,
      ),
      TransactionModel(
        id: 'tx_05',
        date: '2024-10-05',
        amount: 285000, // ₹2,850.00
        direction: 'debit',
        rawDescription: 'BILLDESK*BESCOM*ELECTRICITY 492019',
        cleanMerchantName: 'BESCOM Electricity Bill',
        categoryName: 'Bills & Utilities',
        confidence: 0.96,
        reviewStatus: 'confirmed',
        hash: 'hash_bescom_oct24',
        balance: 25648800,
        bankFormat: 'HDFC',
        updatedAt: now,
      ),
      TransactionModel(
        id: 'tx_06',
        date: '2024-10-06',
        amount: 500000, // ₹5,000.00
        direction: 'debit',
        rawDescription: 'ATM-WDL-HDFC-INDIRANAGAR',
        cleanMerchantName: 'ATM Cash Withdrawal',
        categoryName: 'Other',
        confidence: 0.88,
        reviewStatus: 'auto',
        hash: 'hash_atm_oct24',
        balance: 25148800,
        bankFormat: 'HDFC',
        updatedAt: now,
      ),
      TransactionModel(
        id: 'tx_07',
        date: '2024-10-07',
        amount: 38000, // ₹380.00
        direction: 'debit',
        rawDescription: 'UPI/428491829102/Uber/uber@axis/Trip 8192',
        cleanMerchantName: 'Uber',
        categoryName: 'Transport & Fuel',
        confidence: 0.94,
        reviewStatus: 'auto',
        hash: 'hash_uber_oct24',
        balance: 25110800,
        bankFormat: 'HDFC',
        updatedAt: now,
      ),
      TransactionModel(
        id: 'tx_08',
        date: '2024-10-08',
        amount: 64900, // ₹649.00
        direction: 'debit',
        rawDescription: 'PAYU*NETFLIX*ENTERTAINMENT',
        cleanMerchantName: 'Netflix',
        categoryName: 'Entertainment',
        confidence: 0.98,
        reviewStatus: 'confirmed',
        hash: 'hash_netflix_oct24',
        balance: 25045900,
        bankFormat: 'HDFC',
        updatedAt: now,
      ),
      TransactionModel(
        id: 'tx_09',
        date: '2024-10-09',
        amount: 124000, // ₹1,240.00
        direction: 'debit',
        rawDescription: 'UPI/429182910281/BLINKIT COMMERCE/PAYTM/Grocery',
        cleanMerchantName: 'Blinkit Commerce',
        categoryName: 'Food & Dining',
        confidence: 0.91,
        reviewStatus: 'auto',
        hash: 'hash_blinkit_oct24',
        balance: 24921900,
        bankFormat: 'HDFC',
        updatedAt: now,
      ),
      TransactionModel(
        id: 'tx_10',
        date: '2024-10-10',
        amount: 350000, // ₹3,500.00
        direction: 'credit',
        rawDescription: 'NEFT-CR-AXIS000123-AMIT SHARMA-REFUND',
        cleanMerchantName: 'Amit Sharma Refund',
        categoryName: 'Salary & Income',
        confidence: 0.54,
        reviewStatus: 'needs_review',
        hash: 'hash_refund_oct24',
        balance: 25271900,
        bankFormat: 'HDFC',
        updatedAt: now,
      ),
    ];

    for (final txn in sampleTxns) {
      final scoped = txn.copyWith(userId: localProfileId, syncEnabled: false);
      await db.insert(
        'transactions',
        scoped.toMap(),
        conflictAlgorithm: ConflictAlgorithm.ignore,
      );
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

  Future<void> markUserRowsLocalOnly({required String userId}) async {
    final db = await database;
    await db.update(
      'transactions',
      {'sync_enabled': 0},
      where: 'user_id = ?',
      whereArgs: [userId],
    );
  }

  /// Atomically marks retained local rows local-only (`sync_enabled = 0`) and records
  /// pending `cloud_only` wipe so an interruption at any point cannot resurrect deleted cloud data.
  Future<void> beginCloudOnlyWipe({required String userId}) async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.update(
        'transactions',
        {'sync_enabled': 0},
        where: 'user_id = ?',
        whereArgs: [userId],
      );
      await txn.insert(
        'sync_meta',
        {'key': 'wipe_$userId', 'value': 'cloud_only'},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    });
  }

  Future<void> markUserRowsDeletedPendingPurge({required String userId}) async {
    final db = await database;
    await db.update(
      'transactions',
      {
        'deleted': 1,
        'sync_enabled': 0,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      },
      where: 'user_id = ?',
      whereArgs: [userId],
    );
  }

  /// Atomically hides local rows and records pending `purge_all` wipe before network delete.
  Future<void> beginPurgeAllWipe({required String userId}) async {
    final db = await database;
    final now = DateTime.now().toUtc().toIso8601String();
    await db.transaction((txn) async {
      await txn.update(
        'transactions',
        {
          'deleted': 1,
          'sync_enabled': 0,
          'updated_at': now,
        },
        where: 'user_id = ?',
        whereArgs: [userId],
      );
      await txn.insert(
        'sync_meta',
        {'key': 'wipe_$userId', 'value': 'purge_all'},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    });
  }

  Future<int> enableCloudSyncForLocalRows({required String userId}) async {
    final db = await database;
    return await db.update(
      'transactions',
      {
        'sync_enabled': 1,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      },
      where: 'user_id = ? AND deleted = 0 AND sync_enabled = 0',
      whereArgs: [userId],
    );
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
    return await db.update(
      'transactions',
      {
        'user_id': userId,
        'sync_enabled': 1,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      },
      where: 'deleted = 0 AND (user_id = ? OR user_id IS NULL OR user_id = "")',
      whereArgs: [localProfileId],
    );
  }

  Future<void> deleteUserDataLocally({required String userId}) async {
    final db = await database;
    await db.delete('transactions', where: 'user_id = ?', whereArgs: [userId]);
  }

  Future<void> deleteUnassignedLocalData() async {
    final db = await database;
    await db.delete(
      'transactions',
      where: 'user_id = ? OR user_id IS NULL OR user_id = ""',
      whereArgs: [localProfileId],
    );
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
