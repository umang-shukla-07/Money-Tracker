import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ledgerlens/models/people_models.dart';
import 'package:ledgerlens/models/transaction_model.dart';
import 'package:ledgerlens/providers/finance_provider.dart';
import 'package:ledgerlens/screens/people_screen.dart';
import 'package:ledgerlens/services/people_ledger_service.dart';
import 'package:ledgerlens/services/person_identity_service.dart';
import 'package:ledgerlens/services/person_report_service.dart';
import 'package:ledgerlens/services/statement_parser.dart';
import 'package:ledgerlens/theme/app_theme.dart';
import 'package:provider/provider.dart';

class _StageBUiFinanceProvider extends FinanceProvider {
  _StageBUiFinanceProvider({
    required List<PersonContact> peopleList,
    required List<TransactionModel> txns,
    required List<PersonIdentifier> ids,
    required List<TransactionPersonLink> links,
    required List<PersonDebtRecord> debts,
  })  : _peopleList = peopleList,
        _txns = txns,
        _ids = ids,
        _links = links,
        _debts = debts,
        super(autoInit: false);

  final List<PersonContact> _peopleList;
  final List<TransactionModel> _txns;
  final List<PersonIdentifier> _ids;
  final List<TransactionPersonLink> _links;
  final List<PersonDebtRecord> _debts;

  @override
  List<PersonContact> get people => _peopleList;

  @override
  List<TransactionModel> get allTransactions => _txns;

  @override
  List<PersonIdentifier> get personIdentifiers => _ids;

  @override
  List<TransactionPersonLink> get transactionPersonLinks => _links;

  @override
  List<PersonDebtRecord> get personDebts => _debts;

  @override
  OverallPeopleSummary get peopleSummary => PeopleLedgerService.computeSummary(
        people: _peopleList,
        debts: _debts,
        repayments: const [],
        members: const [],
        expenses: const [],
        splits: const [],
      );
}

