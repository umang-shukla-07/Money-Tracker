import 'dart:convert';
import 'dart:math';
import 'package:crypto/crypto.dart';
import 'package:csv/csv.dart';
import '../models/transaction_model.dart';
import 'categorizer.dart';

class TransactionTimeExtractor {
  /// Extracts `HH:mm:ss` when present in a date/timestamp cell, explicit time cell, or narration.
  static String? extractTime({
    String? rawDate,
    String? explicitTime,
    required String rawNarration,
  }) {
    final candidates = [
      if (explicitTime != null && explicitTime.trim().isNotEmpty) explicitTime,
      if (rawDate != null && rawDate.trim().isNotEmpty) rawDate,
      rawNarration,
    ];
    final timePattern =
        RegExp(r'\b([01]?\d|2[0-3]):([0-5]\d)(?::([0-5]\d))?\s*(AM|PM)?\b', caseSensitive: false);
    for (final text in candidates) {
      final m = timePattern.firstMatch(text);
      if (m == null) continue;
      int hour = int.parse(m.group(1)!);
      final minute = int.parse(m.group(2)!);
      final sec = int.tryParse(m.group(3) ?? '0') ?? 0;
      final meridiem = m.group(4)?.toUpperCase();
      if (meridiem == 'PM' && hour < 12) hour += 12;
      if (meridiem == 'AM' && hour == 12) hour = 0;
      if (hour >= 0 && hour <= 23 && minute >= 0 && minute <= 59 && sec >= 0 && sec <= 59) {
        return '${hour.toString().padLeft(2, '0')}:${minute.toString().padLeft(2, '0')}:${sec.toString().padLeft(2, '0')}';
      }
    }
    return null;
  }
}

class TransactionStatusExtractor {
  /// Extracts payment status conservatively per Blueprint §3.7:
  /// uses explicit status column when present, or detects failure/pending markers in narration;
  /// otherwise returns `PaymentStatuses.unknown`.
  static String extract({
    String? explicitStatus,
    required String rawNarration,
  }) {
    if (explicitStatus != null && explicitStatus.trim().isNotEmpty) {
      return PaymentStatuses.normalizeOrFallback(explicitStatus);
    }
    final upper = rawNarration.toUpperCase();
    if (RegExp(r'\b(FAILED|DECLINED|BOUNCED|REJECTED|UNSUCCESSFUL)\b')
        .hasMatch(upper)) {
      return PaymentStatuses.failed;
    }
    if (RegExp(r'\b(PENDING|IN PROGRESS|PROCESSING)\b').hasMatch(upper)) {
      return PaymentStatuses.pending;
    }
    return PaymentStatuses.unknown;
  }
}

class UuidGenerator {
  static final Random _random = Random.secure();

  /// Generates an RFC-4122 compliant UUID v4 string.
  static String v4() {
    final bytes = List<int>.generate(16, (_) => _random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40; // Version 4
    bytes[8] = (bytes[8] & 0x3f) | 0x80; // Variant 10

    String hex(int b) => b.toRadixString(16).padLeft(2, '0');
    final h = bytes.map(hex).join();
    return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-${h.substring(16, 20)}-${h.substring(20, 32)}';
  }
}

class BankReferenceExtractor {
  static const Set<String> _placeholders = {
    '-',
    '--',
    'NA',
    'N/A',
    'NIL',
    'NONE',
    'NULL'
  };

  static bool _isValidRef(String? value) {
    if (value == null) return false;
    final cleaned = value.trim().toUpperCase();
    if (cleaned.length < 5 || _placeholders.contains(cleaned)) return false;
    // Reject strings composed solely of zeros or punctuation
    if (RegExp(r'^0+$').hasMatch(cleaned)) return false;
    if (!RegExp(r'\d').hasMatch(cleaned)) return false;
    return true;
  }

