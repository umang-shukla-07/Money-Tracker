import '../models/people_models.dart';
import '../models/transaction_model.dart';

class PersonBalanceSummary {
  final PersonContact person;
  final int lentTotal;
  final int lentReturned;
  final int lentRemaining;
  final int borrowedTotal;
  final int borrowedRepaid;
  final int borrowedRemaining;
  final int groupOwedToYou;
  final int groupYouOweThem;
  final List<PersonDebtRecord> debts;
  final List<DebtRepayment> repayments;
  final List<({GroupExpense expense, GroupExpenseSplit split})> groupItems;

  const PersonBalanceSummary({
    required this.person,
    required this.lentTotal,
    required this.lentReturned,
    required this.lentRemaining,
    required this.borrowedTotal,
    required this.borrowedRepaid,
    required this.borrowedRemaining,
    required this.groupOwedToYou,
    required this.groupYouOweThem,
    required this.debts,
    required this.repayments,
    required this.groupItems,
  });

  int get totalTheyOweYou => lentRemaining + groupOwedToYou;
  int get totalYouOweThem => borrowedRemaining + groupYouOweThem;
  int get netOwedToYou => totalTheyOweYou - totalYouOweThem;
}

class OverallPeopleSummary {
  final int totalPeopleOweYou;
  final int totalYouOweOthers;
  final int netBalance;
  final int sharedPersonalExpensesTotal;
  final int sharedRecoverablePaidForOthers;
  final List<PersonBalanceSummary> personSummaries;

  const OverallPeopleSummary({
    required this.totalPeopleOweYou,
    required this.totalYouOweOthers,
    required this.netBalance,
    required this.sharedPersonalExpensesTotal,
    required this.sharedRecoverablePaidForOthers,
    required this.personSummaries,
  });
}

class PeopleLedgerService {
  /// Splits [totalAmountPaise] into [memberCount] equal integer-paise shares.
  /// Remainder paise (at most 1 paise per first member) guarantees `sum == totalAmountPaise`.
  static List<int> computeEqualSplits(int totalAmountPaise, int memberCount) {
    if (totalAmountPaise <= 0) {
      throw ArgumentError.value(totalAmountPaise, 'totalAmountPaise',
          'Total amount must be greater than zero.');
    }
    if (memberCount <= 0) {
      throw ArgumentError.value(
          memberCount, 'memberCount', 'Group must have at least 1 member.');
    }
    final base = totalAmountPaise ~/ memberCount;
    final rem = totalAmountPaise % memberCount;
    return List<int>.generate(
      memberCount,
      (i) => base + (i < rem ? 1 : 0),
    );
  }

  /// Splits [totalAmountPaise] by [percentages] (must sum to 100% +/- 0.05%).
  /// Distributes rounding remainder paise so the exact integer sum equals [totalAmountPaise].
  static List<int> computePercentageSplits(
    int totalAmountPaise,
    List<double> percentages,
  ) {
    if (totalAmountPaise <= 0) {
      throw ArgumentError.value(totalAmountPaise, 'totalAmountPaise',
          'Total amount must be greater than zero.');
    }
    if (percentages.isEmpty) {
      throw ArgumentError('At least one percentage share is required.');
    }
    double pctSum = 0;
    for (final p in percentages) {
      if (p < 0) {
        throw ArgumentError('Split percentage cannot be negative.');
      }
      pctSum += p;
    }
    if ((pctSum - 100.0).abs() > 0.05) {
      throw ArgumentError(
        'Split percentages sum to ${pctSum.toStringAsFixed(2)}% instead of 100%.',
      );
    }
    final shares = <int>[];
    int allocated = 0;
    for (final p in percentages) {
      final share = ((totalAmountPaise * p) / 100.0).floor();
      shares.add(share);
      allocated += share;
    }
    int remainder = totalAmountPaise - allocated;
    int idx = 0;
    while (remainder > 0) {
      if (percentages[idx] > 0) {
        shares[idx] += 1;
        remainder--;
      }
      idx = (idx + 1) % shares.length;
    }
    return shares;
  }

