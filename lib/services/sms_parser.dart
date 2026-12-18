import 'dart:math';
import '../models/transaction_model.dart';
import 'categorizer.dart';
import 'statement_parser.dart';

class SmsMessageData {
  final String sender;
  final String body;
  final DateTime receivedAt;

  const SmsMessageData({
    required this.sender,
    required this.body,
    required this.receivedAt,
  });
}

class SmsParseOutcome {
  final TransactionModel? transaction;
  final String? bankName;
  final bool isLowConfidence;
  final String? skipReason;

  const SmsParseOutcome({
    this.transaction,
    this.bankName,
    this.isLowConfidence = false,
    this.skipReason,
  });

  bool get isParsed => transaction != null;
}

class SmsParserService {
  static final RegExp _otpOrPromoRegex = RegExp(
    r'\b(otp|one time password|verification code|cvv|pin is|pre-approved|apply now|loan offer|e-statement|statement for|due date|minimum due|min amt due|available credit limit)\b',
    caseSensitive: false,
  );

  static final RegExp _failedRegex = RegExp(
    r'\b(declined|failed|unsuccessful|rejected|could not be processed)\b',
    caseSensitive: false,
  );

  static final RegExp _amountRegex = RegExp(
    r'(?:rs\.?|inr|₹)\s*([0-9][0-9,]*(?:\.\d{1,2})?)',
    caseSensitive: false,
  );

  static final RegExp _balanceBoundaryRegex = RegExp(
    r'\b(?:avl\.?\s*bal|available\s*bal|avail\s*bal|bal\s*:|avl\s*lmt|available\s*limit)\b',
    caseSensitive: false,
  );

  static final RegExp _refRegex = RegExp(
    r'(?:upi\s*ref(?:\s*no\.?)?|ref(?:\s*no\.?)?|utr|rrn|imps)[:\s#-]*([A-Za-z0-9]{6,22})|\bupi[:/\s]+(\d{8,18})\b',
    caseSensitive: false,
  );

  /// Identifies supported Indian banks (HDFC, SBI, ICICI, Axis) from sender ID or message body.
  static String? detectBank(String sender, String body) {
    final s = sender.toUpperCase();
    final b = body.toUpperCase();

    if (s.contains('HDFC') ||
        b.contains('HDFC BANK') ||
        b.contains('HDFC CARD')) {
      return 'HDFC';
    }
    if (s.contains('SBI') ||
        s.contains('SBIPSG') ||
        s.contains('CBSSBI') ||
        b.contains('SBI USER') ||
        b.contains('STATE BANK OF INDIA') ||
        RegExp(r'\bSBI\s+(?:A/C|ACCT|CARD|UPI)\b').hasMatch(b)) {
      return 'SBI';
    }
    if (s.contains('ICICI') ||
        b.contains('ICICI BANK') ||
        b.contains('ICICI CARD')) {
      return 'ICICI';
    }
    if (s.contains('AXIS') ||
        b.contains('AXIS BANK') ||
        b.contains('AXIS CARD')) {
      return 'AXIS';
    }
    return null;
  }

  /// Parses an individual bank SMS message into a [TransactionModel] flagged `source = 'sms'`.
  static SmsParseOutcome parseSms(SmsMessageData sms) {
    final body = sms.body.trim();
    if (body.isEmpty) {
      return const SmsParseOutcome(skipReason: 'Empty SMS body');
    }

    final bank = detectBank(sms.sender, body);
    if (bank == null) {
      return const SmsParseOutcome(
        skipReason: 'Not a recognized HDFC, SBI, ICICI, or Axis alert',
      );
    }

    if (_otpOrPromoRegex.hasMatch(body)) {
      return SmsParseOutcome(
        bankName: bank,
        skipReason: 'Ignored OTP, statement, or promotional message',
      );
    }

    if (_failedRegex.hasMatch(body)) {
      return SmsParseOutcome(
        bankName: bank,
        skipReason: 'Ignored declined or failed transaction alert',
      );
    }

    final direction = _detectDirection(body);
    if (direction == null) {
      return SmsParseOutcome(
        bankName: bank,
        skipReason: 'No debit or credit direction detected',
      );
    }

    final amountPaise = _extractAmountPaise(body);
    if (amountPaise == null || amountPaise <= 0) {
      return SmsParseOutcome(
        bankName: bank,
        skipReason: 'Could not parse valid INR amount',
      );
    }

    final isoDate = _extractDateIso(body, sms.receivedAt);
    final bankRef = _extractBankRef(body);
    final merchantResult = _extractMerchant(body, direction);
    final cleanMerchant = merchantResult.name;

    final catResult = CategorizerService.categorize(
      cleanMerchant: cleanMerchant,
      rawDescription: body,
      direction: direction,
    );

    final bool weakMerchant = merchantResult.isAmbiguous;
    final bool isLowConfidence = weakMerchant ||
        catResult.confidence < CategorizerService.confidenceThreshold;

    final double finalConfidence = isLowConfidence
        ? min(catResult.confidence, 0.58)
        : catResult.confidence;
    final String finalReviewStatus =
        isLowConfidence ? ReviewStatuses.needsReview : catResult.reviewStatus;

    final fingerprint = DeduplicationService.generateFingerprint(
      date: isoDate,
      direction: direction,
      amount: amountPaise,
      cleanMerchantName: cleanMerchant,
      bankReference: bankRef,
      rawDescription: body,
    );

    final txn = TransactionModel(
      id: UuidGenerator.v4(),
      date: isoDate,
      amount: amountPaise,
      direction: direction,
      rawDescription: body,
      cleanMerchantName: cleanMerchant,
      categoryId: catResult.categoryId,
      categoryName: catResult.categoryName,
      confidence: finalConfidence,
      reviewStatus: finalReviewStatus,
      hash: fingerprint,
      fingerprint: fingerprint,
      bankReference: bankRef,
      bankFormat: '$bank SMS',
      source: TransactionSources.sms,
      notes: isLowConfidence
          ? 'From $bank SMS — low confidence, please review merchant/category'
          : 'From $bank SMS alert',
    );

    return SmsParseOutcome(
      transaction: txn,
      bankName: bank,
      isLowConfidence: isLowConfidence,
    );
  }