  /// Prefers bank-provided reference column values; falls back to extracting UTR/RRN
  /// tokens from standard Indian UPI/IMPS/NEFT/RTGS narrations.
  static String? extract({
    String? explicitColumnRef,
    required String rawDescription,
  }) {
    if (_isValidRef(explicitColumnRef)) {
      return explicitColumnRef!.trim().toUpperCase();
    }

    final collapsed =
        rawDescription.replaceAll(RegExp(r'\s+'), ' ').trim().toUpperCase();
    final unwrapped = rawDescription
        .replaceAll(RegExp(r'\s*[\r\n]+\s*'), '')
        .trim()
        .toUpperCase();

    for (final candidate in [unwrapped, collapsed]) {
      // UPI RRN: UPI/428381928391/... or UPI/CR/429102918291/...
      final upiMatch = RegExp(r'UPI/(?:(?:CR|DR|P2A|P2M)/)?(\d{10,18})\b')
          .firstMatch(candidate);
      if (upiMatch != null && _isValidRef(upiMatch.group(1))) {
        return upiMatch.group(1);
      }

      // GPay / Navi / Paytm / PhonePe labeled UPI IDs / UTR
      final labeledUpi = RegExp(
              r'(?:UPI\s*TRANSACTION\s*ID|UPI\s*TXN\s*ID|UPI\s*REF\s*NO\.?|UTR)\s*:?\s*(\d{10,18})\b')
          .firstMatch(candidate);
      if (labeledUpi != null && _isValidRef(labeledUpi.group(1))) {
        return labeledUpi.group(1);
      }

      // IMPS / NEFT / RTGS reference token containing digits
      final railMatch = RegExp(
              r'(?:IMPS|NEFT|RTGS)[/-](?:(?:CR|DR|P2A|P2M|IN|OUT)[/-])?([A-Z0-9]{6,22})')
          .firstMatch(candidate);
      if (railMatch != null && _isValidRef(railMatch.group(1))) {
        return railMatch.group(1);
      }
    }

    return null;
  }
}

enum BankFormat { hdfc, sbi, icici, axis, generic }

class IndianNumberParser {
  /// Converts Indian formatted numbers like "2,15,000.50", "₹1,45,210.00", "25000", "(500.00)"
  /// into exact integer paise (e.g. 21500050). Returns null if empty or non-numeric.
  static int? parseToPaise(dynamic raw) {
    if (raw == null) return null;
    String str = raw.toString().trim();
    if (str.isEmpty || str == '-' || str == '—') return null;

    // Detect negative indicators like (500) or -500
    bool isNegative = false;
    if (str.startsWith('(') && str.endsWith(')')) {
      isNegative = true;
      str = str.substring(1, str.length - 1);
    } else if (str.startsWith('-')) {
      isNegative = true;
      str = str.substring(1);
    }

    // Strip currency symbols, commas, spaces, Dr/Cr suffixes
    str = str
        .replaceAll('₹', '')
        .replaceAll('Rs.', '')
        .replaceAll('Rs', '')
        .replaceAll('INR', '')
        .replaceAll('Dr', '')
        .replaceAll('Cr', '')
        .replaceAll(',', '')
        .trim();

    if (str.isEmpty) return null;

    final doubleVal = double.tryParse(str);
    if (doubleVal == null || !doubleVal.isFinite || doubleVal.abs() > 1e12) {
      return null;
    }

    final paise = (doubleVal * 100.0).round();
    if (!paise.isFinite) return null;
    return isNegative ? -paise : paise;
  }
}

class IndianDateParser {
  static const Map<String, String> _monthNames = {
    'jan': '01',
    'january': '01',
    'feb': '02',
    'february': '02',
    'mar': '03',
    'march': '03',
    'apr': '04',
    'april': '04',
    'may': '05',
    'jun': '06',
    'june': '06',
    'jul': '07',
    'july': '07',
    'aug': '08',
    'august': '08',
    'sep': '09',
    'sept': '09',
    'september': '09',
    'oct': '10',
    'october': '10',
    'nov': '11',
    'november': '11',
    'dec': '12',
    'december': '12',
  };

  static String? _validatedIso(int year, int month, int day) {
    if (year < 1900 ||
        year > 2100 ||
        month < 1 ||
        month > 12 ||
        day < 1 ||
        day > 31) {
      return null;
    }
    final dt = DateTime(year, month, day);
    if (dt.year != year || dt.month != month || dt.day != day) {
      return null;
    }
    return '${year.toString().padLeft(4, '0')}-${month.toString().padLeft(2, '0')}-${day.toString().padLeft(2, '0')}';
  }

