import 'package:intl/intl.dart';

/// Canonical review statuses shared between local SQLite, Dart models, and Supabase PostgreSQL.
class ReviewStatuses {
  static const String auto = 'auto';
  static const String confirmed = 'confirmed';
  static const String needsReview = 'needs_review';
  static const String flagged = 'flagged';

  static const Set<String> allowed = {
    auto,
    confirmed,
    needsReview,
    flagged,
  };

  static bool isValid(String? status) =>
      status != null && allowed.contains(status);

  /// Normalizes legacy/outdated status values and maps unknown strings
  /// to a safe fallback ('needs_review') so older records remain syncable.
  static String normalizeOrFallback(String? rawStatus,
      {String fallback = needsReview}) {
    if (rawStatus == null) return auto;
    final cleaned = rawStatus.trim().toLowerCase();
    if (cleaned.isEmpty) return auto;
    if (allowed.contains(cleaned)) return cleaned;

    switch (cleaned) {
      case 'pending':
      case 'pending_review':
      case 'review':
      case 'quarantined':
      case 'unverified':
        return needsReview;
      case 'approved':
      case 'verified':
      case 'manual':
        return confirmed;
      case 'auto_categorized':
      case 'automatic':
        return auto;
      case 'flag':
      case 'suspicious':
        return flagged;
      default:
        return fallback;
    }
  }

  /// Strict validation for explicit writes and sync payloads.
  static String requireValid(String status) {
    if (!allowed.contains(status)) {
      throw ArgumentError.value(
        status,
        'reviewStatus',
        'Invalid review_status "$status". Allowed values: ${allowed.join(", ")}.',
      );
    }
    return status;
  }
}

/// Canonical ingestion origins for a transaction.
class TransactionSources {
  static const String statement = 'statement';
  static const String manual = 'manual';
  static const String sms = 'sms';

  static const Set<String> allowed = {statement, manual, sms};

  static String normalizeOrFallback(String? rawSource) {
    if (rawSource == null) return statement;
    final cleaned = rawSource.trim().toLowerCase();
    if (allowed.contains(cleaned)) return cleaned;
    return statement;
  }
}

/// Canonical settlement statuses preserved from bank/UPI sources (defaults to unknown).
class PaymentStatuses {
  static const String success = 'success';
  static const String failed = 'failed';
  static const String pending = 'pending';
  static const String unknown = 'unknown';

  static const Set<String> allowed = {success, failed, pending, unknown};

  static bool isValid(String? status) =>
      status != null && allowed.contains(status);

  static String normalizeOrFallback(String? rawStatus) {
    if (rawStatus == null) return unknown;
    final cleaned = rawStatus.trim().toLowerCase();
    if (allowed.contains(cleaned)) return cleaned;
    switch (cleaned) {
      case 'completed':
      case 'settled':
      case 'ok':
      case 'cr':
      case 'dr':
        return success;
      case 'fail':
      case 'declined':
      case 'rejected':
      case 'reversed':
        return failed;
      case 'in_progress':
      case 'processing':
      case 'initiated':
        return pending;
      default:
        return unknown;
    }
  }
}

/// Financial-purpose classification for a transaction (Blueprint §4.8).
class TransactionPurposes {
  static const String ordinary = 'ordinary';
  static const String loan = 'loan';
  static const String repayment = 'repayment';
  static const String sharedExpense = 'shared_expense';
  static const String gift = 'gift';
  static const String refund = 'refund';

  static const Set<String> allowed = {
    ordinary,
    loan,
    repayment,
    sharedExpense,
    gift,
    refund,
  };

  static bool isValid(String? purpose) =>
      purpose != null && allowed.contains(purpose);

  static String normalizeOrFallback(String? rawPurpose) {
    if (rawPurpose == null) return ordinary;
    final cleaned = rawPurpose.trim().toLowerCase();
    if (allowed.contains(cleaned)) return cleaned;
    if (cleaned == 'shared' || cleaned == 'group') return sharedExpense;
    return ordinary;
  }
}

