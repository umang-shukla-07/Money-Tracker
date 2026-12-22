import 'dart:math' as math;
import 'package:intl/intl.dart';
import '../models/people_models.dart';
import '../models/transaction_model.dart';
import 'people_ledger_service.dart';
import 'person_identity_service.dart';
import 'reconciliation_service.dart';

class QueryResult {
  final String answer;
  final double? totalAmount;
  final List<TransactionModel> matchedTransactions;
  final List<PersonContact> matchedPeople;
  final List<ExpenseGroup> matchedGroups;
  final String intent;
  final Map<String, dynamic> verifiedMetrics;
  final String? verifiedContextPrompt;
  final bool needsAiInterpretation;

  const QueryResult({
    required this.answer,
    this.totalAmount,
    this.matchedTransactions = const [],
    this.matchedPeople = const [],
    this.matchedGroups = const [],
    this.intent = 'general',
    this.verifiedMetrics = const {},
    this.verifiedContextPrompt,
    this.needsAiInterpretation = false,
  });

  QueryResult copyWith({
    String? answer,
    double? totalAmount,
    List<TransactionModel>? matchedTransactions,
    List<PersonContact>? matchedPeople,
    List<ExpenseGroup>? matchedGroups,
    String? intent,
    Map<String, dynamic>? verifiedMetrics,
    String? verifiedContextPrompt,
    bool? needsAiInterpretation,
  }) {
    return QueryResult(
      answer: answer ?? this.answer,
      totalAmount: totalAmount ?? this.totalAmount,
      matchedTransactions: matchedTransactions ?? this.matchedTransactions,
      matchedPeople: matchedPeople ?? this.matchedPeople,
      matchedGroups: matchedGroups ?? this.matchedGroups,
      intent: intent ?? this.intent,
      verifiedMetrics: verifiedMetrics ?? this.verifiedMetrics,
      verifiedContextPrompt:
          verifiedContextPrompt ?? this.verifiedContextPrompt,
      needsAiInterpretation:
          needsAiInterpretation ?? this.needsAiInterpretation,
    );
  }
}

class _DateWindow {
  final String label;
  final String startIso; // inclusive YYYY-MM-DD
  final String endIso; // inclusive YYYY-MM-DD

  const _DateWindow({
    required this.label,
    required this.startIso,
    required this.endIso,
  });

  bool contains(String dateIso) =>
      dateIso.compareTo(startIso) >= 0 && dateIso.compareTo(endIso) <= 0;
}

class _AmountFilter {
  final int? minPaise;
  final int? maxPaise;
  final String label;

  const _AmountFilter({
    this.minPaise,
    this.maxPaise,
    required this.label,
  });

  bool matches(int paise) {
    if (minPaise != null && paise < minPaise!) return false;
    if (maxPaise != null && paise > maxPaise!) return false;
    return true;
  }
}

class QueryEngine {
  static final NumberFormat _inr = NumberFormat.currency(
    locale: 'en_IN',
    symbol: '₹',
    decimalDigits: 2,
  );

  static const Map<String, int> _monthMap = {
    'january': 1,
    'jan': 1,
    'february': 2,
    'feb': 2,
    'march': 3,
    'mar': 3,
    'april': 4,
    'apr': 4,
    'may': 5,
    'june': 6,
    'jun': 6,
    'july': 7,
    'jul': 7,
    'august': 8,
    'aug': 8,
    'september': 9,
    'sept': 9,
    'sep': 9,
    'october': 10,
    'oct': 10,
    'november': 11,
    'nov': 11,
    'december': 12,
    'dec': 12,
  };

