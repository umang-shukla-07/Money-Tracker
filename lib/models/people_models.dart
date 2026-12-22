import 'package:intl/intl.dart';

String formatInrPaise(int paise,
    {bool showSign = false, bool isPositive = true}) {
  final formatter = NumberFormat.currency(
    locale: 'en_IN',
    symbol: '₹',
    decimalDigits: 2,
  );
  final formatted = formatter.format(paise / 100.0);
  if (!showSign) return formatted;
  return '${isPositive ? '+' : '-'}$formatted';
}

bool _asBool(dynamic v, {bool fallback = false}) {
  if (v == null) return fallback;
  if (v is bool) return v;
  if (v is num) return v != 0;
  return fallback;
}

String _normalizeUtc(dynamic raw, {String? fallbackDate}) {
  if (raw is String && raw.isNotEmpty) {
    final parsed = DateTime.tryParse(raw);
    if (parsed != null) return parsed.toUtc().toIso8601String();
    return raw;
  }
  if (fallbackDate != null && fallbackDate.isNotEmpty) {
    return '${fallbackDate}T00:00:00.000Z';
  }
  return DateTime.now().toUtc().toIso8601String();
}

class PersonContact {
  final String id;
  final String? userId;
  final String name;
  final String? phone;
  final String? notes;
  final String updatedAt;
  final bool deleted;
  final bool syncEnabled;

  PersonContact({
    required this.id,
    this.userId,
    required this.name,
    this.phone,
    this.notes,
    String? updatedAt,
    this.deleted = false,
    this.syncEnabled = true,
  }) : updatedAt = updatedAt ?? DateTime.now().toUtc().toIso8601String();

  Map<String, dynamic> toMap() => {
        'id': id,
        'user_id': userId,
        'name': name,
        'phone': phone,
        'notes': notes,
        'updated_at': updatedAt,
        'deleted': deleted ? 1 : 0,
        'sync_enabled': syncEnabled ? 1 : 0,
      };

  Map<String, dynamic> toSupabaseMap() => {
        'id': id,
        'user_id': userId,
        'name': name,
        'phone': phone,
        'notes': notes,
        'updated_at': updatedAt,
        'deleted': deleted,
      };

  factory PersonContact.fromMap(Map<String, dynamic> map) => PersonContact(
        id: map['id'] as String,
        userId: map['user_id'] as String?,
        name: map['name'] as String,
        phone: map['phone'] as String?,
        notes: map['notes'] as String?,
        updatedAt: _normalizeUtc(map['updated_at']),
        deleted: _asBool(map['deleted']),
        syncEnabled: _asBool(map['sync_enabled'], fallback: true),
      );

  PersonContact copyWith({
    String? userId,
    String? name,
    String? phone,
    String? notes,
    String? updatedAt,
    bool? deleted,
    bool? syncEnabled,
  }) =>
      PersonContact(
        id: id,
        userId: userId ?? this.userId,
        name: name ?? this.name,
        phone: phone ?? this.phone,
        notes: notes ?? this.notes,
        updatedAt: updatedAt ?? DateTime.now().toUtc().toIso8601String(),
        deleted: deleted ?? this.deleted,
        syncEnabled: syncEnabled ?? this.syncEnabled,
      );
}

class DebtDirections {
  static const String lent = 'lent';
  static const String borrowed = 'borrowed';
}

class PersonDebtRecord {
  final String id;
  final String? userId;
  final String personId;
  final String direction; // 'lent' | 'borrowed'
  final int principalAmount; // integer paise
  final int paidAmount; // integer paise
  final String date; // YYYY-MM-DD
  final String? reason;
  final String? dueDate; // YYYY-MM-DD
  final String? linkedTransactionId;
  final String? notes;
  final String updatedAt;
  final bool deleted;
  final bool syncEnabled;

  PersonDebtRecord({
    required this.id,
    this.userId,
    required this.personId,
    required this.direction,
    required this.principalAmount,
    this.paidAmount = 0,
    required this.date,
    this.reason,
    this.dueDate,
    this.linkedTransactionId,
    this.notes,
    String? updatedAt,
    this.deleted = false,
    this.syncEnabled = true,
  }) : updatedAt = updatedAt ?? DateTime.now().toUtc().toIso8601String();

  int get remainingAmount =>
      principalAmount > paidAmount ? principalAmount - paidAmount : 0;

  bool get isLent => direction == DebtDirections.lent;
  bool get isBorrowed => direction == DebtDirections.borrowed;
  bool get isSettled => remainingAmount == 0;
  bool get isPartiallyPaid => paidAmount > 0 && remainingAmount > 0;