  /// Parses DD/MM/YYYY, DD-MM-YYYY, DD/MM/YY, DD-Mon-YYYY, MMM d yyyy, d MMM yyyy,
  /// and ISO YYYY-MM-DD (or YYYY/MM/DD) into standardized ISO 'YYYY-MM-DD'.
  static String? parseToIso(dynamic raw) {
    if (raw == null) return null;
    var str = raw.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
    if (str.isEmpty) return null;
    // Strip optional trailing timestamp (e.g. '2026-04-10 14:35:20' or '11/04/2026 09:10 AM')
    str = str
        .replaceFirst(
          RegExp(
            r'(?:[T\s]+(?:[01]?\d|2[0-3]):[0-5]\d(?::[0-5]\d)?(?:\s*(?:AM|PM))?)$',
            caseSensitive: false,
          ),
          '',
        )
        .trim();
    if (str.isEmpty) return null;

    // Already ISO YYYY-MM-DD or YYYY/MM/DD
    final isoMatch =
        RegExp(r'^(\d{4})[-/](\d{1,2})[-/](\d{1,2})$').firstMatch(str);
    if (isoMatch != null) {
      return _validatedIso(
        int.parse(isoMatch.group(1)!),
        int.parse(isoMatch.group(2)!),
        int.parse(isoMatch.group(3)!),
      );
    }

    // DD/MM/YYYY or DD-MM-YYYY
    final ddmmyyyyMatch =
        RegExp(r'^(\d{1,2})[/-](\d{1,2})[/-](\d{4})$').firstMatch(str);
    if (ddmmyyyyMatch != null) {
      return _validatedIso(
        int.parse(ddmmyyyyMatch.group(3)!),
        int.parse(ddmmyyyyMatch.group(2)!),
        int.parse(ddmmyyyyMatch.group(1)!),
      );
    }

    // DD/MM/YY
    final ddmmyyMatch =
        RegExp(r'^(\d{1,2})[/-](\d{1,2})[/-](\d{2})$').firstMatch(str);
    if (ddmmyyMatch != null) {
      final yy = int.parse(ddmmyyMatch.group(3)!);
      final year = yy < 50 ? 2000 + yy : 1900 + yy;
      return _validatedIso(
        year,
        int.parse(ddmmyyMatch.group(2)!),
        int.parse(ddmmyyMatch.group(1)!),
      );
    }

    // d MMM yyyy / d-MMM-yyyy / d MMM, yyyy (e.g. 01-Oct-2024, 01 Jun, 2026, 16 Nov 2026)
    final dMonYMatch =
        RegExp(r'^(\d{1,2})[\s/-]+([A-Za-z]{3,9}),?[\s/-]+(\d{2,4})$')
            .firstMatch(str);
    if (dMonYMatch != null) {
      final mon = _monthNames[dMonYMatch.group(2)!.toLowerCase()];
      if (mon != null) {
        var year = int.parse(dMonYMatch.group(3)!);
        if (dMonYMatch.group(3)!.length == 2) {
          year = year < 50 ? 2000 + year : 1900 + year;
        }
        return _validatedIso(
          year,
          int.parse(mon),
          int.parse(dMonYMatch.group(1)!),
        );
      }
    }

    // MMM d, yyyy or MMM d yyyy (e.g. Dec 19, 2026)
    final monDYMatch =
        RegExp(r'^([A-Za-z]{3,9})\s+(\d{1,2}),?\s+(\d{2,4})$').firstMatch(str);
    if (monDYMatch != null) {
      final mon = _monthNames[monDYMatch.group(1)!.toLowerCase()];
      if (mon != null) {
        var year = int.parse(monDYMatch.group(3)!);
        if (monDYMatch.group(3)!.length == 2) {
          year = year < 50 ? 2000 + year : 1900 + year;
        }
        return _validatedIso(
          year,
          int.parse(mon),
          int.parse(monDYMatch.group(2)!),
        );
      }
    }

    return null;
  }
}

class MerchantExtractor {
  /// Extracts a human-readable clean merchant name from raw Indian bank narrations.
  static String extractCleanMerchant(String rawNarration) {
    if (rawNarration.trim().isEmpty) return 'Unknown Merchant';
    final raw = rawNarration.replaceAll(RegExp(r'\s+'), ' ').trim();

    // 1. UPI anywhere (including SBI "WDL TFR UPI/DR/..." / "DEP TFR UPI/CR/..." and wrapped slashes)
    final upiIdx = raw.toUpperCase().indexOf('UPI/');
    if (upiIdx != -1) {
      final upiSegment =
          raw.substring(upiIdx).replaceAll(RegExp(r'\s*/\s*'), '/');
      final parts = upiSegment.split('/');
      if (parts.length >= 4) {
        if (parts[1].toUpperCase() == 'CR' || parts[1].toUpperCase() == 'DR') {
          if (parts.length >= 5 && parts[3].trim().isNotEmpty) {
            return _titleCase(parts[3].trim());
          }
        } else if (parts[2].trim().isNotEmpty) {
          return _titleCase(parts[2].trim());
        }
      }
    }

    // 1b. UPI App descriptions ("Paid to X", "Received from X", "Money sent to X", "Recharge of X", "Cashback Received from X")
    final appPhrase = RegExp(
            r'^(?:Cashback\s+Received\s+from|Money\s+sent\s+to|Received\s+from|Paid\s+to|Recharge\s+of)\s+(.+)$',
            caseSensitive: false)
        .firstMatch(raw);
    if (appPhrase != null) {
      final extracted = appPhrase.group(1)!.trim();
      if (extracted.isNotEmpty) return _titleCase(extracted);
    }

    // 2. POS: POS 421456XXXXXX1234 STARBUCKS BANGALORE IN
    final posMatch = RegExp(
            r'POS\s+[\dX*]+\s+(.+?)(?:\s+IN|\s+BLR|\s+MUM|\s+DEL)?$',
            caseSensitive: false)
        .firstMatch(raw);
    if (posMatch != null) {
      final cleaned = posMatch.group(1)!.trim();
      if (cleaned.isNotEmpty) return _titleCase(cleaned);
    }

    // 3. ACH: ACH Dr-ZERODHA BROKING-MUTUAL FUND SIP 12345
    if (raw.toUpperCase().startsWith('ACH')) {
      var s = raw.replaceAll(
          RegExp(r'^ACH\s*(?:Dr|Cr)?[-:]\s*', caseSensitive: false), '');
      s = s.replaceAll(RegExp(r'\s*\d{4,}$'), '').trim();
      if (s.isNotEmpty) return _titleCase(s);
    }

    // 4. NEFT: NEFT-CR-AXIS000123-AMIT SHARMA-REFUND
    if (raw.toUpperCase().startsWith('NEFT')) {
      final parts = raw.split('-');
      if (parts.length >= 4) {
        return _titleCase(parts[3].trim());
      }
    }

    // 5. IMPS: IMPS/P2A/429102918/RAHUL VERMA/HDFC or IMPS-428192-MERCHANT
    if (raw.toUpperCase().startsWith('IMPS')) {
      final slashParts = raw.split('/');
      if (slashParts.length >= 4 && slashParts[3].trim().isNotEmpty) {
        return _titleCase(slashParts[3].trim());
      }
      final dashParts = raw.split('-');
      if (dashParts.length >= 3 && dashParts[2].trim().isNotEmpty) {
        return _titleCase(dashParts[2].trim());
      }
    }

    // 6. ATM: ATM-WDL-HDFC-INDIRANAGAR
    if (raw.toUpperCase().startsWith('ATM')) {
      var s = raw.replaceAll(
          RegExp(r'^ATM[-_\s]*(?:WDL|CWDR)?[-_\s]*', caseSensitive: false), '');
      return _titleCase('ATM ${s.replaceAll(RegExp(r'[-_]'), ' ')}');
    }

    // 7. BILLDESK: BILLDESK*BESCOM*ELECTRICITY 492019
    if (raw.toUpperCase().startsWith('BILLDESK')) {
      final parts = raw.split('*');
      if (parts.length >= 2) {
        var s =
            parts.sublist(1).join(' ').replaceAll(RegExp(r'\s*\d{4,}$'), '');
        return _titleCase(s);
      }
    }

    // 8. SALARY CREDIT: SALARY CREDIT - OCT 2024 - GOOGLE INDIA PVT LTD
    if (raw.toUpperCase().contains('SALARY')) {
      final parts = raw.split('-');
      if (parts.length >= 3) {
        return _titleCase(parts.last.trim());
      }
    }

    // 9. ECOM: ECOM/AMAZON PAY INDIA/421456XXXXXX1234
    if (raw.toUpperCase().startsWith('ECOM')) {
      final parts = raw.split('/');
      if (parts.length >= 2) {
        return _titleCase(parts[1].trim());
      }
    }

    // Fallback: cleanup special characters and return
    return _titleCase(raw
        .replaceAll(RegExp(r'[*_\-/]+'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim());
  }

  static String _titleCase(String text) {
    if (text.isEmpty) return text;
    return text.split(' ').where((w) => w.isNotEmpty).map((word) {
      if (word.length <= 1) return word.toUpperCase();
      return word[0].toUpperCase() + word.substring(1).toLowerCase();
    }).join(' ');
  }
}

class DeduplicationService {
  /// Legacy deterministic SHA-256 hash helper (kept compatible for existing callers).
  static String generateHash({
    required String date,
    required int amount,
    required String cleanMerchantName,
    int? balance,
    String? rawDescription,
  }) {
    final payload =
        '$date|$amount|$cleanMerchantName|${balance ?? ''}|${rawDescription ?? ''}';
    return sha256.convert(utf8.encode(payload)).toString();
  }

  /// Generates a normalized fingerprint for user-scoped duplicate detection.
  /// Prefers [bankReference] when available so slightly different exports of the same
  /// transaction deduplicate reliably without merging distinct same-day purchases.
  static String generateFingerprint({
    required String date,
    required String direction,
    required int amount,
    required String cleanMerchantName,
    String? bankReference,
    int? balance,
    String? rawDescription,
    int occurrenceIndex = 0,
  }) {
    final normRef = bankReference?.trim().toUpperCase();
    if (normRef != null && normRef.isNotEmpty) {
      final payload = 'ref|$date|$direction|$amount|$normRef';
      return sha256.convert(utf8.encode(payload)).toString();
    }

    final normMerchant =
        cleanMerchantName.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
    final normDesc = (rawDescription ?? '')
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'\s+'), ' ');
    final payload =
        'norm|$date|$direction|$amount|$normMerchant|$normDesc|${balance ?? ''}|$occurrenceIndex';
    return sha256.convert(utf8.encode(payload)).toString();
  }
}

class StatementParserService {
  static const List<String> _dateHeaderHints = [
    'transaction_date',
    'transaction date',
    'txn_date',
    'txn date',
    'tran date',
    'value date',
    'date',
  ];

