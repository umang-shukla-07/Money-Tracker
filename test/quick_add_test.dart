import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ledgerlens/models/transaction_model.dart';
import 'package:ledgerlens/providers/finance_provider.dart';
import 'package:ledgerlens/widgets/quick_add_sheet.dart';
import 'package:provider/provider.dart';

class _RecordingFinanceProvider extends FinanceProvider {
  _RecordingFinanceProvider() : super(autoInit: false);

  final List<Map<String, dynamic>> recorded = [];

  @override
  Future<TransactionModel> addManualTransaction({
    required int amountPaise,
    required String direction,
    required String merchant,
    required String categoryName,
    String? categoryId,
    required String dateIso,
    String? notes,
  }) async {
    recorded.add({
      'amountPaise': amountPaise,
      'direction': direction,
      'merchant': merchant,
      'categoryName': categoryName,
      'categoryId': categoryId,
      'dateIso': dateIso,
      'notes': notes,
    });
    return TransactionModel(
      id: 'fake-manual-id',
      date: dateIso,
      amount: amountPaise,
      direction: direction,
      rawDescription: 'MANUAL: $merchant',
      cleanMerchantName: merchant,
      categoryId: categoryId,
      categoryName: categoryName,
      reviewStatus: ReviewStatuses.confirmed,
      hash: 'fake-hash',
      source: TransactionSources.manual,
      notes: notes,
    );
  }
}

void main() {
  testWidgets('QuickAddSheet validates input and saves manual cash entry',
      (tester) async {
    final fakeProvider = _RecordingFinanceProvider();

    await tester.pumpWidget(
      ChangeNotifierProvider<FinanceProvider>.value(
        value: fakeProvider,
        child: const MaterialApp(
          home: Scaffold(
            body: QuickAddSheet(),
          ),
        ),
      ),
    );

    // Submitting empty form shows validation error
    await tester.tap(find.text('Save Transaction'));
    await tester.pump();
    expect(find.text('Enter a valid amount greater than ₹0.'), findsOneWidget);

    // Enter amount & merchant
    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), '125.50');
    await tester.enterText(fields.at(1), 'Chai Tapri');
    await tester.enterText(fields.at(2), 'Paid cash');
    await tester.pump();

    await tester.tap(find.text('Save Transaction'));
    await tester.pumpAndSettle();

    expect(fakeProvider.recorded.length, 1);
    final saved = fakeProvider.recorded.first;
    expect(saved['amountPaise'], 12550);
    expect(saved['direction'], 'debit');
    expect(saved['merchant'], 'Chai Tapri');
    expect(saved['notes'], 'Paid cash');
  });
}