  /// Validates custom split shares match exact [totalAmountPaise] in integer paise.
  static void validateCustomSplits(
      int totalAmountPaise, List<int> customShares) {
    if (totalAmountPaise <= 0) {
      throw ArgumentError('Total amount must be greater than ₹0.');
    }
    if (customShares.isEmpty) {
      throw ArgumentError('At least one split share is required.');
    }
    int sum = 0;
    for (final s in customShares) {
      if (s < 0) {
        throw ArgumentError('Split shares cannot be negative.');
      }
      sum += s;
    }
    if (sum != totalAmountPaise) {
      throw ArgumentError(
        'Custom split sum (${formatInrPaise(sum)}) must equal total bill (${formatInrPaise(totalAmountPaise)}).',
      );
    }
  }

  static OverallPeopleSummary computeSummary({
    required List<PersonContact> people,
    required List<PersonDebtRecord> debts,
    required List<DebtRepayment> repayments,
    required List<GroupMember> members,
    required List<GroupExpense> expenses,
    required List<GroupExpenseSplit> splits,
  }) {
    final activePeople = people.where((p) => !p.deleted).toList();
    final activeDebts = debts.where((d) => !d.deleted).toList();
    final activeRepayments = repayments.where((r) => !r.deleted).toList();
    final activeExpenses = expenses.where((e) => !e.deleted).toList();
    final activeSplits = splits.where((s) => !s.deleted).toList();
    final memberById = {
      for (final m in members.where((m) => !m.deleted)) m.id: m,
    };
    final expenseById = {for (final e in activeExpenses) e.id: e};

    int totalOweYou = 0;
    int totalYouOwe = 0;
    int sharedPersonalTotal = 0;
    int sharedRecoverableOthers = 0;

    // Personal-vs-Shared accounting totals across active group expenses
    for (final exp in activeExpenses) {
      final expSplits =
          activeSplits.where((s) => s.expenseId == exp.id).toList();
      final selfSplit = expSplits.where((s) => s.isSelf).fold<int>(
            0,
            (sum, s) => sum + s.shareAmount,
          );
      if (exp.paidByIsSelf) {
        sharedPersonalTotal += selfSplit;
        final othersRemaining = expSplits
            .where((s) => !s.isSelf)
            .fold<int>(0, (sum, s) => sum + s.remainingAmount);
        sharedRecoverableOthers += othersRemaining;
      }
    }

    final summaries = <PersonBalanceSummary>[];

    for (final person in activePeople) {
      final pDebts = activeDebts.where((d) => d.personId == person.id).toList();
      final pRepayments =
          activeRepayments.where((r) => r.personId == person.id).toList();

      int lentTotal = 0;
      int lentReturned = 0;
      int lentRemaining = 0;
      int borrowedTotal = 0;
      int borrowedRepaid = 0;
      int borrowedRemaining = 0;

      for (final d in pDebts) {
        if (d.isLent) {
          lentTotal += d.principalAmount;
          lentReturned += d.paidAmount;
          lentRemaining += d.remainingAmount;
        } else {
          borrowedTotal += d.principalAmount;
          borrowedRepaid += d.paidAmount;
          borrowedRemaining += d.remainingAmount;
        }
      }

      int groupOwedToYou = 0;
      int groupYouOweThem = 0;
      final groupItems = <({GroupExpense expense, GroupExpenseSplit split})>[];

      for (final exp in activeExpenses) {
        final expSplits =
            activeSplits.where((s) => s.expenseId == exp.id).toList();
        final payer = memberById[exp.paidByMemberId];

        if (exp.paidByIsSelf) {
          for (final s in expSplits) {
            if (!s.isSelf && s.personId == person.id) {
              groupOwedToYou += s.remainingAmount;
              groupItems.add((expense: exp, split: s));
            }
          }
        } else if (payer != null && payer.personId == person.id) {
          for (final s in expSplits) {
            if (s.isSelf) {
              groupYouOweThem += s.remainingAmount;
              groupItems.add((expense: exp, split: s));
            }
          }
        }
      }

      // Include any direct splits whose expense wasn't paid by self or this person
      // solely for history visibility if person participated in the split
      for (final s in activeSplits) {
        if (s.personId == person.id &&
            !groupItems.any((g) => g.split.id == s.id)) {
          final exp = expenseById[s.expenseId];
          if (exp != null) {
            groupItems.add((expense: exp, split: s));
          }
        }
      }

      final theyOwe = lentRemaining + groupOwedToYou;
      final youOwe = borrowedRemaining + groupYouOweThem;
      totalOweYou += theyOwe;
      totalYouOwe += youOwe;

      summaries.add(PersonBalanceSummary(
        person: person,
        lentTotal: lentTotal,
        lentReturned: lentReturned,
        lentRemaining: lentRemaining,
        borrowedTotal: borrowedTotal,
        borrowedRepaid: borrowedRepaid,
        borrowedRemaining: borrowedRemaining,
        groupOwedToYou: groupOwedToYou,
        groupYouOweThem: groupYouOweThem,
        debts: pDebts,
        repayments: pRepayments,
        groupItems: groupItems,
      ));
    }

    summaries
        .sort((a, b) => b.netOwedToYou.abs().compareTo(a.netOwedToYou.abs()));

    return OverallPeopleSummary(
      totalPeopleOweYou: totalOweYou,
      totalYouOweOthers: totalYouOwe,
      netBalance: totalOweYou - totalYouOwe,
      sharedPersonalExpensesTotal: sharedPersonalTotal,
      sharedRecoverablePaidForOthers: sharedRecoverableOthers,
      personSummaries: summaries,
    );
  }