  /// Executes deterministic financial investigation & natural language retrieval
  /// over all local ledgers (transactions, people, debts, repayments, groups, refunds).
  static QueryResult executeQuery(
    String query,
    List<TransactionModel> transactions, {
    List<PersonContact> people = const [],
    List<PersonIdentifier> personIdentifiers = const [],
    List<TransactionPersonLink> transactionPersonLinks = const [],
    List<PersonDebtRecord> personDebts = const [],
    List<DebtRepayment> debtRepayments = const [],
    List<ExpenseGroup> expenseGroups = const [],
    List<GroupMember> groupMembers = const [],
    List<GroupExpense> groupExpenses = const [],
    List<GroupExpenseSplit> groupSplits = const [],
    List<TransactionRefundLink> refundLinks = const [],
    DateTime? nowOverride,
  }) {
    if (query.trim().isEmpty) {
      return const QueryResult(
        answer: 'Please enter a question about your finances.',
        intent: 'empty',
      );
    }

    final q = query.toLowerCase().trim();
    final now = nowOverride ?? DateTime.now();
    final allNonDeleted = transactions.where((t) => !t.deleted).toList()
      ..sort((a, b) => b.date.compareTo(a.date));
    final activeTxns = allNonDeleted
        .where((t) => t.paymentStatus != PaymentStatuses.failed)
        .toList();

    final dateWindow = _extractDateFilter(q, now, allNonDeleted);
    final amountFilter = _extractAmountFilter(q);

    // ------------------------------------------------------------------
    // D1. Investigation: Potential Duplicates
    // ------------------------------------------------------------------
    if (_hasAny(q, ['duplicate', 'charged twice', 'double charge'])) {
      return _investigateDuplicates(activeTxns);
    }

    // ------------------------------------------------------------------
    // D2. Investigation: Unmatched Refunds / Reversals
    // ------------------------------------------------------------------
    if ((q.contains('refund') &&
            _hasAny(q, [
              'unmatched',
              'not matched',
              'pending',
              'link',
              'missing',
              'find',
              'show',
            ])) ||
        q.contains('reversal')) {
      return _investigateUnmatchedRefunds(allNonDeleted, refundLinks);
    }

    // ------------------------------------------------------------------
    // D3. Investigation: Uncategorized / Needs Review / Failed Payments
    // ------------------------------------------------------------------
    if (_hasAny(q, [
          'no category',
          'uncategorized',
          'uncategorised',
          'needs review',
          'review queue',
        ]) ||
        (q.contains('failed') &&
            _hasAny(q, ['payment', 'transaction', 'txn', 'show', 'find']))) {
      return _investigateFlaggedOrUncategorized(q, allNonDeleted);
    }

    // ------------------------------------------------------------------
    // E. Accounting & Balance Explanations (Blueprint §4.8)
    // ------------------------------------------------------------------
    if (_isAccountingExplanationQuery(q)) {
      return _explainAccountingGap(
        transactions: transactions,
        groupExpenses: groupExpenses,
        groupSplits: groupSplits,
        refundLinks: refundLinks,
      );
    }

    // ------------------------------------------------------------------
    // C. Group Expense Intelligence
    // ------------------------------------------------------------------
    final matchedGroups = _findMatchedGroups(q, expenseGroups);
    if (matchedGroups.isNotEmpty || _isGroupQuery(q)) {
      return _answerGroupQuery(
        q: q,
        matchedGroups: matchedGroups,
        expenseGroups: expenseGroups,
        groupMembers: groupMembers,
        groupExpenses: groupExpenses,
        groupSplits: groupSplits,
        transactions: activeTxns,
      );
    }

    // ------------------------------------------------------------------
    // B. People & Lending Intelligence
    // ------------------------------------------------------------------
    final matchedPeople = _findMatchedPeople(q, people);
    if (matchedPeople.isNotEmpty || _isPeopleSummaryQuery(q)) {
      return _answerPeopleQuery(
        q: q,
        matchedPeople: matchedPeople,
        dateWindow: dateWindow,
        people: people,
        personIdentifiers: personIdentifiers,
        transactionPersonLinks: transactionPersonLinks,
        personDebts: personDebts,
        debtRepayments: debtRepayments,
        groupMembers: groupMembers,
        groupExpenses: groupExpenses,
        groupSplits: groupSplits,
        transactions: activeTxns,
      );
    }

    // ------------------------------------------------------------------
    // A1. Spending Change / Month-over-Month Investigation
    // ------------------------------------------------------------------
    if (_isSpendingChangeQuery(q)) {
      return _analyzeMonthOverMonthChange(activeTxns, now);
    }

    // ------------------------------------------------------------------
    // A2. Unusual / Outlier Spending Investigation
    // ------------------------------------------------------------------
    if (_hasAny(q, ['unusual', 'outlier', 'anomaly', 'spike', 'unexpected'])) {
      return _analyzeUnusualTransactions(activeTxns);
    }

    // ------------------------------------------------------------------
    // A3. Small-Purchase Frequency Investigation
    // ------------------------------------------------------------------
    if (_hasAny(q, [
      'small purchase',
      'small payment',
      'small expense',
      'micro',
      'impulse',
      'frequent',
    ])) {
      return _analyzeSmallPurchases(activeTxns, now);
    }

    // ------------------------------------------------------------------
    // D4. Structured Natural-Language Transaction Search (amount/date filters)
    // ------------------------------------------------------------------
    if (amountFilter != null ||
        (dateWindow != null &&
            _hasAny(q, [
              'find',
              'show',
              'list',
              'payment',
              'paid',
              'spent',
              'received',
              'around',
              'transaction',
            ]))) {
      return _structuredTransactionSearch(
        originalQuery: query,
        q: q,
        transactions: activeTxns,
        dateWindow: dateWindow,
        amountFilter: amountFilter,
      );
    }

    // ------------------------------------------------------------------
    // Legacy / Core Offline Fast Paths (Salary, Dining, SIP, Bills, UPI, Net)
    // ------------------------------------------------------------------
    if (q.contains('salary') || q.contains('payroll')) {
      final salaryTxns = activeTxns
          .where((t) =>
              t.countsAsPersonalIncome &&
              !t.cleanMerchantName.toLowerCase().contains('refund') &&
              !t.rawDescription.toLowerCase().contains('refund') &&
              (t.categoryName.toLowerCase().contains('salary') ||
                  t.cleanMerchantName.toLowerCase().contains('salary') ||
                  t.rawDescription.toLowerCase().contains('salary') ||
                  t.rawDescription.toLowerCase().contains('payroll')))
          .toList();

      if (salaryTxns.isEmpty) {
        return const QueryResult(
          answer: 'No salary credit was found in the recorded transactions.',
          intent: 'salary',
        );
      }

      final total = salaryTxns.fold<int>(0, (sum, t) => sum + t.amount) / 100.0;
      final latest = salaryTxns.first;
      return QueryResult(
        answer:
            'Yes! You received ${_inr.format(total)} in salary credits. Latest was ${_inr.format(latest.amountRupees)} from ${latest.cleanMerchantName} on ${latest.date}.',
        totalAmount: total,
        matchedTransactions: salaryTxns,
        intent: 'salary',
      );
    }

    if (q.contains('dining') ||
        q.contains('food') ||
        q.contains('coffee') ||
        q.contains('swiggy') ||
        q.contains('starbucks')) {
      final diningTxns = activeTxns
          .where((t) =>
              t.countsAsPersonalExpense &&
              (t.categoryName == 'Food & Dining' ||
                  t.cleanMerchantName.toLowerCase().contains('swiggy') ||
                  t.cleanMerchantName.toLowerCase().contains('zomato') ||
                  t.cleanMerchantName.toLowerCase().contains('starbucks')))
          .toList();

      if (diningTxns.isEmpty) {
        return const QueryResult(
          answer: 'No dining or coffee expenses found for this period.',
          intent: 'dining',
        );
      }

      final total = diningTxns.fold<int>(0, (sum, t) => sum + t.amount) / 100.0;
      final summary = diningTxns
          .take(3)
          .map((t) =>
              '${t.cleanMerchantName}: ${_inr.format(t.amountRupees)} on ${t.date}')
          .join(', ');

      return QueryResult(
        answer:
            'You spent ${_inr.format(total)} on Food & Dining across ${diningTxns.length} transactions ($summary).',
        totalAmount: total,
        matchedTransactions: diningTxns,
        intent: 'dining',
      );
    }

    if (q.contains('sip') ||
        q.contains('invest') ||
        q.contains('zerodha') ||
        q.contains('mutual fund') ||
        q.contains('groww')) {
      final sipTxns = activeTxns
          .where((t) =>
              t.countsAsPersonalExpense &&
              (t.categoryName == 'Investments & SIP' ||
                  t.cleanMerchantName.toLowerCase().contains('zerodha') ||
                  t.cleanMerchantName.toLowerCase().contains('sip') ||
                  t.cleanMerchantName.toLowerCase().contains('mutual fund')))
          .toList();

      if (sipTxns.isEmpty) {
        return const QueryResult(
          answer: 'No investment or SIP transactions found.',
          intent: 'sip',
        );
      }

      final total = sipTxns.fold<int>(0, (sum, t) => sum + t.amount) / 100.0;
      return QueryResult(
        answer:
            'You invested ${_inr.format(total)} in Mutual Funds & SIPs across ${sipTxns.length} transactions.',
        totalAmount: total,
        matchedTransactions: sipTxns,
        intent: 'sip',
      );
    }

    if (q.contains('electricity') ||
        q.contains('bescom') ||
        q.contains('bill') ||
        q.contains('utility') ||
        q.contains('airtel')) {
      final billTxns = activeTxns
          .where((t) =>
              t.countsAsPersonalExpense &&
              (t.categoryName == 'Bills & Utilities' ||
                  t.cleanMerchantName.toLowerCase().contains('bescom') ||
                  t.cleanMerchantName.toLowerCase().contains('electricity') ||
                  t.cleanMerchantName.toLowerCase().contains('billdesk') ||
                  t.cleanMerchantName.toLowerCase().contains('airtel')))
          .toList();

      if (billTxns.isEmpty) {
        return const QueryResult(
          answer: 'No utility or bill payments found.',
          intent: 'utility',
        );
      }

      final total = billTxns.fold<int>(0, (sum, t) => sum + t.amount) / 100.0;
      return QueryResult(
        answer:
            'Your utility bill payments total ${_inr.format(total)} across ${billTxns.length} bills.',
        totalAmount: total,
        matchedTransactions: billTxns,
        intent: 'utility',
      );
    }

    if (q.contains('upi')) {
      final upiTxns = activeTxns
          .where((t) =>
              t.rawDescription.toUpperCase().contains('UPI') ||
              t.cleanMerchantName.toUpperCase().contains('UPI'))
          .toList();

      if (upiTxns.isEmpty) {
        return const QueryResult(
          answer: 'No UPI transactions found.',
          intent: 'upi',
        );
      }

      final total = upiTxns.fold<int>(0, (sum, t) => sum + t.amount) / 100.0;
      return QueryResult(
        answer:
            'Found ${upiTxns.length} UPI transactions totaling ${_inr.format(total)}.',
        totalAmount: total,
        matchedTransactions: upiTxns,
        intent: 'upi',
      );
    }

    if (q.contains('saving') ||
        q.contains('cashflow') ||
        q.contains('balance') ||
        q.contains('net')) {
      final summary = PeopleLedgerService.computePersonalAccounting(
        transactions: transactions,
        groupExpenses: groupExpenses,
        groupSplits: groupSplits,
        refundLinks: refundLinks,
      );
      final income = summary.personalIncomeRupees;
      final expense = summary.personalExpenseRupees;
      final net = summary.netPersonalSavingsRupees;
      final rate = summary.savingsRatePercent;

      return QueryResult(
        answer:
            'Your net cashflow is ${_inr.format(net)} with an overall savings rate of ${rate.toStringAsFixed(1)}% (Total Income: ${_inr.format(income)}, Total Expense: ${_inr.format(expense)}).',
        totalAmount: net,
        matchedTransactions: activeTxns,
        intent: 'cashflow_summary',
      );
    }

    // ------------------------------------------------------------------
    // General merchant / category / notes / reference substring search
    // ------------------------------------------------------------------
    final matches = activeTxns
        .where((t) =>
            t.cleanMerchantName.toLowerCase().contains(q) ||
            t.categoryName.toLowerCase().contains(q) ||
            t.rawDescription.toLowerCase().contains(q) ||
            (t.notes?.toLowerCase().contains(q) ?? false) ||
            (t.bankReference?.toLowerCase().contains(q) ?? false))
        .toList();

    if (matches.isNotEmpty) {
      final total = matches.fold<int>(0, (sum, t) => sum + t.amount) / 100.0;
      return QueryResult(
        answer:
            'Found ${matches.length} transactions matching "$query" totaling ${_inr.format(total)}.',
        totalAmount: total,
        matchedTransactions: matches,
        intent: 'general_search',
      );
    }

    // Verified baseline context for optional Gemini interpretation on open-ended queries
    final summary = PeopleLedgerService.computePersonalAccounting(
      transactions: transactions,
      groupExpenses: groupExpenses,
      groupSplits: groupSplits,
      refundLinks: refundLinks,
    );
    final recentSlice = activeTxns.take(10).toList();
    final ctx = StringBuffer()
      ..writeln(
          'Verified Personal Accounting: Income=${_inr.format(summary.personalIncomeRupees)}, Expense=${_inr.format(summary.personalExpenseRupees)}, Net=${_inr.format(summary.netPersonalSavingsRupees)}')
      ..writeln(
          'Non-Personal Outflows Excluded: LoansGiven=${_inr.format(summary.loansGivenPaise / 100.0)}, RecoverableGroup=${_inr.format(summary.sharedRecoverableOutflowPaise / 100.0)}, Refunds=${_inr.format(summary.refundsReceivedPaise / 100.0)}, FailedCount=${summary.failedCount}');
    if (recentSlice.isNotEmpty) {
      ctx.writeln('Verified Recent Matching Context (up to 10):');
      for (final t in recentSlice) {
        ctx.writeln(
            '- ${t.date} | ${t.cleanMerchantName} | ${t.formattedAmount} | ${t.categoryName} | purpose=${t.purpose}');
      }
    }

    return QueryResult(
      answer:
          'I couldn\'t find any transactions related to "$query". Try asking who owes you, why spending changed this month, unmatched refunds, group settlements, or searching by amount/merchant.',
      intent: 'unknown',
      verifiedMetrics: {
        'personalIncomePaise': summary.personalIncomePaise,
        'personalExpensePaise': summary.personalExpensePaise,
        'netPersonalSavingsPaise': summary.netPersonalSavingsPaise,
      },
      verifiedContextPrompt: ctx.toString(),
      needsAiInterpretation: activeTxns.isNotEmpty,
    );
  }

