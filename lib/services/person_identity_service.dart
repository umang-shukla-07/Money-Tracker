import '../models/people_models.dart';
import '../models/transaction_model.dart';
import 'people_ledger_service.dart';
import 'statement_parser.dart';

class PersonMatchCandidate {
  final TransactionModel transaction;
  final PersonContact person;
  final double confidence;
  final String matchBasis;
  final String? extractedIdentifierType;
  final String? extractedIdentifierValue;

  const PersonMatchCandidate({
    required this.transaction,
    required this.person,
    required this.confidence,
    required this.matchBasis,
    this.extractedIdentifierType,
    this.extractedIdentifierValue,
  });

  TransactionPersonLink toSuggestedLink(
      {String? userId, bool syncEnabled = false}) {
    return TransactionPersonLink(
      id: UuidGenerator.v4(),
      userId: userId,
      transactionId: transaction.id,
      personId: person.id,
      confidence: confidence,
      matchBasis: matchBasis,
      status: PersonLinkStatuses.suggested,
      syncEnabled: syncEnabled,
    );
  }
}

class PersonTimelineEntry {
  final String date;
  final String? time;
  final String title;
  final String subtitle;
  final int amountPaise;
  final bool isIncoming;
  final String kind; // 'bank_txn' | 'debt' | 'repayment' | 'group'
  final String? bankReference;
  final String? paymentStatus;
  final String? purpose;

  const PersonTimelineEntry({
    required this.date,
    this.time,
    required this.title,
    required this.subtitle,
    required this.amountPaise,
    required this.isIncoming,
    required this.kind,
    this.bankReference,
    this.paymentStatus,
    this.purpose,
  });
}

class MonthlyPersonStat {
  final String month; // YYYY-MM
  final int receivedPaise;
  final int sentPaise;
  final int count;

  const MonthlyPersonStat({
    required this.month,
    required this.receivedPaise,
    required this.sentPaise,
    required this.count,
  });
}

class PersonInsightsReport {
  final PersonContact person;
  final List<PersonIdentifier> identifiers;
  final String? startDate;
  final String? endDate;
  final String directionFilter;
  final int totalReceivedPaise;
  final int totalSentPaise;
  final int netTransferPaise;
  final int receivedCount;
  final int sentCount;
  final int averageReceivedPaise;
  final int averageSentPaise;
  final String? busiestDate;
  final int busiestDateCount;
  final List<MonthlyPersonStat> monthlyBreakdown;
  final String overallConclusion;
  final List<TransactionModel> receivedTransactions;
  final List<TransactionModel> sentTransactions;
  final List<PersonTimelineEntry> timeline;
  final PersonBalanceSummary balanceSummary;

  const PersonInsightsReport({
    required this.person,
    required this.identifiers,
    this.startDate,
    this.endDate,
    required this.directionFilter,
    required this.totalReceivedPaise,
    required this.totalSentPaise,
    required this.netTransferPaise,
    required this.receivedCount,
    required this.sentCount,
    this.averageReceivedPaise = 0,
    this.averageSentPaise = 0,
    this.busiestDate,
    this.busiestDateCount = 0,
    this.monthlyBreakdown = const [],
    this.overallConclusion = '',
    required this.receivedTransactions,
    required this.sentTransactions,
    required this.timeline,
    required this.balanceSummary,
  });
}

class PersonIdentityService {
  static final RegExp _upiRegex = RegExp(
    r'\b([a-zA-Z0-9._-]{2,}@[a-zA-Z0-9]{2,})\b',
  );
  static final RegExp _phoneRegex = RegExp(r'(?<!\d)([6-9]\d{9})(?!\d)');

  static String? extractUpiId(String rawDescription) {
    final m = _upiRegex.firstMatch(rawDescription);
    return m?.group(1)?.toLowerCase();
  }

  static String? extractPhoneHint(String rawDescription) {
    final m = _phoneRegex.firstMatch(rawDescription);
    return m?.group(1);
  }