  String get statusLabel =>
      isSettled ? 'Settled' : (isPartiallyPaid ? 'Partial' : 'Unpaid');

  Map<String, dynamic> toMap() => {
        'id': id,
        'user_id': userId,
        'person_id': personId,
        'direction': direction,
        'principal_amount': principalAmount,
        'paid_amount': paidAmount,
        'date': date,
        'reason': reason,
        'due_date': dueDate,
        'linked_transaction_id': linkedTransactionId,
        'notes': notes,
        'updated_at': updatedAt,
        'deleted': deleted ? 1 : 0,
        'sync_enabled': syncEnabled ? 1 : 0,
      };

  Map<String, dynamic> toSupabaseMap() => {
        'id': id,
        'user_id': userId,
        'person_id': personId,
        'direction': direction,
        'principal_amount': principalAmount,
        'paid_amount': paidAmount,
        'date': date,
        'reason': reason,
        'due_date': dueDate,
        'linked_transaction_id': linkedTransactionId,
        'notes': notes,
        'updated_at': updatedAt,
        'deleted': deleted,
      };

  factory PersonDebtRecord.fromMap(Map<String, dynamic> map) =>
      PersonDebtRecord(
        id: map['id'] as String,
        userId: map['user_id'] as String?,
        personId: map['person_id'] as String,
        direction: map['direction'] as String,
        principalAmount: (map['principal_amount'] as num).toInt(),
        paidAmount: (map['paid_amount'] as num?)?.toInt() ?? 0,
        date: map['date'] as String,
        reason: map['reason'] as String?,
        dueDate: map['due_date'] as String?,
        linkedTransactionId: map['linked_transaction_id'] as String?,
        notes: map['notes'] as String?,
        updatedAt: _normalizeUtc(map['updated_at'],
            fallbackDate: map['date'] as String?),
        deleted: _asBool(map['deleted']),
        syncEnabled: _asBool(map['sync_enabled'], fallback: true),
      );

  PersonDebtRecord copyWith({
    String? userId,
    int? paidAmount,
    String? reason,
    String? dueDate,
    String? linkedTransactionId,
    String? notes,
    String? updatedAt,
    bool? deleted,
    bool? syncEnabled,
  }) =>
      PersonDebtRecord(
        id: id,
        userId: userId ?? this.userId,
        personId: personId,
        direction: direction,
        principalAmount: principalAmount,
        paidAmount: paidAmount ?? this.paidAmount,
        date: date,
        reason: reason ?? this.reason,
        dueDate: dueDate ?? this.dueDate,
        linkedTransactionId: linkedTransactionId ?? this.linkedTransactionId,
        notes: notes ?? this.notes,
        updatedAt: updatedAt ?? DateTime.now().toUtc().toIso8601String(),
        deleted: deleted ?? this.deleted,
        syncEnabled: syncEnabled ?? this.syncEnabled,
      );
}

class DebtRepayment {
  final String id;
  final String? userId;
  final String personId;
  final String? debtId;
  final String? groupSplitId;
  final String? linkedTransactionId;
  final int amount; // integer paise
  final String direction; // 'received' | 'paid'
  final String date; // YYYY-MM-DD
  final String? notes;
  final String? idempotencyKey;
  final String updatedAt;
  final bool deleted;
  final bool syncEnabled;

  DebtRepayment({
    required this.id,
    this.userId,
    required this.personId,
    this.debtId,
    this.groupSplitId,
    this.linkedTransactionId,
    required this.amount,
    required this.direction,
    required this.date,
    this.notes,
    this.idempotencyKey,
    String? updatedAt,
    this.deleted = false,
    this.syncEnabled = true,
  }) : updatedAt = updatedAt ?? DateTime.now().toUtc().toIso8601String();

  Map<String, dynamic> toMap() => {
        'id': id,
        'user_id': userId,
        'person_id': personId,
        'debt_id': debtId,
        'group_split_id': groupSplitId,
        'linked_transaction_id': linkedTransactionId,
        'amount': amount,
        'direction': direction,
        'date': date,
        'notes': notes,
        'idempotency_key': idempotencyKey,
        'updated_at': updatedAt,
        'deleted': deleted ? 1 : 0,
        'sync_enabled': syncEnabled ? 1 : 0,
      };

  Map<String, dynamic> toSupabaseMap() => {
        'id': id,
        'user_id': userId,
        'person_id': personId,
        'debt_id': debtId,
        'group_split_id': groupSplitId,
        'linked_transaction_id': linkedTransactionId,
        'amount': amount,
        'direction': direction,
        'date': date,
        'notes': notes,
        'idempotency_key': idempotencyKey,
        'updated_at': updatedAt,
        'deleted': deleted,
      };