  // =====================================================================
  // Capability A: Hidden Patterns, Period Deltas & Anomalies
  // =====================================================================

  static QueryResult _analyzeMonthOverMonthChange(
    List<TransactionModel> activeTxns,
    DateTime now,
  ) {
    final personalDebits =
        activeTxns.where((t) => t.countsAsPersonalExpense).toList();
    if (personalDebits.isEmpty) {
      return const QueryResult(
        answer: 'No personal expense transactions available to compare months.',
        intent: 'spending_change',
      );
    }

    final months = personalDebits
        .map((t) => t.date.length >= 7 ? t.date.substring(0, 7) : '')
        .where((m) => m.length == 7)
        .toSet()
        .toList()
      ..sort();

    if (months.length < 2) {
      final onlyMonth = months.isEmpty ? 'current period' : months.first;
      final totalPaise = personalDebits.fold<int>(0, (s, t) => s + t.amount);
      return QueryResult(
        answer:
            'Only one month ($onlyMonth) of spending data exists (${_inr.format(totalPaise / 100.0)} across ${personalDebits.length} expenses). Import an older month to compare month-over-month changes.',
        totalAmount: totalPaise / 100.0,
        matchedTransactions: personalDebits.take(5).toList(),
        intent: 'spending_change',
      );
    }

    final currentYm = months.last;
    final previousYm = months[months.length - 2];

    final currTxns =
        personalDebits.where((t) => t.date.startsWith(currentYm)).toList();
    final prevTxns =
        personalDebits.where((t) => t.date.startsWith(previousYm)).toList();

    final currTotal = currTxns.fold<int>(0, (s, t) => s + t.amount);
    final prevTotal = prevTxns.fold<int>(0, (s, t) => s + t.amount);
    final delta = currTotal - prevTotal;

    final catCurr = <String, int>{};
    final catPrev = <String, int>{};
    for (final t in currTxns) {
      catCurr[t.categoryName] = (catCurr[t.categoryName] ?? 0) + t.amount;
    }
    for (final t in prevTxns) {
      catPrev[t.categoryName] = (catPrev[t.categoryName] ?? 0) + t.amount;
    }

    final allCats = {...catCurr.keys, ...catPrev.keys};
    final catDeltas = allCats
        .map((c) => (
              name: c,
              delta: (catCurr[c] ?? 0) - (catPrev[c] ?? 0),
              curr: catCurr[c] ?? 0,
            ))
        .where((e) => e.delta != 0)
        .toList()
      ..sort((a, b) =>
          delta >= 0 ? b.delta.compareTo(a.delta) : a.delta.compareTo(b.delta));

    final merchCurr = <String, int>{};
    final merchPrev = <String, int>{};
    for (final t in currTxns) {
      merchCurr[t.cleanMerchantName] =
          (merchCurr[t.cleanMerchantName] ?? 0) + t.amount;
    }
    for (final t in prevTxns) {
      merchPrev[t.cleanMerchantName] =
          (merchPrev[t.cleanMerchantName] ?? 0) + t.amount;
    }
    final allMerch = {...merchCurr.keys, ...merchPrev.keys};
    final merchDeltas = allMerch
        .map((m) => (
              name: m,
              delta: (merchCurr[m] ?? 0) - (merchPrev[m] ?? 0),
            ))
        .where((e) => e.delta != 0)
        .toList()
      ..sort((a, b) =>
          delta >= 0 ? b.delta.compareTo(a.delta) : a.delta.compareTo(b.delta));

    final topContributors = [...currTxns]
      ..sort((a, b) => b.amount.compareTo(a.amount));
    final top3Txns = topContributors.take(3).toList();

    final verb = delta >= 0 ? 'increased' : 'decreased';
    final signDelta = delta >= 0 ? '+' : '-';
    final absDeltaStr = _inr.format(delta.abs() / 100.0);
    final catSummary = catDeltas
        .take(3)
        .map((c) =>
            '${c.name} (${c.delta >= 0 ? '+' : '-'}${_inr.format(c.delta.abs() / 100.0)})')
        .join(', ');
    final merchSummary = merchDeltas
        .take(3)
        .map((m) =>
            '${m.name} (${m.delta >= 0 ? '+' : '-'}${_inr.format(m.delta.abs() / 100.0)})')
        .join(', ');

    final buf = StringBuffer()
      ..writeln(
          'Personal expenses $verb by $signDelta$absDeltaStr from $previousYm (${_inr.format(prevTotal / 100.0)}) to $currentYm (${_inr.format(currTotal / 100.0)}).');
    if (catSummary.isNotEmpty) {
      buf.writeln('Top category drivers: $catSummary.');
    }
    if (merchSummary.isNotEmpty) {
      buf.writeln('Top merchant changes: $merchSummary.');
    }

    return QueryResult(
      answer: buf.toString().trim(),
      totalAmount: delta / 100.0,
      matchedTransactions: top3Txns,
      intent: 'spending_change',
      verifiedMetrics: {
        'currentMonth': currentYm,
        'previousMonth': previousYm,
        'currentTotalPaise': currTotal,
        'previousTotalPaise': prevTotal,
        'deltaPaise': delta,
      },
      verifiedContextPrompt:
          'Verified Month Comparison ($previousYm -> $currentYm):\n$buf',
      needsAiInterpretation: true,
    );
  }