  static const List<String> _moneyOrDetailHeaderHints = [
    'transaction details',
    'transaction remarks',
    'narration',
    'description',
    'particulars',
    'details',
    'withdrawal',
    'deposit',
    'debit',
    'credit',
    'amount',
    'spent',
    'received',
    'balance',
  ];

  /// Detects the bank format from CSV/table header rows.
  static BankFormat detectFormat(List<String> headers) {
    final lowerHeaders = headers.map((h) => h.trim().toLowerCase()).toList();

    if (lowerHeaders.any((h) => h.contains('narration')) &&
        lowerHeaders
            .any((h) => h.contains('withdrawal') || h.contains('deposit'))) {
      return BankFormat.hdfc;
    }

    final hasSeparateDebitCol = lowerHeaders.any((h) =>
        h == 'debit' || h.startsWith('debit ') || h.startsWith('debit('));
    final hasSeparateCreditCol = lowerHeaders.any((h) =>
        h == 'credit' || h.startsWith('credit ') || h.startsWith('credit('));
    if (lowerHeaders.any((h) =>
            h == 'date' ||
            h.contains('txn date') ||
            h.contains('value date')) &&
        hasSeparateDebitCol &&
        hasSeparateCreditCol) {
      return BankFormat.sbi;
    }
    if (lowerHeaders.any((h) => h.contains('transaction remarks')) &&
        lowerHeaders.any((h) =>
            h.contains('withdrawal amount') || h.contains('deposit amount'))) {
      return BankFormat.icici;
    }
    if (lowerHeaders.any((h) => h.contains('particulars')) &&
        lowerHeaders
            .any((h) => h.contains('tran date') || h.contains('chq no'))) {
      return BankFormat.axis;
    }

    return BankFormat.generic;
  }