  factory DebtRepayment.fromMap(Map<String, dynamic> map) => DebtRepayment(
        id: map['id'] as String,
        userId: map['user_id'] as String?,
        personId: map['person_id'] as String,
        debtId: map['debt_id'] as String?,
        groupSplitId: map['group_split_id'] as String?,
        linkedTransactionId: map['linked_transaction_id'] as String?,
        amount: (map['amount'] as num).toInt(),
        direction: map['direction'] as String,
        date: map['date'] as String,
        notes: map['notes'] as String?,
        idempotencyKey: map['idempotency_key'] as String?,
        updatedAt: _normalizeUtc(map['updated_at'],
            fallbackDate: map['date'] as String?),
        deleted: _asBool(map['deleted']),
        syncEnabled: _asBool(map['sync_enabled'], fallback: true),
      );

  DebtRepayment copyWith({
    String? userId,
    String? linkedTransactionId,
    String? idempotencyKey,
    String? updatedAt,
    bool? deleted,
    bool? syncEnabled,
  }) =>
      DebtRepayment(
        id: id,
        userId: userId ?? this.userId,
        personId: personId,
        debtId: debtId,
        groupSplitId: groupSplitId,
        linkedTransactionId: linkedTransactionId ?? this.linkedTransactionId,
        amount: amount,
        direction: direction,
        date: date,
        notes: notes,
        idempotencyKey: idempotencyKey ?? this.idempotencyKey,
        updatedAt: updatedAt ?? DateTime.now().toUtc().toIso8601String(),
        deleted: deleted ?? this.deleted,
        syncEnabled: syncEnabled ?? this.syncEnabled,
      );
}

class ExpenseGroup {
  final String id;
  final String? userId;
  final String name;
  final String? description;
  final bool isCollaborative;
  final String? inviteCode;
  final String updatedAt;
  final bool deleted;
  final bool syncEnabled;

  ExpenseGroup({
    required this.id,
    this.userId,
    required this.name,
    this.description,
    this.isCollaborative = false,
    this.inviteCode,
    String? updatedAt,
    this.deleted = false,
    this.syncEnabled = true,
  }) : updatedAt = updatedAt ?? DateTime.now().toUtc().toIso8601String();

  Map<String, dynamic> toMap() => {
        'id': id,
        'user_id': userId,
        'name': name,
        'description': description,
        'is_collaborative': isCollaborative ? 1 : 0,
        'invite_code': inviteCode,
        'updated_at': updatedAt,
        'deleted': deleted ? 1 : 0,
        'sync_enabled': syncEnabled ? 1 : 0,
      };

  Map<String, dynamic> toSupabaseMap() => {
        'id': id,
        'user_id': userId,
        'name': name,
        'description': description,
        'is_collaborative': isCollaborative,
        'invite_code': inviteCode,
        'updated_at': updatedAt,
        'deleted': deleted,
      };

  factory ExpenseGroup.fromMap(Map<String, dynamic> map) => ExpenseGroup(
        id: map['id'] as String,
        userId: map['user_id'] as String?,
        name: map['name'] as String,
        description: map['description'] as String?,
        isCollaborative: _asBool(map['is_collaborative']),
        inviteCode: map['invite_code'] as String?,
        updatedAt: _normalizeUtc(map['updated_at']),
        deleted: _asBool(map['deleted']),
        syncEnabled: _asBool(map['sync_enabled'], fallback: true),
      );

  ExpenseGroup copyWith({
    String? userId,
    String? name,
    String? description,
    bool? isCollaborative,
    String? inviteCode,
    String? updatedAt,
    bool? deleted,
    bool? syncEnabled,
  }) =>
      ExpenseGroup(
        id: id,
        userId: userId ?? this.userId,
        name: name ?? this.name,
        description: description ?? this.description,
        isCollaborative: isCollaborative ?? this.isCollaborative,
        inviteCode: inviteCode ?? this.inviteCode,
        updatedAt: updatedAt ?? DateTime.now().toUtc().toIso8601String(),
        deleted: deleted ?? this.deleted,
        syncEnabled: syncEnabled ?? this.syncEnabled,
      );
}

class GroupMember {
  final String id;
  final String? userId;
  final String groupId;
  final String? personId;
  final String displayName;
  final bool isSelf;
  final String updatedAt;
  final bool deleted;
  final bool syncEnabled;

  GroupMember({
    required this.id,
    this.userId,
    required this.groupId,
    this.personId,
    required this.displayName,
    this.isSelf = false,
    String? updatedAt,
    this.deleted = false,
    this.syncEnabled = true,
  }) : updatedAt = updatedAt ?? DateTime.now().toUtc().toIso8601String();