  static QueryResult _analyzeUnusualTransactions(
      List<TransactionModel> activeTxns) {
    final debits = activeTxns.where((t) => t.countsAsPersonalExpense).toList();
    if (debits.length < 3) {
      return QueryResult(
        answer:
            'Need at least 3 personal expense entries to detect unusual outliers accurately.',
        matchedTransactions: debits,
        intent: 'anomaly_detection',
      );
    }

    final sortedAmounts = debits.map((t) => t.amount).toList()..sort();
    final median = sortedAmounts[sortedAmounts.length ~/ 2];
    final avg =
        (sortedAmounts.fold<int>(0, (s, a) => s + a) / debits.length).round();
    final threshold = math.max((median * 2.0).round(), (avg * 1.6).round());

    final outliers = debits.where((t) => t.amount >= threshold).toList()
      ..sort((a, b) => b.amount.compareTo(a.amount));

    if (outliers.isEmpty) {
      return QueryResult(
        answer:
            'No unusually large spikes detected. Your personal expenses stay close to your typical median of ${_inr.format(median / 100.0)}.',
        totalAmount: 0,
        intent: 'anomaly_detection',
      );
    }

    final totalOutlier = outliers.fold<int>(0, (s, t) => s + t.amount);
    final preview = outliers
        .take(3)
        .map((t) =>
            '${t.cleanMerchantName} (${_inr.format(t.amountRupees)} on ${t.date})')
        .join(', ');

    final msg =
        'Found ${outliers.length} unusually large expense(s) above ${_inr.format(threshold / 100.0)} (vs median ${_inr.format(median / 100.0)}), totaling ${_inr.format(totalOutlier / 100.0)}: $preview.';

    return QueryResult(
      answer: msg,
      totalAmount: totalOutlier / 100.0,
      matchedTransactions: outliers,
      intent: 'anomaly_detection',
      verifiedMetrics: {
        'medianPaise': median,
        'thresholdPaise': threshold,
        'outlierCount': outliers.length,
        'outlierTotalPaise': totalOutlier,
      },
      verifiedContextPrompt: msg,
      needsAiInterpretation: true,
    );
  }

  static QueryResult _analyzeSmallPurchases(
    List<TransactionModel> activeTxns,
    DateTime now,
  ) {
    final debits = activeTxns.where((t) => t.countsAsPersonalExpense).toList();
    if (debits.isEmpty) {
      return const QueryResult(
        answer: 'No personal expenses recorded yet.',
        intent: 'small_purchases',
      );
    }

    const thresholdPaise = 50000; // ₹500
    final small = debits.where((t) => t.amount <= thresholdPaise).toList();
    if (small.isEmpty) {
      return const QueryResult(
        answer: 'You have no small purchases (≤ ₹500) in your history.',
        totalAmount: 0,
        intent: 'small_purchases',
      );
    }

    final smallTotal = small.fold<int>(0, (s, t) => s + t.amount);
    final allTotal = debits.fold<int>(0, (s, t) => s + t.amount);
    final pct = allTotal > 0 ? (smallTotal * 100.0 / allTotal) : 0.0;

    final merchCounts = <String, int>{};
    for (final t in small) {
      merchCounts[t.cleanMerchantName] =
          (merchCounts[t.cleanMerchantName] ?? 0) + 1;
    }
    final topMerch = merchCounts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final topMerchText =
        topMerch.take(3).map((e) => '${e.key} (${e.value}x)').join(', ');

    final msg =
        '${small.length} of ${debits.length} personal expenses are ≤ ₹500, totaling ${_inr.format(smallTotal / 100.0)} (${pct.toStringAsFixed(1)}% of personal spending). Most frequent: $topMerchText.';

    return QueryResult(
      answer: msg,
      totalAmount: smallTotal / 100.0,
      matchedTransactions: small.take(6).toList(),
      intent: 'small_purchases',
      verifiedMetrics: {
        'smallCount': small.length,
        'totalExpenseCount': debits.length,
        'smallTotalPaise': smallTotal,
      },
      verifiedContextPrompt: msg,
      needsAiInterpretation: true,
    );
  }

  // =====================================================================
  // Capability B: People & Lending Intelligence
  // =====================================================================