class TransactionModel {
  final String id;
  final String? userId; // Scoped to Supabase Auth User ID
  final String date; // YYYY-MM-DD
  final int amount; // Exact integer paise (e.g. 64250 = ₹642.50)
  final String direction; // 'debit' or 'credit'
  final String rawDescription;
  final String cleanMerchantName;
  final String? categoryId;
  final String categoryName;
  final double confidence;
  final String reviewStatus; // 'auto', 'confirmed', 'needs_review', 'flagged'
  final String hash; // Legacy alias kept in sync with fingerprint
  final String
      fingerprint; // Normalized content fingerprint for user-scoped duplicate detection
  final String?
      bankReference; // Bank-provided UTR/RRN/Cheque/Ref number when available
  final int? balance;
  final String? bankFormat;
  final String source; // 'statement', 'manual', or 'sms'
  final String? txTime; // Optional HH:mm:ss when available from statement/UPI
  final String paymentStatus; // 'success', 'failed', 'pending', 'unknown'
  final String purpose; // 'ordinary', 'loan', 'repayment', 'shared_expense', 'gift', 'refund'
  final String? importBatchId;
  final String? notes;
  final String updatedAt; // ISO 8601 UTC timestamp for Last-Write-Wins
  final bool deleted; // Soft delete flag for sync propagation
  final bool
      syncEnabled; // Local-only flag: false after cloud wipe until explicitly re-enabled

  TransactionModel({
    required this.id,
    this.userId,
    required this.date,
    required this.amount,
    required this.direction,
    required this.rawDescription,
    required this.cleanMerchantName,
    this.categoryId,
    required this.categoryName,
    this.confidence = 1.0,
    String reviewStatus = ReviewStatuses.auto,
    required this.hash,
    String? fingerprint,
    this.bankReference,
    this.balance,
    this.bankFormat,
    String source = TransactionSources.statement,
    this.txTime,
    String paymentStatus = PaymentStatuses.unknown,
    String purpose = TransactionPurposes.ordinary,
    this.importBatchId,
    this.notes,
    String? updatedAt,
    this.deleted = false,
    this.syncEnabled = true,
  })  : reviewStatus = ReviewStatuses.requireValid(reviewStatus),
        source = TransactionSources.normalizeOrFallback(source),
        paymentStatus = PaymentStatuses.normalizeOrFallback(paymentStatus),
        purpose = TransactionPurposes.normalizeOrFallback(purpose),
        fingerprint = (fingerprint != null && fingerprint.isNotEmpty)
            ? fingerprint
            : hash,
        updatedAt = updatedAt ?? DateTime.now().toUtc().toIso8601String();

  bool get isCredit => direction == 'credit';
  bool get isDebit => direction == 'debit';
  double get amountRupees => amount / 100.0;

  /// Per Blueprint §4.8, loan borrowing, repayments received, refunds, and shared-expense
  /// recoveries are not new personal income. Failed transactions also never count.
  bool get countsAsPersonalIncome =>
      isCredit &&
      paymentStatus != PaymentStatuses.failed &&
      (purpose == TransactionPurposes.ordinary ||
          purpose == TransactionPurposes.gift);

  /// Per Blueprint §4.8, loans given and debt repayments made are excluded from
  /// personal spending; failed payments are also excluded.
  bool get countsAsPersonalExpense =>
      isDebit &&
      paymentStatus != PaymentStatuses.failed &&
      (purpose == TransactionPurposes.ordinary ||
          purpose == TransactionPurposes.gift);