  Map<String, dynamic> toMap() => {
        'id': id,
        'user_id': userId,
        'group_id': groupId,
        'person_id': personId,
        'display_name': displayName,
        'is_self': isSelf ? 1 : 0,
        'updated_at': updatedAt,
        'deleted': deleted ? 1 : 0,
        'sync_enabled': syncEnabled ? 1 : 0,
      };

  Map<String, dynamic> toSupabaseMap() => {
        'id': id,
        'user_id': userId,
        'group_id': groupId,
        'person_id': personId,
        'display_name': displayName,
        'is_self': isSelf,
        'updated_at': updatedAt,
        'deleted': deleted,
      };

  factory GroupMember.fromMap(Map<String, dynamic> map) => GroupMember(
        id: map['id'] as String,
        userId: map['user_id'] as String?,
        groupId: map['group_id'] as String,
        personId: map['person_id'] as String?,
        displayName: map['display_name'] as String,
        isSelf: _asBool(map['is_self']),
        updatedAt: _normalizeUtc(map['updated_at']),
        deleted: _asBool(map['deleted']),
        syncEnabled: _asBool(map['sync_enabled'], fallback: true),
      );

  GroupMember copyWith({
    String? userId,
    String? updatedAt,
    bool? deleted,
    bool? syncEnabled,
  }) =>
      GroupMember(
        id: id,
        userId: userId ?? this.userId,
        groupId: groupId,
        personId: personId,
        displayName: displayName,
        isSelf: isSelf,
        updatedAt: updatedAt ?? DateTime.now().toUtc().toIso8601String(),
        deleted: deleted ?? this.deleted,
        syncEnabled: syncEnabled ?? this.syncEnabled,
      );
}

class GroupExpense {
  final String id;
  final String? userId;
  final String groupId;
  final String title;
  final int totalAmount; // integer paise
  final String paidByMemberId;
  final bool paidByIsSelf;
  final String splitMode; // 'equal' | 'custom'
  final String categoryName;
  final String date; // YYYY-MM-DD
  final String? notes;
  final String? linkedTransactionId;
  final String updatedAt;
  final bool deleted;
  final bool syncEnabled;

  GroupExpense({
    required this.id,
    this.userId,
    required this.groupId,
    required this.title,
    required this.totalAmount,
    required this.paidByMemberId,
    required this.paidByIsSelf,
    this.splitMode = 'equal',
    this.categoryName = 'Food & Dining',
    required this.date,
    this.notes,
    this.linkedTransactionId,
    String? updatedAt,
    this.deleted = false,
    this.syncEnabled = true,
  }) : updatedAt = updatedAt ?? DateTime.now().toUtc().toIso8601String();

  Map<String, dynamic> toMap() => {
        'id': id,
        'user_id': userId,
        'group_id': groupId,
        'title': title,
        'total_amount': totalAmount,
        'paid_by_member_id': paidByMemberId,
        'paid_by_is_self': paidByIsSelf ? 1 : 0,
        'split_mode': splitMode,
        'category_name': categoryName,
        'date': date,
        'notes': notes,
        'linked_transaction_id': linkedTransactionId,
        'updated_at': updatedAt,
        'deleted': deleted ? 1 : 0,
        'sync_enabled': syncEnabled ? 1 : 0,
      };

  Map<String, dynamic> toSupabaseMap() => {
        'id': id,
        'user_id': userId,
        'group_id': groupId,
        'title': title,
        'total_amount': totalAmount,
        'paid_by_member_id': paidByMemberId,
        'paid_by_is_self': paidByIsSelf,
        'split_mode': splitMode,
        'category_name': categoryName,
        'date': date,
        'notes': notes,
        'linked_transaction_id': linkedTransactionId,
        'updated_at': updatedAt,
        'deleted': deleted,
      };

  factory GroupExpense.fromMap(Map<String, dynamic> map) => GroupExpense(
        id: map['id'] as String,
        userId: map['user_id'] as String?,
        groupId: map['group_id'] as String,
        title: map['title'] as String,
        totalAmount: (map['total_amount'] as num).toInt(),
        paidByMemberId: map['paid_by_member_id'] as String,
        paidByIsSelf: _asBool(map['paid_by_is_self']),
        splitMode: (map['split_mode'] as String?) ?? 'equal',
        categoryName: (map['category_name'] as String?) ?? 'Food & Dining',
        date: map['date'] as String,
        notes: map['notes'] as String?,
        linkedTransactionId: map['linked_transaction_id'] as String?,
        updatedAt: _normalizeUtc(map['updated_at'],
            fallbackDate: map['date'] as String?),
        deleted: _asBool(map['deleted']),
        syncEnabled: _asBool(map['sync_enabled'], fallback: true),
      );