  static QueryResult _answerPeopleQuery({
    required String q,
    required List<PersonContact> matchedPeople,
    required _DateWindow? dateWindow,
    required List<PersonContact> people,
    required List<PersonIdentifier> personIdentifiers,
    required List<TransactionPersonLink> transactionPersonLinks,
    required List<PersonDebtRecord> personDebts,
    required List<DebtRepayment> debtRepayments,
    required List<GroupMember> groupMembers,
    required List<GroupExpense> groupExpenses,
    required List<GroupExpenseSplit> groupSplits,
    required List<TransactionModel> transactions,
  }) {
    final summary = PeopleLedgerService.computeSummary(
      people: people,
      debts: personDebts,
      repayments: debtRepayments,
      members: groupMembers,
      expenses: groupExpenses,
      splits: groupSplits,
    );

    if (matchedPeople.isEmpty) {
      final debtors = summary.personSummaries
          .where((p) => p.totalTheyOweYou > 0)
          .toList()
        ..sort((a, b) => b.totalTheyOweYou.compareTo(a.totalTheyOweYou));
      final creditors = summary.personSummaries
          .where((p) => p.totalYouOweThem > 0)
          .toList()
        ..sort((a, b) => b.totalYouOweThem.compareTo(a.totalYouOweThem));
      final reminders = ReconciliationService.computeDueReminders(
        people: people,
        debts: personDebts,
      );

      if (_hasAny(q, ['owe me', 'owes me', 'collect', 'reminder', 'overdue'])) {
        if (debtors.isEmpty) {
          return const QueryResult(
            answer:
                'Nobody currently owes you any pending lending or split balance.',
            totalAmount: 0,
            intent: 'people_balance',
          );
        }
        final parts = debtors
            .map((d) =>
                '${d.person.name}: ${_inr.format(d.totalTheyOweYou / 100.0)} (Lent rem ${_inr.format(d.lentRemaining / 100.0)}, Group ${_inr.format(d.groupOwedToYou / 100.0)})')
            .join('; ');
        final overdueNote = reminders.isNotEmpty
            ? ' ${reminders.length} reminder(s) active (earliest due ${reminders.first.dueDate}).'
            : '';
        return QueryResult(
          answer:
              'People owe you ${_inr.format(summary.totalPeopleOweYou / 100.0)} total: $parts.$overdueNote',
          totalAmount: summary.totalPeopleOweYou / 100.0,
          matchedPeople: debtors.map((d) => d.person).toList(),
          intent: 'people_balance',
        );
      }

      if (creditors.isEmpty && debtors.isEmpty) {
        return const QueryResult(
          answer:
              'No active lending, borrowing, or group balances with people.',
          totalAmount: 0,
          intent: 'people_balance',
        );
      }

      return QueryResult(
        answer:
            'People owe you ${_inr.format(summary.totalPeopleOweYou / 100.0)} and you owe others ${_inr.format(summary.totalYouOweOthers / 100.0)} (Net: ${_inr.format(summary.netBalance / 100.0)}).',
        totalAmount: summary.netBalance / 100.0,
        matchedPeople: summary.personSummaries.map((p) => p.person).toList(),
        intent: 'people_balance',
      );
    }

    // Specific person query
    final person = matchedPeople.first;
    final pSummary = summary.personSummaries
        .where((s) => s.person.id == person.id)
        .firstOrNull;
    final report = PersonIdentityService.buildPersonReport(
      person: person,
      identifiers: personIdentifiers,
      links: transactionPersonLinks,
      transactions: transactions,
      debts: personDebts,
      repayments: debtRepayments,
      groupExpenses: groupExpenses,
      groupSplits: groupSplits,
      startDate: dateWindow?.startIso,
      endDate: dateWindow?.endIso,
    );

    final confirmedTxns = <TransactionModel>[
      ...report.receivedTransactions,
      ...report.sentTransactions,
    ]..sort((a, b) => b.date.compareTo(a.date));

    final filteredRepayments = debtRepayments.where((r) {
      if (r.deleted || r.personId != person.id) return false;
      if (dateWindow != null && !dateWindow.contains(r.date)) return false;
      return true;
    }).toList();

    if (dateWindow != null ||
        _hasAny(q, ['show', 'history', 'transaction', 'transfer'])) {
      final scopeLabel = dateWindow != null ? ' in ${dateWindow.label}' : '';
      final receivedRepay = filteredRepayments
          .where((r) => r.direction == 'received')
          .fold<int>(0, (s, r) => s + r.amount);
      if (confirmedTxns.isEmpty && filteredRepayments.isEmpty) {
        return QueryResult(
          answer:
              'No confirmed transactions or repayments found for ${person.name}$scopeLabel.',
          matchedPeople: [person],
          intent: 'people_history',
        );
      }
      final netRemaining = pSummary?.netOwedToYou ?? 0;
      return QueryResult(
        answer:
            'For ${person.name}$scopeLabel: ${confirmedTxns.length} confirmed bank transaction(s) (Received ${_inr.format(report.totalReceivedPaise / 100.0)}, Sent ${_inr.format(report.totalSentPaise / 100.0)}) and ${filteredRepayments.length} recorded repayment(s) (${_inr.format(receivedRepay / 100.0)} returned). Current net balance: ${_inr.format(netRemaining.abs() / 100.0)} ${netRemaining >= 0 ? 'owed to you' : 'you owe'}.',
        totalAmount:
            (report.totalReceivedPaise + report.totalSentPaise) / 100.0,
        matchedTransactions: confirmedTxns,
        matchedPeople: [person],
        intent: 'people_history',
      );
    }

    final lent = pSummary?.lentTotal ?? 0;
    final returned = pSummary?.lentReturned ?? 0;
    final lentRem = pSummary?.lentRemaining ?? 0;
    final borrowed = pSummary?.borrowedTotal ?? 0;
    final borrowedRepaid = pSummary?.borrowedRepaid ?? 0;
    final groupOwed = pSummary?.groupOwedToYou ?? 0;
    final groupYouOwe = pSummary?.groupYouOweThem ?? 0;

    return QueryResult(
      answer:
          '${person.name}: Lent ${_inr.format(lent / 100.0)}, Returned ${_inr.format(returned / 100.0)}, Lent remaining ${_inr.format(lentRem / 100.0)}. Borrowed ${_inr.format(borrowed / 100.0)} (Repaid ${_inr.format(borrowedRepaid / 100.0)}). Group net: ${_inr.format((groupOwed - groupYouOwe).abs() / 100.0)} ${groupOwed >= groupYouOwe ? 'they owe you' : 'you owe'}. Confirmed transfers: Received ${_inr.format(report.totalReceivedPaise / 100.0)}, Sent ${_inr.format(report.totalSentPaise / 100.0)}.',
      totalAmount: (lentRem +
              groupOwed -
              (pSummary?.borrowedRemaining ?? 0) -
              groupYouOwe) /
          100.0,
      matchedTransactions: confirmedTxns,
      matchedPeople: [person],
      intent: 'people_balance',
    );
  }

  // =====================================================================
  // Capability C: Group Expense Intelligence
  // =====================================================================

  static QueryResult _answerGroupQuery({
    required String q,
    required List<ExpenseGroup> matchedGroups,
    required List<ExpenseGroup> expenseGroups,
    required List<GroupMember> groupMembers,
    required List<GroupExpense> groupExpenses,
    required List<GroupExpenseSplit> groupSplits,
    required List<TransactionModel> transactions,
  }) {
    final activeGroups = expenseGroups.where((g) => !g.deleted).toList();
    if (activeGroups.isEmpty) {
      return const QueryResult(
        answer: 'No expense groups have been created yet.',
        intent: 'group_summary',
      );
    }

    final targets = matchedGroups.isNotEmpty ? matchedGroups : activeGroups;
    final lines = <String>[];
    final linkedTxns = <TransactionModel>[];
    int totalGroupSpendPaise = 0;

    for (final group in targets) {
      final members = groupMembers
          .where((m) => !m.deleted && m.groupId == group.id)
          .toList();
      final expenses = groupExpenses
          .where((e) => !e.deleted && e.groupId == group.id)
          .toList();
      final splits = groupSplits
          .where((s) => !s.deleted && s.groupId == group.id)
          .toList();

      final groupTotal = expenses.fold<int>(0, (s, e) => s + e.totalAmount);
      totalGroupSpendPaise += groupTotal;

      int selfSharePaise = 0;
      int unsettledCount = 0;
      final unsettledNames = <String>[];
      for (final split in splits) {
        if (split.isSelf) {
          selfSharePaise += split.shareAmount;
        }
        final exp = expenses.where((e) => e.id == split.expenseId).firstOrNull;
        if (exp != null &&
            split.memberId != exp.paidByMemberId &&
            split.remainingAmount > 0) {
          unsettledCount++;
          if (!unsettledNames.contains(split.memberName)) {
            unsettledNames.add(split.memberName);
          }
        }
      }

      final transfers = PeopleLedgerService.computeGroupDebtSimplification(
        members: members,
        expenses: expenses,
        splits: splits,
      );

      final transferText = transfers.isEmpty
          ? 'All settled!'
          : transfers
              .map((tr) =>
                  '${tr.fromName} → ${tr.toName}: ${_inr.format(tr.amountPaise / 100.0)}')
              .join(', ');

      lines.add(
          '${group.name}: Total ${_inr.format(groupTotal / 100.0)} across ${expenses.length} bill(s) (Your share ${_inr.format(selfSharePaise / 100.0)}). Unsettled splits: $unsettledCount${unsettledNames.isNotEmpty ? ' (${unsettledNames.join(", ")})' : ''}. Settlement plan: $transferText.');

      for (final exp in expenses) {
        if (exp.linkedTransactionId != null) {
          final match =
              transactions.where((t) => t.id == exp.linkedTransactionId);
          linkedTxns.addAll(match);
        }
      }
    }

    return QueryResult(
      answer: lines.join('\n'),
      totalAmount: totalGroupSpendPaise / 100.0,
      matchedTransactions: linkedTxns,
      matchedGroups: targets,
      intent: 'group_summary',
    );
  }