void main() {
  group('Blueprint Stage B — People Insights, Identity Matching & Reports', () {
    test('Parser extracts txTime and conservative paymentStatus', () {
      const csv =
          '''Transaction_Date,Details,Spent,Received,Account_Balance,Status
2026-04-10 14:35:20,UPI/428381928391/Rahul/rahul@okaxis,500.00,,,FAILED
2026-04-11 09:10 AM,UPI/428381928392/Priya/priya@okicici,,1200.00,,SUCCESS
2026-04-12,UPI/428381928393/Aman,300.00,,,''';

      final txns = StatementParserService.parseCsv(csv);
      expect(txns.length, 3);

      expect(txns[0].txTime, '14:35:20');
      expect(txns[0].paymentStatus, PaymentStatuses.failed);

      expect(txns[1].txTime, '09:10:00');
      expect(txns[1].paymentStatus, PaymentStatuses.success);

      expect(txns[2].txTime, isNull);
      expect(txns[2].paymentStatus, PaymentStatuses.unknown);
    });

    test(
        'PersonIdentityService suggests confirmed-UPI matches and marks duplicate first names ambiguous',
        () {
      final rahulA = PersonContact(id: 'p_r1', name: 'Rahul Sharma');
      final rahulB = PersonContact(id: 'p_r2', name: 'Rahul Verma');
      final priya = PersonContact(id: 'p_p1', name: 'Priya Nair');

      final identifiers = [
        PersonIdentifier(
          id: 'id_priya',
          personId: 'p_p1',
          identifierType: IdentifierTypes.upiId,
          identifierValue: 'priya@okicici',
        ),
      ];

      final txns = [
        TransactionModel(
          id: 'tx_upi_priya',
          date: '2026-04-10',
          amount: 120000,
          direction: 'credit',
          rawDescription: 'UPI/428381928391/PRIYA N/priya@okicici/Settled',
          cleanMerchantName: 'Priya N',
          categoryName: 'Other',
          hash: 'h_priya',
        ),
        TransactionModel(
          id: 'tx_ambiguous_rahul',
          date: '2026-04-11',
          amount: 50000,
          direction: 'debit',
          rawDescription: 'UPI/428381928399/RAHUL/rahul@ybl',
          cleanMerchantName: 'Rahul',
          categoryName: 'Other',
          hash: 'h_rahul',
        ),
      ];

      final candidates = PersonIdentityService.suggestMatches(
        transactions: txns,
        people: [rahulA, rahulB, priya],
        identifiers: identifiers,
        existingLinks: const [],
      );

      final priyaMatch =
          candidates.where((c) => c.transaction.id == 'tx_upi_priya').single;
      expect(priyaMatch.person.id, 'p_p1');
      expect(priyaMatch.confidence, greaterThan(0.9));
      expect(priyaMatch.toSuggestedLink().status, PersonLinkStatuses.suggested);

      // Ambiguous "Rahul" matches BOTH Rahuls conservatively at low confidence (0.55)
      final rahulMatches = candidates
          .where((c) => c.transaction.id == 'tx_ambiguous_rahul')
          .toList();
      expect(rahulMatches.length, 2);
      expect(
        rahulMatches.every(
            (c) => c.confidence <= 0.6 && c.matchBasis.contains('ambiguous')),
        isTrue,
      );
    });

    test(
        'PersonIdentityService.buildPersonReport separates incoming/outgoing, excludes suggested & failed, and generates CSV + PDF',
        () {
      final rahul = PersonContact(id: 'p_rahul', name: 'Rahul Sharma');
      final identifiers = [
        PersonIdentifier(
          id: 'pid_1',
          personId: 'p_rahul',
          identifierType: IdentifierTypes.upiId,
          identifierValue: 'rahul@okaxis',
        ),
      ];

      final txns = [
        TransactionModel(
          id: 't_rec',
          date: '2026-04-10',
          txTime: '11:20:00',
          amount: 200000,
          direction: 'credit',
          rawDescription: 'UPI/998877665544/RAHUL/rahul@okaxis',
          cleanMerchantName: 'Rahul Sharma',
          categoryName: 'Other',
          bankReference: '998877665544',
          paymentStatus: PaymentStatuses.success,
          purpose: TransactionPurposes.repayment,
          hash: 'h1',
        ),
        TransactionModel(
          id: 't_sent',
          date: '2026-04-08',
          txTime: '18:05:00',
          amount: 500000,
          direction: 'debit',
          rawDescription: 'UPI/112233445566/RAHUL/rahul@okaxis',
          cleanMerchantName: 'Rahul Sharma',
          categoryName: 'Other',
          bankReference: '112233445566',
          paymentStatus: PaymentStatuses.success,
          purpose: TransactionPurposes.loan,
          hash: 'h2',
        ),
        // Failed txn must NOT inflate sent totals
        TransactionModel(
          id: 't_fail',
          date: '2026-04-09',
          amount: 99900,
          direction: 'debit',
          rawDescription: 'UPI/FAILED/rahul@okaxis',
          cleanMerchantName: 'Rahul Sharma',
          categoryName: 'Other',
          paymentStatus: PaymentStatuses.failed,
          hash: 'h3',
        ),
        // Unconfirmed suggestion must NOT be included
        TransactionModel(
          id: 't_unconfirmed',
          date: '2026-04-12',
          amount: 75000,
          direction: 'credit',
          rawDescription: 'UPI/MAYBE/RAHUL',
          cleanMerchantName: 'Rahul',
          categoryName: 'Other',
          hash: 'h4',
        ),
      ];

      final links = [
        TransactionPersonLink(
          id: 'l1',
          transactionId: 't_rec',
          personId: 'p_rahul',
          status: PersonLinkStatuses.confirmed,
        ),
        TransactionPersonLink(
          id: 'l2',
          transactionId: 't_sent',
          personId: 'p_rahul',
          status: PersonLinkStatuses.confirmed,
        ),
        TransactionPersonLink(
          id: 'l3',
          transactionId: 't_fail',
          personId: 'p_rahul',
          status: PersonLinkStatuses.confirmed,
        ),
        TransactionPersonLink(
          id: 'l4',
          transactionId: 't_unconfirmed',
          personId: 'p_rahul',
          status: PersonLinkStatuses.suggested,
        ),
      ];

      final debts = [
        PersonDebtRecord(
          id: 'd1',
          personId: 'p_rahul',
          direction: DebtDirections.lent,
          principalAmount: 500000,
          paidAmount: 200000,
          date: '2026-04-08',
          linkedTransactionId: 't_sent',
        ),
      ];

      final report = PersonIdentityService.buildPersonReport(
        person: rahul,
        identifiers: identifiers,
        links: links,
        transactions: txns,
        debts: debts,
        repayments: const [],
        groupExpenses: const [],
        groupSplits: const [],
      );

      expect(report.totalReceivedPaise, 200000);
      expect(report.totalSentPaise, 500000);
      expect(report.netTransferPaise, -300000);
      expect(report.receivedCount, 1);
      expect(report.sentCount, 2); // failed appears in table but not total
      expect(report.averageReceivedPaise, 200000);
      expect(report.averageSentPaise, 500000);
      expect(report.monthlyBreakdown.length, 1);
      expect(report.monthlyBreakdown.first.month, '2026-04');
      expect(report.busiestDate, isNotNull);
      expect(report.overallConclusion, contains('Rahul Sharma'));
      expect(report.overallConclusion, contains('₹5,000.00'));
      expect(report.overallConclusion, contains('₹2,000.00'));
      expect(report.balanceSummary.netOwedToYou, 300000);

      // Verify status, minAmount, and reference filtering
      final filteredReport = PersonIdentityService.buildPersonReport(
        person: rahul,
        identifiers: identifiers,
        links: links,
        transactions: txns,
        debts: debts,
        repayments: const [],
        groupExpenses: const [],
        groupSplits: const [],
        statusFilter: PaymentStatuses.success,
        minAmountPaise: 300000,
        searchRefQuery: '11223344',
      );
      expect(filteredReport.receivedCount, 0);
      expect(filteredReport.sentCount, 1);
      expect(filteredReport.sentTransactions.first.id, 't_sent');

      final csv = PersonReportService.generateCsv(
        report,
        maskSensitiveIdentifiers: true,
      );
      expect(csv, contains('LedgerLens Person-Wise Statement'));
      expect(csv, contains('Overall Conclusion'));
      expect(csv, contains('RECEIVED'));
      expect(csv, contains('SENT'));
      expect(csv, contains('********5544'));
      expect(csv, isNot(contains('998877665544')));

      final pdfBytes = PersonReportService.generatePdfBytes(
        report,
        maskSensitiveIdentifiers: true,
      );
      expect(pdfBytes.length, greaterThan(500));
      expect(String.fromCharCodes(pdfBytes.take(5)), '%PDF-');
    });

    test(
        'PeopleLedgerService.computePercentageSplits distributes remainder paise accurately',
        () {
      final splits = PeopleLedgerService.computePercentageSplits(
        10000,
        [33.33, 33.33, 33.34],
      );
      expect(splits.reduce((a, b) => a + b), 10000);
      expect(
        () => PeopleLedgerService.computePercentageSplits(10000, [50.0, 40.0]),
        throwsArgumentError,
      );
    });

    testWidgets(
        'PeopleScreen shows suggested matches banner, search bar, and People Insights sheet',
        (tester) async {
      final person = PersonContact(id: 'p1', name: 'Rahul Sharma');
      final txn = TransactionModel(
        id: 't1',
        date: '2026-04-10',
        amount: 50000,
        direction: 'debit',
        rawDescription: 'UPI/428381928391/RAHUL/rahul@okaxis',
        cleanMerchantName: 'Rahul Sharma',
        categoryName: 'Other',
        bankReference: '428381928391',
        hash: 'h1',
      );
      final provider = _StageBUiFinanceProvider(
        peopleList: [person],
        txns: [txn],
        ids: [
          PersonIdentifier(
            id: 'pid1',
            personId: 'p1',
            identifierType: IdentifierTypes.upiId,
            identifierValue: 'rahul@okaxis',
          ),
        ],
        links: [
          TransactionPersonLink(
            id: 'l1',
            transactionId: 't1',
            personId: 'p1',
            confidence: 0.96,
            matchBasis: 'upi_id: rahul@okaxis',
            status: PersonLinkStatuses.suggested,
          ),
        ],
        debts: [
          PersonDebtRecord(
            id: 'd1',
            personId: 'p1',
            direction: DebtDirections.lent,
            principalAmount: 50000,
            paidAmount: 0,
            date: '2026-04-10',
          ),
        ],
      );

      await tester.pumpWidget(
        ChangeNotifierProvider<FinanceProvider>.value(
          value: provider,
          child: MaterialApp(
            theme: AppTheme.darkTheme,
            home: const PeopleScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('SUGGESTED PERSON MATCHES (1)'), findsOneWidget);
      expect(find.text('Confirm & Save UPI'), findsOneWidget);
      final rahulTile = find.text('Rahul Sharma');
      expect(rahulTile, findsOneWidget);
      expect(find.text('1 ID'), findsOneWidget);

      await tester.ensureVisible(rahulTile);
      await tester.pumpAndSettle();
      await tester.tap(rahulTile);
      await tester.pumpAndSettle();

      expect(find.text('Add UPI / Alias'), findsOneWidget);
      await tester.drag(find.byType(ListView).last, const Offset(0, -300));
      await tester.pumpAndSettle();
      expect(find.text('Export PDF'), findsOneWidget);
      expect(find.text('Export CSV'), findsOneWidget);
    });
  });
}