  GroupExpense copyWith({
    String? userId,
    String? linkedTransactionId,
    String? updatedAt,
    bool? deleted,
    bool? syncEnabled,
  }) =>
      GroupExpense(
        id: id,
        userId: userId ?? this.userId,
        groupId: groupId,
        title: title,
        totalAmount: totalAmount,
        paidByMemberId: paidByMemberId,
        paidByIsSelf: paidByIsSelf,
        splitMode: splitMode,
        categoryName: categoryName,
        date: date,
        notes: notes,
        linkedTransactionId: linkedTransactionId ?? this.linkedTransactionId,
        updatedAt: updatedAt ?? DateTime.now().toUtc().toIso8601String(),
        deleted: deleted ?? this.deleted,
        syncEnabled: syncEnabled ?? this.syncEnabled,
      );
}

class GroupExpenseSplit {
  final String id;
  final String? userId;
  final String expenseId;
  final String groupId;
  final String memberId;
  final String? personId;
  final String memberName;
  final bool isSelf;
  final int shareAmount; // integer paise
  final int paidAmount; // integer paise
  final String updatedAt;
  final bool deleted;
  final bool syncEnabled;

  GroupExpenseSplit({
    required this.id,
    this.userId,
    required this.expenseId,
    required this.groupId,
    required this.memberId,
    this.personId,
    required this.memberName,
    this.isSelf = false,
    required this.shareAmount,
    this.paidAmount = 0,
    String? updatedAt,
    this.deleted = false,
    this.syncEnabled = true,
  }) : updatedAt = updatedAt ?? DateTime.now().toUtc().toIso8601String();

  int get remainingAmount =>
      shareAmount > paidAmount ? shareAmount - paidAmount : 0;

  bool get isSettled => remainingAmount == 0;
  bool get isPartiallyPaid => paidAmount > 0 && remainingAmount > 0;

  Map<String, dynamic> toMap() => {
        'id': id,
        'user_id': userId,
        'expense_id': expenseId,
        'group_id': groupId,
        'member_id': memberId,
        'person_id': personId,
        'member_name': memberName,
        'is_self': isSelf ? 1 : 0,
        'share_amount': shareAmount,
        'paid_amount': paidAmount,
        'updated_at': updatedAt,
        'deleted': deleted ? 1 : 0,
        'sync_enabled': syncEnabled ? 1 : 0,
      };

  Map<String, dynamic> toSupabaseMap() => {
        'id': id,
        'user_id': userId,
        'expense_id': expenseId,
        'group_id': groupId,
        'member_id': memberId,
        'person_id': personId,
        'member_name': memberName,
        'is_self': isSelf,
        'share_amount': shareAmount,
        'paid_amount': paidAmount,
        'updated_at': updatedAt,
        'deleted': deleted,
      };

  factory GroupExpenseSplit.fromMap(Map<String, dynamic> map) =>
      GroupExpenseSplit(
        id: map['id'] as String,
        userId: map['user_id'] as String?,
        expenseId: map['expense_id'] as String,
        groupId: map['group_id'] as String,
        memberId: map['member_id'] as String,
        personId: map['person_id'] as String?,
        memberName: map['member_name'] as String,
        isSelf: _asBool(map['is_self']),
        shareAmount: (map['share_amount'] as num).toInt(),
        paidAmount: (map['paid_amount'] as num?)?.toInt() ?? 0,
        updatedAt: _normalizeUtc(map['updated_at']),
        deleted: _asBool(map['deleted']),
        syncEnabled: _asBool(map['sync_enabled'], fallback: true),
      );

  GroupExpenseSplit copyWith({
    String? userId,
    int? paidAmount,
    String? updatedAt,
    bool? deleted,
    bool? syncEnabled,
  }) =>
      GroupExpenseSplit(
        id: id,
        userId: userId ?? this.userId,
        expenseId: expenseId,
        groupId: groupId,
        memberId: memberId,
        personId: personId,
        memberName: memberName,
        isSelf: isSelf,
        shareAmount: shareAmount,
        paidAmount: paidAmount ?? this.paidAmount,
        updatedAt: updatedAt ?? DateTime.now().toUtc().toIso8601String(),
        deleted: deleted ?? this.deleted,
        syncEnabled: syncEnabled ?? this.syncEnabled,
      );
}

class IdentifierTypes {
  static const String upiId = 'upi_id';
  static const String alias = 'alias';
  static const String phone = 'phone';
  static const String accountRef = 'account_ref';