  /// Computes personal vs recoverable/loan/refund/failed accounting in pure integer paise
  /// (Blueprint §4.8 / §4.16), adjusting spending downward for confirmed refund/reversal links.
  static PersonalAccountingSummary computePersonalAccounting({
    required List<TransactionModel> transactions,
    List<GroupExpense> groupExpenses = const [],
    List<GroupExpenseSplit> groupSplits = const [],
    List<TransactionRefundLink> refundLinks = const [],
  }) {
    final txById = {for (final t in transactions) t.id: t};
    final expenseByTxId = <String, GroupExpense>{};
    for (final exp in groupExpenses) {
      if (!exp.deleted && exp.linkedTransactionId != null) {
        expenseByTxId[exp.linkedTransactionId!] = exp;
      }
    }

    final selfShareByExpenseId = <String, int>{};
    for (final split in groupSplits) {
      if (!split.deleted && split.isSelf) {
        selfShareByExpenseId[split.expenseId] =
            (selfShareByExpenseId[split.expenseId] ?? 0) + split.shareAmount;
      }
    }

    int personalIncomePaise = 0;
    int personalExpensePaise = 0;
    int grossInflowPaise = 0;
    int grossOutflowPaise = 0;
    int loansGivenPaise = 0;
    int loansBorrowedPaise = 0;
    int repaymentsReceivedPaise = 0;
    int repaymentsPaidPaise = 0;
    int refundsReceivedPaise = 0;
    int sharedRecoverableOutflowPaise = 0;
    int failedCount = 0;
    final categoryBreakdownPaise = <String, int>{};

    for (final t in transactions) {
      if (t.deleted) continue;
      if (t.paymentStatus == PaymentStatuses.failed) {
        failedCount++;
        continue;
      }

      if (t.isCredit) {
        grossInflowPaise += t.amount;
        if (t.countsAsPersonalIncome) {
          personalIncomePaise += t.amount;
        } else if (t.purpose == TransactionPurposes.loan) {
          loansBorrowedPaise += t.amount;
        } else if (t.purpose == TransactionPurposes.repayment ||
            t.purpose == TransactionPurposes.sharedExpense) {
          repaymentsReceivedPaise += t.amount;
        } else if (t.purpose == TransactionPurposes.refund) {
          refundsReceivedPaise += t.amount;
        }
      } else if (t.isDebit) {
        grossOutflowPaise += t.amount;
        if (t.countsAsPersonalExpense) {
          personalExpensePaise += t.amount;
          categoryBreakdownPaise[t.categoryName] =
              (categoryBreakdownPaise[t.categoryName] ?? 0) + t.amount;
        } else if (t.purpose == TransactionPurposes.loan) {
          loansGivenPaise += t.amount;
        } else if (t.purpose == TransactionPurposes.repayment) {
          repaymentsPaidPaise += t.amount;
        } else if (t.purpose == TransactionPurposes.sharedExpense) {
          final linkedExp = expenseByTxId[t.id];
          if (linkedExp != null) {
            final rawSelfShare = selfShareByExpenseId[linkedExp.id] ?? 0;
            final selfShare = rawSelfShare.clamp(0, t.amount);
            final recoverable = (t.amount - selfShare).clamp(0, t.amount);
            if (selfShare > 0) {
              personalExpensePaise += selfShare;
              categoryBreakdownPaise[t.categoryName] =
                  (categoryBreakdownPaise[t.categoryName] ?? 0) + selfShare;
            }
            sharedRecoverableOutflowPaise += recoverable;
          } else {
            sharedRecoverableOutflowPaise += t.amount;
          }
        }
      }
    }

    // Reduce personal expense & category totals for confirmed refund/reversal links
    for (final link in refundLinks) {
      if (link.deleted || !link.isConfirmed) continue;
      final orig = txById[link.originalTransactionId];
      if (orig == null || orig.deleted || !orig.isDebit) continue;
      if (orig.paymentStatus == PaymentStatuses.failed) continue;
      final deduction = link.refundAmount.clamp(0, personalExpensePaise);
      personalExpensePaise = (personalExpensePaise - deduction).clamp(0, personalExpensePaise);
      final catCurr = categoryBreakdownPaise[orig.categoryName] ?? 0;
      if (catCurr > 0) {
        final nextCat = (catCurr - link.refundAmount).clamp(0, catCurr);
        if (nextCat == 0) {
          categoryBreakdownPaise.remove(orig.categoryName);
        } else {
          categoryBreakdownPaise[orig.categoryName] = nextCat;
        }
      }
    }

    return PersonalAccountingSummary(
      personalIncomePaise: personalIncomePaise,
      personalExpensePaise: personalExpensePaise,
      netPersonalSavingsPaise: personalIncomePaise - personalExpensePaise,
      grossInflowPaise: grossInflowPaise,
      grossOutflowPaise: grossOutflowPaise,
      loansGivenPaise: loansGivenPaise,
      loansBorrowedPaise: loansBorrowedPaise,
      repaymentsReceivedPaise: repaymentsReceivedPaise,
      repaymentsPaidPaise: repaymentsPaidPaise,
      refundsReceivedPaise: refundsReceivedPaise,
      sharedRecoverableOutflowPaise: sharedRecoverableOutflowPaise,
      failedCount: failedCount,
      categoryBreakdownPaise: categoryBreakdownPaise,
    );
  }

