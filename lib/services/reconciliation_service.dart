import '../models/people_models.dart';
import '../models/transaction_model.dart';
import 'statement_parser.dart';

class ObligationMatchCandidate {
  final TransactionModel transaction;
  final PersonContact person;
  final PersonDebtRecord? debt;
  final GroupExpenseSplit? groupSplit;
  final int suggestedApplyPaise;
  final double confidence;
  final String matchBasis;

  const ObligationMatchCandidate({
    required this.transaction,
    required this.person,
    this.debt,
    this.groupSplit,
    required this.suggestedApplyPaise,
    required this.confidence,
    required this.matchBasis,
  });

  String get idempotencyKey =>
      'reconcile_${transaction.id}_${debt?.id ?? groupSplit?.id ?? 'unknown'}';
}

class RefundMatchCandidate {
  final TransactionModel refundTransaction;
  final TransactionModel originalTransaction;
  final int refundAmountPaise;
  final double confidence;
  final String matchBasis;

  const RefundMatchCandidate({
    required this.refundTransaction,
    required this.originalTransaction,
    required this.refundAmountPaise,
    required this.confidence,
    required this.matchBasis,
  });
}

class ReconciliationService {
  static final RegExp _refundCueRegex = RegExp(
    r'\b(REFUND|REV|REVERSAL|CHARGEBACK|RETURN|CASHBACK REVERSAL)\b',
    caseSensitive: false,
  );

  /// Suggests linking real transactions to open debts or unsettled group splits.
  /// Never auto-settles; requires explicit user confirmation (Blueprint §3.4 #21).
  static List<ObligationMatchCandidate> suggestObligationSettlements({
    required List<TransactionModel> transactions,
    required List<PersonContact> people,
    required List<PersonDebtRecord> debts,
    required List<GroupExpense> groupExpenses,
    required List<GroupExpenseSplit> groupSplits,
    required List<DebtRepayment> repayments,
    required List<TransactionPersonLink> personLinks,
  }) {
    final alreadyLinkedTxIds = repayments
        .where((r) => !r.deleted && r.linkedTransactionId != null)
        .map((r) => r.linkedTransactionId!)
        .toSet();
    final debtLinkedTxIds = debts
        .where((d) => !d.deleted && d.linkedTransactionId != null)
        .map((d) => d.linkedTransactionId!)
        .toSet();

    final peopleById = {for (final p in people.where((p) => !p.deleted)) p.id: p};
    final expenseById = {
      for (final e in groupExpenses.where((e) => !e.deleted)) e.id: e
    };

    final confirmedPersonByTx = <String, Set<String>>{};
    for (final l in personLinks.where((l) => !l.deleted && l.isConfirmed)) {
      confirmedPersonByTx.putIfAbsent(l.transactionId, () => {}).add(l.personId);
    }

    final openDebts = debts.where((d) => !d.deleted && !d.isSettled).toList();
    final openSplits = groupSplits
        .where((s) => !s.deleted && !s.isSelf && !s.isSettled && s.personId != null)
        .toList();

    final candidates = <ObligationMatchCandidate>[];

    for (final tx in transactions) {
      if (tx.deleted ||
          tx.paymentStatus == PaymentStatuses.failed ||
          alreadyLinkedTxIds.contains(tx.id) ||
          debtLinkedTxIds.contains(tx.id)) {
        continue;
      }

      final confirmedPeople = confirmedPersonByTx[tx.id] ?? const <String>{};
      final rawLower = tx.rawDescription.toLowerCase();
      final merchantLower = tx.cleanMerchantName.toLowerCase();

      // 1. Check open personal debts
      ObligationMatchCandidate? best;
      for (final debt in openDebts) {
        final person = peopleById[debt.personId];
        if (person == null) continue;
        // Direction rule: credit settles 'lent' debt; debit settles 'borrowed' debt
        final directionMatches =
            (tx.isCredit && debt.isLent) || (tx.isDebit && !debt.isLent);
        if (!directionMatches) continue;
        if (tx.amount > debt.remainingAmount) continue;

        final isConfirmedPerson = confirmedPeople.contains(person.id);
        final nameMatched = _personMatchesText(person.name, merchantLower, rawLower);
        if (!isConfirmedPerson && !nameMatched) continue;

        final exactAmt = tx.amount == debt.remainingAmount;
        final conf = isConfirmedPerson
            ? (exactAmt ? 0.94 : 0.84)
            : (exactAmt ? 0.78 : 0.65);

        best = ObligationMatchCandidate(
          transaction: tx,
          person: person,
          debt: debt,
          suggestedApplyPaise: tx.amount,
          confidence: conf,
          matchBasis: isConfirmedPerson
              ? 'Confirmed person + ${exactAmt ? 'exact' : 'partial'} amount match'
              : 'Name similarity + ${exactAmt ? 'exact' : 'partial'} amount match',
        );
        break;
      }

      if (best != null) {
        candidates.add(best);
        continue;
      }

      // 2. Check unsettled group splits where 'You' paid and expect member contribution
      if (tx.isCredit) {
        for (final split in openSplits) {
          final exp = expenseById[split.expenseId];
          if (exp == null || !exp.paidByIsSelf) continue;
          final person = peopleById[split.personId!];
          if (person == null) continue;
          if (tx.amount > split.remainingAmount) continue;

          final isConfirmedPerson = confirmedPeople.contains(person.id);
          final nameMatched = _personMatchesText(person.name, merchantLower, rawLower);
          if (!isConfirmedPerson && !nameMatched) continue;

          final exactAmt = tx.amount == split.remainingAmount;
          candidates.add(ObligationMatchCandidate(
            transaction: tx,
            person: person,
            groupSplit: split,
            suggestedApplyPaise: tx.amount,
            confidence: isConfirmedPerson ? (exactAmt ? 0.92 : 0.80) : 0.72,
            matchBasis:
                'Group "${exp.title}" settlement (${exactAmt ? 'exact' : 'partial'})',
          ));
          break;
        }
      }
    }

    candidates.sort((a, b) => b.confidence.compareTo(a.confidence));
    return candidates;
  }

