import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ledgerlens/models/transaction_model.dart';
import 'package:ledgerlens/providers/finance_provider.dart';
import 'package:ledgerlens/screens/ask_screen.dart';
import 'package:ledgerlens/screens/dashboard_screen.dart';
import 'package:ledgerlens/screens/insights_screen.dart';
import 'package:provider/provider.dart';

class _FakeUiFinanceProvider extends FinanceProvider {
  _FakeUiFinanceProvider({List<TransactionModel>? txns})
      : _txns = txns ?? const [],
        super(autoInit: false);

  final List<TransactionModel> _txns;
  final List<String> askedQueries = [];

  @override
  List<TransactionModel> get allTransactions => _txns;

  @override
  List<TransactionModel> get transactions {
    // Simulate active search filter returning empty in Transactions tab
    return const [];
  }

  @override
  double get totalIncome =>
      _txns.where((t) => t.isCredit).fold<int>(0, (s, t) => s + t.amount) /
      100.0;

  @override
  double get totalExpense =>
      _txns.where((t) => t.isDebit).fold<int>(0, (s, t) => s + t.amount) /
      100.0;

  @override
  double get netFlow => totalIncome - totalExpense;

  @override
  double get savingsRate => totalIncome == 0
      ? (totalExpense > 0 ? -100.0 : 0.0)
      : (netFlow / totalIncome) * 100.0;

  @override
  Map<String, double> get categoryBreakdown {
    final map = <String, double>{};
    for (final t in _txns.where((t) => t.isDebit)) {
      map[t.categoryName] = (map[t.categoryName] ?? 0) + t.amount / 100.0;
    }
    return map;
  }

  @override
  Future<String> askQuery(String query) async {
    askedQueries.add(query);
    return 'Real query answer for: $query';
  }
}

void main() {
  testWidgets('InsightsScreen never displays hardcoded fake October data',
      (tester) async {
    final emptyProvider = _FakeUiFinanceProvider();
    await tester.pumpWidget(
      ChangeNotifierProvider<FinanceProvider>.value(
        value: emptyProvider,
        child: const MaterialApp(home: InsightsScreen()),
      ),
    );

    expect(find.textContaining('No debit transactions recorded yet'),
        findsOneWidget);
    expect(find.textContaining('BESCOM'), findsNothing);
    expect(
        find.textContaining('Zerodha Mutual Fund SIP on Oct 02'), findsNothing);
  });

  testWidgets('AskScreen starts without fabricated numbers and submits queries',
      (tester) async {
    final provider = _FakeUiFinanceProvider();
    await tester.pumpWidget(
      ChangeNotifierProvider<FinanceProvider>.value(
        value: provider,
        child: const MaterialApp(home: AskScreen()),
      ),
    );

    expect(find.textContaining('₹1,062.50'), findsNothing);

    await tester.tap(find.text('Did I receive salary?'));
    await tester.pumpAndSettle();

    expect(provider.askedQueries, ['Did I receive salary?']);
    expect(find.text('Real query answer for: Did I receive salary?'),
        findsOneWidget);
  });

  testWidgets(
      'DashboardScreen keeps recent transactions unfiltered & formats negative savings rate cleanly',
      (tester) async {
    final provider = _FakeUiFinanceProvider(txns: [
      TransactionModel(
        id: 'tx-real-1',
        date: '2026-12-19',
        amount: 50000,
        direction: 'debit',
        rawDescription: 'UPI/Swiggy',
        cleanMerchantName: 'Swiggy Real Order',
        categoryName: 'Food & Dining',
        hash: 'h-real-1',
      ),
    ]);

    await tester.pumpWidget(
      ChangeNotifierProvider<FinanceProvider>.value(
        value: provider,
        child: MaterialApp(home: DashboardScreen(onNavigate: (_) {})),
      ),
    );

    expect(find.text('Swiggy Real Order'), findsOneWidget);
    expect(find.textContaining('+-'), findsNothing);
    expect(find.text('-100.0% Saved'), findsOneWidget);
  });
}