  /// Parses a list of SMS messages and collects successfully parsed transactions + skip stats.
  static List<TransactionModel> parseBatch(List<SmsMessageData> messages) {
    final parsed = <TransactionModel>[];
    for (final msg in messages) {
      final outcome = parseSms(msg);
      if (outcome.transaction != null) {
        parsed.add(outcome.transaction!);
      }
    }
    return parsed;
  }

  static String? _detectDirection(String body) {
    final lower = body.toLowerCase();

    // Strong account-level debit phrases must win even if ICICI/UPI appends "<Merchant> credited"
    if (RegExp(
      r'\b(acct|a/c|account|card)\b.{0,28}\b(debited|charged|used|spent)\b|\b(debited\s+(?:by|for|with|from)|spent\s+(?:rs|inr|₹)|sent\s+(?:rs|inr|₹)|withdrawn|paid\s+(?:rs|inr|₹)|purchase\s+of)\b',
    ).hasMatch(lower)) {
      return 'debit';
    }

    if (RegExp(
      r'\b(acct|a/c|account)\b.{0,28}\b(credited|deposited|received)\b|\b(credited\s+(?:to|with|by)|received\s+(?:rs|inr|₹)|salary\s+credit|refund\s+of)\b',
    ).hasMatch(lower)) {
      return 'credit';
    }

    if (lower.contains('debited') ||
        lower.contains('withdrawn') ||
        lower.contains('spent')) {
      return 'debit';
    }
    if (lower.contains('credited') || lower.contains('deposited')) {
      return 'credit';
    }
    return null;
  }

  static int? _extractAmountPaise(String body) {
    // Search only the segment BEFORE any available-balance trailer
    final balMatch = _balanceBoundaryRegex.firstMatch(body);
    final head = balMatch != null ? body.substring(0, balMatch.start) : body;
    final match =
        _amountRegex.firstMatch(head) ?? _amountRegex.firstMatch(body);
    if (match == null) return null;
    return IndianNumberParser.parseToPaise(match.group(1));
  }