  static String maskIdentifier(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return trimmed;
    final atIdx = trimmed.indexOf('@');
    if (atIdx > 1) {
      final userPart = trimmed.substring(0, atIdx);
      final domain = trimmed.substring(atIdx);
      final visible = userPart.length <= 2
          ? userPart.substring(0, 1)
          : userPart.substring(0, 2);
      return '$visible***$domain';
    }
    if (trimmed.length <= 4) return '****';
    return '${'*' * (trimmed.length - 4)}${trimmed.substring(trimmed.length - 4)}';
  }

  /// Generates conservative suggested person matches for review.
  /// Never auto-confirms ambiguous names or skips existing confirmed/rejected decisions.
  static List<PersonMatchCandidate> suggestMatches({
    required List<TransactionModel> transactions,
    required List<PersonContact> people,
    required List<PersonIdentifier> identifiers,
    required List<TransactionPersonLink> existingLinks,
  }) {
    final activePeople = people.where((p) => !p.deleted).toList();
    if (activePeople.isEmpty || transactions.isEmpty) return const [];

    final peopleById = {for (final p in activePeople) p.id: p};
    final linksByTx = <String, List<TransactionPersonLink>>{};
    for (final l in existingLinks.where((l) => !l.deleted)) {
      linksByTx.putIfAbsent(l.transactionId, () => []).add(l);
    }

    final firstTokenCount = <String, int>{};
    for (final p in activePeople) {
      final first = _normalizeTokens(p.name).firstOrNull;
      if (first != null && first.length >= 3) {
        firstTokenCount[first] = (firstTokenCount[first] ?? 0) + 1;
      }
    }

    final activeIdentifiers =
        identifiers.where((i) => !i.deleted && i.confirmed).toList();
    final suggestions = <PersonMatchCandidate>[];

    for (final tx in transactions) {
      if (tx.deleted) continue;
      final txLinks = linksByTx[tx.id] ?? const [];
      if (txLinks.any((l) => l.status == PersonLinkStatuses.confirmed)) {
        continue;
      }

      final rejectedPersonIds = txLinks
          .where((l) => l.status == PersonLinkStatuses.rejected)
          .map((l) => l.personId)
          .toSet();
      final alreadySuggestedIds = txLinks
          .where((l) => l.status == PersonLinkStatuses.suggested)
          .map((l) => l.personId)
          .toSet();

      final rawLower = tx.rawDescription.toLowerCase();
      final merchantLower = tx.cleanMerchantName.toLowerCase();
      final upiInTx = extractUpiId(tx.rawDescription);
      final phoneInTx = extractPhoneHint(tx.rawDescription);

      // 1. Exact confirmed PersonIdentifier match
      PersonMatchCandidate? best;
      for (final ident in activeIdentifiers) {
        final person = peopleById[ident.personId];
        if (person == null ||
            rejectedPersonIds.contains(person.id) ||
            alreadySuggestedIds.contains(person.id)) {
          continue;
        }
        final val = ident.identifierValue.trim().toLowerCase();
        if (val.isEmpty) continue;
        final matched = (ident.identifierType == IdentifierTypes.upiId &&
                (upiInTx == val || rawLower.contains(val))) ||
            (ident.identifierType == IdentifierTypes.phone &&
                (phoneInTx == val || rawLower.contains(val))) ||
            (rawLower.contains(val) || merchantLower.contains(val));

        if (matched) {
          best = PersonMatchCandidate(
            transaction: tx,
            person: person,
            confidence: 0.96,
            matchBasis: '${ident.identifierType}: $val',
            extractedIdentifierType: upiInTx != null
                ? IdentifierTypes.upiId
                : (phoneInTx != null ? IdentifierTypes.phone : null),
            extractedIdentifierValue: upiInTx ?? phoneInTx,
          );
          break;
        }
      }

      if (best != null) {
        suggestions.add(best);
        continue;
      }

      // 2. Contact phone or full/partial name match (always conservative)
      final txTokens =
          _normalizeTokens('${tx.cleanMerchantName} ${tx.rawDescription}');
      for (final person in activePeople) {
        if (rejectedPersonIds.contains(person.id) ||
            alreadySuggestedIds.contains(person.id)) {
          continue;
        }
        final phone = person.phone?.replaceAll(RegExp(r'\D'), '');
        if (phone != null &&
            phone.length >= 10 &&
            rawLower.contains(phone.substring(phone.length - 10))) {
          suggestions.add(PersonMatchCandidate(
            transaction: tx,
            person: person,
            confidence: 0.92,
            matchBasis: 'phone: ${maskIdentifier(phone)}',
            extractedIdentifierType: IdentifierTypes.phone,
            extractedIdentifierValue: phone.substring(phone.length - 10),
          ));
          break;
        }

        final personNorm = person.name.trim().toLowerCase();
        final pTokens = _normalizeTokens(person.name);
        if (pTokens.isEmpty) continue;

        final fullNamePresent = personNorm.length >= 3 &&
            (merchantLower == personNorm || rawLower.contains(personNorm));
        final firstToken = pTokens.first;
        final tokenMatched =
            firstToken.length >= 3 && txTokens.contains(firstToken);

        if (fullNamePresent || tokenMatched) {
          final isAmbiguous =
              (firstTokenCount[firstToken] ?? 0) > 1 && !fullNamePresent;
          suggestions.add(PersonMatchCandidate(
            transaction: tx,
            person: person,
            confidence: isAmbiguous ? 0.55 : (fullNamePresent ? 0.82 : 0.72),
            matchBasis: isAmbiguous
                ? 'ambiguous_name_match: $firstToken'
                : 'name_match: ${person.name}',
            extractedIdentifierType: upiInTx != null
                ? IdentifierTypes.upiId
                : (phoneInTx != null ? IdentifierTypes.phone : null),
            extractedIdentifierValue: upiInTx ?? phoneInTx,
          ));
        }
      }
    }

    return suggestions;
  }