  // =====================================================================
  // Capability D: Investigation Helpers
  // =====================================================================

  static QueryResult _investigateDuplicates(List<TransactionModel> activeTxns) {
    final buckets = <String, List<TransactionModel>>{};
    for (final t in activeTxns) {
      final key = '${t.amount}_${t.direction}';
      buckets.putIfAbsent(key, () => []).add(t);
    }

    final suspects = <TransactionModel>[];
    final descriptions = <String>[];

    for (final list in buckets.values) {
      if (list.length < 2) continue;
      list.sort((a, b) => a.date.compareTo(b.date));
      for (int i = 0; i < list.length - 1; i++) {
        final a = list[i];
        final b = list[i + 1];
        final dA = DateTime.tryParse(a.date);
        final dB = DateTime.tryParse(b.date);
        final dayDiff =
            (dA != null && dB != null) ? dB.difference(dA).inDays.abs() : 99;
        final sameMerchant = a.cleanMerchantName.toLowerCase() ==
                b.cleanMerchantName.toLowerCase() ||
            a.cleanMerchantName
                .toLowerCase()
                .contains(b.cleanMerchantName.toLowerCase()) ||
            b.cleanMerchantName
                .toLowerCase()
                .contains(a.cleanMerchantName.toLowerCase());
        if (dayDiff <= 2 && sameMerchant) {
          if (!suspects.any((x) => x.id == a.id)) suspects.add(a);
          if (!suspects.any((x) => x.id == b.id)) suspects.add(b);
          descriptions.add(
              '${a.cleanMerchantName} (${a.formattedAmount} on ${a.date} & ${b.date})');
        }
      }
    }

    if (suspects.isEmpty) {
      return const QueryResult(
        answer:
            'No suspected duplicate transactions found (same amount, merchant, and direction within 2 days).',
        totalAmount: 0,
        intent: 'duplicate_check',
      );
    }

    return QueryResult(
      answer:
          'Found ${descriptions.length} potential duplicate pair(s): ${descriptions.take(3).join('; ')}. Tap any entry below to inspect.',
      totalAmount: suspects.fold<int>(0, (s, t) => s + t.amount) / 100.0,
      matchedTransactions: suspects,
      intent: 'duplicate_check',
    );
  }

  static QueryResult _investigateUnmatchedRefunds(
    List<TransactionModel> allTxns,
    List<TransactionRefundLink> refundLinks,
  ) {
    final candidates = ReconciliationService.suggestRefundLinks(
      transactions: allTxns,
      existingLinks: refundLinks,
    );

    if (candidates.isEmpty) {
      return const QueryResult(
        answer: 'No unmatched refund or reversal transactions need linking.',
        totalAmount: 0,
        intent: 'unmatched_refunds',
      );
    }

    final total = candidates.fold<int>(0, (s, c) => s + c.refundAmountPaise);
    final summary = candidates
        .take(3)
        .map((c) =>
            '${c.refundTransaction.cleanMerchantName} (${_inr.format(c.refundAmountPaise / 100.0)} ↔ ${c.originalTransaction.cleanMerchantName})')
        .join('; ');

    return QueryResult(
      answer:
          'Found ${candidates.length} unmatched refund match(es) totaling ${_inr.format(total / 100.0)}: $summary. You can confirm them in People & Shared.',
      totalAmount: total / 100.0,
      matchedTransactions: candidates.map((c) => c.refundTransaction).toList(),
      intent: 'unmatched_refunds',
    );
  }

  static QueryResult _investigateFlaggedOrUncategorized(
    String q,
    List<TransactionModel> allTxns,
  ) {
    if (q.contains('failed')) {
      final failed = allTxns
          .where((t) => t.paymentStatus == PaymentStatuses.failed)
          .toList();
      if (failed.isEmpty) {
        return const QueryResult(
          answer: 'No failed transactions found in your records.',
          totalAmount: 0,
          intent: 'failed_check',
        );
      }
      final total = failed.fold<int>(0, (s, t) => s + t.amount);
      return QueryResult(
        answer:
            'Found ${failed.length} failed transaction(s) totaling ${_inr.format(total / 100.0)} (already excluded from personal income and spending).',
        totalAmount: total / 100.0,
        matchedTransactions: failed,
        intent: 'failed_check',
      );
    }

    final matches = allTxns
        .where((t) =>
            t.paymentStatus != PaymentStatuses.failed &&
            (t.categoryName == 'Other' ||
                t.categoryName.trim().isEmpty ||
                t.reviewStatus == ReviewStatuses.needsReview))
        .toList();

    if (matches.isEmpty) {
      return const QueryResult(
        answer:
            'All transactions are categorized and confirmed—none are uncategorized or waiting review.',
        totalAmount: 0,
        intent: 'uncategorized_review',
      );
    }

    final total = matches.fold<int>(0, (s, t) => s + t.amount);
    return QueryResult(
      answer:
          'Found ${matches.length} transaction(s) categorized as Other or needing review, totaling ${_inr.format(total / 100.0)}.',
      totalAmount: total / 100.0,
      matchedTransactions: matches,
      intent: 'uncategorized_review',
    );
  }