  /// Parses CSV text using the specified or auto-detected bank adapter.
  static List<TransactionModel> parseCsv(String csvContent,
      {BankFormat? forceFormat}) {
    if (csvContent.trim().isEmpty) return [];

    final cleaned = csvContent
        .replaceFirst('\uFEFF', '')
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n');
    final normalized = _normalizeUnquotedNumbers(cleaned);
    final rows = const CsvToListConverter(eol: '\n', shouldParseNumbers: false)
        .convert(normalized);
    if (rows.isEmpty) return [];

    final stringRows =
        rows.map((r) => r.map((c) => c.toString().trim()).toList()).toList();
    return parseRows(stringRows, forceFormat: forceFormat);
  }

  /// Parses tabular rows (shared by CSV and Excel importers).
  static List<TransactionModel> parseRows(
    List<List<String>> rows, {
    BankFormat? forceFormat,
  }) {
    if (rows.isEmpty) return [];

    final headerIndex = _findHeaderRowIndex(rows);
    if (headerIndex == -1) return [];
    final headers = rows[headerIndex];

    final format = forceFormat ?? detectFormat(headers);
    final transactions = <TransactionModel>[];
    final occurrenceCounter = <String, int>{};

    for (int r = headerIndex + 1; r < rows.length; r++) {
      final row = rows[r];
      if (row.length < 3 || row.every((c) => c.isEmpty)) continue;

      final txn = _parseRow(row, headers, format, occurrenceCounter);
      if (txn != null) {
        transactions.add(txn);
      }
    }

    return transactions;
  }

