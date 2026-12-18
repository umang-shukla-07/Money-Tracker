import 'package:flutter_test/flutter_test.dart';
import 'package:ledgerlens/models/transaction_model.dart';
import 'package:ledgerlens/services/database_service.dart';
import 'package:ledgerlens/services/sms_ingestion_service.dart';
import 'package:ledgerlens/services/sms_parser.dart';
import 'package:ledgerlens/services/statement_parser.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _FakeSmsInboxReader implements SmsInboxReader {
  @override
  final bool isSupportedPlatform;
  bool granted;
  final bool grantOnRequest;
  final List<SmsMessageData> messages;

  _FakeSmsInboxReader({
    this.isSupportedPlatform = true,
    this.granted = true,
    this.grantOnRequest = true,
    this.messages = const [],
  });

  @override
  Future<bool> hasPermission() async => granted;

  @override
  Future<bool> requestPermission() async {
    granted = grantOnRequest;
    return granted;
  }

  @override
  Future<List<SmsMessageData>> readRecentInboxMessages(
          {int daysBack = 30}) async =>
      messages;
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  group('Phase 4 — Bank SMS Alert Parser Tests (Fake Sample SMS)', () {
    test('Parses HDFC UPI debit alert accurately and flags from SMS', () {
      final outcome = SmsParserService.parseSms(
        SmsMessageData(
          sender: 'VM-HDFCBK',
          body:
              'Amt Sent Rs.642.50 From HDFC Bank A/C *1234 To SWIGGY On 03-10-24 Ref 428381928391 Avl Bal Rs.25,975.00',
          receivedAt: DateTime(2024, 10, 3, 20, 15),
        ),
      );

      expect(outcome.isParsed, isTrue);
      expect(outcome.bankName, 'HDFC');
      final tx = outcome.transaction!;
      expect(tx.source, TransactionSources.sms);
      expect(tx.direction, 'debit');
      expect(tx.amount, 64250);
      expect(tx.date, '2024-10-03');
      expect(tx.cleanMerchantName.toLowerCase(), contains('swiggy'));
      expect(tx.categoryName, 'Food & Dining');
      expect(tx.bankReference, '428381928391');
      expect(tx.reviewStatus, ReviewStatuses.auto);
    });

    test('Parses SBI debit & credit NEFT alerts cleanly', () {
      final debitOutcome = SmsParserService.parseSms(
        SmsMessageData(
          sender: 'AD-SBIINB',
          body:
              'Dear SBI User, your A/c X1234-debited by Rs.2,850.00 on 05Oct24 transfer to BESCOM Ref No 428381928399',
          receivedAt: DateTime(2024, 10, 5),
        ),
      );
      expect(debitOutcome.isParsed, isTrue);
      expect(debitOutcome.bankName, 'SBI');
      expect(debitOutcome.transaction!.direction, 'debit');
      expect(debitOutcome.transaction!.amount, 285000);
      expect(debitOutcome.transaction!.date, '2024-10-05');
      expect(debitOutcome.transaction!.categoryName, 'Bills & Utilities');

      final creditOutcome = SmsParserService.parseSms(
        SmsMessageData(
          sender: 'AD-CBSSBI',
          body:
              'Your A/C XXXXX1234 Credited INR 2,15,000.00 on 01/10/24 towards SALARY CREDIT. Avl Bal INR 2,85,400.50',
          receivedAt: DateTime(2024, 10, 1),
        ),
      );
      expect(creditOutcome.isParsed, isTrue);
      expect(creditOutcome.transaction!.direction, 'credit');
      expect(creditOutcome.transaction!.amount, 21500000);
      expect(creditOutcome.transaction!.categoryName, 'Salary & Income');
    });

    test('Parses ICICI alert where merchant appears with "credited" trailer',
        () {
      final outcome = SmsParserService.parseSms(
        SmsMessageData(
          sender: 'JD-ICICIB',
          body:
              'ICICI Bank Acct XX123 debited for Rs 1,240.00 on 09-Oct-24; BLINKIT COMMERCE credited. UPI:429182910281.',
          receivedAt: DateTime(2024, 10, 9),
        ),
      );

      expect(outcome.isParsed, isTrue);
      expect(outcome.bankName, 'ICICI');
      final tx = outcome.transaction!;
      expect(tx.direction,
          'debit'); // Must NOT confuse merchant credited as credit!
      expect(tx.amount, 124000);
      expect(tx.date, '2024-10-09');
      expect(tx.cleanMerchantName.toLowerCase(), contains('blinkit'));
      expect(tx.bankReference, '429182910281');
    });

    test('Parses Axis Bank debit alert cleanly', () {
      final outcome = SmsParserService.parseSms(
        SmsMessageData(
          sender: 'AX-AXISBK',
          body:
              'INR 380.00 debited from Axis Bank A/c no. XX9876 on 07-10-24 at UBER INDIA. UPI Ref 428491829102',
          receivedAt: DateTime(2024, 10, 7),
        ),
      );

      expect(outcome.isParsed, isTrue);
      expect(outcome.bankName, 'AXIS');
      final tx = outcome.transaction!;
      expect(tx.direction, 'debit');
      expect(tx.amount, 38000);
      expect(tx.categoryName, 'Transport & Fuel');
      expect(tx.source, TransactionSources.sms);
    });

    test('Ignores OTPs, promos, and declined alerts', () {
      final otp = SmsParserService.parseSms(
        SmsMessageData(
          sender: 'VM-HDFCBK',
          body:
              '123456 is your OTP for Rs.5,000.00 transaction on HDFC Bank Card XX1234. Do not share OTP.',
          receivedAt: DateTime(2024, 10, 10),
        ),
      );
      expect(otp.isParsed, isFalse);

      final promo = SmsParserService.parseSms(
        SmsMessageData(
          sender: 'AX-AXISBK',
          body:
              'Pre-approved Personal Loan of Rs.5,00,000 on your Axis Bank A/c! Apply now.',
          receivedAt: DateTime(2024, 10, 10),
        ),
      );
      expect(promo.isParsed, isFalse);

      final failed = SmsParserService.parseSms(
        SmsMessageData(
          sender: 'JD-ICICIB',
          body:
              'Transaction of Rs.999.00 on ICICI Bank Card XX4444 declined due to insufficient limit.',
          receivedAt: DateTime(2024, 10, 10),
        ),
      );
      expect(failed.isParsed, isFalse);
    });

    test('Routes low-confidence / unknown merchant SMS to Review Queue', () {
      final outcome = SmsParserService.parseSms(
        SmsMessageData(
          sender: 'VM-HDFCBK',
          body:
              'Rs.1,750.00 debited from HDFC Bank A/C **4433 on 11-10-24 at KARNATAKA TRADERS Ref 9911223344',
          receivedAt: DateTime(2024, 10, 11),
        ),
      );

      expect(outcome.isParsed, isTrue);
      expect(outcome.isLowConfidence, isTrue);
      final tx = outcome.transaction!;
      expect(tx.source, TransactionSources.sms);
      expect(tx.reviewStatus, ReviewStatuses.needsReview);
      expect(tx.confidence, lessThan(0.70));
    });
  });

  group('Phase 4 — SMS Ingestion & Cross-Source Statement Deduplication', () {
    late Database db;
    late DatabaseService dbService;

    setUp(() async {
      db = await openDatabase(
        inMemoryDatabasePath,
        version: 7,
        onCreate: (d, _) => DatabaseService.createSchema(d),
      );
      dbService = DatabaseService.withDatabase(db);
    });

    tearDown(() async {
      await db.close();
    });

    test(
        'Deduplicates SMS against existing statement import on amount + date + merchant',
        () async {
      // 1. User already imported HDFC CSV statement containing Swiggy ₹642.50 on 2024-10-03
      final csvTxns = StatementParserService.parseCsv(
        'Date,Narration,Chq./Ref.No.,Value Dt,Withdrawal Amt.,Deposit Amt.,Closing Balance\n'
        '03/10/24,UPI/428381928391/Swiggy/swiggy@icici/Order,999999,03/10/24,642.50,,259758.00',
        forceFormat: BankFormat.hdfc,
      );
      await dbService.insertTransactionsBatch(csvTxns, userId: 'u1');

      // 2. Now user scans SMS containing the same Swiggy purchase (even with a different/missing bankRef)
      final reader = _FakeSmsInboxReader(
        messages: [
          SmsMessageData(
            sender: 'VM-HDFCBK',
            body:
                'Amt Sent Rs.642.50 From HDFC Bank A/C *1234 To SWIGGY INDIA On 03-10-24',
            receivedAt: DateTime(2024, 10, 3),
          ),
          SmsMessageData(
            sender: 'AX-AXISBK',
            body:
                'INR 499.00 debited from Axis Bank A/c XX9876 on 04-10-24 at SRI LAKSHMI TRADERS Ref 77889900',
            receivedAt: DateTime(2024, 10, 4),
          ),
        ],
      );

      final service = SmsIngestionService.forTest(
        reader: reader,
        dbService: dbService,
      );
      final summary = await service.scanAndImport(userId: 'u1');

      expect(summary.permissionDenied, isFalse);
      expect(summary.parsedAlerts, 2);
      expect(summary.duplicateCount, 1); // Swiggy deduped against statement!
      expect(summary.importedCount, 1); // Sri Lakshmi Traders imported
      expect(summary.reviewQueueCount, 1); // Low-confidence merchant flagged

      final all = await dbService.getAllTransactions(userId: 'u1');
      expect(all.length, 2);
      final smsRow = all.firstWhere((t) => t.source == TransactionSources.sms);
      expect(smsRow.reviewStatus, ReviewStatuses.needsReview);
    });

    test(
        'Upgrades earlier SMS record when matching bank statement is later imported',
        () async {
      // 1. User scans SMS first
      final reader = _FakeSmsInboxReader(
        messages: [
          SmsMessageData(
            sender: 'JD-ICICIB',
            body:
                'ICICI Bank Acct XX123 debited for Rs 1,240.00 on 09-Oct-24; BLINKIT COMMERCE credited.',
            receivedAt: DateTime(2024, 10, 9),
          ),
        ],
      );
      final service = SmsIngestionService.forTest(
        reader: reader,
        dbService: dbService,
      );
      await service.scanAndImport(userId: 'u1');

      // 2. Later, user imports monthly bank statement containing same Blinkit txn with full balance/ref
      final csvTxns = StatementParserService.parseCsv(
        'Date,Narration,Chq./Ref.No.,Value Dt,Withdrawal Amt.,Deposit Amt.,Closing Balance\n'
        '09/10/24,UPI/429182910281/BLINKIT COMMERCE/PAYTM/Grocery,429182910281,09/10/24,1240.00,,249219.00',
        forceFormat: BankFormat.hdfc,
      );
      await dbService.insertTransactionsBatch(csvTxns, userId: 'u1');

      final all = await dbService.getAllTransactions(userId: 'u1');
      expect(all.length, 1); // Merged cleanly, zero duplicate!
      expect(all.first.source, TransactionSources.statement);
      expect(all.first.balance, 24921900);
      expect(all.first.bankReference, '429182910281');
    });

    test('Handles READ_SMS permission denial gracefully', () async {
      final reader = _FakeSmsInboxReader(
        granted: false,
        grantOnRequest: false,
      );
      final service = SmsIngestionService.forTest(
        reader: reader,
        dbService: dbService,
      );
      final summary = await service.scanAndImport(userId: 'u1');

      expect(summary.permissionDenied, isTrue);
      expect(summary.importedCount, 0);
    });

    test('Skips SMS scan cleanly on non-Android platforms', () async {
      final reader = _FakeSmsInboxReader(isSupportedPlatform: false);
      final service = SmsIngestionService.forTest(
        reader: reader,
        dbService: dbService,
      );
      final summary = await service.scanAndImport(userId: 'u1');
      expect(summary.importedCount, 0);
      expect(summary.message, contains('Android'));
    });
  });
}