  static QueryResult _structuredTransactionSearch({
    required String originalQuery,
    required String q,
    required List<TransactionModel> transactions,
    required _DateWindow? dateWindow,
    required _AmountFilter? amountFilter,
  }) {
    String? directionFilter;
    if (_hasAny(q, ['received', 'credit', 'income', 'incoming', 'refund'])) {
      directionFilter = 'credit';
    } else if (_hasAny(q, ['paid', 'payment', 'spent', 'debit', 'outgoing'])) {
      directionFilter = 'debit';
    }

    final merchantTerms = _extractRemainingTerms(q);
    var results = transactions.where((t) {
      if (dateWindow != null && !dateWindow.contains(t.date)) return false;
      if (amountFilter != null && !amountFilter.matches(t.amount)) return false;
      if (directionFilter != null && t.direction != directionFilter) {
        // Only enforce direction if query specifically didn't mention general "transaction"
        if (!q.contains('transaction')) return false;
      }
      if (merchantTerms.isNotEmpty) {
        final hay =
            '${t.cleanMerchantName} ${t.rawDescription} ${t.categoryName} ${t.notes ?? ''}'
                .toLowerCase();
        for (final term in merchantTerms) {
          if (!hay.contains(term)) return false;
        }
      }
      return true;
    }).toList();

    // Relax direction if zero hits when searching broadly
    if (results.isEmpty && directionFilter != null) {
      results = transactions.where((t) {
        if (dateWindow != null && !dateWindow.contains(t.date)) return false;
        if (amountFilter != null && !amountFilter.matches(t.amount)) {
          return false;
        }
        if (merchantTerms.isNotEmpty) {
          final hay =
              '${t.cleanMerchantName} ${t.rawDescription} ${t.categoryName} ${t.notes ?? ''}'
                  .toLowerCase();
          for (final term in merchantTerms) {
            if (!hay.contains(term)) return false;
          }
        }
        return true;
      }).toList();
    }

    if (results.isEmpty) {
      final filters = <String>[
        if (amountFilter != null) amountFilter.label,
        if (dateWindow != null) dateWindow.label,
        if (merchantTerms.isNotEmpty) 'matching "${merchantTerms.join(" ")}"',
      ].join(', ');
      return QueryResult(
        answer: 'No transactions found for $filters.',
        totalAmount: 0,
        intent: 'transaction_search',
      );
    }

    final total = results.fold<int>(0, (s, t) => s + t.amount);
    final preview = results
        .take(3)
        .map(
            (t) => '${t.cleanMerchantName} (${t.formattedAmount} on ${t.date})')
        .join(', ');

    return QueryResult(
      answer:
          'Found ${results.length} matching transaction(s) totaling ${_inr.format(total / 100.0)}: $preview.',
      totalAmount: total / 100.0,
      matchedTransactions: results,
      intent: 'transaction_search',
    );
  }

  // =====================================================================
  // Capability E: Financial Accounting Explanations
  // =====================================================================

  static QueryResult _explainAccountingGap({
    required List<TransactionModel> transactions,
    required List<GroupExpense> groupExpenses,
    required List<GroupExpenseSplit> groupSplits,
    required List<TransactionRefundLink> refundLinks,
  }) {
    final summary = PeopleLedgerService.computePersonalAccounting(
      transactions: transactions,
      groupExpenses: groupExpenses,
      groupSplits: groupSplits,
      refundLinks: refundLinks,
    );

    final excludedTxns = transactions
        .where((t) =>
            !t.deleted &&
            (t.paymentStatus == PaymentStatuses.failed ||
                t.purpose != TransactionPurposes.ordinary))
        .toList();

    final buf = StringBuffer()
      ..writeln(
          'Personal Income: ${_inr.format(summary.personalIncomeRupees)} (vs Gross Bank Inflow ${_inr.format(summary.grossInflowPaise / 100.0)}).')
      ..writeln(
          'Excluded from Income: Loans borrowed ${_inr.format(summary.loansBorrowedPaise / 100.0)}, Repayments received ${_inr.format(summary.repaymentsReceivedPaise / 100.0)}, Refunds ${_inr.format(summary.refundsReceivedPaise / 100.0)}.')
      ..writeln(
          'Personal Expense: ${_inr.format(summary.personalExpenseRupees)} (vs Gross Bank Outflow ${_inr.format(summary.grossOutflowPaise / 100.0)}).')
      ..writeln(
          'Adjusted from Outflow: Loans given ${_inr.format(summary.loansGivenPaise / 100.0)}, Repayments paid ${_inr.format(summary.repaymentsPaidPaise / 100.0)}, Recoverable group shares ${_inr.format(summary.sharedRecoverableOutflowPaise / 100.0)}, plus ${summary.failedCount} failed txn(s) excluded.')
      ..writeln(
          'Net Personal Savings: ${_inr.format(summary.netPersonalSavingsRupees)} (${summary.savingsRatePercent.toStringAsFixed(1)}%).');

    final msg = buf.toString().trim();
    return QueryResult(
      answer: msg,
      totalAmount: summary.netPersonalSavingsRupees,
      matchedTransactions: excludedTxns,
      intent: 'accounting_explanation',
      verifiedMetrics: {
        'personalIncomePaise': summary.personalIncomePaise,
        'grossInflowPaise': summary.grossInflowPaise,
        'personalExpensePaise': summary.personalExpensePaise,
        'grossOutflowPaise': summary.grossOutflowPaise,
        'netPersonalSavingsPaise': summary.netPersonalSavingsPaise,
        'loansGivenPaise': summary.loansGivenPaise,
        'repaymentsReceivedPaise': summary.repaymentsReceivedPaise,
        'refundsReceivedPaise': summary.refundsReceivedPaise,
        'sharedRecoverableOutflowPaise': summary.sharedRecoverableOutflowPaise,
      },
      verifiedContextPrompt: msg,
      needsAiInterpretation: true,
    );
  }

  // =====================================================================
  // Pure Parsing & Matching Helpers
  // =====================================================================

  static bool _hasAny(String q, List<String> terms) =>
      terms.any((t) => q.contains(t));

  static bool _isAccountingExplanationQuery(String q) {
    return q.contains('available balance') ||
        (q.contains('why') && _hasAny(q, ['saving', 'balance', 'income'])) ||
        q.contains('repayments were counted') ||
        q.contains('repayment counted') ||
        q.contains('my share of group') ||
        q.contains('recoverable');
  }

  static bool _isGroupQuery(String q) {
    return _hasAny(q, [
      'group expense',
      'group settlement',
      'who hasn\'t paid',
      'hasnt paid',
      'everyone owe',
      'unsettled',
      'settlement history',
      'trip',
      'hostel',
    ]);
  }

  static bool _isPeopleSummaryQuery(String q) {
    return _hasAny(q, [
      'who owes me',
      'owe me money',
      'owes me money',
      'who do i owe',
      'people owe',
      'repayment reminder',
      'overdue',
    ]);
  }

  static bool _isSpendingChangeQuery(String q) {
    return (q.contains('why') &&
            _hasAny(q, ['spend', 'expense', 'increase', 'more', 'changed'])) ||
        q.contains('compare with last month') ||
        q.contains('compared to last month') ||
        q.contains('what changed in my finances') ||
        q.contains('why did spending change');
  }

  static List<PersonContact> _findMatchedPeople(
    String q,
    List<PersonContact> people,
  ) {
    final active = people.where((p) => !p.deleted).toList()
      ..sort((a, b) => b.name.length.compareTo(a.name.length));
    final exactFull = <PersonContact>[];
    for (final p in active) {
      final lower = p.name.toLowerCase().trim();
      if (lower.isEmpty) continue;
      if (RegExp(r'\b' + RegExp.escape(lower) + r'\b').hasMatch(q)) {
        exactFull.add(p);
      }
    }
    if (exactFull.isNotEmpty) return exactFull;

    // Fallback: match unique first name (>= 3 chars)
    final firstMatches = <PersonContact>[];
    for (final p in active) {
      final first = p.name.toLowerCase().trim().split(RegExp(r'\s+')).first;
      if (first.length < 3) continue;
      if (RegExp(r'\b' + RegExp.escape(first) + r'\b').hasMatch(q)) {
        firstMatches.add(p);
      }
    }
    return firstMatches;
  }