  String get formattedAmount {
    final formatter = NumberFormat.currency(
      locale: 'en_IN',
      symbol: '₹',
      decimalDigits: 2,
    );
    return '${isCredit ? "+" : "-"}${formatter.format(amountRupees)}';
  }

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'user_id': userId,
      'date': date,
      'amount': amount,
      'direction': direction,
      'raw_description': rawDescription,
      'clean_merchant_name': cleanMerchantName,
      'category_id': categoryId,
      'category_name': categoryName,
      'confidence': confidence,
      'review_status': reviewStatus,
      'hash': hash,
      'fingerprint': fingerprint,
      'bank_reference': bankReference,
      'balance': balance,
      'bank_format': bankFormat,
      'source': source,
      'tx_time': txTime,
      'payment_status': paymentStatus,
      'purpose': purpose,
      'import_batch_id': importBatchId,
      'notes': notes,
      'updated_at': updatedAt,
      'deleted': deleted ? 1 : 0,
      'sync_enabled': syncEnabled ? 1 : 0,
    };
  }

  Map<String, dynamic> toSupabaseMap() {
    return {
      'id': id,
      'user_id': userId,
      'date': date,
      'amount': amount,
      'direction': direction,
      'raw_description': rawDescription,
      'clean_merchant_name': cleanMerchantName,
      'category_id': categoryId,
      'category_name': categoryName,
      'confidence': confidence,
      'review_status': reviewStatus,
      'hash': hash,
      'fingerprint': fingerprint,
      'bank_reference': bankReference,
      'balance': balance,
      'bank_format': bankFormat,
      'source': source,
      'tx_time': txTime,
      'payment_status': paymentStatus,
      'purpose': purpose,
      'import_batch_id': importBatchId,
      'notes': notes,
      'updated_at': updatedAt,
      'deleted': deleted,
    };
  }

  factory TransactionModel.fromMap(Map<String, dynamic> map) {
    final rawUpdated = map['updated_at'] as String?;
    final parsedUpdated = rawUpdated != null
        ? DateTime.tryParse(rawUpdated)?.toUtc().toIso8601String()
        : null;
    final normalizedUpdated = parsedUpdated ??
        rawUpdated ??
        (map['date'] != null
            ? '${map['date']}T00:00:00.000Z'
            : DateTime.now().toUtc().toIso8601String());

    return TransactionModel(
      id: map['id'] as String,
      userId: map['user_id'] as String?,
      date: map['date'] as String,
      amount: (map['amount'] as num).toInt(),
      direction: map['direction'] as String,
      rawDescription: map['raw_description'] as String,
      cleanMerchantName: map['clean_merchant_name'] as String,
      categoryId: map['category_id'] as String?,
      categoryName: map['category_name'] as String,
      confidence: (map['confidence'] as num?)?.toDouble() ?? 1.0,
      reviewStatus:
          ReviewStatuses.normalizeOrFallback(map['review_status'] as String?),
      hash: (map['hash'] as String?) ?? (map['fingerprint'] as String?) ?? '',
      fingerprint: (map['fingerprint'] as String?) ?? (map['hash'] as String?),
      bankReference: map['bank_reference'] as String?,
      balance: (map['balance'] as num?)?.toInt(),
      bankFormat: map['bank_format'] as String?,
      source: TransactionSources.normalizeOrFallback(map['source'] as String?),
      txTime: map['tx_time'] as String?,
      paymentStatus: PaymentStatuses.normalizeOrFallback(
          map['payment_status'] as String?),
      purpose:
          TransactionPurposes.normalizeOrFallback(map['purpose'] as String?),
      importBatchId: map['import_batch_id'] as String?,
      notes: map['notes'] as String?,
      updatedAt: normalizedUpdated,
      deleted: map['deleted'] == 1 || map['deleted'] == true,
      syncEnabled: map['sync_enabled'] == null
          ? true
          : (map['sync_enabled'] == 1 || map['sync_enabled'] == true),
    );
  }

  TransactionModel copyWith({
    String? categoryName,
    String? categoryId,
    String? reviewStatus,
    double? confidence,
    String? userId,
    String? updatedAt,
    bool? deleted,
    bool? syncEnabled,
    String? notes,
    String? source,
    String? txTime,
    String? paymentStatus,
    String? purpose,
    String? importBatchId,
    String? bankReference,
    String? fingerprint,
  }) {
    return TransactionModel(
      id: id,
      userId: userId ?? this.userId,
      date: date,
      amount: amount,
      direction: direction,
      rawDescription: rawDescription,
      cleanMerchantName: cleanMerchantName,
      categoryId: categoryId ?? this.categoryId,
      categoryName: categoryName ?? this.categoryName,
      confidence: confidence ?? this.confidence,
      reviewStatus: reviewStatus ?? this.reviewStatus,
      hash: hash,
      fingerprint: fingerprint ?? this.fingerprint,
      bankReference: bankReference ?? this.bankReference,
      balance: balance,
      bankFormat: bankFormat,
      source: source ?? this.source,
      txTime: txTime ?? this.txTime,
      paymentStatus: paymentStatus ?? this.paymentStatus,
      purpose: purpose ?? this.purpose,
      importBatchId: importBatchId ?? this.importBatchId,
      notes: notes ?? this.notes,
      updatedAt: updatedAt ?? DateTime.now().toUtc().toIso8601String(),
      deleted: deleted ?? this.deleted,
      syncEnabled: syncEnabled ?? this.syncEnabled,
    );
  }
}
