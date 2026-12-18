import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import '../models/transaction_model.dart';
import 'database_service.dart';
import 'sms_parser.dart';

class SmsScanSummary {
  final int scannedMessages;
  final int parsedAlerts;
  final int importedCount;
  final int duplicateCount;
  final int reviewQueueCount;
  final bool permissionDenied;
  final String message;

  const SmsScanSummary({
    this.scannedMessages = 0,
    this.parsedAlerts = 0,
    this.importedCount = 0,
    this.duplicateCount = 0,
    this.reviewQueueCount = 0,
    this.permissionDenied = false,
    required this.message,
  });
}

abstract class SmsInboxReader {
  bool get isSupportedPlatform;
  Future<bool> hasPermission();
  Future<bool> requestPermission();
  Future<List<SmsMessageData>> readRecentInboxMessages({int daysBack = 30});
}

class AndroidMethodChannelSmsReader implements SmsInboxReader {
  static const MethodChannel _channel = MethodChannel('com.ledgerlens.app/sms');

  @override
  bool get isSupportedPlatform =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  @override
  Future<bool> hasPermission() async {
    if (!isSupportedPlatform) return false;
    final res = await _channel.invokeMethod<bool>('hasSmsPermission');
    return res ?? false;
  }

  @override
  Future<bool> requestPermission() async {
    if (!isSupportedPlatform) return false;
    final res = await _channel.invokeMethod<bool>('requestSmsPermission');
    return res ?? false;
  }

  @override
  Future<List<SmsMessageData>> readRecentInboxMessages(
      {int daysBack = 30}) async {
    if (!isSupportedPlatform) return [];
    final rawList = await _channel.invokeMethod<List<dynamic>>(
      'readInboxSms',
      {'daysBack': daysBack},
    );
    if (rawList == null) return [];
    return rawList.map((item) {
      final map = Map<String, dynamic>.from(item as Map);
      final millis = (map['date'] as num?)?.toInt() ??
          DateTime.now().millisecondsSinceEpoch;
      return SmsMessageData(
        sender: (map['address'] as String?) ?? '',
        body: (map['body'] as String?) ?? '',
        receivedAt: DateTime.fromMillisecondsSinceEpoch(millis),
      );
    }).toList();
  }
}

class SmsIngestionService {
  static final SmsIngestionService instance = SmsIngestionService._init();

  final SmsInboxReader _reader;
  final DatabaseService _dbService;

  SmsIngestionService._init()
      : _reader = AndroidMethodChannelSmsReader(),
        _dbService = DatabaseService.instance;

  @visibleForTesting
  SmsIngestionService.forTest({
    required SmsInboxReader reader,
    required DatabaseService dbService,
  })  : _reader = reader,
        _dbService = dbService;

  bool get isSupported => _reader.isSupportedPlatform;

  Future<bool> hasPermission() => _reader.hasPermission();

  /// Requests READ_SMS, parses HDFC/SBI/ICICI/Axis alerts on-device, deduplicates against
  /// existing statement/SMS records, and routes low-confidence entries to the Review queue.
  Future<SmsScanSummary> scanAndImport({
    String? userId,
    int daysBack = 30,
  }) async {
    if (!_reader.isSupportedPlatform) {
      return const SmsScanSummary(
        message: 'SMS alert ingestion is only supported on Android devices.',
      );
    }

    var granted = await _reader.hasPermission();
    if (!granted) {
      granted = await _reader.requestPermission();
    }
    if (!granted) {
      return const SmsScanSummary(
        permissionDenied: true,
        message:
            'READ_SMS permission denied. Grant SMS permission to scan bank alerts.',
      );
    }

    final messages = await _reader.readRecentInboxMessages(daysBack: daysBack);
    final parsed = SmsParserService.parseBatch(messages);
    if (parsed.isEmpty) {
      return SmsScanSummary(
        scannedMessages: messages.length,
        message:
            'Scanned ${messages.length} SMS messages; no new bank alerts matched.',
      );
    }

    final stats = await _dbService.insertTransactionsBatch(
      parsed,
      userId: userId,
      // Statements already handle intra-batch uncertain flagging; SMS routes low-confidence directly via Categorizer/Parser
      flagUncertainDuplicates: false,
    );

    final reviewCount = parsed
        .where((t) => t.reviewStatus == ReviewStatuses.needsReview)
        .length;

    final imported = stats['imported'] ?? 0;
    final duplicates = stats['duplicates'] ?? 0;

    return SmsScanSummary(
      scannedMessages: messages.length,
      parsedAlerts: parsed.length,
      importedCount: imported,
      duplicateCount: duplicates,
      reviewQueueCount: reviewCount,
      message:
          'Scanned ${messages.length} SMS: $imported imported ($duplicates skipped as duplicates).',
    );
  }
}
