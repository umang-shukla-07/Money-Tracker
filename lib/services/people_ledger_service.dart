import '../models/people_models.dart';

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
}
