import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ledgerlens/models/people_models.dart';
import 'package:ledgerlens/models/transaction_model.dart';
import 'package:ledgerlens/providers/finance_provider.dart';
import 'package:ledgerlens/screens/ask_screen.dart';
import 'package:ledgerlens/services/query_engine.dart';
import 'package:ledgerlens/theme/app_theme.dart';
import 'package:provider/provider.dart';

void main() {
  group('LedgerLens Financial Intelligence (Capabilities A-E)', () {
    final now = DateTime(2026, 12, 22);

    final rahul = PersonContact(id: 'p_rahul', name: 'Rahul Sharma');
    final alice = PersonContact(id: 'p_alice', name: 'Alice');

    final rahulUpi = PersonIdentifier(
      id: 'id_rahul',
      personId: 'p_rahul',
      identifierType: IdentifierTypes.upiId,
      identifierValue: 'rahul@okaxis',
      confirmed: true,
    );

    final tripGroup = ExpenseGroup(id: 'g_manali', name: 'Manali Trip');
    final gSelf = GroupMember(
      id: 'gm_self',
      groupId: 'g_manali',
      displayName: 'You',
      isSelf: true,
    );
    final gAlice = GroupMember(
      id: 'gm_alice',
      groupId: 'g_manali',
      personId: 'p_alice',
      displayName: 'Alice',
    );
    final gHotel = GroupExpense(
      id: 'ge_hotel',
      groupId: 'g_manali',
      title: 'Hotel Snow View',
      totalAmount: 400000, // ₹4,000
      paidByMemberId: 'gm_self',
      paidByIsSelf: true,
      splitMode: 'equal',
      date: '2026-12-10',
      linkedTransactionId: 'tx_hotel',
    );
    final gSplits = [
      GroupExpenseSplit(
        id: 'gs_self',
        expenseId: 'ge_hotel',
        groupId: 'g_manali',
        memberId: 'gm_self',
        memberName: 'You',
        isSelf: true,
        shareAmount: 200000,
        paidAmount: 200000,
      ),
      GroupExpenseSplit(
        id: 'gs_alice',
        expenseId: 'ge_hotel',
        groupId: 'g_manali',
        memberId: 'gm_alice',
        personId: 'p_alice',
        memberName: 'Alice',
        isSelf: false,
        shareAmount: 200000,
        paidAmount: 0,
      ),
    ];

    final rahulDebt = PersonDebtRecord(
      id: 'debt_rahul',
      personId: 'p_rahul',
      direction: DebtDirections.lent,
      principalAmount: 300000, // ₹3,000
      paidAmount: 100000, // ₹1,000 returned
      date: '2026-11-10',
      reason: 'Emergency cab',
      dueDate: '2026-12-20',
    );

    final rahulRepayment = DebtRepayment(
      id: 'rep_rahul',
      personId: 'p_rahul',
      debtId: 'debt_rahul',
      amount: 100000,
      direction: 'received',
      date: '2026-11-20',
      linkedTransactionId: 'tx_rahul_repay',
    );

    final txns = [
      TransactionModel(
        id: 'tx_salary',
        date: '2026-12-01',
        amount: 10000000, // ₹1,00,000
        direction: 'credit',
        rawDescription: 'NEFT SALARY ACME',
        cleanMerchantName: 'Acme Corp',
        categoryName: 'Salary & Income',
        hash: 'h_sal',
      ),
      TransactionModel(
        id: 'tx_nov_amazon_small',
        date: '2026-11-15',
        amount: 50000, // ₹500
        direction: 'debit',
        rawDescription: 'UPI/1111/Amazon/amazon@apl',
        cleanMerchantName: 'Amazon',
        categoryName: 'Shopping',
        hash: 'h_n1',
      ),
      TransactionModel(
        id: 'tx_nov_tea',
        date: '2026-11-16',
        amount: 15000, // ₹150
        direction: 'debit',
        rawDescription: 'UPI/1112/ChaiPoint',
        cleanMerchantName: 'ChaiPoint',
        categoryName: 'Food & Dining',
        hash: 'h_n2',
      ),
      TransactionModel(
        id: 'tx_rahul_repay',
        date: '2026-11-20',
        amount: 100000, // ₹1,000
        direction: 'credit',
        rawDescription: 'UPI/2222/RAHUL SHARMA/rahul@okaxis/RETURN',
        cleanMerchantName: 'Rahul Sharma',
        categoryName: 'Transfers',
        hash: 'h_n3',
        purpose: TransactionPurposes.repayment,
      ),
      TransactionModel(
        id: 'tx_dec_amazon_big',
        date: '2026-12-05',
        amount: 250000, // ₹2,500
        direction: 'debit',
        rawDescription: 'UPI/3333/AMAZON/amazon@apl',
        cleanMerchantName: 'Amazon',
        categoryName: 'Shopping',
        hash: 'h_d1',
      ),
      TransactionModel(
        id: 'tx_dec_swiggy_1',
        date: '2026-12-08',
        amount: 45000, // ₹450
        direction: 'debit',
        rawDescription: 'UPI/4444/SWIGGY',
        cleanMerchantName: 'Swiggy',
        categoryName: 'Food & Dining',
        hash: 'h_d2',
      ),
      TransactionModel(
        id: 'tx_dec_swiggy_dup',
        date: '2026-12-09',
        amount: 45000, // ₹450 potential duplicate within 2 days
        direction: 'debit',
        rawDescription: 'UPI/4445/SWIGGY',
        cleanMerchantName: 'Swiggy',
        categoryName: 'Food & Dining',
        hash: 'h_d3',
      ),
      TransactionModel(
        id: 'tx_swiggy_refund',
        date: '2026-12-10',
        amount: 45000, // ₹450 unmatched refund
        direction: 'credit',
        rawDescription: 'UPI/4446/SWIGGY ORDER REFUND',
        cleanMerchantName: 'Swiggy Refund',
        categoryName: 'Salary & Income',
        hash: 'h_d4',
        purpose: TransactionPurposes.refund,
      ),
      TransactionModel(
        id: 'tx_hotel',
        date: '2026-12-10',
        amount: 400000, // ₹4,000 shared trip hotel (₹2,000 personal share)
        direction: 'debit',
        rawDescription: 'UPI/5555/HOTEL SNOW VIEW',
        cleanMerchantName: 'Hotel Snow View',
        categoryName: 'Food & Dining',
        hash: 'h_d5',
        purpose: TransactionPurposes.sharedExpense,
      ),
      TransactionModel(
        id: 'tx_uncat',
        date: '2026-12-12',
        amount: 20000, // ₹200
        direction: 'debit',
        rawDescription: 'UPI/6666/UNKNOWN SHOP',
        cleanMerchantName: 'Unknown Shop',
        categoryName: 'Other',
        reviewStatus: ReviewStatuses.needsReview,
        hash: 'h_d6',
      ),
      TransactionModel(
        id: 'tx_failed',
        date: '2026-12-13',
        amount: 99900,
        direction: 'debit',
        rawDescription: 'UPI/7777/FAILED TXN',
        cleanMerchantName: 'Failed Merchant',
        categoryName: 'Other',
        paymentStatus: PaymentStatuses.failed,
        hash: 'h_d7',
      ),
    ];

    QueryResult ask(String q) => QueryEngine.executeQuery(
          q,
          txns,
          people: [rahul, alice],
          personIdentifiers: [rahulUpi],
          personDebts: [rahulDebt],
          debtRepayments: [rahulRepayment],
          expenseGroups: [tripGroup],
          groupMembers: [gSelf, gAlice],
          groupExpenses: [gHotel],
          groupSplits: gSplits,
          nowOverride: now,
        );

    test('A1: Explains month-over-month spending change with drivers', () {
      final res = ask(
          'Why did my expenses increase this month compared with last month?');
      expect(res.intent, equals('spending_change'));
      // Nov personal: ₹650 (500 + 150). Dec personal: 2500 + 450 + 450 + 2000 (self hotel) + 200?
      // Wait: tx_hotel has purpose=sharedExpense -> countsAsPersonalExpense=false in transaction getter,
      // so Nov=650 (₹650), Dec=2500+450+450+200 = ₹3,600 -> +₹2,950
      expect(res.answer, contains('increased'));
      expect(res.answer, contains('Shopping'));
      expect(res.answer, contains('Amazon'));
      expect(res.matchedTransactions, isNotEmpty);
      expect(res.verifiedContextPrompt, isNotNull);
      expect(res.needsAiInterpretation, isTrue);
    });

    test('A2 & A3: Detects unusual large spikes and frequent small purchases',
        () {
      final unusual = ask('Show me unusually large transactions');
      expect(unusual.intent, equals('anomaly_detection'));
      expect(unusual.matchedTransactions.first.id, equals('tx_dec_amazon_big'));

      final small = ask('Am I making many small purchases?');
      expect(small.intent, equals('small_purchases'));
      expect(small.matchedTransactions, isNotEmpty);
      expect(small.answer, contains('≤ ₹500'));
    });

    test(
        'B: Answers who owes me and person-specific history with November filter',
        () {
      final whoOwes = ask('Who owes me money?');
      expect(whoOwes.intent, equals('people_balance'));
      expect(whoOwes.answer, contains('Rahul Sharma'));
      expect(whoOwes.answer, contains('Alice'));
      expect(whoOwes.totalAmount, equals(4000.0)); // 2000 Rahul + 2000 Alice
      expect(whoOwes.matchedPeople.length, equals(2));

      final rahulSummary = ask('How much has Rahul returned?');
      expect(rahulSummary.answer, contains('Lent ₹3,000.00'));
      expect(rahulSummary.answer, contains('Returned ₹1,000.00'));
      expect(rahulSummary.answer, contains('Lent remaining ₹2,000.00'));

      final rahulNov = ask('Show all transactions with Rahul from November');
      expect(rahulNov.intent, equals('people_history'));
      expect(rahulNov.matchedPeople.first.id, equals('p_rahul'));
      expect(rahulNov.matchedTransactions.any((t) => t.id == 'tx_rahul_repay'),
          isTrue);
    });

    test('C: Answers Manali group spend, unsettled splits, and settlements',
        () {
      final res = ask('How much did I spend on our Manali trip?');
      expect(res.intent, equals('group_summary'));
      expect(res.matchedGroups.first.id, equals('g_manali'));
      expect(res.answer, contains('Total ₹4,000.00'));
      expect(res.answer, contains('Your share ₹2,000.00'));
      expect(res.answer, contains('Alice → You: ₹2,000.00'));
      expect(res.matchedTransactions.any((t) => t.id == 'tx_hotel'), isTrue);
    });

    test(
        'D: Supports amount/date search, duplicate detection, unmatched refunds, and uncategorized',
        () {
      final nov500 = ask('Find the ₹500 payment I made around 15 November');
      expect(nov500.intent, equals('transaction_search'));
      expect(nov500.matchedTransactions.length, equals(1));
      expect(
          nov500.matchedTransactions.first.id, equals('tx_nov_amazon_small'));

      final above1000 = ask('Show payments above ₹1,000 to Amazon');
      expect(above1000.intent, equals('transaction_search'));
      expect(above1000.matchedTransactions.length, equals(1));
      expect(
          above1000.matchedTransactions.first.id, equals('tx_dec_amazon_big'));

      final dups = ask('Find a transaction that might be a duplicate');
      expect(dups.intent, equals('duplicate_check'));
      expect(dups.matchedTransactions.length, equals(2));

      final refunds = ask('Show all refunds that haven\'t been matched');
      expect(refunds.intent, equals('unmatched_refunds'));
      expect(refunds.matchedTransactions.first.id, equals('tx_swiggy_refund'));

      final uncat = ask('Find payments that have no category');
      expect(uncat.intent, equals('uncategorized_review'));
      expect(uncat.matchedTransactions.first.id, equals('tx_uncat'));
    });

    test(
        'E: Explains accounting gap between gross cashflow and personal net savings',
        () {
      final res =
          ask('Why is my available balance different from my net savings?');
      expect(res.intent, equals('accounting_explanation'));
      expect(res.answer, contains('Repayments received ₹1,000.00'));
      expect(res.answer, contains('Recoverable group shares ₹2,000.00'));
      expect(res.answer, contains('1 failed txn(s) excluded'));
      expect(res.needsAiInterpretation, isTrue);
    });
  });

  testWidgets(
      'AskScreen renders clickable transaction evidence chip and opens detail sheet',
      (WidgetTester tester) async {
    final provider = _IntelligenceTestFinanceProvider(txns: [
      TransactionModel(
        id: 'tx-amz',
        date: '2026-12-10',
        amount: 250000,
        direction: 'debit',
        rawDescription: 'UPI/1234/AMAZON',
        cleanMerchantName: 'Amazon',
        categoryName: 'Shopping',
        hash: 'h-amz',
      ),
    ]);

    await tester.pumpWidget(
      ChangeNotifierProvider<FinanceProvider>.value(
        value: provider,
        child: MaterialApp(
          theme: AppTheme.darkTheme,
          home: const AskScreen(),
        ),
      ),
    );

    await tester.enterText(
      find.byType(TextField),
      'Show payments above ₹1,000 to Amazon',
    );
    await tester.tap(find.byIcon(Icons.arrow_upward));
    await tester.pumpAndSettle();

    expect(find.textContaining('Amazon -₹2,500.00'), findsOneWidget);
    await tester.tap(find.textContaining('Amazon -₹2,500.00'));
    await tester.pumpAndSettle();

    expect(find.text('FINANCIAL PURPOSE'), findsOneWidget);
    expect(find.text('Link to Person / Debt'), findsOneWidget);
  });
}

class _IntelligenceTestFinanceProvider extends FinanceProvider {
  _IntelligenceTestFinanceProvider({required List<TransactionModel> txns})
      : _txns = txns,
        super(autoInit: false);

  final List<TransactionModel> _txns;

  @override
  List<TransactionModel> get allTransactions => _txns;

  @override
  List<TransactionModel> get transactions => _txns;

  @override
  Future<String> askQuery(String query) async {
    final res = await askQueryDetailed(query);
    return res.answer;
  }

  @override
  Future<QueryResult> askQueryDetailed(String query) async {
    return QueryEngine.executeQuery(query, _txns);
  }
}