  /// Calculates the minimum set of transfers that settles all unpaid group balances
  /// while preserving every member's exact integer-paise net entitlement (Blueprint §3.4 #22).
  static List<SimplifiedGroupTransfer> computeGroupDebtSimplification({
    required List<GroupMember> members,
    required List<GroupExpense> expenses,
    required List<GroupExpenseSplit> splits,
  }) {
    final activeMembers = members.where((m) => !m.deleted).toList();
    if (activeMembers.length < 2) return const [];

    final memberNames = {
      for (final m in activeMembers) m.id: m.displayName,
    };
    final expenseById = {
      for (final e in expenses.where((e) => !e.deleted)) e.id: e,
    };

    // Net balance per member: + means owed money by the group; - means owes money to the group
    final netByMember = <String, int>{
      for (final m in activeMembers) m.id: 0,
    };

    for (final split in splits) {
      if (split.deleted) continue;
      final exp = expenseById[split.expenseId];
      if (exp == null) continue;
      final payerId = exp.paidByMemberId;
      if (split.memberId == payerId) continue;

      final owed = split.remainingAmount;
      if (owed <= 0) continue;
      netByMember[payerId] = (netByMember[payerId] ?? 0) + owed;
      netByMember[split.memberId] = (netByMember[split.memberId] ?? 0) - owed;
    }

    final creditors = <({String id, int amount})>[];
    final debtors = <({String id, int amount})>[];

    netByMember.forEach((id, net) {
      if (net > 0) {
        creditors.add((id: id, amount: net));
      } else if (net < 0) {
        debtors.add((id: id, amount: -net));
      }
    });

    creditors.sort((a, b) => b.amount.compareTo(a.amount));
    debtors.sort((a, b) => b.amount.compareTo(a.amount));

    final transfers = <SimplifiedGroupTransfer>[];
    int cIdx = 0;
    int dIdx = 0;
    int cRem = creditors.isNotEmpty ? creditors[0].amount : 0;
    int dRem = debtors.isNotEmpty ? debtors[0].amount : 0;

    while (cIdx < creditors.length && dIdx < debtors.length) {
      final transfer = cRem < dRem ? cRem : dRem;
      if (transfer > 0) {
        final from = debtors[dIdx];
        final to = creditors[cIdx];
        transfers.add(SimplifiedGroupTransfer(
          fromMemberId: from.id,
          fromName: memberNames[from.id] ?? 'Member',
          toMemberId: to.id,
          toName: memberNames[to.id] ?? 'Member',
          amountPaise: transfer,
        ));
      }
      cRem -= transfer;
      dRem -= transfer;
      if (cRem == 0) {
        cIdx++;
        if (cIdx < creditors.length) cRem = creditors[cIdx].amount;
      }
      if (dRem == 0) {
        dIdx++;
        if (dIdx < debtors.length) dRem = debtors[dIdx].amount;
      }
    }

    return transfers;
  }
}