  static String _extractDateIso(String body, DateTime fallback) {
    // Handles: 18-12-26, 18/12/2024, 09-Oct-24, 05Oct24, 18 Dec 2024
    final compactMonthMatch = RegExp(
      r'\b(\d{1,2})([A-Za-z]{3})(\d{2,4})\b',
    ).firstMatch(body);
    if (compactMonthMatch != null) {
      final spaced =
          '${compactMonthMatch.group(1)}-${compactMonthMatch.group(2)}-${compactMonthMatch.group(3)}';
      final iso = IndianDateParser.parseToIso(spaced);
      if (iso != null) return iso;
    }

    final dateMatch = RegExp(
      r'\b(\d{1,2}[-/ ]\d{1,2}[-/ ]\d{2,4}|\d{1,2}[-/ ][A-Za-z]{3}[-/ ]\d{2,4})\b',
    ).firstMatch(body);
    if (dateMatch != null) {
      final iso = IndianDateParser.parseToIso(dateMatch.group(1));
      if (iso != null) return iso;
    }

    final d = fallback;
    return '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  }

  static String? _extractBankRef(String body) {
    final match = _refRegex.firstMatch(body);
    if (match == null) return null;
    return (match.group(1) ?? match.group(2))?.trim().toUpperCase();
  }

  static ({String name, bool isAmbiguous}) _extractMerchant(
      String body, String direction) {
    // 1. ICICI style: "; BLINKIT COMMERCE credited."
    final iciciMatch = RegExp(
      r';\s*([A-Za-z0-9 &*._-]{2,45}?)\s+credited\b',
      caseSensitive: false,
    ).firstMatch(body);
    if (iciciMatch != null) {
      final raw = iciciMatch.group(1)!.trim();
      if (raw.isNotEmpty) {
        return (
          name: _cleanSmsMerchant(raw),
          isAmbiguous: _isAmbiguousName(raw)
        );
      }
    }

    // 2. HDFC / Axis / SBI VPA with name in parens: "VPA rahul@icici (Rahul Sharma)"
    final vpaParenMatch = RegExp(
      r'\bVPA\s+[A-Za-z0-9._-]+@[A-Za-z0-9]+\s*\(([^)]{2,40})\)',
      caseSensitive: false,
    ).firstMatch(body);
    if (vpaParenMatch != null) {
      final raw = vpaParenMatch.group(1)!.trim();
      return (name: _cleanSmsMerchant(raw), isAmbiguous: _isAmbiguousName(raw));
    }

    // 3. Explicit "at <merchant> on|via|for|.|," or "transfer to <merchant>" or "To <merchant> On"
    final prepPatterns = [
      RegExp(
        r'\b(?:transfer\s+to|paid\s+to)\s+([A-Za-z0-9 &*._@-]{2,45}?)(?=\s+(?:on|via|ref|upi|avl|bal|from)\b|[.;,\n]|$)',
        caseSensitive: false,
      ),
      RegExp(
        r'\b(?:at|to|towards)\s+([A-Za-z0-9 &*._@-]{2,45}?)(?=\s+(?:on|via|ref|upi|avl|bal|for|from)\b|[.;,\n]|$)',
        caseSensitive: false,
      ),
      RegExp(
        r'\bfrom\s+(?:VPA\s+)?([A-Za-z0-9 &*._@-]{2,45}?)(?=\s+(?:on|via|ref|upi|avl|bal)\b|[.;,\n]|$)',
        caseSensitive: false,
      ),
      RegExp(
        r'\bInfo:\s*([A-Za-z0-9 &*._/-]{2,45}?)(?=[.;\n]|$)',
        caseSensitive: false,
      ),
    ];

    for (final rx in prepPatterns) {
      final m = rx.firstMatch(body);
      if (m != null) {
        var candidate = m.group(1)!.trim();
        // Skip false captures like "HDFC Bank A/C", "Axis Bank Card", "your A/c"
        if (RegExp(
          r'^(?:your\s+)?(?:hdfc|sbi|icici|axis)\s+(?:bank|card|a/c|acct)|^(?:a/c|acct|account)\b',
          caseSensitive: false,
        ).hasMatch(candidate)) {
          continue;
        }
        // Handle VPA handle like swiggy@icici or vpa merchant@okaxis
        if (candidate.toLowerCase().startsWith('vpa ')) {
          candidate = candidate.substring(4).trim();
        }
        if (candidate.contains('@')) {
          final handle = candidate.split('@').first;
          final cleanedHandle = _cleanSmsMerchant(handle);
          return (
            name: cleanedHandle,
            isAmbiguous: _isAmbiguousName(cleanedHandle),
          );
        }
        if (candidate.isNotEmpty) {
          final cleaned = _cleanSmsMerchant(candidate);
          return (name: cleaned, isAmbiguous: _isAmbiguousName(cleaned));
        }
      }
    }

    // 4. Generic fallback
    if (direction == 'credit' && body.toLowerCase().contains('salary')) {
      return (name: 'Salary Credit', isAmbiguous: false);
    }
    return (
      name: direction == 'credit' ? 'Bank Credit Alert' : 'Card / UPI Spend',
      isAmbiguous: true,
    );
  }

  static String _cleanSmsMerchant(String raw) {
    final normalized = raw
        .replaceAll(RegExp(r'^UPI[-/]\s*', caseSensitive: false), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (normalized.isEmpty) return 'Unknown Merchant';
    return MerchantExtractor.extractCleanMerchant(normalized);
  }

  static bool _isAmbiguousName(String name) {
    final lower = name.trim().toLowerCase();
    if (lower.length < 3) return true;
    const vague = {
      'upi',
      'vpa',
      'merchant',
      'unknown',
      'transfer',
      'payment',
      'card purchase',
      'upi transfer',
      'bank credit alert',
      'card / upi spend',
      'user',
      'pos',
    };
    if (vague.contains(lower)) return true;
    // Purely numeric or masked strings (e.g., 9876543210, XX1234)
    if (RegExp(r'^[xX*\d\s-]+$').hasMatch(lower)) return true;
    return false;
  }
}