  /// Detects refund/reversal credits and pairs them with prior original debits (Blueprint §3.3 #15).
  static List<RefundMatchCandidate> suggestRefundLinks({
    required List<TransactionModel> transactions,
    required List<TransactionRefundLink> existingLinks,
  }) {
    final handledRefundIds = existingLinks
        .where((l) => !l.deleted)
        .map((l) => l.refundTransactionId)
        .toSet();
    final usedOriginalIds = existingLinks
        .where((l) => !l.deleted && l.isConfirmed)
        .map((l) => l.originalTransactionId)
        .toSet();

    final debits = transactions
        .where((t) =>
            !t.deleted &&
            t.isDebit &&
            t.paymentStatus != PaymentStatuses.failed &&
            t.countsAsPersonalExpense &&
            !usedOriginalIds.contains(t.id))
        .toList();

    final results = <RefundMatchCandidate>[];

    for (final credit in transactions) {
      if (credit.deleted ||
          !credit.isCredit ||
          credit.paymentStatus == PaymentStatuses.failed ||
          handledRefundIds.contains(credit.id)) {
        continue;
      }

      final hasRefundCue = credit.purpose == TransactionPurposes.refund ||
          _refundCueRegex.hasMatch(credit.rawDescription) ||
          _refundCueRegex.hasMatch(credit.cleanMerchantName);
      if (!hasRefundCue) continue;

      final creditDt = DateTime.tryParse(credit.date);
      final creditTokens = _merchantTokens(
          '${credit.cleanMerchantName} ${credit.rawDescription}');

      RefundMatchCandidate? best;
      double bestScore = 0;

      for (final debit in debits) {
        if (credit.amount > debit.amount) continue;
        final debitDt = DateTime.tryParse(debit.date);
        if (creditDt != null && debitDt != null) {
          final diffDays = creditDt.difference(debitDt).inDays;
          if (diffDays < 0 || diffDays > 60) continue;
        }

        final debitTokens = _merchantTokens(
            '${debit.cleanMerchantName} ${debit.rawDescription}');
        final overlap = creditTokens.intersection(debitTokens);
        final exactAmount = credit.amount == debit.amount;
        if (overlap.isEmpty && !exactAmount) continue;

        final score = (overlap.isNotEmpty ? 0.65 : 0.40) +
            (exactAmount ? 0.30 : 0.10);
        if (score > bestScore) {
          bestScore = score;
          best = RefundMatchCandidate(
            refundTransaction: credit,
            originalTransaction: debit,
            refundAmountPaise: credit.amount,
            confidence: score.clamp(0.0, 0.99),
            matchBasis: overlap.isNotEmpty && exactAmount
                ? 'Merchant (${overlap.first}) + exact refund amount'
                : (overlap.isNotEmpty
                    ? 'Merchant (${overlap.first}) partial refund'
                    : 'Exact reversal amount within 60 days'),
          );
        }
      }

      if (best != null) {
        results.add(best);
      }
    }

    results.sort((a, b) => b.confidence.compareTo(a.confidence));
    return results;
  }