  static int _findHeaderRowIndex(List<List<String>> rows) {
    int bestIndex = -1;
    int bestScore = 0;

    final scanLimit = rows.length < 60 ? rows.length : 60;
    for (int i = 0; i < scanLimit; i++) {
      final row = rows[i];
      final nonEmpty = row.where((c) => c.isNotEmpty).toList();
      if (nonEmpty.length < 3) continue;

      final lowerCells = nonEmpty.map((c) => c.toLowerCase()).toList();
      final hasDate = lowerCells.any(
        (c) => _dateHeaderHints.any((h) => c == h || c.contains(h)),
      );
      if (!hasDate) continue;

      int score = 0;
      for (final cell in lowerCells) {
        if (_dateHeaderHints.any((h) => cell == h || cell.contains(h))) {
          score += 2;
        }
        if (_moneyOrDetailHeaderHints
            .any((h) => cell == h || cell.contains(h))) {
          score += 2;
        }
      }

      if (score >= 4 && score > bestScore) {
        bestScore = score;
        bestIndex = i;
      }
    }

    if (bestIndex != -1) return bestIndex;

    // Legacy fallback: first row with >= 3 non-empty cells
    for (int i = 0; i < rows.length; i++) {
      if (rows[i].where((c) => c.isNotEmpty).length >= 3) return i;
    }
    return -1;
  }