  static List<ExpenseGroup> _findMatchedGroups(
    String q,
    List<ExpenseGroup> groups,
  ) {
    final active = groups.where((g) => !g.deleted).toList()
      ..sort((a, b) => b.name.length.compareTo(a.name.length));
    final matched = <ExpenseGroup>[];
    for (final g in active) {
      final lower = g.name.toLowerCase().trim();
      if (lower.isEmpty) continue;
      if (q.contains(lower)) {
        matched.add(g);
        continue;
      }
      final tokens =
          lower.split(RegExp(r'\s+')).where((w) => w.length >= 4).toList();
      if (tokens.any(
          (tok) => RegExp(r'\b' + RegExp.escape(tok) + r'\b').hasMatch(q))) {
        matched.add(g);
      }
    }
    return matched;
  }

  static _DateWindow? _extractDateFilter(
    String q,
    DateTime now,
    List<TransactionModel> txns,
  ) {
    if (q.contains('this week') || q.contains('past 7 days')) {
      final start = now.subtract(const Duration(days: 7));
      return _DateWindow(
        label: 'this week',
        startIso: _iso(start),
        endIso: _iso(now),
      );
    }
    if (q.contains('this month')) {
      final start = DateTime(now.year, now.month, 1);
      final end = DateTime(now.year, now.month + 1, 0);
      return _DateWindow(
        label: 'this month',
        startIso: _iso(start),
        endIso: _iso(end),
      );
    }
    if (q.contains('last month') || q.contains('previous month')) {
      final prev = DateTime(now.year, now.month - 1, 1);
      final end = DateTime(prev.year, prev.month + 1, 0);
      return _DateWindow(
        label: 'last month',
        startIso: _iso(prev),
        endIso: _iso(end),
      );
    }

    // Specific "15 November" or "November 15"
    for (final entry in _monthMap.entries) {
      final monthRe = RegExp(r'\b' + entry.key + r'\b');
      if (!monthRe.hasMatch(q)) continue;
      final monthNum = entry.value;

      // Infer year from dataset if present, else now.year (or previous year if month > now.month)
      int year = now.year;
      final yearMatch = RegExp(r'\b(20\d{2})\b').firstMatch(q);
      if (yearMatch != null) {
        year = int.parse(yearMatch.group(1)!);
      } else {
        final mm = monthNum.toString().padLeft(2, '0');
        final dataYear = txns
            .map((t) => t.date)
            .where((d) => d.length >= 7 && d.substring(5, 7) == mm)
            .map((d) => int.tryParse(d.substring(0, 4)))
            .whereType<int>()
            .firstOrNull;
        if (dataYear != null) {
          year = dataYear;
        } else if (monthNum > now.month) {
          year = now.year - 1;
        }
      }

      final dayBefore =
          RegExp(r'\b([1-2]?\d|3[01])\s+' + entry.key + r'\b').firstMatch(q);
      final dayAfter =
          RegExp(r'\b' + entry.key + r'\s+([1-2]?\d|3[01])\b').firstMatch(q);
      final dayStr = dayBefore?.group(1) ?? dayAfter?.group(1);
      if (dayStr != null) {
        final day = int.parse(dayStr);
        final target = DateTime(year, monthNum, day);
        final pad = q.contains('around') || q.contains('near') ? 3 : 0;
        return _DateWindow(
          label: '${pad > 0 ? 'around ' : ''}$day ${entry.key} $year',
          startIso: _iso(target.subtract(Duration(days: pad))),
          endIso: _iso(target.add(Duration(days: pad))),
        );
      }

      final start = DateTime(year, monthNum, 1);
      final end = DateTime(year, monthNum + 1, 0);
      return _DateWindow(
        label: '${entry.key} $year',
        startIso: _iso(start),
        endIso: _iso(end),
      );
    }
    return null;
  }

  static _AmountFilter? _extractAmountFilter(String q) {
    final monthsPattern = _monthMap.keys.join('|');
    var sanitized = q.replaceAll(
      RegExp(r'\b([1-2]?\d|3[01])\s+(' + monthsPattern + r')\b'),
      ' ',
    );
    sanitized = sanitized.replaceAll(
      RegExp(r'\b(' + monthsPattern + r')\s+([1-2]?\d|3[01])\b'),
      ' ',
    );
    sanitized = sanitized.replaceAll(RegExp(r'\b20\d{2}\b'), ' ');

    final compRe = RegExp(
      r'\b(above|over|more than|greater than|at least|under|below|less than|at most|around|near|about)\s*(?:₹|rs\.?|inr)?\s*([\d,]+(?:\.\d{1,2})?)',
    );
    final comp = compRe.firstMatch(sanitized);
    if (comp != null) {
      final op = comp.group(1)!;
      final numVal = double.tryParse(comp.group(2)!.replaceAll(',', ''));
      if (numVal == null || numVal <= 0) return null;
      final paise = (numVal * 100).round();
      if (_hasAny(op, ['above', 'over', 'more', 'greater', 'at least'])) {
        return _AmountFilter(
            minPaise: paise, label: 'above ${_inr.format(numVal)}');
      }
      if (_hasAny(op, ['under', 'below', 'less', 'at most'])) {
        return _AmountFilter(
            maxPaise: paise, label: 'under ${_inr.format(numVal)}');
      }
      final delta = math.max(5000, (paise * 0.2).round());
      return _AmountFilter(
        minPaise: (paise - delta).clamp(1, paise),
        maxPaise: paise + delta,
        label: 'around ${_inr.format(numVal)}',
      );
    }

    final exactRe = RegExp(
      r'(?:₹|rs\.?|inr)\s*([\d,]+(?:\.\d{1,2})?)',
    );
    final exact = exactRe.firstMatch(sanitized);
    if (exact != null) {
      final numVal = double.tryParse(exact.group(1)!.replaceAll(',', ''));
      if (numVal == null || numVal <= 0) return null;
      final paise = (numVal * 100).round();
      return _AmountFilter(
        minPaise: paise,
        maxPaise: paise,
        label: _inr.format(numVal),
      );
    }
    return null;
  }

  static List<String> _extractRemainingTerms(String q) {
    var cleaned = q;
    cleaned = cleaned.replaceAll(
      RegExp(
          r'\b(above|over|more than|greater than|at least|under|below|less than|at most|around|near|about)\s*(?:₹|rs\.?|inr)?\s*[\d,]+(?:\.\d{1,2})?\b'),
      ' ',
    );
    cleaned = cleaned.replaceAll(
        RegExp(r'(?:₹|rs\.?|inr)\s*[\d,]+(?:\.\d{1,2})?'), ' ');
    for (final m in _monthMap.keys) {
      cleaned = cleaned.replaceAll(RegExp(r'\b' + m + r'\b'), ' ');
    }
    cleaned = cleaned.replaceAll(RegExp(r'\b20\d{2}\b|\b\d{1,2}\b'), ' ');
    const stopWords = {
      'find',
      'show',
      'list',
      'get',
      'all',
      'the',
      'a',
      'an',
      'me',
      'my',
      'i',
      'made',
      'make',
      'around',
      'near',
      'about',
      'above',
      'over',
      'under',
      'below',
      'that',
      'payment',
      'payments',
      'transaction',
      'transactions',
      'txn',
      'txns',
      'paid',
      'spent',
      'received',
      'to',
      'for',
      'from',
      'in',
      'on',
      'at',
      'by',
      'this',
      'last',
      'previous',
      'week',
      'month',
      'past',
      'days',
      'with',
      'did',
      'what',
      'where',
      'when',
      'which',
      'how',
      'much',
    };
    return cleaned
        .split(RegExp(r'[^a-z0-9]+'))
        .where((w) => w.length >= 2 && !stopWords.contains(w))
        .toList();
  }

  static String _iso(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
}