class PersonalAccountingSummary {
  final int personalIncomePaise;
  final int personalExpensePaise;
  final int netPersonalSavingsPaise;
  final int grossInflowPaise;
  final int grossOutflowPaise;
  final int loansGivenPaise;
  final int loansBorrowedPaise;
  final int repaymentsReceivedPaise;
  final int repaymentsPaidPaise;
  final int refundsReceivedPaise;
  final int sharedRecoverableOutflowPaise;
  final int failedCount;
  final Map<String, int> categoryBreakdownPaise;

  const PersonalAccountingSummary({
    required this.personalIncomePaise,
    required this.personalExpensePaise,
    required this.netPersonalSavingsPaise,
    required this.grossInflowPaise,
    required this.grossOutflowPaise,
    required this.loansGivenPaise,
    required this.loansBorrowedPaise,
    required this.repaymentsReceivedPaise,
    required this.repaymentsPaidPaise,
    required this.refundsReceivedPaise,
    required this.sharedRecoverableOutflowPaise,
    required this.failedCount,
    required this.categoryBreakdownPaise,
  });

  double get personalIncomeRupees => personalIncomePaise / 100.0;
  double get personalExpenseRupees => personalExpensePaise / 100.0;
  double get netPersonalSavingsRupees => netPersonalSavingsPaise / 100.0;

  double get savingsRatePercent {
    if (personalIncomePaise == 0) {
      return personalExpensePaise > 0 ? -100.0 : 0.0;
    }
    return (netPersonalSavingsPaise / personalIncomePaise) * 100.0;
  }

  Map<String, double> get categoryBreakdownRupees =>
      categoryBreakdownPaise.map((k, v) => MapEntry(k, v / 100.0));
}