  static const Set<String> allowed = {upiId, alias, phone, accountRef};

  static String normalizeOrFallback(String? rawType) {
    final cleaned = rawType?.trim().toLowerCase() ?? '';
    return allowed.contains(cleaned) ? cleaned : alias;
  }
}

class PersonIdentifier {
  final String id;
  final String? userId;
  final String personId;
  final String identifierType; // 'upi_id' | 'alias' | 'phone' | 'account_ref'
  final String identifierValue;
  final bool confirmed;
  final String updatedAt;
  final bool deleted;
  final bool syncEnabled;

  PersonIdentifier({
    required this.id,
    this.userId,
    required this.personId,
    String identifierType = IdentifierTypes.upiId,
    required this.identifierValue,
    this.confirmed = true,
    String? updatedAt,
    this.deleted = false,
    this.syncEnabled = true,
  })  : identifierType = IdentifierTypes.normalizeOrFallback(identifierType),
        updatedAt = updatedAt ?? DateTime.now().toUtc().toIso8601String();

  Map<String, dynamic> toMap() => {
        'id': id,
        'user_id': userId,
        'person_id': personId,
        'identifier_type': identifierType,
        'identifier_value': identifierValue,
        'confirmed': confirmed ? 1 : 0,
        'updated_at': updatedAt,
        'deleted': deleted ? 1 : 0,
        'sync_enabled': syncEnabled ? 1 : 0,
      };

  Map<String, dynamic> toSupabaseMap() => {
        'id': id,
        'user_id': userId,
        'person_id': personId,
        'identifier_type': identifierType,
        'identifier_value': identifierValue,
        'confirmed': confirmed,
        'updated_at': updatedAt,
        'deleted': deleted,
      };

  factory PersonIdentifier.fromMap(Map<String, dynamic> map) =>
      PersonIdentifier(
        id: map['id'] as String,
        userId: map['user_id'] as String?,
        personId: map['person_id'] as String,
        identifierType: IdentifierTypes.normalizeOrFallback(
            map['identifier_type'] as String?),
        identifierValue: map['identifier_value'] as String,
        confirmed: _asBool(map['confirmed'], fallback: true),
        updatedAt: _normalizeUtc(map['updated_at']),
        deleted: _asBool(map['deleted']),
        syncEnabled: _asBool(map['sync_enabled'], fallback: true),
      );

  PersonIdentifier copyWith({
    String? userId,
    bool? confirmed,
    String? updatedAt,
    bool? deleted,
    bool? syncEnabled,
  }) =>
      PersonIdentifier(
        id: id,
        userId: userId ?? this.userId,
        personId: personId,
        identifierType: identifierType,
        identifierValue: identifierValue,
        confirmed: confirmed ?? this.confirmed,
        updatedAt: updatedAt ?? DateTime.now().toUtc().toIso8601String(),
        deleted: deleted ?? this.deleted,
        syncEnabled: syncEnabled ?? this.syncEnabled,
      );
}

class PersonLinkStatuses {
  static const String suggested = 'suggested';
  static const String confirmed = 'confirmed';
  static const String rejected = 'rejected';

  static const Set<String> allowed = {suggested, confirmed, rejected};

  static String normalizeOrFallback(String? rawStatus) {
    final cleaned = rawStatus?.trim().toLowerCase() ?? '';
    return allowed.contains(cleaned) ? cleaned : suggested;
  }
}

class TransactionPersonLink {
  final String id;
  final String? userId;
  final String transactionId;
  final String personId;
  final double confidence;
  final String? matchBasis;
  final String status; // 'suggested' | 'confirmed' | 'rejected'
  final String updatedAt;
  final bool deleted;
  final bool syncEnabled;

  TransactionPersonLink({
    required this.id,
    this.userId,
    required this.transactionId,
    required this.personId,
    this.confidence = 1.0,
    this.matchBasis,
    String status = PersonLinkStatuses.suggested,
    String? updatedAt,
    this.deleted = false,
    this.syncEnabled = true,
  })  : status = PersonLinkStatuses.normalizeOrFallback(status),
        updatedAt = updatedAt ?? DateTime.now().toUtc().toIso8601String();

  bool get isConfirmed => status == PersonLinkStatuses.confirmed;
  bool get isSuggested => status == PersonLinkStatuses.suggested;

  Map<String, dynamic> toMap() => {
        'id': id,
        'user_id': userId,
        'transaction_id': transactionId,
        'person_id': personId,
        'confidence': confidence,
        'match_basis': matchBasis,
        'status': status,
        'updated_at': updatedAt,
        'deleted': deleted ? 1 : 0,
        'sync_enabled': syncEnabled ? 1 : 0,
      };