  static TransactionModel? _parseRow(
    List<String> row,
    List<String> headers,
    BankFormat format,
    Map<String, int> occurrenceCounter,
  ) {
    String? rawDate;
    String rawDesc = '';
    String? rawRef;
    int? debitPaise;
    int? creditPaise;
    int? balancePaise;
    int? singleAmountPaise;
    String? txnType;

    switch (format) {
      case BankFormat.hdfc:
        rawDate = _getCell(row, headers, ['date', 'txn date']);
        rawDesc = _getCell(row, headers, ['narration', 'description']) ?? '';
        rawRef = _getCell(
            row, headers, ['chq./ref.no.', 'chq./ref.no', 'chq', 'ref no']);
        debitPaise = IndianNumberParser.parseToPaise(_getCell(
            row, headers, ['withdrawal amt.', 'withdrawal amt', 'debit']));
        creditPaise = IndianNumberParser.parseToPaise(
            _getCell(row, headers, ['deposit amt.', 'deposit amt', 'credit']));
        balancePaise = IndianNumberParser.parseToPaise(
            _getCell(row, headers, ['closing balance', 'balance']));
        break;

      case BankFormat.sbi:
        rawDate = _getCell(row, headers, ['txn date', 'date']);
        rawDesc =
            _getCell(row, headers, ['description', 'details', 'narration']) ??
                '';
        rawRef = _getCell(row, headers, [
          'ref no./cheque no.',
          'ref no/cheque no',
          'ref no./cheque no',
          'ref no',
          'cheque no',
        ]);
        debitPaise =
            IndianNumberParser.parseToPaise(_getCell(row, headers, ['debit']));
        creditPaise =
            IndianNumberParser.parseToPaise(_getCell(row, headers, ['credit']));
        balancePaise = IndianNumberParser.parseToPaise(
            _getCell(row, headers, ['balance']));
        break;

      case BankFormat.icici:
        rawDate = _getCell(row, headers, ['transaction date', 'date']);
        rawDesc = _getCell(row, headers,
                ['transaction remarks', 'remarks', 'description']) ??
            '';
        rawRef = _getCell(
            row, headers, ['ref no', 'reference', 'utr', 'rrn', 'chq']);
        debitPaise = IndianNumberParser.parseToPaise(
            _getCell(row, headers, ['withdrawal amount', 'debit']));
        creditPaise = IndianNumberParser.parseToPaise(
            _getCell(row, headers, ['deposit amount', 'credit']));
        balancePaise = IndianNumberParser.parseToPaise(
            _getCell(row, headers, ['balance']));
        break;

      case BankFormat.axis:
        rawDate = _getCell(row, headers, ['tran date', 'date']);
        rawDesc = _getCell(
                row, headers, ['particulars', 'narration', 'description']) ??
            '';
        rawRef = _getCell(
            row, headers, ['ref no', 'reference', 'utr', 'rrn', 'chq']);
        debitPaise =
            IndianNumberParser.parseToPaise(_getCell(row, headers, ['debit']));
        creditPaise =
            IndianNumberParser.parseToPaise(_getCell(row, headers, ['credit']));
        balancePaise = IndianNumberParser.parseToPaise(
            _getCell(row, headers, ['balance']));
        break;

      case BankFormat.generic:
        rawDate = _getCell(
            row, headers, ['transaction_date', 'txn_date', 'date', 'txn date']);
        rawDesc = _getCell(row, headers, [
              'transaction details',
              'details',
              'description',
              'narration',
              'particulars',
              'remarks',
            ]) ??
            '';
        rawRef = _getCell(row, headers, [
          'bank_reference',
          'upi ref no',
          'utr',
          'rrn',
          'ref_no',
          'ref no',
          'reference',
          'transaction id',
          'ref',
        ]);
        debitPaise = IndianNumberParser.parseToPaise(_getCell(
            row, headers, ['spent', 'withdrawal', 'outflow', 'debit']));
        creditPaise = IndianNumberParser.parseToPaise(_getCell(
            row, headers, ['received', 'deposit', 'inflow', 'credit']));
        // Avoid matching "Credit/debit instrument" metadata column as numeric amount
        final hasAmountCol = headers.any((h) =>
            h.toLowerCase().trim() == 'amount' ||
            h.toLowerCase().trim() == 'txn amount');
        if (hasAmountCol || (debitPaise == null && creditPaise == null)) {
          singleAmountPaise = IndianNumberParser.parseToPaise(
            _getCell(row, headers, ['amount', 'txn amount']),
          );
          txnType = _getCell(
            row,
            headers,
            ['transaction type', 'txn type', 'dr/cr', 'type'],
          );
        }
        balancePaise = IndianNumberParser.parseToPaise(_getCell(
            row, headers, ['account_balance', 'closing balance', 'balance']));
        break;
    }

    if (creditPaise == null &&
        debitPaise == null &&
        singleAmountPaise != null &&
        singleAmountPaise != 0) {
      final normType = (txnType ?? '').trim().toUpperCase();
      if (normType == 'CREDIT' || normType == 'CR') {
        creditPaise = singleAmountPaise.abs();
      } else if (normType == 'DEBIT' || normType == 'DR') {
        debitPaise = singleAmountPaise.abs();
      } else if (singleAmountPaise < 0) {
        debitPaise = singleAmountPaise.abs();
      } else {
        final lowerDesc = rawDesc.toLowerCase();
        if (lowerDesc.startsWith('received') ||
            lowerDesc.startsWith('cashback') ||
            lowerDesc.startsWith('refund')) {
          creditPaise = singleAmountPaise.abs();
        } else {
          debitPaise = singleAmountPaise.abs();
        }
      }
    }

    final isoDate = IndianDateParser.parseToIso(rawDate);
    if (isoDate == null) return null;

    final isCredit = (creditPaise != null && creditPaise > 0);
    final isDebit = (debitPaise != null && debitPaise > 0);
    if (!isCredit && !isDebit) return null;

    final amount = isCredit ? creditPaise : debitPaise!;
    final direction = isCredit ? 'credit' : 'debit';
    final cleanMerchant = MerchantExtractor.extractCleanMerchant(rawDesc);
    final bankRef = BankReferenceExtractor.extract(
      explicitColumnRef: rawRef,
      rawDescription: rawDesc,
    );

    // Track per-batch occurrence for rows without bankReference & balance so two identical
    // purchases in the same statement remain distinct while re-importing the same file deduplicates.
    final occKey =
        '$isoDate|$direction|$amount|${cleanMerchant.toLowerCase()}|${balancePaise ?? ''}';
    final occurrenceIndex = occurrenceCounter[occKey] ?? 0;
    occurrenceCounter[occKey] = occurrenceIndex + 1;

    // Run 3-stage Categorization
    final catResult = CategorizerService.categorize(
      cleanMerchant: cleanMerchant,
      rawDescription: rawDesc,
      direction: direction,
    );

    final explicitTime =
        _getCell(row, headers, ['time', 'txn time', 'transaction time']);
    final explicitStatus = _getCell(
        row, headers, ['status', 'payment status', 'txn status', 'state']);
    final txTime = TransactionTimeExtractor.extractTime(
      rawDate: rawDate,
      explicitTime: explicitTime,
      rawNarration: rawDesc,
    );
    final paymentStatus = TransactionStatusExtractor.extract(
      explicitStatus: explicitStatus,
      rawNarration: rawDesc,
    );

    final fingerprint = DeduplicationService.generateFingerprint(
      date: isoDate,
      direction: direction,
      amount: amount,
      cleanMerchantName: cleanMerchant,
      bankReference: bankRef,
      balance: balancePaise,
      rawDescription: rawDesc,
      occurrenceIndex: occurrenceIndex,
    );

    return TransactionModel(
      id: UuidGenerator.v4(),
      date: isoDate,
      txTime: txTime,
      paymentStatus: paymentStatus,
      amount: amount,
      direction: direction,
      rawDescription: rawDesc,
      cleanMerchantName: cleanMerchant,
      categoryId: catResult.categoryId,
      categoryName: catResult.categoryName,
      confidence: catResult.confidence,
      reviewStatus: catResult.reviewStatus,
      hash: fingerprint,
      fingerprint: fingerprint,
      bankReference: bankRef,
      balance: balancePaise,
      bankFormat: format.name.toUpperCase(),
    );
  }

  static String? _getCell(
      List<String> row, List<String> headers, List<String> potentialMatches) {
    for (final match in potentialMatches) {
      final needle = match.toLowerCase();
      for (int col = 0; col < headers.length; col++) {
        final headerName = headers[col].toLowerCase().trim();
        if (headerName == needle && col < row.length) {
          final val = row[col].trim();
          if (val.isNotEmpty) return val;
        }
      }
    }
    for (final match in potentialMatches) {
      final needle = match.toLowerCase();
      for (int col = 0; col < headers.length; col++) {
        final headerName = headers[col].toLowerCase().trim();
        if (headerName.contains(needle) && col < row.length) {
          final val = row[col].trim();
          if (val.isNotEmpty) return val;
        }
      }
    }
    return null;
  }

  static String _normalizeUnquotedNumbers(String input) {
    final lines = input.split('\n');
    final numRegex =
        RegExp(r'(?<=,|^)(\d{1,2}(?:,\d{2})*,\d{3}(?:\.\d{2})?)(?=,|$)');

    return lines.map((line) {
      if (line.contains('"')) return line;
      return line.replaceAllMapped(numRegex, (m) => '"${m.group(1)}"');
    }).join('\n');
  }
}
