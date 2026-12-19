import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ledgerlens/models/transaction_model.dart';
import 'package:ledgerlens/providers/finance_provider.dart';
import 'package:ledgerlens/screens/ask_screen.dart';
import 'package:ledgerlens/screens/dashboard_screen.dart';
import 'package:ledgerlens/screens/insights_screen.dart';
import 'package:ledgerlens/screens/main_shell.dart';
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

  testWidgets(
      'MainShell has 5 bottom nav tabs without Upload/People/Review and Dash opens all actions repeatedly',
      (tester) async {
    final provider = _FakeUiFinanceProvider(txns: [
      TransactionModel(
        id: 'tx-real-2',
        date: '2026-12-19',
        amount: 25000,
        direction: 'debit',
        rawDescription: 'UPI/Zomato',
        cleanMerchantName: 'Zomato Order',
        categoryName: 'Food & Dining',
        hash: 'h-real-2',
      ),
    ]);

    await tester.pumpWidget(
      ChangeNotifierProvider<FinanceProvider>.value(
        value: provider,
        child: const MaterialApp(home: MainShell()),
      ),
    );
    await tester.pumpAndSettle();

    final navBar =
        tester.widget<BottomNavigationBar>(find.byType(BottomNavigationBar));
    expect(navBar.items.length, 5);
    expect(
      navBar.items.map((e) => e.label).toList(),
      ['Dash', 'Txns', 'Insights', 'Ask', 'Settings'],
    );

    // Quick Action buttons ARE present in Dash
    expect(find.text('Upload'), findsOneWidget);
    expect(find.text('People'), findsOneWidget);
    expect(find.text('Review'), findsOneWidget);
    expect(find.text('Ask AI'), findsOneWidget);

    // Open Upload, People, Review 3 times each via Dash quick actions and return
    for (var round = 0; round < 3; round++) {
      await tester.tap(find.text('Upload'));
      await tester.pumpAndSettle();
      expect(find.text('Import Bank Statement'), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();

      await tester.tap(find.text('People'));
      await tester.pumpAndSettle();
      expect(find.text('People & Shared'), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();

      await tester.tap(find.text('Review'));
      await tester.pumpAndSettle();
      expect(find.text('Review Queue'), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();

      // Test Ask AI quick action -> Ask tab (index 3)
      await tester.tap(find.text('Ask AI'));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<BottomNavigationBar>(find.byType(BottomNavigationBar))
            .currentIndex,
        3,
      );

      // Switch through all 5 bottom tabs
      for (final label in ['Txns', 'Insights', 'Ask', 'Settings', 'Dash']) {
        await tester.tap(
          find.descendant(
            of: find.byType(BottomNavigationBar),
            matching: find.text(label),
          ),
        );
        await tester.pumpAndSettle();
      }
      expect(
        tester
            .widget<BottomNavigationBar>(find.byType(BottomNavigationBar))
            .currentIndex,
        0,
      );
    }

    expect(tester.takeException(), isNull);
  });
}
