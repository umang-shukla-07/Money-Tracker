import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../models/category_model.dart';
import '../models/people_models.dart';
import '../models/transaction_model.dart';
import '../providers/finance_provider.dart';
import '../theme/app_theme.dart';

class TransactionsScreen extends StatelessWidget {
  const TransactionsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final finance = context.watch<FinanceProvider>();
    final txns = finance.transactions;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Transactions'),
        actions: [
          Center(
            child: Padding(
              padding: const EdgeInsets.only(right: 16),
              child: Text(
                '${txns.length} entries',
                style: const TextStyle(fontSize: 12, color: AppTheme.textFaint),
              ),
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          // Search & Filter Header
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: TextField(
              onChanged: (q) => finance.setSearchQuery(q),
              style: const TextStyle(fontSize: 13),
              decoration: InputDecoration(
                hintText: 'Search merchant, description...',
                hintStyle:
                    const TextStyle(fontSize: 13, color: AppTheme.textFaint),
                prefixIcon: const Icon(Icons.search,
                    size: 18, color: AppTheme.textMuted),
                contentPadding: const EdgeInsets.symmetric(vertical: 8),
                filled: true,
                fillColor: AppTheme.surface,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: const BorderSide(color: AppTheme.border),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: const BorderSide(color: AppTheme.border),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: const BorderSide(color: AppTheme.primary),
                ),
              ),
            ),
          ),

          // Filter Chips
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Row(
              children: [
                _FilterChip(
                  label: 'All',
                  isSelected: finance.selectedAmountRange == 'all',
                  onTap: () => finance.setAmountRange('all'),
                ),
                const SizedBox(width: 8),
                _FilterChip(
                  label: 'Under ₹500',
                  isSelected: finance.selectedAmountRange == 'under_500',
                  onTap: () => finance.setAmountRange('under_500'),
                ),
                const SizedBox(width: 8),
                _FilterChip(
                  label: '₹500–₹5k',
                  isSelected: finance.selectedAmountRange == '500_to_5000',
                  onTap: () => finance.setAmountRange('500_to_5000'),
                ),
                const SizedBox(width: 8),
                _FilterChip(
                  label: 'Over ₹5k',
                  isSelected: finance.selectedAmountRange == 'over_5000',
                  onTap: () => finance.setAmountRange('over_5000'),
                ),
                const SizedBox(width: 8),
                _FilterChip(
                  label: 'Income Only',
                  isSelected: finance.selectedAmountRange == 'income',
                  onTap: () => finance.setAmountRange('income'),
                ),
                const SizedBox(width: 8),
                PopupMenuButton<String>(
                  color: AppTheme.surface,
                  onSelected: finance.setCategoryFilter,
                  itemBuilder: (_) => [
                    const PopupMenuItem(
                        value: 'all', child: Text('All Categories')),
                    ...CategoryModel.defaultCategories.map(
                      (c) => PopupMenuItem(value: c.name, child: Text(c.name)),
                    ),
                  ],
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    decoration: BoxDecoration(
                      color: finance.selectedCategory != 'all'
                          ? AppTheme.primary
                          : AppTheme.surface,
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(
                        color: finance.selectedCategory != 'all'
                            ? AppTheme.primary
                            : AppTheme.border,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          finance.selectedCategory == 'all'
                              ? 'Category ▾'
                              : '${finance.selectedCategory} ▾',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: finance.selectedCategory != 'all'
                                ? Colors.black
                                : AppTheme.textMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                PopupMenuButton<String>(
                  color: AppTheme.surface,
                  onSelected: finance.setPurposeFilter,
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: 'all', child: Text('All Purposes')),
                    PopupMenuItem(value: 'ordinary', child: Text('Ordinary')),
                    PopupMenuItem(value: 'loan', child: Text('Loan')),
                    PopupMenuItem(value: 'repayment', child: Text('Repayment')),
                    PopupMenuItem(
                        value: 'shared_expense', child: Text('Shared Expense')),
                    PopupMenuItem(value: 'gift', child: Text('Gift')),
                    PopupMenuItem(value: 'refund', child: Text('Refund')),
                  ],
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    decoration: BoxDecoration(
                      color: finance.selectedPurpose != 'all'
                          ? AppTheme.primary
                          : AppTheme.surface,
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(
                        color: finance.selectedPurpose != 'all'
                            ? AppTheme.primary
                            : AppTheme.border,
                      ),
                    ),
                    child: Text(
                      finance.selectedPurpose == 'all'
                          ? 'Purpose ▾'
                          : '${finance.selectedPurpose} ▾',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: finance.selectedPurpose != 'all'
                            ? Colors.black
                            : AppTheme.textMuted,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(height: 8),

          // Transaction List
          Expanded(
            child: txns.isEmpty
                ? const Center(
                    child: Text(
                      'No transactions match your search.',
                      style: TextStyle(color: AppTheme.textFaint),
                    ),
                  )
                : ListView.separated(
                    padding: const EdgeInsets.all(16),
                    itemCount: txns.length,
                    separatorBuilder: (context, index) =>
                        const SizedBox(height: 8),
                    itemBuilder: (context, index) {
                      final t = txns[index];
                      return InkWell(
                        borderRadius: BorderRadius.circular(14),
                        onTap: () => showTransactionDetailSheet(context, t),
                        child: Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: AppTheme.surface,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: AppTheme.border),
                          ),
                          child: Row(
                            children: [
                              CircleAvatar(
                                radius: 18,
                                backgroundColor: t.isCredit
                                    ? AppTheme.income.withOpacity(0.12)
                                    : AppTheme.expense.withOpacity(0.12),
                                child: Icon(
                                  t.isCredit
                                      ? Icons.arrow_downward
                                      : Icons.arrow_upward,
                                  size: 16,
                                  color: t.isCredit
                                      ? AppTheme.income
                                      : AppTheme.expense,
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      t.cleanMerchantName,
                                      style: const TextStyle(
                                          fontSize: 13,
                                          fontWeight: FontWeight.w600),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    const SizedBox(height: 2),
                                    Row(
                                      children: [
                                        Flexible(
                                          child: Text(
                                            '${t.date}${t.txTime != null ? ' ${t.txTime!.substring(0, 5)}' : ''} • ${t.categoryName}${t.syncEnabled ? '' : ' • Local-only'}',
                                            style: const TextStyle(
                                                fontSize: 11,
                                                color: AppTheme.textFaint),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ),
                                        if (t.purpose !=
                                            TransactionPurposes.ordinary) ...[
                                          const SizedBox(width: 6),
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                                horizontal: 5, vertical: 1),
                                            decoration: BoxDecoration(
                                              color: AppTheme.primary
                                                  .withOpacity(0.16),
                                              borderRadius:
                                                  BorderRadius.circular(4),
                                            ),
                                            child: Text(
                                              t.purpose.toUpperCase(),
                                              style: const TextStyle(
                                                fontSize: 8.5,
                                                fontWeight: FontWeight.w700,
                                                color: AppTheme.primary,
                                              ),
                                            ),
                                          ),
                                        ],
                                        if (t.paymentStatus ==
                                                PaymentStatuses.failed ||
                                            t.paymentStatus ==
                                                PaymentStatuses.pending) ...[
                                          const SizedBox(width: 6),
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                                horizontal: 5, vertical: 1),
                                            decoration: BoxDecoration(
                                              color: (t.paymentStatus ==
                                                          PaymentStatuses.failed
                                                      ? AppTheme.expense
                                                      : AppTheme.warning)
                                                  .withOpacity(0.18),
                                              borderRadius:
                                                  BorderRadius.circular(4),
                                            ),
                                            child: Text(
                                              t.paymentStatus.toUpperCase(),
                                              style: TextStyle(
                                                fontSize: 8.5,
                                                fontWeight: FontWeight.w700,
                                                color: t.paymentStatus ==
                                                        PaymentStatuses.failed
                                                    ? AppTheme.expense
                                                    : AppTheme.warning,
                                              ),
                                            ),
                                          ),
                                        ],
                                        if (t.source ==
                                            TransactionSources.sms) ...[
                                          const SizedBox(width: 6),
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                                horizontal: 5, vertical: 1),
                                            decoration: BoxDecoration(
                                              color: AppTheme.primary
                                                  .withOpacity(0.14),
                                              borderRadius:
                                                  BorderRadius.circular(4),
                                            ),
                                            child: const Text(
                                              'From SMS',
                                              style: TextStyle(
                                                fontSize: 9,
                                                fontWeight: FontWeight.w600,
                                                color: AppTheme.primary,
                                              ),
                                            ),
                                          ),
                                        ] else if (t.source ==
                                            TransactionSources.manual) ...[
                                          const SizedBox(width: 6),
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                                horizontal: 5, vertical: 1),
                                            decoration: BoxDecoration(
                                              color: AppTheme.warning
                                                  .withOpacity(0.14),
                                              borderRadius:
                                                  BorderRadius.circular(4),
                                            ),
                                            child: const Text(
                                              'Manual',
                                              style: TextStyle(
                                                fontSize: 9,
                                                fontWeight: FontWeight.w600,
                                                color: AppTheme.warning,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 8),
                              Flexible(
                                child: Text(
                                  t.formattedAmount,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontFamily: 'monospace',
                                    fontWeight: FontWeight.bold,
                                    color: t.isCredit
                                        ? AppTheme.income
                                        : AppTheme.expense,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  /// Opens the interactive transaction inspection/purpose/link sheet from any screen.
  static void showTransactionDetailSheet(
    BuildContext context,
    TransactionModel t,
  ) =>
      _showTransactionOptions(context, t);

  static void _showTransactionOptions(
      BuildContext context, TransactionModel t) {
    final finance = context.read<FinanceProvider>();
    final confirmedLinks = finance.transactionPersonLinks
        .where((l) => l.transactionId == t.id && l.isConfirmed && !l.deleted)
        .toList();
    final linkedNames = confirmedLinks
        .map((l) => finance.people
            .where((p) => p.id == l.personId)
            .map((p) => p.name)
            .firstOrNull)
        .whereType<String>()
        .toList();

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppTheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Text(
                      t.cleanMerchantName,
                      style: const TextStyle(
                          fontSize: 16, fontWeight: FontWeight.bold),
                    ),
                  ),
                  Text(
                    t.formattedAmount,
                    style: TextStyle(
                      fontSize: 16,
                      fontFamily: 'monospace',
                      fontWeight: FontWeight.bold,
                      color: t.isCredit ? AppTheme.income : AppTheme.expense,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                '${t.date}${t.txTime != null ? ' ${t.txTime}' : ''} • ${t.categoryName} • ${t.source == TransactionSources.sms ? 'From SMS' : (t.source == TransactionSources.manual ? 'Manual' : 'Statement')} • ${t.syncEnabled ? 'Cloud Synced' : 'Local-only'}',
                style: const TextStyle(fontSize: 12, color: AppTheme.textMuted),
              ),
              if (t.bankReference != null && t.bankReference!.isNotEmpty) ...[
                const SizedBox(height: 8),
                InkWell(
                  onTap: () {
                    Clipboard.setData(ClipboardData(text: t.bankReference!));
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                          content: Text('Bank reference copied to clipboard.')),
                    );
                  },
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.copy, size: 13, color: AppTheme.primary),
                      const SizedBox(width: 6),
                      Text(
                        'Ref: ${t.bankReference}',
                        style: const TextStyle(
                          fontSize: 11,
                          fontFamily: 'monospace',
                          color: AppTheme.primary,
                        ),
                      ),
                    ],
                  ),
                ),
              ] else ...[
                const SizedBox(height: 8),
                const Text(
                  'Ref: Not available',
                  style: TextStyle(
                    fontSize: 11,
                    fontFamily: 'monospace',
                    color: AppTheme.textFaint,
                  ),
                ),
              ],
              if (linkedNames.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  'Linked person: ${linkedNames.join(', ')}',
                  style: const TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: AppTheme.income),
                ),
              ],
              const SizedBox(height: 10),
              Text(
                t.rawDescription,
                style: const TextStyle(
                    fontSize: 11,
                    fontFamily: 'monospace',
                    color: AppTheme.textFaint),
              ),
              const SizedBox(height: 14),
              const Text('FINANCIAL PURPOSE',
                  style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w600,
                      color: AppTheme.textMuted)),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: TransactionPurposes.allowed.map((p) {
                  final selected = t.purpose == p;
                  return ChoiceChip(
                    label: Text(p.replaceAll('_', ' ')),
                    selected: selected,
                    onSelected: (_) async {
                      Navigator.pop(ctx);
                      await finance.updateTransactionClassification(
                        id: t.id,
                        purpose: p,
                      );
                    },
                  );
                }).toList(),
              ),
              const SizedBox(height: 12),
              const Text('PAYMENT STATUS',
                  style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w600,
                      color: AppTheme.textMuted)),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                children: PaymentStatuses.allowed.map((s) {
                  final selected = t.paymentStatus == s;
                  return ChoiceChip(
                    label: Text(s),
                    selected: selected,
                    onSelected: (_) async {
                      Navigator.pop(ctx);
                      await finance.updateTransactionClassification(
                        id: t.id,
                        paymentStatus: s,
                      );
                    },
                  );
                }).toList(),
              ),
              const SizedBox(height: 14),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppTheme.income,
                    side: const BorderSide(color: AppTheme.income),
                    padding: const EdgeInsets.symmetric(vertical: 12),
                  ),
                  onPressed: () {
                    Navigator.pop(ctx);
                    _showLinkPersonDialog(context, finance, t);
                  },
                  icon: const Icon(Icons.person_add_alt_1_outlined, size: 18),
                  label: const Text('Link to Person / Debt'),
                ),
              ),
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppTheme.warning,
                    side: const BorderSide(color: AppTheme.warning),
                    padding: const EdgeInsets.symmetric(vertical: 12),
                  ),
                  onPressed: () {
                    Navigator.pop(ctx);
                    _showCreateDebtFromTxDialog(context, finance, t);
                  },
                  icon: const Icon(Icons.handshake_outlined, size: 18),
                  label: const Text('Create Loan / Borrowed Record'),
                ),
              ),
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppTheme.primary,
                    side: const BorderSide(color: AppTheme.primary),
                    padding: const EdgeInsets.symmetric(vertical: 12),
                  ),
                  onPressed: () {
                    Navigator.pop(ctx);
                    _showChangeCategoryDialog(context, finance, t);
                  },
                  icon: const Icon(Icons.category_outlined, size: 18),
                  label: const Text('Change Category'),
                ),
              ),
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppTheme.expense,
                    side: const BorderSide(color: AppTheme.expense),
                    padding: const EdgeInsets.symmetric(vertical: 12),
                  ),
                  onPressed: () async {
                    Navigator.pop(ctx);
                    await finance.deleteTransaction(t.id);
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('Transaction deleted.')),
                      );
                    }
                  },
                  icon: const Icon(Icons.delete_outline, size: 18),
                  label: const Text('Delete Transaction'),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  static void _showCreateDebtFromTxDialog(
    BuildContext context,
    FinanceProvider finance,
    TransactionModel t,
  ) {
    final nameCtrl = TextEditingController(
      text: finance.people.isNotEmpty ? '' : t.cleanMerchantName,
    );
    final reasonCtrl = TextEditingController(text: t.cleanMerchantName);
    final dueCtrl = TextEditingController();
    String? selectedPersonId =
        finance.people.isNotEmpty ? finance.people.first.id : null;
    String direction =
        t.isDebit ? DebtDirections.lent : DebtDirections.borrowed;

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
                'Create Loan Record (${formatInrPaise(t.amount)})',
                style:
                    const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
              ),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: ChoiceChip(
                            label: const Center(child: Text('Lent')),
                            selected: direction == DebtDirections.lent,
                            onSelected: (_) => setDialogState(
                                () => direction = DebtDirections.lent),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: ChoiceChip(
                            label: const Center(child: Text('Borrowed')),
                            selected: direction == DebtDirections.borrowed,
                            onSelected: (_) => setDialogState(
                                () => direction = DebtDirections.borrowed),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    if (finance.people.isNotEmpty) ...[
                      DropdownButtonFormField<String>(
                        value: selectedPersonId,
                        dropdownColor: AppTheme.surface,
                        decoration: const InputDecoration(
                          labelText: 'Person',
                          border: OutlineInputBorder(),
                        ),
                        items: finance.people
                            .map((p) => DropdownMenuItem(
                                value: p.id, child: Text(p.name)))
                            .toList(),
                        onChanged: (v) =>
                            setDialogState(() => selectedPersonId = v),
                      ),
                      const SizedBox(height: 10),
                    ],
                    TextField(
                      controller: nameCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Or New Person Name',
                        hintText: 'e.g. Rahul Sharma',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: reasonCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Reason / Note',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: dueCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Due Date (optional YYYY-MM-DD)',
                        hintText: '2026-12-31',
                        border: OutlineInputBorder(),
                      ),
                    ),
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
                    final newName = nameCtrl.text.trim();
                    String? targetName;
                    if (newName.isNotEmpty) {
                      targetName = newName;
                    } else if (selectedPersonId != null) {
                      targetName = finance.people
                          .firstWhere((p) => p.id == selectedPersonId)
                          .name;
                    }
                    if (targetName == null || targetName.isEmpty) return;

                    Navigator.pop(ctx);
                    await finance.createDebtFromTransaction(
                      transaction: t,
                      personName: targetName,
                      direction: direction,
                      reason: reasonCtrl.text.trim(),
                      dueDate: dueCtrl.text.trim(),
                    );
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                              'Created ${direction == DebtDirections.lent ? 'lent' : 'borrowed'} obligation for $targetName.'),
                        ),
                      );
                    }
                  },
                  child: const Text('Save Loan'),
                ),
              ],
            );
          },
        );
      },
    );
  }

  static void _showLinkPersonDialog(
    BuildContext context,
    FinanceProvider finance,
    TransactionModel t,
  ) {
    final newNameCtrl = TextEditingController();
    String? selectedPersonId =
        finance.people.isNotEmpty ? finance.people.first.id : null;
    String? selectedDebtId;

    showDialog(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setDialogState) {
            final openDebts = finance.personDebts
                .where((d) =>
                    !d.deleted &&
                    !d.isSettled &&
                    (selectedPersonId == null ||
                        d.personId == selectedPersonId))
                .toList();

            return AlertDialog(
              backgroundColor: AppTheme.surface,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16)),
              title: const Text('Link Transaction to Person',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (finance.people.isNotEmpty) ...[
                      DropdownButtonFormField<String>(
                        value: selectedPersonId,
                        dropdownColor: AppTheme.surface,
                        decoration: const InputDecoration(
                          labelText: 'Select Existing Person',
                          border: OutlineInputBorder(),
                        ),
                        items: finance.people
                            .map((p) => DropdownMenuItem(
                                value: p.id, child: Text(p.name)))
                            .toList(),
                        onChanged: (v) => setDialogState(() {
                          selectedPersonId = v;
                          selectedDebtId = null;
                        }),
                      ),
                      const SizedBox(height: 10),
                    ],
                    TextField(
                      controller: newNameCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Or Create New Person',
                        hintText: 'e.g. Rahul Sharma',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    if (openDebts.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      DropdownButtonFormField<String?>(
                        value: selectedDebtId,
                        dropdownColor: AppTheme.surface,
                        decoration: const InputDecoration(
                          labelText: 'Also link to obligation (optional)',
                          border: OutlineInputBorder(),
                        ),
                        items: [
                          const DropdownMenuItem<String?>(
                            value: null,
                            child: Text('None'),
                          ),
                          ...openDebts.map(
                            (d) => DropdownMenuItem<String?>(
                              value: d.id,
                              child: Text(
                                  '${d.isLent ? 'Lent' : 'Borrowed'} ${formatInrPaise(d.principalAmount)} (${d.date})'),
                            ),
                          ),
                        ],
                        onChanged: (v) =>
                            setDialogState(() => selectedDebtId = v),
                      ),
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
                    PersonContact person;
                    final newName = newNameCtrl.text.trim();
                    if (newName.isNotEmpty) {
                      person = await finance.findOrCreatePerson(newName);
                    } else if (selectedPersonId != null) {
                      person = finance.people
                          .firstWhere((p) => p.id == selectedPersonId);
                    } else {
                      return;
                    }
                    if (ctx.mounted) Navigator.pop(ctx);
                    await finance.linkTransactionToPerson(
                      transactionId: t.id,
                      personId: person.id,
                      confirmed: true,
                      matchBasis: 'manual_link',
                    );
                    if (selectedDebtId != null) {
                      await finance.linkDebtToTransaction(
                        debtId: selectedDebtId!,
                        transactionId: t.id,
                      );
                    }
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                            content:
                                Text('Transaction linked to ${person.name}.')),
                      );
                    }
                  },
                  child: const Text('Confirm Link',
                      style: TextStyle(fontWeight: FontWeight.bold)),
                ),
              ],
            );
          },
        );
      },
    );
  }

  static void _showChangeCategoryDialog(
    BuildContext context,
    FinanceProvider finance,
    TransactionModel t,
  ) {
    showDialog(
      context: context,
      builder: (ctx) {
        return AlertDialog(
          backgroundColor: AppTheme.surface,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: const Text('Select Category',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
          content: SizedBox(
            width: double.maxFinite,
            child: ListView(
              shrinkWrap: true,
              children: CategoryModel.defaultCategories.map((cat) {
                return ListTile(
                  dense: true,
                  leading: Icon(cat.icon, size: 18, color: cat.color),
                  title: Text(cat.name, style: const TextStyle(fontSize: 13)),
                  trailing: cat.name == t.categoryName
                      ? const Icon(Icons.check,
                          size: 16, color: AppTheme.primary)
                      : null,
                  onTap: () async {
                    Navigator.pop(ctx);
                    await finance.confirmReview(t.id, categoryName: cat.name);
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text('Updated category to ${cat.name}.'),
                        ),
                      );
                    }
                  },
                );
              }).toList(),
            ),
          ),
        );
      },
    );
  }
}

class _FilterChip extends StatelessWidget {
  final String label;
  final bool isSelected;
  final VoidCallback onTap;

  const _FilterChip({
    required this.label,
    required this.isSelected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: isSelected ? AppTheme.primary : AppTheme.surface,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: isSelected ? AppTheme.primary : AppTheme.border,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w600,
            color: isSelected ? Colors.black : AppTheme.textMuted,
          ),
        ),
      ),
    );
  }
}