  Map<String, dynamic> toSupabaseMap() => {
        'id': id,
        'user_id': userId,
        'transaction_id': transactionId,
        'person_id': personId,
        'confidence': confidence,
        'match_basis': matchBasis,
        'status': status,
        'updated_at': updatedAt,
        'deleted': deleted,
      };

  factory TransactionPersonLink.fromMap(Map<String, dynamic> map) =>
      TransactionPersonLink(
        id: map['id'] as String,
        userId: map['user_id'] as String?,
        transactionId: map['transaction_id'] as String,
        personId: map['person_id'] as String,
        confidence: (map['confidence'] as num?)?.toDouble() ?? 1.0,
        matchBasis: map['match_basis'] as String?,
        status: PersonLinkStatuses.normalizeOrFallback(map['status'] as String?),
        updatedAt: _normalizeUtc(map['updated_at']),
        deleted: _asBool(map['deleted']),
        syncEnabled: _asBool(map['sync_enabled'], fallback: true),
      );

  TransactionPersonLink copyWith({
    String? userId,
    String? status,
    double? confidence,
    String? matchBasis,
    String? updatedAt,
    bool? deleted,
    bool? syncEnabled,
  }) =>
      TransactionPersonLink(
        id: id,
        userId: userId ?? this.userId,
        transactionId: transactionId,
        personId: personId,
        confidence: confidence ?? this.confidence,
        matchBasis: matchBasis ?? this.matchBasis,
        status: status ?? this.status,
        updatedAt: updatedAt ?? DateTime.now().toUtc().toIso8601String(),
        deleted: deleted ?? this.deleted,
        syncEnabled: syncEnabled ?? this.syncEnabled,
      );
}

class ImportBatch {
  final String id;
  final String? userId;
  final String fileName;
  final String fileType;
  final String? bankFormat;
  final String source;
  final int importedCount;
  final int duplicateCount;
  final int reviewCount;
  final String importedAt;
  final String updatedAt;
  final bool deleted;
  final bool syncEnabled;

  ImportBatch({
    required this.id,
    this.userId,
    required this.fileName,
    required this.fileType,
    this.bankFormat,
    this.source = 'statement',
    this.importedCount = 0,
    this.duplicateCount = 0,
    this.reviewCount = 0,
    String? importedAt,
    String? updatedAt,
    this.deleted = false,
    this.syncEnabled = true,
  })  : importedAt = importedAt ?? DateTime.now().toUtc().toIso8601String(),
        updatedAt = updatedAt ?? DateTime.now().toUtc().toIso8601String();

  Map<String, dynamic> toMap() => {
        'id': id,
        'user_id': userId,
        'file_name': fileName,
        'file_type': fileType,
        'bank_format': bankFormat,
        'source': source,
        'imported_count': importedCount,
        'duplicate_count': duplicateCount,
        'review_count': reviewCount,
        'imported_at': importedAt,
        'updated_at': updatedAt,
        'deleted': deleted ? 1 : 0,
        'sync_enabled': syncEnabled ? 1 : 0,
      };

  Map<String, dynamic> toSupabaseMap() => {
        'id': id,
        'user_id': userId,
        'file_name': fileName,
        'file_type': fileType,
        'bank_format': bankFormat,
        'source': source,
        'imported_count': importedCount,
        'duplicate_count': duplicateCount,
        'review_count': reviewCount,
        'imported_at': importedAt,
        'updated_at': updatedAt,
        'deleted': deleted,
      };

  factory ImportBatch.fromMap(Map<String, dynamic> map) => ImportBatch(
        id: map['id'] as String,
        userId: map['user_id'] as String?,
        fileName: map['file_name'] as String,
        fileType: map['file_type'] as String,
        bankFormat: map['bank_format'] as String?,
        source: (map['source'] as String?) ?? 'statement',
        importedCount: (map['imported_count'] as num?)?.toInt() ?? 0,
        duplicateCount: (map['duplicate_count'] as num?)?.toInt() ?? 0,
        reviewCount: (map['review_count'] as num?)?.toInt() ?? 0,
        importedAt: _normalizeUtc(map['imported_at']),
        updatedAt: _normalizeUtc(map['updated_at']),
        deleted: _asBool(map['deleted']),
        syncEnabled: _asBool(map['sync_enabled'], fallback: true),
      );

