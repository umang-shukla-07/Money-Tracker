import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../models/category_model.dart';
import '../models/people_models.dart';
import '../providers/finance_provider.dart';
import '../services/people_ledger_service.dart';
import '../services/statement_parser.dart';
import '../theme/app_theme.dart';

class PeopleScreen extends StatefulWidget {
  const PeopleScreen({super.key});

  @override
  State<PeopleScreen> createState() => _PeopleScreenState();
}

class _PeopleScreenState extends State<PeopleScreen> {
  int _segment = 0; // 0: People, 1: Groups, 2: History

  static String _todayIso() {
    final now = DateTime.now();
    return '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final finance = context.watch<FinanceProvider>();
    final summary = finance.peopleSummary;

    return Scaffold(
      appBar: AppBar(
        title: const Text('People & Shared'),
        actions: [
          IconButton(
            tooltip: 'Create Group',
            icon: const Icon(Icons.group_add_outlined, color: AppTheme.primary),
            onPressed: _showCreateGroupDialog,
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          // 1. PEOPLE — SUMMARY Card
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'PEOPLE — SUMMARY',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 0.6,
                      color: AppTheme.textMuted,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text('People owe you',
                                style: TextStyle(
                                    fontSize: 11, color: AppTheme.textFaint)),
                            const SizedBox(height: 4),
                            Text(
                              formatInrPaise(summary.totalPeopleOweYou),
                              style: const TextStyle(
                                fontSize: 18,
                                fontFamily: 'monospace',
                                fontWeight: FontWeight.bold,
                                color: AppTheme.income,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text('You owe others',
                                style: TextStyle(
                                    fontSize: 11, color: AppTheme.textFaint)),
                            const SizedBox(height: 4),
                            Text(
                              formatInrPaise(summary.totalYouOweOthers),
                              style: const TextStyle(
                                fontSize: 18,
                                fontFamily: 'monospace',
                                fontWeight: FontWeight.bold,
                                color: AppTheme.expense,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  if (summary.sharedPersonalExpensesTotal > 0 ||
                      summary.sharedRecoverablePaidForOthers > 0) ...[
                    const Divider(height: 20),
                    Text(
                      'Shared accounting: ${formatInrPaise(summary.sharedPersonalExpensesTotal)} your share • ${formatInrPaise(summary.sharedRecoverablePaidForOthers)} recoverable from others',
                      style: const TextStyle(
                          fontSize: 11, color: AppTheme.textMuted),
                    ),
                  ],
                ],
              ),
            ),
          ),

          const SizedBox(height: 12),

          // 2. Quick Actions (PDF Section 4)
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                _QuickPill(
                  icon: Icons.call_made,
                  label: 'I gave money',
                  color: AppTheme.income,
                  onTap: () => _showDebtDialog(DebtDirections.lent),
                ),
                const SizedBox(width: 8),
                _QuickPill(
                  icon: Icons.call_received,
                  label: 'I borrowed money',
                  color: AppTheme.expense,
                  onTap: () => _showDebtDialog(DebtDirections.borrowed),
                ),
                const SizedBox(width: 8),
                _QuickPill(
                  icon: Icons.groups_outlined,
                  label: 'Group expense',
                  color: AppTheme.primary,
                  onTap: _openGroupExpenseFlow,
                ),
                const SizedBox(width: 8),
                _QuickPill(
                  icon: Icons.history,
                  label: 'History',
                  color: AppTheme.warning,
                  onTap: () => setState(() => _segment = 2),
                ),
              ],
            ),
          ),

          const SizedBox(height: 14),

          // 3. Sub-navigation: People | Groups | History
          Row(
            children: [
              _SegmentTab(
                label: 'People (${summary.personSummaries.length})',
                selected: _segment == 0,
                onTap: () => setState(() => _segment = 0),
              ),
              const SizedBox(width: 8),
              _SegmentTab(
                label: 'Groups (${finance.expenseGroups.length})',
                selected: _segment == 1,
                onTap: () => setState(() => _segment = 1),
              ),
              const SizedBox(width: 8),
              _SegmentTab(
                label: 'History',
                selected: _segment == 2,
                onTap: () => setState(() => _segment = 2),
              ),
            ],
          ),

          const SizedBox(height: 14),

          if (_segment == 0)
            _buildPeopleList(summary)
          else if (_segment == 1)
            _buildGroupsList(finance)
          else
            _buildHistoryList(finance),
        ],
      ),
    );
  }

  Widget _buildPeopleList(OverallPeopleSummary summary) {
    if (summary.personSummaries.isEmpty) {
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            children: [
              const Icon(Icons.people_outline,
                  size: 40, color: AppTheme.textMuted),
              const SizedBox(height: 10),
              const Text(
                'No people or lending entries yet',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 4),
              const Text(
                'Tap "I gave money", "I borrowed money", or "Group expense" above to track balances per person.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: AppTheme.textFaint),
              ),
            ],
          ),
        ),
      );
    }

    return Column(
      children: summary.personSummaries.map((p) {
        final net = p.netOwedToYou;
        final isOwedToYou = net > 0;
        final isZero = net == 0;
        final statusText = isZero
            ? 'Settled'
            : (isOwedToYou
                ? 'Owes you ${formatInrPaise(net)}'
                : 'You owe ${formatInrPaise(net.abs())}');

        return Card(
          margin: const EdgeInsets.only(bottom: 10),
          child: ListTile(
            onTap: () => _showPersonProfileSheet(p),
            leading: CircleAvatar(
              backgroundColor: isZero
                  ? AppTheme.surfaceSubtle
                  : (isOwedToYou
                      ? AppTheme.income.withOpacity(0.15)
                      : AppTheme.expense.withOpacity(0.15)),
              child: Text(
                p.person.name.isNotEmpty ? p.person.name[0].toUpperCase() : '?',
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  color: isZero
                      ? AppTheme.textMuted
                      : (isOwedToYou ? AppTheme.income : AppTheme.expense),
                ),
              ),
            ),
            title: Text(p.person.name,
                style:
                    const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
            subtitle: Text(
              'Lent rem: ${formatInrPaise(p.lentRemaining)} • Borrowed rem: ${formatInrPaise(p.borrowedRemaining)} • Group net: ${formatInrPaise((p.groupOwedToYou - p.groupYouOweThem).abs())}',
              style: const TextStyle(fontSize: 10.5, color: AppTheme.textFaint),
            ),
            trailing: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  statusText,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontFamily: 'monospace',
                    fontWeight: FontWeight.bold,
                    color: isZero
                        ? AppTheme.textMuted
                        : (isOwedToYou ? AppTheme.income : AppTheme.expense),
                  ),
                ),
                const Icon(Icons.chevron_right,
                    size: 16, color: AppTheme.textFaint),
              ],
            ),
          ),
        );
      }).toList(),
    );
  }

  Widget _buildGroupsList(FinanceProvider finance) {
    final groups = finance.expenseGroups;
    if (groups.isEmpty) {
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            children: [
              const Icon(Icons.groups_outlined,
                  size: 40, color: AppTheme.textMuted),
              const SizedBox(height: 10),
              const Text('No expense groups yet',
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold)),
              const SizedBox(height: 4),
              const Text(
                'Create a group (e.g. "College Friends" or "Manali Trip") to split bills equally or by custom shares.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: AppTheme.textFaint),
              ),
              const SizedBox(height: 14),
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppTheme.primary,
                  foregroundColor: Colors.black,
                ),
                onPressed: _showCreateGroupDialog,
                icon: const Icon(Icons.group_add, size: 18),
                label: const Text('Create Group',
                    style: TextStyle(fontWeight: FontWeight.bold)),
              ),
            ],
          ),
        ),
      );
    }

    return Column(
      children: groups.map((group) {
        final members = finance.groupMembers
            .where((m) => m.groupId == group.id && !m.deleted)
            .toList();
        final expenses = finance.groupExpenses
            .where((e) => e.groupId == group.id && !e.deleted)
            .toList();

        return Card(
          margin: const EdgeInsets.only(bottom: 12),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(group.name,
                              style: const TextStyle(
                                  fontSize: 15, fontWeight: FontWeight.bold)),
                          Text(
                            '${members.length} members • ${expenses.length} expenses',
                            style: const TextStyle(
                                fontSize: 11, color: AppTheme.textFaint),
                          ),
                        ],
                      ),
                    ),
                    TextButton.icon(
                      onPressed: () => _showAddGroupMemberDialog(group),
                      icon: const Icon(Icons.person_add_alt_1, size: 15),
                      label:
                          const Text('Member', style: TextStyle(fontSize: 11)),
                    ),
                    ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppTheme.primary,
                        foregroundColor: Colors.black,
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 6),
                      ),
                      onPressed: () => _showGroupExpenseDialog(group),
                      child: const Text('+ Split',
                          style: TextStyle(
                              fontSize: 11, fontWeight: FontWeight.bold)),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: members.map((m) {
                    return Chip(
                      label: Text(m.displayName,
                          style: const TextStyle(fontSize: 11)),
                      backgroundColor: AppTheme.surfaceSubtle,
                      deleteIcon:
                          m.isSelf ? null : const Icon(Icons.close, size: 14),
                      onDeleted: m.isSelf
                          ? null
                          : () => finance.removeMemberFromGroup(m.id),
                    );
                  }).toList(),
                ),
                if (expenses.isNotEmpty) ...[
                  const Divider(height: 20),
                  ...expenses.map((exp) {
                    final expSplits = finance.groupSplits
                        .where((s) => s.expenseId == exp.id && !s.deleted)
                        .toList();
                    final payerMatches = members
                        .where((m) => m.id == exp.paidByMemberId)
                        .map((m) => m.displayName)
                        .toList();
                    final payerName = payerMatches.isNotEmpty
                        ? payerMatches.first
                        : (exp.paidByIsSelf ? 'You' : 'Member');

                    return Container(
                      margin: const EdgeInsets.only(bottom: 10),
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: AppTheme.surfaceSubtle,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: AppTheme.border),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Expanded(
                                child: Text(
                                  '${exp.title} • Paid by $payerName',
                                  style: const TextStyle(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w600),
                                ),
                              ),
                              Text(
                                formatInrPaise(exp.totalAmount),
                                style: const TextStyle(
                                  fontSize: 12.5,
                                  fontFamily: 'monospace',
                                  fontWeight: FontWeight.bold,
                                  color: AppTheme.primary,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Text(
                            '${exp.date} • ${exp.splitMode.toUpperCase()} split',
                            style: const TextStyle(
                                fontSize: 10.5, color: AppTheme.textFaint),
                          ),
                          const SizedBox(height: 8),
                          ...expSplits.map((s) {
                            final isPayer = s.memberId == exp.paidByMemberId;
                            return Padding(
                              padding: const EdgeInsets.symmetric(vertical: 3),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      s.memberName,
                                      style: const TextStyle(fontSize: 11.5),
                                    ),
                                  ),
                                  Text(
                                    'Share ${formatInrPaise(s.shareAmount)}',
                                    style: const TextStyle(
                                        fontSize: 10.5,
                                        color: AppTheme.textMuted),
                                  ),
                                  const SizedBox(width: 8),
                                  if (isPayer)
                                    const Text(
                                      'Paid bill',
                                      style: TextStyle(
                                          fontSize: 10.5,
                                          color: AppTheme.primary),
                                    )
                                  else if (s.isSettled)
                                    const Text(
                                      'Settled',
                                      style: TextStyle(
                                          fontSize: 10.5,
                                          color: AppTheme.income,
                                          fontWeight: FontWeight.w600),
                                    )
                                  else
                                    Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(
                                          'Rem ${formatInrPaise(s.remainingAmount)}',
                                          style: const TextStyle(
                                              fontSize: 10.5,
                                              color: AppTheme.warning,
                                              fontWeight: FontWeight.w600),
                                        ),
                                        if (s.personId != null ||
                                            (s.isSelf &&
                                                !exp.paidByIsSelf)) ...[
                                          const SizedBox(width: 6),
                                          InkWell(
                                            onTap: () {
                                              final targetPersonId = s.isSelf
                                                  ? members
                                                      .firstWhere((m) =>
                                                          m.id ==
                                                          exp.paidByMemberId)
                                                      .personId
                                                  : s.personId;
                                              if (targetPersonId != null) {
                                                _showRepaymentDialog(
                                                  personId: targetPersonId,
                                                  personName: s.isSelf
                                                      ? payerName
                                                      : s.memberName,
                                                  groupSplitId: s.id,
                                                  remainingPaise:
                                                      s.remainingAmount,
                                                  direction: exp.paidByIsSelf
                                                      ? 'received'
                                                      : 'paid',
                                                );
                                              }
                                            },
                                            child: Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                      horizontal: 6,
                                                      vertical: 2),
                                              decoration: BoxDecoration(
                                                color: AppTheme.primary
                                                    .withOpacity(0.18),
                                                borderRadius:
                                                    BorderRadius.circular(6),
                                              ),
                                              child: const Text(
                                                'Settle',
                                                style: TextStyle(
                                                  fontSize: 10,
                                                  fontWeight: FontWeight.bold,
                                                  color: AppTheme.primary,
                                                ),
                                              ),
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                ],
                              ),
                            );
                          }),
                        ],
                      ),
                    );
                  }),
                ],
              ],
            ),
          ),
        );
      }).toList(),
    );
  }

  Widget _buildHistoryList(FinanceProvider finance) {
    final peopleById = {for (final p in finance.people) p.id: p.name};
    final items = <({
      String date,
      String title,
      String subtitle,
      int paise,
      bool positive
    })>[];

    for (final d in finance.personDebts) {
      final name = peopleById[d.personId] ?? 'Contact';
      items.add((
        date: d.date,
        title: d.isLent ? 'Lent to $name' : 'Borrowed from $name',
        subtitle:
            '${d.reason ?? 'Personal'} • ${d.statusLabel} (Rem: ${formatInrPaise(d.remainingAmount)})',
        paise: d.principalAmount,
        positive: d.isLent,
      ));
    }

    for (final r in finance.debtRepayments) {
      final name = peopleById[r.personId] ?? 'Contact';
      items.add((
        date: r.date,
        title:
            r.direction == 'received' ? 'Repayment from $name' : 'Repaid $name',
        subtitle: r.notes ?? 'Repayment recorded',
        paise: r.amount,
        positive: r.direction == 'received',
      ));
    }

    for (final e in finance.groupExpenses) {
      items.add((
        date: e.date,
        title: 'Group: ${e.title}',
        subtitle: e.paidByIsSelf
            ? 'You paid total bill (${e.splitMode} split)'
            : 'Paid by another group member (${e.splitMode} split)',
        paise: e.totalAmount,
        positive: e.paidByIsSelf,
      ));
    }

    items.sort((a, b) => b.date.compareTo(a.date));

    if (items.isEmpty) {
      return const Card(
        child: Padding(
          padding: EdgeInsets.all(20),
          child: Center(
            child: Text(
              'No lending, borrowing, repayment, or shared expense history yet.',
              style: TextStyle(fontSize: 12, color: AppTheme.textFaint),
              textAlign: TextAlign.center,
            ),
          ),
        ),
      );
    }

    return Column(
      children: items.map((item) {
        return Card(
          margin: const EdgeInsets.only(bottom: 8),
          child: ListTile(
            title: Text(item.title,
                style:
                    const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
            subtitle: Text('${item.date} • ${item.subtitle}',
                style:
                    const TextStyle(fontSize: 11, color: AppTheme.textFaint)),
            trailing: Text(
              formatInrPaise(item.paise),
              style: TextStyle(
                fontSize: 12.5,
                fontFamily: 'monospace',
                fontWeight: FontWeight.bold,
                color: item.positive ? AppTheme.income : AppTheme.expense,
              ),
            ),
          ),
        );
      }).toList(),
    );
  }

  void _showPersonProfileSheet(PersonBalanceSummary summary) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppTheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return DraggableScrollableSheet(
          initialChildSize: 0.72,
          minChildSize: 0.45,
          maxChildSize: 0.92,
          expand: false,
          builder: (_, scrollCtrl) {
            return ListView(
              controller: scrollCtrl,
              padding: const EdgeInsets.all(20),
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      summary.person.name,
                      style: const TextStyle(
                          fontSize: 18, fontWeight: FontWeight.bold),
                    ),
                    Text(
                      summary.netOwedToYou >= 0
                          ? 'Owes you ${formatInrPaise(summary.netOwedToYou)}'
                          : 'You owe ${formatInrPaise(summary.netOwedToYou.abs())}',
                      style: TextStyle(
                        fontSize: 13,
                        fontFamily: 'monospace',
                        fontWeight: FontWeight.bold,
                        color: summary.netOwedToYou >= 0
                            ? AppTheme.income
                            : AppTheme.expense,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: AppTheme.surfaceSubtle,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: AppTheme.border),
                  ),
                  child: Column(
                    children: [
                      _SummaryRow(
                          'Total Lent', formatInrPaise(summary.lentTotal)),
                      _SummaryRow('Total Returned',
                          formatInrPaise(summary.lentReturned)),
                      _SummaryRow('Lent Outstanding',
                          formatInrPaise(summary.lentRemaining)),
                      const Divider(height: 14),
                      _SummaryRow('Total Borrowed',
                          formatInrPaise(summary.borrowedTotal)),
                      _SummaryRow('Borrowed Repaid',
                          formatInrPaise(summary.borrowedRepaid)),
                      _SummaryRow('Borrowed Outstanding',
                          formatInrPaise(summary.borrowedRemaining)),
                      const Divider(height: 14),
                      _SummaryRow('Shared Group (They Owe You)',
                          formatInrPaise(summary.groupOwedToYou)),
                      _SummaryRow('Shared Group (You Owe Them)',
                          formatInrPaise(summary.groupYouOweThem)),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                if (summary.debts.isNotEmpty) ...[
                  const Text('PERSONAL LENDING & BORROWING',
                      style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: AppTheme.textMuted)),
                  const SizedBox(height: 8),
                  ...summary.debts.map((d) {
                    return Card(
                      color: AppTheme.surfaceSubtle,
                      margin: const EdgeInsets.only(bottom: 8),
                      child: ListTile(
                        title: Text(
                          '${d.isLent ? 'Lent' : 'Borrowed'} ${formatInrPaise(d.principalAmount)}',
                          style: const TextStyle(
                              fontSize: 13, fontWeight: FontWeight.w600),
                        ),
                        subtitle: Text(
                          '${d.date} • ${d.reason ?? 'No reason'} • Paid ${formatInrPaise(d.paidAmount)} • Rem ${formatInrPaise(d.remainingAmount)}',
                          style: const TextStyle(
                              fontSize: 11, color: AppTheme.textFaint),
                        ),
                        trailing: d.isSettled
                            ? const Text('Settled',
                                style: TextStyle(
                                    fontSize: 11, color: AppTheme.income))
                            : ElevatedButton(
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: AppTheme.primary,
                                  foregroundColor: Colors.black,
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 10, vertical: 4),
                                ),
                                onPressed: () {
                                  Navigator.pop(ctx);
                                  _showRepaymentDialog(
                                    personId: summary.person.id,
                                    personName: summary.person.name,
                                    debtId: d.id,
                                    remainingPaise: d.remainingAmount,
                                    direction: d.isLent ? 'received' : 'paid',
                                  );
                                },
                                child: const Text('Repay',
                                    style: TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.bold)),
                              ),
                      ),
                    );
                  }),
                ],
                if (summary.repayments.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  const Text('PAYMENT HISTORY',
                      style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: AppTheme.textMuted)),
                  const SizedBox(height: 8),
                  ...summary.repayments.map((r) {
                    return ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        r.direction == 'received'
                            ? 'Received ${formatInrPaise(r.amount)}'
                            : 'Paid ${formatInrPaise(r.amount)}',
                        style: const TextStyle(fontSize: 12.5),
                      ),
                      subtitle: Text(
                        '${r.date}${r.notes != null ? ' • ${r.notes}' : ''}',
                        style: const TextStyle(
                            fontSize: 11, color: AppTheme.textFaint),
                      ),
                    );
                  }),
                ],
              ],
            );
          },
        );
      },
    );
  }

  void _showDebtDialog(String direction) {
    final finance = context.read<FinanceProvider>();
    final nameCtrl = TextEditingController();
    final amountCtrl = TextEditingController();
    final reasonCtrl = TextEditingController();
    final dueCtrl = TextEditingController();
    final notesCtrl = TextEditingController();
    final isLent = direction == DebtDirections.lent;
    String? errText;

    showDialog(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setDialogState) {
            return AlertDialog(
              backgroundColor: AppTheme.surface,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16)),
              title: Text(
                isLent ? 'I Gave Money (Lent)' : 'I Borrowed Money',
                style:
                    const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
              ),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (finance.people.isNotEmpty) ...[
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: finance.people.take(6).map((p) {
                          return ActionChip(
                            label: Text(p.name,
                                style: const TextStyle(fontSize: 11)),
                            onPressed: () => nameCtrl.text = p.name,
                          );
                        }).toList(),
                      ),
                      const SizedBox(height: 8),
                    ],
                    TextField(
                      controller: nameCtrl,
                      textCapitalization: TextCapitalization.words,
                      decoration: const InputDecoration(
                        labelText: 'Person Name',
                        hintText: 'e.g. Rahul',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: amountCtrl,
                      keyboardType:
                          const TextInputType.numberWithOptions(decimal: true),
                      decoration: const InputDecoration(
                        prefixText: '₹ ',
                        labelText: 'Amount',
                        hintText: '500.00',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: reasonCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Reason (Optional)',
                        hintText: 'e.g. Lunch, Cab, Rent share',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: dueCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Expected Return Date (Optional)',
                        hintText: 'YYYY-MM-DD',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: notesCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Notes (Optional)',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    if (errText != null) ...[
                      const SizedBox(height: 8),
                      Text(errText!,
                          style: const TextStyle(
                              fontSize: 11, color: AppTheme.expense)),
                    ],
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('Cancel',
                      style: TextStyle(color: AppTheme.textMuted)),
                ),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppTheme.primary,
                    foregroundColor: Colors.black,
                  ),
                  onPressed: () async {
                    final name = nameCtrl.text.trim();
                    final paise =
                        IndianNumberParser.parseToPaise(amountCtrl.text.trim());
                    if (name.isEmpty) {
                      setDialogState(
                          () => errText = 'Enter the person\'s name.');
                      return;
                    }
                    if (paise == null || paise <= 0) {
                      setDialogState(
                          () => errText = 'Enter a valid amount > ₹0.');
                      return;
                    }
                    if (ctx.mounted) Navigator.pop(ctx);
                    await finance.recordPersonDebt(
                      personName: name,
                      direction: direction,
                      amountPaise: paise,
                      dateIso: _todayIso(),
                      reason: reasonCtrl.text,
                      dueDate: dueCtrl.text,
                      notes: notesCtrl.text,
                    );
                    if (mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(isLent
                              ? 'Recorded ${formatInrPaise(paise)} lent to $name.'
                              : 'Recorded ${formatInrPaise(paise)} borrowed from $name.'),
                        ),
                      );
                    }
                  },
                  child: const Text('Save',
                      style: TextStyle(fontWeight: FontWeight.bold)),
                ),
              ],
            );
          },
        );
      },
    );
  }

  void _showRepaymentDialog({
    required String personId,
    required String personName,
    String? debtId,
    String? groupSplitId,
    required int remainingPaise,
    required String direction,
  }) {
    final finance = context.read<FinanceProvider>();
    final amountCtrl = TextEditingController(
      text: (remainingPaise / 100.0).toStringAsFixed(2),
    );
    final notesCtrl = TextEditingController();
    String? errText;

    showDialog(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setDialogState) {
            return AlertDialog(
              backgroundColor: AppTheme.surface,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16)),
              title: Text(
                direction == 'received'
                    ? 'Payment from $personName'
                    : 'Repay $personName',
                style:
                    const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
              ),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Remaining balance: ${formatInrPaise(remainingPaise)} (partial repayments supported)',
                    style: const TextStyle(
                        fontSize: 12, color: AppTheme.textMuted),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: amountCtrl,
                    keyboardType:
                        const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(
                      prefixText: '₹ ',
                      labelText: 'Repayment Amount',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: notesCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Notes (Optional)',
                      hintText: 'e.g. Paid via UPI',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  if (errText != null) ...[
                    const SizedBox(height: 8),
                    Text(errText!,
                        style: const TextStyle(
                            fontSize: 11, color: AppTheme.expense)),
                  ],
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('Cancel',
                      style: TextStyle(color: AppTheme.textMuted)),
                ),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppTheme.primary,
                    foregroundColor: Colors.black,
                  ),
                  onPressed: () async {
                    final paise =
                        IndianNumberParser.parseToPaise(amountCtrl.text.trim());
                    if (paise == null || paise <= 0) {
                      setDialogState(
                          () => errText = 'Enter a valid repayment amount.');
                      return;
                    }
                    if (paise > remainingPaise) {
                      setDialogState(() => errText =
                          'Cannot exceed remaining ${formatInrPaise(remainingPaise)}.');
                      return;
                    }
                    if (ctx.mounted) Navigator.pop(ctx);
                    await finance.recordDebtRepayment(
                      personId: personId,
                      debtId: debtId,
                      groupSplitId: groupSplitId,
                      amountPaise: paise,
                      direction: direction,
                      dateIso: _todayIso(),
                      notes: notesCtrl.text,
                    );
                    if (mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                              'Recorded ${formatInrPaise(paise)} repayment.'),
                        ),
                      );
                    }
                  },
                  child: const Text('Record Payment',
                      style: TextStyle(fontWeight: FontWeight.bold)),
                ),
              ],
            );
          },
        );
      },
    );
  }

  void _showCreateGroupDialog() {
    final finance = context.read<FinanceProvider>();
    final nameCtrl = TextEditingController();
    final membersCtrl = TextEditingController();
    String? errText;

    showDialog(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setDialogState) {
            return AlertDialog(
              backgroundColor: AppTheme.surface,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16)),
              title: const Text('Create Expense Group',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextField(
                    controller: nameCtrl,
                    textCapitalization: TextCapitalization.words,
                    decoration: const InputDecoration(
                      labelText: 'Group Name',
                      hintText: 'e.g. College Friends, Manali Trip',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: membersCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Members (comma separated)',
                      hintText: 'Rahul, Aman, Rohit, Mohit',
                      helperText: '"You" are added automatically.',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  if (errText != null) ...[
                    const SizedBox(height: 8),
                    Text(errText!,
                        style: const TextStyle(
                            fontSize: 11, color: AppTheme.expense)),
                  ],
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('Cancel',
                      style: TextStyle(color: AppTheme.textMuted)),
                ),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppTheme.primary,
                    foregroundColor: Colors.black,
                  ),
                  onPressed: () async {
                    final name = nameCtrl.text.trim();
                    if (name.isEmpty) {
                      setDialogState(() => errText = 'Enter a group name.');
                      return;
                    }
                    final memberNames = membersCtrl.text
                        .split(',')
                        .map((s) => s.trim())
                        .where((s) => s.isNotEmpty)
                        .toList();
                    if (ctx.mounted) Navigator.pop(ctx);
                    await finance.createExpenseGroup(
                      name: name,
                      memberNames: memberNames,
                    );
                    if (mounted) {
                      setState(() => _segment = 1);
                    }
                  },
                  child: const Text('Create',
                      style: TextStyle(fontWeight: FontWeight.bold)),
                ),
              ],
            );
          },
        );
      },
    );
  }

  void _showAddGroupMemberDialog(ExpenseGroup group) {
    final finance = context.read<FinanceProvider>();
    final memberCtrl = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppTheme.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text('Add Member to ${group.name}',
            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
        content: TextField(
          controller: memberCtrl,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(
            labelText: 'Member Name',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () async {
              final n = memberCtrl.text.trim();
              if (n.isNotEmpty) {
                if (ctx.mounted) Navigator.pop(ctx);
                await finance.addMemberToGroup(
                    groupId: group.id, memberName: n);
              }
            },
            child: const Text('Add'),
          ),
        ],
      ),
    );
  }

  void _openGroupExpenseFlow() {
    final finance = context.read<FinanceProvider>();
    if (finance.expenseGroups.isEmpty) {
      _showCreateGroupDialog();
      return;
    }
    if (finance.expenseGroups.length == 1) {
      _showGroupExpenseDialog(finance.expenseGroups.first);
      return;
    }
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppTheme.surface,
        title: const Text('Select Group',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: finance.expenseGroups.map((g) {
            return ListTile(
              title: Text(g.name),
              onTap: () {
                Navigator.pop(ctx);
                _showGroupExpenseDialog(g);
              },
            );
          }).toList(),
        ),
      ),
    );
  }

  void _showGroupExpenseDialog(ExpenseGroup group) {
    final finance = context.read<FinanceProvider>();
    final members = finance.groupMembers
        .where((m) => m.groupId == group.id && !m.deleted)
        .toList();
    if (members.isEmpty) return;

    final titleCtrl = TextEditingController();
    final totalCtrl = TextEditingController();
    String paidById =
        members.firstWhere((m) => m.isSelf, orElse: () => members.first).id;
    String splitMode = 'equal';
    String categoryName = CategoryModel.defaultCategories.first.name;
    final customCtrls = {
      for (final m in members) m.id: TextEditingController(),
    };
    String? errText;

    showDialog(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setDialogState) {
            return AlertDialog(
              backgroundColor: AppTheme.surface,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16)),
              title: Text('Split Bill in ${group.name}',
                  style: const TextStyle(
                      fontSize: 16, fontWeight: FontWeight.bold)),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TextField(
                      controller: titleCtrl,
                      textCapitalization: TextCapitalization.words,
                      decoration: const InputDecoration(
                        labelText: 'Expense Title',
                        hintText: 'e.g. Team Dinner, Cab',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: totalCtrl,
                      keyboardType:
                          const TextInputType.numberWithOptions(decimal: true),
                      decoration: const InputDecoration(
                        prefixText: '₹ ',
                        labelText: 'Total Bill Amount',
                        hintText: '2000.00',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 10),
                    DropdownButtonFormField<String>(
                      value: paidById,
                      dropdownColor: AppTheme.surface,
                      decoration: const InputDecoration(
                        labelText: 'Paid By',
                        border: OutlineInputBorder(),
                      ),
                      items: members
                          .map((m) => DropdownMenuItem(
                              value: m.id, child: Text(m.displayName)))
                          .toList(),
                      onChanged: (v) {
                        if (v != null) setDialogState(() => paidById = v);
                      },
                    ),
                    const SizedBox(height: 10),
                    DropdownButtonFormField<String>(
                      value: categoryName,
                      dropdownColor: AppTheme.surface,
                      decoration: const InputDecoration(
                        labelText: 'Personal Share Category',
                        border: OutlineInputBorder(),
                      ),
                      items: CategoryModel.defaultCategories
                          .map((c) => DropdownMenuItem(
                              value: c.name, child: Text(c.name)))
                          .toList(),
                      onChanged: (v) {
                        if (v != null) setDialogState(() => categoryName = v);
                      },
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        ChoiceChip(
                          label: const Text('Equal Split'),
                          selected: splitMode == 'equal',
                          onSelected: (_) =>
                              setDialogState(() => splitMode = 'equal'),
                        ),
                        const SizedBox(width: 8),
                        ChoiceChip(
                          label: const Text('Custom Shares'),
                          selected: splitMode == 'custom',
                          onSelected: (_) =>
                              setDialogState(() => splitMode = 'custom'),
                        ),
                      ],
                    ),
                    if (splitMode == 'custom') ...[
                      const SizedBox(height: 10),
                      ...members.map((m) {
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: TextField(
                            controller: customCtrls[m.id],
                            keyboardType: const TextInputType.numberWithOptions(
                                decimal: true),
                            decoration: InputDecoration(
                              prefixText: '₹ ',
                              labelText: '${m.displayName} share',
                              border: const OutlineInputBorder(),
                            ),
                          ),
                        );
                      }),
                    ],
                    if (errText != null) ...[
                      const SizedBox(height: 8),
                      Text(errText!,
                          style: const TextStyle(
                              fontSize: 11, color: AppTheme.expense)),
                    ],
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('Cancel',
                      style: TextStyle(color: AppTheme.textMuted)),
                ),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppTheme.primary,
                    foregroundColor: Colors.black,
                  ),
                  onPressed: () async {
                    final title = titleCtrl.text.trim();
                    final totalPaise =
                        IndianNumberParser.parseToPaise(totalCtrl.text.trim());
                    if (title.isEmpty) {
                      setDialogState(() => errText = 'Enter expense title.');
                      return;
                    }
                    if (totalPaise == null || totalPaise <= 0) {
                      setDialogState(
                          () => errText = 'Enter a valid bill amount > ₹0.');
                      return;
                    }

                    final Map<String, int> shares = {};
                    if (splitMode == 'equal') {
                      final splitAmounts =
                          PeopleLedgerService.computeEqualSplits(
                              totalPaise, members.length);
                      for (int i = 0; i < members.length; i++) {
                        shares[members[i].id] = splitAmounts[i];
                      }
                    } else {
                      int customSum = 0;
                      for (final m in members) {
                        final raw = customCtrls[m.id]!.text.trim();
                        final p = raw.isEmpty
                            ? 0
                            : (IndianNumberParser.parseToPaise(raw) ?? -1);
                        if (p < 0) {
                          setDialogState(() =>
                              errText = 'Invalid amount for ${m.displayName}.');
                          return;
                        }
                        shares[m.id] = p;
                        customSum += p;
                      }
                      if (customSum != totalPaise) {
                        setDialogState(() => errText =
                            'Shares total ${formatInrPaise(customSum)}, must equal ${formatInrPaise(totalPaise)}.');
                        return;
                      }
                    }

                    if (ctx.mounted) Navigator.pop(ctx);
                    await finance.recordGroupExpense(
                      groupId: group.id,
                      title: title,
                      totalAmountPaise: totalPaise,
                      paidByMemberId: paidById,
                      splitMode: splitMode,
                      memberSharesPaise: shares,
                      categoryName: categoryName,
                      dateIso: _todayIso(),
                    );
                    if (mounted) {
                      setState(() => _segment = 1);
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text(
                              'Group expense split saved (personal share separated).'),
                        ),
                      );
                    }
                  },
                  child: const Text('Save Split',
                      style: TextStyle(fontWeight: FontWeight.bold)),
                ),
              ],
            );
          },
        );
      },
    );
  }
}

class _QuickPill extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;

  const _QuickPill({
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return OutlinedButton.icon(
      style: OutlinedButton.styleFrom(
        foregroundColor: color,
        side: BorderSide(color: color.withOpacity(0.4)),
        backgroundColor: AppTheme.surface,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      ),
      onPressed: onTap,
      icon: Icon(icon, size: 15),
      label: Text(label,
          style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600)),
    );
  }
}

class _SegmentTab extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _SegmentTab({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 8),
          decoration: BoxDecoration(
            color: selected ? AppTheme.primary : AppTheme.surface,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
                color: selected ? AppTheme.primary : AppTheme.border),
          ),
          child: Text(
            label,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.bold,
              color: selected ? Colors.black : AppTheme.textMuted,
            ),
          ),
        ),
      ),
    );
  }
}

class _SummaryRow extends StatelessWidget {
  final String label;
  final String value;

  const _SummaryRow(this.label, this.value);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label,
              style: const TextStyle(fontSize: 12, color: AppTheme.textMuted)),
          Text(value,
              style: const TextStyle(
                  fontSize: 12,
                  fontFamily: 'monospace',
                  fontWeight: FontWeight.bold)),
        ],
      ),
    );
  }
}