  static PersonInsightsReport buildPersonReport({
    required PersonContact person,
    required List<PersonIdentifier> identifiers,
    required List<TransactionPersonLink> links,
    required List<TransactionModel> transactions,
    required List<PersonDebtRecord> debts,
    required List<DebtRepayment> repayments,
    required List<GroupExpense> groupExpenses,
    required List<GroupExpenseSplit> groupSplits,
    String? startDate,
    String? endDate,
    String directionFilter = 'all', // 'all' | 'credit' | 'debit'
    String? purposeFilter,
    String? statusFilter,
    int? minAmountPaise,
    String? searchRefQuery,
  }) {
    final confirmedTxIds = links
        .where((l) => !l.deleted && l.personId == person.id && l.isConfirmed)
        .map((l) => l.transactionId)
        .toSet();

    final txById = {for (final t in transactions) t.id: t};
    // Also include bank transactions explicitly linked from person debts / repayments
    for (final d in debts.where((d) => !d.deleted && d.personId == person.id)) {
      if (d.linkedTransactionId != null &&
          txById.containsKey(d.linkedTransactionId)) {
        confirmedTxIds.add(d.linkedTransactionId!);
      }
    }
    for (final r
        in repayments.where((r) => !r.deleted && r.personId == person.id)) {
      if (r.linkedTransactionId != null &&
          txById.containsKey(r.linkedTransactionId)) {
        confirmedTxIds.add(r.linkedTransactionId!);
      }
    }

    bool withinPeriod(String date) {
      if (startDate != null &&
          startDate.isNotEmpty &&
          date.compareTo(startDate) < 0) {
        return false;
      }
      if (endDate != null &&
          endDate.isNotEmpty &&
          date.compareTo(endDate) > 0) {
        return false;
      }
      return true;
    }

    final refQ = searchRefQuery?.trim().toLowerCase() ?? '';
    final matchedTxns = transactions.where((t) {
      if (t.deleted || !confirmedTxIds.contains(t.id)) return false;
      if (!withinPeriod(t.date)) return false;
      if (directionFilter == 'credit' && !t.isCredit) return false;
      if (directionFilter == 'debit' && !t.isDebit) return false;
      if (purposeFilter != null &&
          purposeFilter != 'all' &&
          t.purpose != purposeFilter) {
        return false;
      }
      if (statusFilter != null &&
          statusFilter != 'all' &&
          t.paymentStatus != statusFilter) {
        return false;
      }
      if (minAmountPaise != null && t.amount < minAmountPaise) {
        return false;
      }
      if (refQ.isNotEmpty) {
        final hay =
            '${t.bankReference ?? ''} ${t.cleanMerchantName} ${t.rawDescription} ${t.notes ?? ''}'
                .toLowerCase();
        if (!hay.contains(refQ)) return false;
      }
      return true;
    }).toList()
      ..sort((a, b) {
        final cmp = b.date.compareTo(a.date);
        if (cmp != 0) return cmp;
        return (b.txTime ?? '').compareTo(a.txTime ?? '');
      });

    final received = matchedTxns.where((t) => t.isCredit).toList();
    final sent = matchedTxns.where((t) => t.isDebit).toList();

    final nonFailedReceived = received
        .where((t) => t.paymentStatus != PaymentStatuses.failed)
        .toList();
    final nonFailedSent =
        sent.where((t) => t.paymentStatus != PaymentStatuses.failed).toList();

    final receivedPaise =
        nonFailedReceived.fold<int>(0, (s, t) => s + t.amount);
    final sentPaise = nonFailedSent.fold<int>(0, (s, t) => s + t.amount);
    final avgReceivedPaise = nonFailedReceived.isEmpty
        ? 0
        : (receivedPaise / nonFailedReceived.length).round();
    final avgSentPaise =
        nonFailedSent.isEmpty ? 0 : (sentPaise / nonFailedSent.length).round();

    final monthBuckets =
        <String, ({int receivedPaise, int sentPaise, int count})>{};
    final dayCounts = <String, int>{};
    for (final t in matchedTxns) {
      dayCounts[t.date] = (dayCounts[t.date] ?? 0) + 1;
      if (t.date.length >= 7) {
        final ym = t.date.substring(0, 7);
        final prev =
            monthBuckets[ym] ?? (receivedPaise: 0, sentPaise: 0, count: 0);
        final nonFailed = t.paymentStatus != PaymentStatuses.failed;
        monthBuckets[ym] = (
          receivedPaise:
              prev.receivedPaise + (nonFailed && t.isCredit ? t.amount : 0),
          sentPaise: prev.sentPaise + (nonFailed && t.isDebit ? t.amount : 0),
          count: prev.count + 1,
        );
      }
    }

    final monthlyBreakdown = monthBuckets.entries
        .map((e) => MonthlyPersonStat(
              month: e.key,
              receivedPaise: e.value.receivedPaise,
              sentPaise: e.value.sentPaise,
              count: e.value.count,
            ))
        .toList()
      ..sort((a, b) => b.month.compareTo(a.month));

    String? busiestDate;
    int busiestDateCount = 0;
    dayCounts.forEach((day, count) {
      if (count > busiestDateCount ||
          (count == busiestDateCount &&
              busiestDate != null &&
              day.compareTo(busiestDate!) > 0)) {
        busiestDate = day;
        busiestDateCount = count;
      }
    });

    final periodLabel = (startDate != null && startDate.isNotEmpty) ||
            (endDate != null && endDate.isNotEmpty)
        ? 'From ${startDate ?? 'beginning'} to ${endDate ?? 'present'}'
        : 'Across all recorded transactions';
    final String overallConclusion;
    if (received.isEmpty && sent.isEmpty) {
      overallConclusion =
          '$periodLabel, no confirmed transactions matched for ${person.name}.';
    } else {
      final flowSentence = sentPaise > receivedPaise
          ? 'Your outgoing transfers exceeded your incoming transfers by ${formatInrPaise(sentPaise - receivedPaise)}.'
          : (receivedPaise > sentPaise
              ? 'Your incoming transfers exceeded your outgoing transfers by ${formatInrPaise(receivedPaise - sentPaise)}.'
              : 'Your incoming and outgoing transfers balanced cleanly.');
      overallConclusion =
          '$periodLabel, you made ${sent.length} payment(s) to ${person.name} totalling ${formatInrPaise(sentPaise)} and received ${received.length} payment(s) totalling ${formatInrPaise(receivedPaise)}. $flowSentence';
    }

    final overallSummary = PeopleLedgerService.computeSummary(
      people: [person],
      debts: debts,
      repayments: repayments,
      members: const [],
      expenses: groupExpenses,
      splits: groupSplits,
    );
    final balanceSummary = overallSummary.personSummaries.first;

    final timeline = <PersonTimelineEntry>[];
    final linkedBankTxIdsInObligations = <String>{};

    for (final t in matchedTxns) {
      timeline.add(PersonTimelineEntry(
        date: t.date,
        time: t.txTime,
        title: t.cleanMerchantName,
        subtitle: t.rawDescription,
        amountPaise: t.amount,
        isIncoming: t.isCredit,
        kind: 'bank_txn',
        bankReference: t.bankReference,
        paymentStatus: t.paymentStatus,
        purpose: t.purpose,
      ));
    }

    for (final d in balanceSummary.debts) {
      if (!withinPeriod(d.date)) continue;
      if (d.linkedTransactionId != null) {
        linkedBankTxIdsInObligations.add(d.linkedTransactionId!);
      }
      timeline.add(PersonTimelineEntry(
        date: d.date,
        title: d.isLent ? 'Loan Given' : 'Loan Borrowed',
        subtitle: '${d.reason ?? 'Personal obligation'} • ${d.statusLabel}',
        amountPaise: d.principalAmount,
        isIncoming: !d.isLent,
        kind: 'debt',
        paymentStatus: d.isSettled ? 'settled' : 'open',
        purpose: TransactionPurposes.loan,
      ));
    }

    for (final r in balanceSummary.repayments) {
      if (!withinPeriod(r.date)) continue;
      timeline.add(PersonTimelineEntry(
        date: r.date,
        title:
            r.direction == 'received' ? 'Repayment Received' : 'Repayment Paid',
        subtitle: r.notes ?? 'Obligation settlement',
        amountPaise: r.amount,
        isIncoming: r.direction == 'received',
        kind: 'repayment',
        purpose: TransactionPurposes.repayment,
      ));
    }

    for (final item in balanceSummary.groupItems) {
      if (!withinPeriod(item.expense.date)) continue;
      final s = item.split;
      final e = item.expense;
      timeline.add(PersonTimelineEntry(
        date: e.date,
        title: 'Group: ${e.title}',
        subtitle: e.paidByIsSelf
            ? 'You paid • Their share: ${formatInrPaise(s.shareAmount)}'
            : 'Paid by group • Your share',
        amountPaise: s.shareAmount,
        isIncoming: e.paidByIsSelf,
        kind: 'group',
        purpose: TransactionPurposes.sharedExpense,
      ));
    }

    timeline.sort((a, b) {
      final cmp = b.date.compareTo(a.date);
      if (cmp != 0) return cmp;
      return (b.time ?? '').compareTo(a.time ?? '');
    });

    final personIdentifiers = identifiers
        .where((i) => !i.deleted && i.personId == person.id)
        .toList();

    return PersonInsightsReport(
      person: person,
      identifiers: personIdentifiers,
      startDate: startDate,
      endDate: endDate,
      directionFilter: directionFilter,
      totalReceivedPaise: receivedPaise,
      totalSentPaise: sentPaise,
      netTransferPaise: receivedPaise - sentPaise,
      receivedCount: received.length,
      sentCount: sent.length,
      averageReceivedPaise: avgReceivedPaise,
      averageSentPaise: avgSentPaise,
      busiestDate: busiestDate,
      busiestDateCount: busiestDateCount,
      monthlyBreakdown: monthlyBreakdown,
      overallConclusion: overallConclusion,
      receivedTransactions: received,
      sentTransactions: sent,
      timeline: timeline,
      balanceSummary: balanceSummary,
    );
  }

  static List<String> _normalizeTokens(String input) {
    return input
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9\s]'), ' ')
        .split(RegExp(r'\s+'))
        .where((t) => t.isNotEmpty)
        .toList();
  }
}
