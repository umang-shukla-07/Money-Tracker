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
  final int amount; // integer paise
  final String direction; // 'received' | 'paid'
  final String date; // YYYY-MM-DD
  final String? notes;
  final String updatedAt;
  final bool deleted;
  final bool syncEnabled;

  DebtRepayment({
    required this.id,
    this.userId,
    required this.personId,
    this.debtId,
    this.groupSplitId,
    required this.amount,
    required this.direction,
    required this.date,
    this.notes,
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
        'amount': amount,
        'direction': direction,
        'date': date,
        'notes': notes,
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
        'amount': amount,
        'direction': direction,
        'date': date,
        'notes': notes,
        'updated_at': updatedAt,
        'deleted': deleted,
      };

  factory DebtRepayment.fromMap(Map<String, dynamic> map) => DebtRepayment(
        id: map['id'] as String,
        userId: map['user_id'] as String?,
        personId: map['person_id'] as String,
        debtId: map['debt_id'] as String?,
        groupSplitId: map['group_split_id'] as String?,
        amount: (map['amount'] as num).toInt(),
        direction: map['direction'] as String,
        date: map['date'] as String,
        notes: map['notes'] as String?,
        updatedAt: _normalizeUtc(map['updated_at'],
            fallbackDate: map['date'] as String?),
        deleted: _asBool(map['deleted']),
        syncEnabled: _asBool(map['sync_enabled'], fallback: true),
      );

  DebtRepayment copyWith({
    String? userId,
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
        amount: amount,
        direction: direction,
        date: date,
        notes: notes,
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
  final String updatedAt;
  final bool deleted;
  final bool syncEnabled;

  ExpenseGroup({
    required this.id,
    this.userId,
    required this.name,
    this.description,
    String? updatedAt,
    this.deleted = false,
    this.syncEnabled = true,
  }) : updatedAt = updatedAt ?? DateTime.now().toUtc().toIso8601String();

  Map<String, dynamic> toMap() => {
        'id': id,
        'user_id': userId,
        'name': name,
        'description': description,
        'updated_at': updatedAt,
        'deleted': deleted ? 1 : 0,
        'sync_enabled': syncEnabled ? 1 : 0,
      };

  Map<String, dynamic> toSupabaseMap() => {
        'id': id,
        'user_id': userId,
        'name': name,
        'description': description,
        'updated_at': updatedAt,
        'deleted': deleted,
      };

  factory ExpenseGroup.fromMap(Map<String, dynamic> map) => ExpenseGroup(
        id: map['id'] as String,
        userId: map['user_id'] as String?,
        name: map['name'] as String,
        description: map['description'] as String?,
        updatedAt: _normalizeUtc(map['updated_at']),
        deleted: _asBool(map['deleted']),
        syncEnabled: _asBool(map['sync_enabled'], fallback: true),
      );

  ExpenseGroup copyWith({
    String? userId,
    String? name,
    String? description,
    String? updatedAt,
    bool? deleted,
    bool? syncEnabled,
  }) =>
      ExpenseGroup(
        id: id,
        userId: userId ?? this.userId,
        name: name ?? this.name,
        description: description ?? this.description,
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
