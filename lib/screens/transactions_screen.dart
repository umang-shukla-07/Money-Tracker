import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../models/category_model.dart';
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
                        onTap: () => _showTransactionOptions(context, t),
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
                                            '${t.date} • ${t.categoryName}${t.syncEnabled ? '' : ' • Local-only'}',
                                            style: const TextStyle(
                                                fontSize: 11,
                                                color: AppTheme.textFaint),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ),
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

  void _showTransactionOptions(BuildContext context, TransactionModel t) {
    final finance = context.read<FinanceProvider>();
    showModalBottomSheet(
      context: context,
      backgroundColor: AppTheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return Padding(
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
                '${t.date} • ${t.categoryName} • ${t.source == TransactionSources.sms ? 'From SMS' : (t.source == TransactionSources.manual ? 'Manual' : 'Statement')} • ${t.syncEnabled ? 'Cloud Synced' : 'Local-only'}',
                style: const TextStyle(fontSize: 12, color: AppTheme.textMuted),
              ),
              const SizedBox(height: 12),
              Text(
                t.rawDescription,
                style: const TextStyle(
                    fontSize: 11,
                    fontFamily: 'monospace',
                    color: AppTheme.textFaint),
              ),
              const SizedBox(height: 18),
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

  void _showChangeCategoryDialog(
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
