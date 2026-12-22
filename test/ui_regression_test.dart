import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ledgerlens/models/transaction_model.dart';
import 'package:ledgerlens/providers/finance_provider.dart';
import 'package:ledgerlens/screens/ask_screen.dart';
import 'package:ledgerlens/screens/dashboard_screen.dart';
import 'package:ledgerlens/screens/insights_screen.dart';
import 'package:ledgerlens/screens/main_shell.dart';
import 'package:ledgerlens/screens/people_screen.dart';
import 'package:ledgerlens/screens/review_screen.dart';
import 'package:ledgerlens/screens/upload_screen.dart';
import 'package:ledgerlens/theme/app_theme.dart';
import 'package:ledgerlens/widgets/quick_add_sheet.dart';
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

  testWidgets(
      'All screens render with zero RenderFlex overflow at 2.0x font scale and tablet portrait/landscape',
      (tester) async {
    final longTxn = TransactionModel(
      id: 'tx-long-1',
      date: '2026-12-19',
      amount: 2500000,
      direction: 'debit',
      rawDescription: 'ACH ZERODHA BROKING MUTUAL FUND SIP 12345',
      cleanMerchantName: 'Very Long Merchant Name Example Pvt Ltd India',
      categoryName: 'Investments & SIP',
      confidence: 0.55,
      reviewStatus: 'needs_review',
      hash: 'h-long-1',
    );
    final prov = _OverflowAuditFinanceProvider([longTxn]);

    for (final cfg in [
      const (Size(360, 780), 2.0),
      const (Size(893, 533), 1.3),
      const (Size(533, 893), 2.0),
    ]) {
      tester.view.physicalSize = cfg.$1;
      tester.view.devicePixelRatio = 1.0;

      for (final screen in <Widget>[
        const MainShell(),
        const UploadScreen(),
        const PeopleScreen(),
        const ReviewScreen(),
        const Scaffold(body: QuickAddSheet()),
      ]) {
        await tester.pumpWidget(
          ChangeNotifierProvider<FinanceProvider>.value(
            value: prov,
            child: MediaQuery(
              data: MediaQueryData(
                size: cfg.$1,
                textScaler: TextScaler.linear(cfg.$2),
              ),
              child: MaterialApp(theme: AppTheme.darkTheme, home: screen),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 200));
        expect(
          tester.takeException(),
          isNull,
          reason: '${cfg.$1} -> ${screen.runtimeType}',
        );
      }

      await tester.pumpWidget(
        ChangeNotifierProvider<FinanceProvider>.value(
          value: prov,
          child: MediaQuery(
            data: MediaQueryData(
              size: cfg.$1,
              textScaler: TextScaler.linear(cfg.$2),
            ),
            child:
                MaterialApp(theme: AppTheme.darkTheme, home: const MainShell()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      for (final tab in ['Txns', 'Insights', 'Ask', 'Settings', 'Dash']) {
        await tester.tap(
          find.descendant(
            of: find.byType(BottomNavigationBar),
            matching: find.text(tab),
          ),
        );
        await tester.pump(const Duration(milliseconds: 200));
        expect(tester.takeException(), isNull, reason: '${cfg.$1} tab -> $tab');
      }
    }
    tester.view.reset();
  });

  testWidgets(
      'InsightsScreen excludes failed, loan, and repayment debits from trend and largest expense',
      (WidgetTester tester) async {
    final txns = [
      TransactionModel(
        id: 't-ordinary',
        date: '2026-12-10',
        amount: 15000, // ₹150
        direction: 'debit',
        rawDescription: 'UPI-GENUINE-TEA',
        cleanMerchantName: 'GenuineTea',
        categoryName: 'Food & Dining',
        hash: 'h-ordinary',
        paymentStatus: PaymentStatuses.success,
        purpose: TransactionPurposes.ordinary,
      ),
      TransactionModel(
        id: 't-failed',
        date: '2026-12-11',
        amount: 250000, // ₹2,500
        direction: 'debit',
        rawDescription: 'UPI-FAILED-ORDER',
        cleanMerchantName: 'SwiggyFailed',
        categoryName: 'Food & Dining',
        hash: 'h-failed',
        paymentStatus: PaymentStatuses.failed,
        purpose: TransactionPurposes.ordinary,
      ),
      TransactionModel(
        id: 't-loan',
        date: '2026-12-12',
        amount: 500000, // ₹5,000
        direction: 'debit',
        rawDescription: 'UPI-RAHUL-LOAN',
        cleanMerchantName: 'RahulLoan',
        categoryName: 'Transfers',
        hash: 'h-loan',
        paymentStatus: PaymentStatuses.success,
        purpose: TransactionPurposes.loan,
      ),
      TransactionModel(
        id: 't-repay',
        date: '2026-12-13',
        amount: 300000, // ₹3,000
        direction: 'debit',
        rawDescription: 'UPI-REPAY-ALICE',
        cleanMerchantName: 'RepayAlice',
        categoryName: 'Transfers',
        hash: 'h-repay',
        paymentStatus: PaymentStatuses.success,
        purpose: TransactionPurposes.repayment,
      ),
    ];

    final prov = _OverflowAuditFinanceProvider(txns);

    await tester.pumpWidget(
      ChangeNotifierProvider<FinanceProvider>.value(
        value: prov,
        child: MaterialApp(
          theme: AppTheme.darkTheme,
          home: const InsightsScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('GenuineTea'), findsWidgets);
    expect(find.textContaining('SwiggyFailed'), findsNothing);
    expect(find.textContaining('RahulLoan'), findsNothing);
    expect(find.textContaining('RepayAlice'), findsNothing);
    expect(find.textContaining('2.5k'), findsNothing);
    expect(find.textContaining('5.0k'), findsNothing);
    expect(find.textContaining('3.0k'), findsNothing);
  });
}

class _OverflowAuditFinanceProvider extends _FakeUiFinanceProvider {
  _OverflowAuditFinanceProvider(List<TransactionModel> txns)
      : super(txns: txns);

  @override
  List<TransactionModel> get transactions => allTransactions;

  @override
  List<TransactionModel> get reviewQueue => allTransactions;

  @override
  int get pendingReviewCount => allTransactions.length;
}
