import 'dart:math';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import '../models/transaction_model.dart';
import '../providers/finance_provider.dart';
import '../theme/app_theme.dart';

class InsightsScreen extends StatelessWidget {
  const InsightsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final finance = context.watch<FinanceProvider>();
    final inrFormat =
        NumberFormat.currency(locale: 'en_IN', symbol: '₹', decimalDigits: 0);
    final txns = finance.allTransactions;
    final weekBuckets = _computeWeeklyOutflow(txns);
    final maxWeekPaise = weekBuckets.fold<int>(
      0,
      (prev, b) => max(prev, b.amountPaise),
    );
    final dynamicInsights = _buildDynamicInsights(txns, finance, inrFormat);
    final categoryEntries = finance.categoryBreakdown.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    return Scaffold(
      appBar: AppBar(
        title: const Text('Spending Insights'),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          // 1. Dynamic Weekly Outflow Chart Card
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    weekBuckets.isEmpty
                        ? 'OUTFLOW TREND'
                        : 'OUTFLOW TREND (${weekBuckets.first.periodLabel})',
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 0.6,
                      color: AppTheme.textMuted,
                    ),
                  ),
                  const SizedBox(height: 20),
                  if (maxWeekPaise == 0)
                    const SizedBox(
                      height: 80,
                      child: Center(
                        child: Text(
                          'No debit transactions recorded yet.',
                          style: TextStyle(
                              fontSize: 12, color: AppTheme.textFaint),
                        ),
                      ),
                    )
                  else
                    SizedBox(
                      height: 92 + MediaQuery.textScalerOf(context).scale(32),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: weekBuckets.map((bucket) {
                          final ratio = maxWeekPaise > 0
                              ? (bucket.amountPaise / maxWeekPaise)
                                  .clamp(0.06, 1.0)
                              : 0.0;
                          return _WeekBar(
                            week: bucket.label,
                            heightRatio: bucket.amountPaise == 0 ? 0.0 : ratio,
                            amount: _formatCompactRupees(
                                bucket.amountPaise / 100.0),
                          );
                        }).toList(),
                      ),
                    ),
                ],
              ),
            ),
          ),

          const SizedBox(height: 16),

          // 2. Dynamic Financial Summary Card
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Row(
                    children: [
                      Icon(Icons.auto_awesome,
                          size: 16, color: AppTheme.primary),
                      SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'FINANCIAL INSIGHTS',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            letterSpacing: 0.6,
                            color: AppTheme.textMuted,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  for (int i = 0; i < dynamicInsights.length; i++) ...[
                    if (i > 0) const Divider(height: 20),
                    _InsightItem(
                      emoji: dynamicInsights[i].emoji,
                      title: dynamicInsights[i].title,
                      description: dynamicInsights[i].description,
                    ),
                  ],
                ],
              ),
            ),
          ),

          const SizedBox(height: 16),

          // 3. Category Breakdown Details
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'CATEGORY ALLOCATION',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 0.6,
                      color: AppTheme.textMuted,
                    ),
                  ),
                  const SizedBox(height: 12),
                  if (categoryEntries.isEmpty)
                    const Text(
                      'Add or import expenses to view category breakdown.',
                      style: TextStyle(fontSize: 12, color: AppTheme.textFaint),
                    )
                  else
                    ...categoryEntries.map((e) {
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Expanded(
                              child: Text(
                                e.key,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 12),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              inrFormat.format(e.value),
                              style: const TextStyle(
                                fontSize: 12,
                                fontFamily: 'monospace',
                                fontWeight: FontWeight.bold,
                                color: AppTheme.textPrimary,
                              ),
                            ),
                          ],
                        ),
                      );
                    }),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  static String _formatCompactRupees(double rupees) {
    if (rupees >= 100000) {
      return '₹${(rupees / 100000).toStringAsFixed(1)}L';
    }
    if (rupees >= 1000) {
      return '₹${(rupees / 1000).toStringAsFixed(1)}k';
    }
    return '₹${rupees.toStringAsFixed(0)}';
  }

  static List<_WeekBucket> _computeWeeklyOutflow(List<TransactionModel> txns) {
    final debits = txns.where((t) => t.countsAsPersonalExpense).toList();
    if (debits.isEmpty) return [];

    // Group by the latest active YYYY-MM present in transactions
    final dated = <(DateTime dt, TransactionModel tx)>[];
    for (final t in debits) {
      final dt = DateTime.tryParse(t.date);
      if (dt != null) dated.add((dt, t));
    }
    if (dated.isEmpty) return [];

    dated.sort((a, b) => b.$1.compareTo(a.$1));
    final latest = dated.first.$1;
    final periodLabel = DateFormat('MMM yyyy').format(latest).toUpperCase();

    final sums = [0, 0, 0, 0];
    for (final (dt, tx) in dated) {
      if (dt.year == latest.year && dt.month == latest.month) {
        final idx = ((dt.day - 1) ~/ 7).clamp(0, 3);
        sums[idx] += tx.amount;
      }
    }

    return List.generate(
      4,
      (i) => _WeekBucket(
        label: 'Wk ${i + 1}',
        amountPaise: sums[i],
        periodLabel: periodLabel,
      ),
    );
  }

  static List<_InsightData> _buildDynamicInsights(
    List<TransactionModel> txns,
    FinanceProvider finance,
    NumberFormat inrFormat,
  ) {
    if (txns.isEmpty) {
      return const [
        _InsightData(
          emoji: '📊',
          title: 'No Transactions Yet',
          description:
              'Import a bank statement CSV/TXT, scan SMS alerts, or tap + to add cash entries and unlock live spending insights.',
        ),
      ];
    }

    final insights = <_InsightData>[];
    final debits = txns.where((t) => t.countsAsPersonalExpense).toList();

    // Top Spending Category
    final catEntries = finance.categoryBreakdown.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    if (catEntries.isNotEmpty) {
      final top = catEntries.first;
      final sharePct = finance.totalExpense > 0
          ? (top.value / finance.totalExpense * 100).toStringAsFixed(0)
          : '0';
      insights.add(_InsightData(
        emoji: '📌',
        title: 'Top Category: ${top.key}',
        description:
            '${inrFormat.format(top.value)} spent ($sharePct% of total outflow).',
      ));
    }

    // Investments & SIPs
    final sipTxns =
        debits.where((t) => t.categoryName == 'Investments & SIP').toList();
    if (sipTxns.isNotEmpty) {
      final sipTotal = sipTxns.fold<int>(0, (s, t) => s + t.amount) / 100.0;
      insights.add(_InsightData(
        emoji: '📈',
        title: 'Investments & SIPs',
        description:
            '${inrFormat.format(sipTotal)} invested across ${sipTxns.length} transaction(s).',
      ));
    }

    // Largest single expense
    if (debits.isNotEmpty) {
      debits.sort((a, b) => b.amount.compareTo(a.amount));
      final biggest = debits.first;
      insights.add(_InsightData(
        emoji: '⚡',
        title: 'Largest Expense: ${biggest.cleanMerchantName}',
        description:
            '${inrFormat.format(biggest.amountRupees)} on ${biggest.date} (${biggest.categoryName}).',
      ));
    }

    // Pending Review / Savings summary
    if (finance.pendingReviewCount > 0) {
      insights.add(_InsightData(
        emoji: '📥',
        title: '${finance.pendingReviewCount} Pending Review',
        description:
            'Confirm or recategorize low-confidence items in the Review tab to keep analytics accurate.',
      ));
    }

    return insights;
  }
}