  /// Builds local reminder notifications for due/overdue debts (within 7 days or past due).
  static List<ObligationReminder> computeDueReminders({
    required List<PersonDebtRecord> debts,
    required List<PersonContact> people,
    DateTime? now,
    Set<String> dismissedIds = const {},
  }) {
    final today = now ?? DateTime.now();
    final todayDateOnly = DateTime(today.year, today.month, today.day);
    final peopleById = {for (final p in people.where((p) => !p.deleted)) p.id: p};

    final reminders = <ObligationReminder>[];
    for (final debt in debts) {
      if (debt.deleted || debt.isSettled) continue;
      final dueRaw = debt.dueDate?.trim();
      if (dueRaw == null || dueRaw.isEmpty) continue;
      if (dismissedIds.contains(debt.id)) continue;

      final dueIso = IndianDateParser.parseToIso(dueRaw) ?? dueRaw;
      final dueDt = DateTime.tryParse(dueIso);
      if (dueDt == null) continue;

      final dueDateOnly = DateTime(dueDt.year, dueDt.month, dueDt.day);
      final diffDays = todayDateOnly.difference(dueDateOnly).inDays;
      // Only surface overdue or due within the next 7 days
      if (diffDays < -7) continue;

      final personName = peopleById[debt.personId]?.name ?? 'Contact';
      final isLent = debt.isLent;
      reminders.add(ObligationReminder(
        id: debt.id,
        title: isLent
            ? 'Collect ${formatInrPaise(debt.remainingAmount)} from $personName'
            : 'Repay ${formatInrPaise(debt.remainingAmount)} to $personName',
        subtitle: debt.reason ?? (isLent ? 'Loan due' : 'Borrowed due'),
        personId: debt.personId,
        debtId: debt.id,
        dueDate: dueIso,
        amountPaise: debt.remainingAmount,
        direction: isLent ? 'collect' : 'pay',
        daysOverdue: diffDays,
      ));
    }

    reminders.sort((a, b) => b.daysOverdue.compareTo(a.daysOverdue));
    return reminders;
  }

  static bool _personMatchesText(
      String personName, String merchantLower, String rawLower) {
    final cleaned = personName.trim().toLowerCase();
    if (cleaned.length < 3) return false;
    if (merchantLower.contains(cleaned) || rawLower.contains(cleaned)) {
      return true;
    }
    final first = cleaned.split(RegExp(r'\s+')).first;
    return first.length >= 3 &&
        (merchantLower.contains(first) || rawLower.contains(first));
  }

  static Set<String> _merchantTokens(String text) {
    const ignore = {
      'upi',
      'refund',
      'reversal',
      'rev',
      'neft',
      'imps',
      'pos',
      'paytm',
      'phonepe',
      'gpay',
      'icici',
      'hdfc',
      'sbi',
      'axis',
      'india',
      'order',
      'txn',
      'the',
      'and',
    };
    return text
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z\s]'), ' ')
        .split(RegExp(r'\s+'))
        .where((t) => t.length >= 3 && !ignore.contains(t))
        .toSet();
  }
}