  ImportBatch copyWith({
    String? userId,
    String? updatedAt,
    bool? deleted,
    bool? syncEnabled,
  }) =>
      ImportBatch(
        id: id,
        userId: userId ?? this.userId,
        fileName: fileName,
        fileType: fileType,
        bankFormat: bankFormat,
        source: source,
        importedCount: importedCount,
        duplicateCount: duplicateCount,
        reviewCount: reviewCount,
        importedAt: importedAt,
        updatedAt: updatedAt ?? DateTime.now().toUtc().toIso8601String(),
        deleted: deleted ?? this.deleted,
        syncEnabled: syncEnabled ?? this.syncEnabled,
      );
}

class TransactionRefundLink {
  final String id;
  final String? userId;
  final String refundTransactionId;
  final String originalTransactionId;
  final int refundAmount; // integer paise
  final String status; // 'suggested' | 'confirmed' | 'rejected'
  final String? matchBasis;
  final String updatedAt;
  final bool deleted;
  final bool syncEnabled;

  TransactionRefundLink({
    required this.id,
    this.userId,
    required this.refundTransactionId,
    required this.originalTransactionId,
    required this.refundAmount,
    String status = PersonLinkStatuses.suggested,
    this.matchBasis,
    String? updatedAt,
    this.deleted = false,
    this.syncEnabled = true,
  })  : status = PersonLinkStatuses.normalizeOrFallback(status),
        updatedAt = updatedAt ?? DateTime.now().toUtc().toIso8601String();

  bool get isConfirmed => status == PersonLinkStatuses.confirmed;
  bool get isSuggested => status == PersonLinkStatuses.suggested;

  Map<String, dynamic> toMap() => {
        'id': id,
        'user_id': userId,
        'refund_transaction_id': refundTransactionId,
        'original_transaction_id': originalTransactionId,
        'refund_amount': refundAmount,
        'status': status,
        'match_basis': matchBasis,
        'updated_at': updatedAt,
        'deleted': deleted ? 1 : 0,
        'sync_enabled': syncEnabled ? 1 : 0,
      };

  Map<String, dynamic> toSupabaseMap() => {
        'id': id,
        'user_id': userId,
        'refund_transaction_id': refundTransactionId,
        'original_transaction_id': originalTransactionId,
        'refund_amount': refundAmount,
        'status': status,
        'match_basis': matchBasis,
        'updated_at': updatedAt,
        'deleted': deleted,
      };

  factory TransactionRefundLink.fromMap(Map<String, dynamic> map) =>
      TransactionRefundLink(
        id: map['id'] as String,
        userId: map['user_id'] as String?,
        refundTransactionId: map['refund_transaction_id'] as String,
        originalTransactionId: map['original_transaction_id'] as String,
        refundAmount: (map['refund_amount'] as num).toInt(),
        status: PersonLinkStatuses.normalizeOrFallback(map['status'] as String?),
        matchBasis: map['match_basis'] as String?,
        updatedAt: _normalizeUtc(map['updated_at']),
        deleted: _asBool(map['deleted']),
        syncEnabled: _asBool(map['sync_enabled'], fallback: true),
      );

  TransactionRefundLink copyWith({
    String? userId,
    String? status,
    int? refundAmount,
    String? matchBasis,
    String? updatedAt,
    bool? deleted,
    bool? syncEnabled,
  }) =>
      TransactionRefundLink(
        id: id,
        userId: userId ?? this.userId,
        refundTransactionId: refundTransactionId,
        originalTransactionId: originalTransactionId,
        refundAmount: refundAmount ?? this.refundAmount,
        status: status ?? this.status,
        matchBasis: matchBasis ?? this.matchBasis,
        updatedAt: updatedAt ?? DateTime.now().toUtc().toIso8601String(),
        deleted: deleted ?? this.deleted,
        syncEnabled: syncEnabled ?? this.syncEnabled,
      );
}

class ObligationReminder {
  final String id;
  final String title;
  final String subtitle;
  final String personId;
  final String? debtId;
  final String? groupSplitId;
  final String dueDate;
  final int amountPaise;
  final String direction; // 'collect' | 'pay'
  final int daysOverdue;

  const ObligationReminder({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.personId,
    this.debtId,
    this.groupSplitId,
    required this.dueDate,
    required this.amountPaise,
    required this.direction,
    required this.daysOverdue,
  });

  bool get isOverdue => daysOverdue > 0;
  bool get isDueToday => daysOverdue == 0;
  bool get isDueSoon => daysOverdue < 0 && daysOverdue >= -7;
}

class SimplifiedGroupTransfer {
  final String fromMemberId;
  final String fromName;
  final String toMemberId;
  final String toName;
  final int amountPaise;

  const SimplifiedGroupTransfer({
    required this.fromMemberId,
    required this.fromName,
    required this.toMemberId,
    required this.toName,
    required this.amountPaise,
  });
}