class _WeekBucket {
  final String label;
  final int amountPaise;
  final String periodLabel;

  const _WeekBucket({
    required this.label,
    required this.amountPaise,
    required this.periodLabel,
  });
}

class _InsightData {
  final String emoji;
  final String title;
  final String description;

  const _InsightData({
    required this.emoji,
    required this.title,
    required this.description,
  });
}

class _WeekBar extends StatelessWidget {
  final String week;
  final double heightRatio;
  final String amount;

  const _WeekBar({
    required this.week,
    required this.heightRatio,
    required this.amount,
  });

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final amountReserve =
                    MediaQuery.textScalerOf(context).scale(14) + 6;
                final availableBarHeight =
                    (constraints.maxHeight - amountReserve)
                        .clamp(4.0, constraints.maxHeight);
                final barHeight = heightRatio > 0
                    ? (availableBarHeight * heightRatio.clamp(0.06, 1.0))
                        .clamp(4.0, availableBarHeight)
                    : 4.0;
                return Column(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    Text(
                      amount,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 10,
                          fontFamily: 'monospace',
                          color: AppTheme.textMuted),
                    ),
                    const SizedBox(height: 4),
                    Container(
                      height: barHeight,
                      margin: const EdgeInsets.symmetric(horizontal: 10),
                      decoration: BoxDecoration(
                        color: heightRatio > 0
                            ? AppTheme.primary
                            : AppTheme.border,
                        borderRadius: heightRatio > 0
                            ? const BorderRadius.vertical(
                                top: Radius.circular(6))
                            : BorderRadius.circular(2),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
          const SizedBox(height: 6),
          Text(week,
              style: const TextStyle(fontSize: 10, color: AppTheme.textFaint)),
        ],
      ),
    );
  }
}

class _InsightItem extends StatelessWidget {
  final String emoji;
  final String title;
  final String description;

  const _InsightItem({
    required this.emoji,
    required this.title,
    required this.description,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(emoji, style: const TextStyle(fontSize: 16)),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title,
                  style: const TextStyle(
                      fontSize: 12, fontWeight: FontWeight.bold)),
              const SizedBox(height: 2),
              Text(
                description,
                style: const TextStyle(
                    fontSize: 11, color: AppTheme.textMuted, height: 1.4),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
