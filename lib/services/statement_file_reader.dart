import 'dart:convert';
import 'dart:typed_data';
import 'package:archive/archive.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart';
import 'package:xml/xml.dart';
import '../models/transaction_model.dart';
import 'categorizer.dart';
import 'ooxml_decryptor.dart';
import 'statement_parser.dart';

/// Unified on-device statement reader supporting CSV, TXT, Excel (.xlsx/.xls,
/// including password-protected Agile OOXML), and PDF (including password-protected).
class StatementFileReader {
  static Future<List<TransactionModel>> parseBytes({
    required Uint8List bytes,
    required String extension,
    BankFormat? forceFormat,
    String? password,
  }) async {
    final ext = extension.toLowerCase().replaceFirst('.', '').trim();

    if (ext == 'pdf' || _looksLikePdf(bytes)) {
      return _parsePdf(bytes, password: password, forceFormat: forceFormat);
    }

    if (ext == 'xlsx' ||
        ext == 'xls' ||
        _looksLikeZip(bytes) ||
        OoxmlDecryptor.isCdfv2Encrypted(bytes)) {
      return _parseSpreadsheet(
        bytes,
        password: password,
        forceFormat: forceFormat,
      );
    }

    final text = utf8.decode(bytes, allowMalformed: true);
    return StatementParserService.parseCsv(text, forceFormat: forceFormat);
  }

  static bool _looksLikePdf(Uint8List bytes) {
    if (bytes.length < 4) return false;
    return bytes[0] == 0x25 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x44 &&
        bytes[3] == 0x46; // %PDF
  }

  static bool _looksLikeZip(Uint8List bytes) {
    if (bytes.length < 4) return false;
    return bytes[0] == 0x50 &&
        bytes[1] == 0x4B &&
        bytes[2] == 0x03 &&
        bytes[3] == 0x04;
  }

  static List<TransactionModel> _parseSpreadsheet(
    Uint8List bytes, {
    String? password,
    BankFormat? forceFormat,
  }) {
    var workbookBytes = bytes;
    if (OoxmlDecryptor.isCdfv2Encrypted(workbookBytes)) {
      workbookBytes = OoxmlDecryptor.decryptXlsx(workbookBytes, password);
    }

    if (_looksLikeZip(workbookBytes)) {
      return _parseXlsxArchive(workbookBytes, forceFormat: forceFormat);
    }

    // Disguised HTML or TSV/CSV exported with .xls extension
    final text = utf8.decode(workbookBytes, allowMalformed: true);
    if (text.toLowerCase().contains('<tr') &&
        text.toLowerCase().contains('<td')) {
      final rows = _extractHtmlTableRows(text);
      return StatementParserService.parseRows(rows, forceFormat: forceFormat);
    }
    if (text.contains('\t') && !text.contains(',')) {
      final rows = text
          .replaceAll('\r\n', '\n')
          .replaceAll('\r', '\n')
          .split('\n')
          .map((l) => l.split('\t').map((c) => c.trim()).toList())
          .toList();
      return StatementParserService.parseRows(rows, forceFormat: forceFormat);
    }
    return StatementParserService.parseCsv(text, forceFormat: forceFormat);
  }

  static List<TransactionModel> _parseXlsxArchive(
    Uint8List zipBytes, {
    BankFormat? forceFormat,
  }) {
    final archive = ZipDecoder().decodeBytes(zipBytes);

    // 1. Read shared strings table if present
    final sharedStrings = <String>[];
    final ssFile = archive.findFile('xl/sharedStrings.xml');
    if (ssFile != null) {
      final ssXml = XmlDocument.parse(
          utf8.decode(ssFile.content as List<int>, allowMalformed: true));
      for (final si in ssXml.findAllElements('si')) {
        final buf = StringBuffer();
        for (final t in si.descendants
            .whereType<XmlElement>()
            .where((e) => e.name.local == 't')) {
          buf.write(t.innerText);
        }
        sharedStrings.add(buf.toString());
      }
    }

    // 2. Identify date style indexes from xl/styles.xml (for serial date cells)
    final dateStyleIndices = _extractExcelDateStyleIndices(archive);

    // 3. Parse sheets in workbook order; pick the sheet producing the most transactions
    final sheetFiles = archive.files
        .where((f) =>
            f.isFile &&
            f.name.startsWith('xl/worksheets/sheet') &&
            f.name.endsWith('.xml'))
        .toList()
      ..sort((a, b) => a.name.compareTo(b.name));

    List<TransactionModel> bestTxns = [];
    for (final sf in sheetFiles) {
      final rows = _extractWorksheetRows(
        utf8.decode(sf.content as List<int>, allowMalformed: true),
        sharedStrings,
        dateStyleIndices,
      );
      if (rows.isEmpty) continue;
      final parsed =
          StatementParserService.parseRows(rows, forceFormat: forceFormat);
      if (parsed.length > bestTxns.length) {
        bestTxns = parsed;
      }
    }
    return bestTxns;
  }

  static Set<int> _extractExcelDateStyleIndices(Archive archive) {
    final dateNumFmtIds = <int>{
      14, 15, 16, 17, 18, 19, 20, 21, 22, 45, 46, 47, // Built-in date/time IDs
    };
    final dateStyles = <int>{};
    final stylesFile = archive.findFile('xl/styles.xml');
    if (stylesFile == null) return dateStyles;

    try {
      final doc = XmlDocument.parse(
          utf8.decode(stylesFile.content as List<int>, allowMalformed: true));
      for (final nf in doc.descendants
          .whereType<XmlElement>()
          .where((e) => e.name.local == 'numFmt')) {
        final id = int.tryParse(nf.getAttribute('numFmtId') ?? '');
        final code = (nf.getAttribute('formatCode') ?? '').toLowerCase();
        if (id != null &&
            (code.contains('yy') ||
                code.contains('dd') ||
                code.contains('mmm'))) {
          dateNumFmtIds.add(id);
        }
      }
      final cellXfs = doc.descendants
          .whereType<XmlElement>()
          .where((e) => e.name.local == 'cellXfs')
          .firstOrNull;
      if (cellXfs != null) {
        final xfs = cellXfs.children
            .whereType<XmlElement>()
            .where((e) => e.name.local == 'xf')
            .toList();
        for (int i = 0; i < xfs.length; i++) {
          final nfId = int.tryParse(xfs[i].getAttribute('numFmtId') ?? '');
          if (nfId != null && dateNumFmtIds.contains(nfId)) {
            dateStyles.add(i);
          }
        }
      }
    } catch (_) {}
    return dateStyles;
  }

  static List<List<String>> _extractWorksheetRows(
    String xmlText,
    List<String> sharedStrings,
    Set<int> dateStyles,
  ) {
    final doc = XmlDocument.parse(xmlText);
    final rowsOut = <List<String>>[];

    for (final rowEl in doc.descendants
        .whereType<XmlElement>()
        .where((e) => e.name.local == 'row')) {
      final cells = rowEl.children
          .whereType<XmlElement>()
          .where((e) => e.name.local == 'c')
          .toList();
      if (cells.isEmpty) continue;

      final rowMap = <int, String>{};
      int maxCol = 0;
      for (final c in cells) {
        final ref = c.getAttribute('r') ?? '';
        final colIdx = ref.isNotEmpty ? _colRefToIndex(ref) : maxCol;
        if (colIdx > maxCol) maxCol = colIdx;

        final type = c.getAttribute('t') ?? '';
        final styleIdx = int.tryParse(c.getAttribute('s') ?? '');
        String val = '';

        if (type == 'inlineStr') {
          final isEl = c.children
              .whereType<XmlElement>()
              .where((e) => e.name.local == 'is')
              .firstOrNull;
          if (isEl != null) {
            val = isEl.descendants
                .whereType<XmlElement>()
                .where((e) => e.name.local == 't')
                .map((e) => e.innerText)
                .join();
          }
        } else {
          final vEl = c.children
              .whereType<XmlElement>()
              .where((e) => e.name.local == 'v')
              .firstOrNull;
          if (vEl != null) {
            final rawV = vEl.innerText;
            if (type == 's') {
              final idx = int.tryParse(rawV);
              if (idx != null && idx >= 0 && idx < sharedStrings.length) {
                val = sharedStrings[idx];
              }
            } else if (type == 'str' || type == 'b') {
              val = rawV;
            } else if (styleIdx != null && dateStyles.contains(styleIdx)) {
              final serial = double.tryParse(rawV);
              if (serial != null && serial >= 20000 && serial <= 80000) {
                final dt =
                    DateTime(1899, 12, 30).add(Duration(days: serial.floor()));
                val =
                    '${dt.year}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}';
              } else {
                val = rawV;
              }
            } else {
              val = rawV;
            }
          }
        }
        rowMap[colIdx] = val.trim();
      }

      final rowList = List<String>.generate(maxCol + 1, (i) => rowMap[i] ?? '');
      rowsOut.add(rowList);
    }

    return rowsOut;
  }

  static int _colRefToIndex(String cellRef) {
    int col = 0;
    for (final code in cellRef.codeUnits) {
      if (code >= 65 && code <= 90) {
        col = col * 26 + (code - 64);
      } else if (code >= 97 && code <= 122) {
        col = col * 26 + (code - 96);
      } else {
        break;
      }
    }
    return col > 0 ? col - 1 : 0;
  }

  static List<List<String>> _extractHtmlTableRows(String html) {
    final rows = <List<String>>[];
    final trMatches =
        RegExp(r'<tr[^>]*>(.*?)</tr>', caseSensitive: false, dotAll: true)
            .allMatches(html);
    for (final tr in trMatches) {
      final cells = <String>[];
      final tdMatches = RegExp(r'<t[dh][^>]*>(.*?)</t[dh]>',
              caseSensitive: false, dotAll: true)
          .allMatches(tr.group(1)!);
      for (final td in tdMatches) {
        final plain = td
            .group(1)!
            .replaceAll(RegExp(r'<[^>]+>'), ' ')
            .replaceAll('&nbsp;', ' ')
            .replaceAll('&amp;', '&')
            .replaceAll(RegExp(r'\s+'), ' ')
            .trim();
        cells.add(plain);
      }
      if (cells.isNotEmpty) rows.add(cells);
    }
    return rows;
  }

  // --- PDF Statement Reader ---

  static List<TransactionModel> _parsePdf(
    Uint8List bytes, {
    String? password,
    BankFormat? forceFormat,
  }) {
    PdfDocument doc;
    try {
      doc = PdfDocument(inputBytes: bytes, password: password);
    } on ArgumentError catch (e) {
      final msg = e.toString().toLowerCase();
      if (msg.contains('password') || msg.contains('encrypted')) {
        if (password == null || password.isEmpty) {
          throw const StatementPasswordRequiredException(
            'This PDF statement is password-protected. Please enter its password.',
          );
        }
        throw const StatementWrongPasswordException(
          'Incorrect PDF password. Please check and try again.',
        );
      }
      rethrow;
    }

    try {
      final extractor = PdfTextExtractor(doc);
      final allLines = <TextLine>[];
      final rawTextBuf = StringBuffer();

      for (int p = 0; p < doc.pages.count; p++) {
        final pageLines = extractor.extractTextLines(
          startPageIndex: p,
          endPageIndex: p,
        );
        for (final line in pageLines) {
          allLines.add(line);
          rawTextBuf.writeln(line.text);
        }
      }

      final fullText = rawTextBuf.toString();
      if (fullText.trim().isEmpty) return [];

      // Detect specialized Indian UPI / Bank PDF formats first
      if (fullText.contains('UPI Transaction ID:') ||
          fullText.contains('Google Pay')) {
        final gpay = _parseGPayPdfLines(allLines);
        if (gpay.isNotEmpty) return gpay;
      }

      if (fullText.contains('UPI txn ID:') ||
          fullText.contains('done via Navi')) {
        final navi = _parseNaviPdfLines(allLines);
        if (navi.isNotEmpty) return navi;
      }

      final sbiOrBank = _parseTabularBankPdfLines(
        allLines,
        forceFormat: forceFormat,
      );
      if (sbiOrBank.isNotEmpty) return sbiOrBank;

      return [];
    } finally {
      doc.dispose();
    }
  }

  static List<TransactionModel> _parseGPayPdfLines(List<TextLine> lines) {
    // GPay lines follow sequential blocks starting with date on left (`x < 80`)
    final dateRegex = RegExp(r'^(\d{1,2}\s+[A-Za-z]{3,9},?\s+\d{4})$');
    final transactions = <TransactionModel>[];
    final occurrenceCounter = <String, int>{};

    int i = 0;
    while (i < lines.length) {
      final text = lines[i].text.trim();
      final dateMatch = dateRegex.firstMatch(text);
      if (dateMatch != null && lines[i].bounds.left < 90) {
        final isoDate = IndianDateParser.parseToIso(dateMatch.group(1)!);
        final block = <TextLine>[lines[i]];
        int j = i + 1;
        while (j < lines.length) {
          final nt = lines[j].text.trim();
          if (dateRegex.hasMatch(nt) && lines[j].bounds.left < 90) break;
          block.add(lines[j]);
          j++;
        }
        i = j;

        if (isoDate == null) continue;
        final txn = _buildUpiAppPdfTxn(
          isoDate: isoDate,
          block: block,
          appLabel: 'GPAY_PDF',
          occurrenceCounter: occurrenceCounter,
        );
        if (txn != null) transactions.add(txn);
      } else {
        i++;
      }
    }
    return transactions;
  }

  static List<TransactionModel> _parseNaviPdfLines(List<TextLine> lines) {
    final dateRegex = RegExp(r'^(\d{1,2}\s+[A-Za-z]{3,9}\s+\d{4})$');
    final transactions = <TransactionModel>[];
    final occurrenceCounter = <String, int>{};

    int i = 0;
    while (i < lines.length) {
      final text = lines[i].text.trim();
      final dateMatch = dateRegex.firstMatch(text);
      if (dateMatch != null && lines[i].bounds.left < 90) {
        final isoDate = IndianDateParser.parseToIso(dateMatch.group(1)!);
        final block = <TextLine>[lines[i]];
        int j = i + 1;
        while (j < lines.length) {
          final nt = lines[j].text.trim();
          if (dateRegex.hasMatch(nt) && lines[j].bounds.left < 90) break;
          block.add(lines[j]);
          j++;
        }
        i = j;

        if (isoDate == null) continue;
        final txn = _buildUpiAppPdfTxn(
          isoDate: isoDate,
          block: block,
          appLabel: 'NAVI_PDF',
          occurrenceCounter: occurrenceCounter,
        );
        if (txn != null) transactions.add(txn);
      } else {
        i++;
      }
    }
    return transactions;
  }

  static TransactionModel? _buildUpiAppPdfTxn({
    required String isoDate,
    required List<TextLine> block,
    required String appLabel,
    required Map<String, int> occurrenceCounter,
  }) {
    String? rawTitle;
    String? ref;
    int? amountPaise;
    bool? isCreditHint;

    for (final line in block) {
      final t = line.text.trim();
      if (t.startsWith('Page ') || t.startsWith('Note: This statement')) {
        continue;
      }
      if (t.startsWith('₹')) {
        final parsed = IndianNumberParser.parseToPaise(t);
        if (parsed != null && parsed > 0) {
          amountPaise = parsed;
        }
        continue;
      }
      final refMatch = RegExp(
              r'(?:UPI\s*Transaction\s*ID|UPI\s*txn\s*ID)\s*:\s*(\d{10,18})',
              caseSensitive: false)
          .firstMatch(t);
      if (refMatch != null) {
        ref = refMatch.group(1);
        continue;
      }
      final lower = t.toLowerCase();
      if (lower.startsWith('paid to ') ||
          lower.startsWith('recharge of ') ||
          lower.startsWith('money sent to ')) {
        rawTitle ??= t;
        isCreditHint ??= false;
      } else if (lower.startsWith('received from ') ||
          lower.startsWith('cashback')) {
        rawTitle ??= t;
        isCreditHint ??= true;
      } else if (lower.startsWith('paid by ')) {
        isCreditHint ??= false;
      } else if (lower.startsWith('paid to ')) {
        isCreditHint ??= true;
      } else if (line.bounds.left >= 100 &&
          line.bounds.left <= 350 &&
          rawTitle == null &&
          !lower.startsWith('note:') &&
          !RegExp(r'^\d{1,2}:\d{2}\s*(?:am|pm)$', caseSensitive: false)
              .hasMatch(t)) {
        rawTitle = t;
      }
    }

    if (amountPaise == null || amountPaise <= 0 || rawTitle == null) {
      return null;
    }

    final direction = (isCreditHint ?? false) ? 'credit' : 'debit';
    final rawDesc = block.map((b) => b.text.trim()).join(' | ');
    final cleanMerchant = MerchantExtractor.extractCleanMerchant(rawTitle);
    final bankRef = BankReferenceExtractor.extract(
      explicitColumnRef: ref,
      rawDescription: rawDesc,
    );

    final occKey =
        '$isoDate|$direction|$amountPaise|${cleanMerchant.toLowerCase()}';
    final occIdx = occurrenceCounter[occKey] ?? 0;
    occurrenceCounter[occKey] = occIdx + 1;

    final catResult = CategorizerService.categorize(
      cleanMerchant: cleanMerchant,
      rawDescription: rawDesc,
      direction: direction,
    );
    final fp = DeduplicationService.generateFingerprint(
      date: isoDate,
      direction: direction,
      amount: amountPaise,
      cleanMerchantName: cleanMerchant,
      bankReference: bankRef,
      rawDescription: rawDesc,
      occurrenceIndex: occIdx,
    );

    return TransactionModel(
      id: UuidGenerator.v4(),
      date: isoDate,
      amount: amountPaise,
      direction: direction,
      rawDescription: rawDesc,
      cleanMerchantName: cleanMerchant,
      categoryId: catResult.categoryId,
      categoryName: catResult.categoryName,
      confidence: catResult.confidence,
      reviewStatus: catResult.reviewStatus,
      hash: fp,
      fingerprint: fp,
      bankReference: bankRef,
      bankFormat: appLabel,
    );
  }

  /// Parses bank statement PDFs (e.g., SBI 47-page PDF) where rows begin with a
  /// date on the left margin and include Debit / Credit / Balance numbers.
  static List<TransactionModel> _parseTabularBankPdfLines(
    List<TextLine> lines, {
    BankFormat? forceFormat,
  }) {
    final rowStartRegex = RegExp(
        r'^(\d{1,2}[/-]\d{1,2}[/-]\d{2,4}|\d{1,2}[\s/-][A-Za-z]{3}[\s/-]\d{2,4})\b');
    final numOrDashToken = RegExp(r'^(?:-|[\d,]+\.\d{2})$');

    final blocks = <List<TextLine>>[];
    List<TextLine>? current;

    for (final line in lines) {
      final t = line.text.trim();
      if (t.isEmpty) continue;
      if (rowStartRegex.hasMatch(t) && line.bounds.left < 95) {
        if (current != null) blocks.add(current);
        current = [line];
      } else if (current != null) {
        final lower = t.toLowerCase();
        if (lower.startsWith('statement summary') ||
            lower.startsWith('brought forward') ||
            lower.startsWith('closing balance') ||
            lower.startsWith('dr count')) {
          blocks.add(current);
          current = null;
          break;
        }
        if (lower.startsWith('please do not share') ||
            lower.startsWith('page ') ||
            lower == 'balance' ||
            lower.startsWith('txn date') ||
            lower.startsWith('account statement')) {
          continue;
        }
        current.add(line);
      }
    }
    if (current != null) blocks.add(current);

    final transactions = <TransactionModel>[];
    final occurrenceCounter = <String, int>{};

    for (final block in blocks) {
      final firstText = block.first.text.trim();
      final m = rowStartRegex.firstMatch(firstText);
      if (m == null) continue;
      final isoDate = IndianDateParser.parseToIso(m.group(1)!);
      if (isoDate == null) continue;

      // Collect tokens across block, preferring right-side numeric line(s) for Debit / Credit / Balance
      String? debitStr;
      String? creditStr;
      String? balanceStr;
      final narrationParts = <String>[];

      // Strip leading date(s) from first line
      final firstRemainder = firstText
          .replaceFirst(RegExp(r'^(\d{1,2}[/-]\d{1,2}[/-]\d{2,4}\s*){1,2}'), '')
          .trim();

      final candidates = <String>[
        if (firstRemainder.isNotEmpty) firstRemainder,
        ...block.skip(1).map((l) => l.text.trim()),
      ];

      for (final seg in candidates) {
        final tokens =
            seg.split(RegExp(r'\s+')).where((s) => s.isNotEmpty).toList();
        if (tokens.length >= 3 &&
            tokens
                .sublist(tokens.length - 3)
                .every((tok) => numOrDashToken.hasMatch(tok))) {
          final n = tokens.length;
          debitStr = tokens[n - 3];
          creditStr = tokens[n - 2];
          balanceStr = tokens[n - 1];
          final prefix = tokens.sublist(0, n - 3).join(' ').trim();
          if (prefix.isNotEmpty && prefix != '-') {
            narrationParts.add(prefix);
          }
        } else {
          narrationParts.add(seg);
        }
      }

      final debitPaise = IndianNumberParser.parseToPaise(debitStr);
      final creditPaise = IndianNumberParser.parseToPaise(creditStr);
      final balancePaise = IndianNumberParser.parseToPaise(balanceStr);

      final isCredit = creditPaise != null && creditPaise > 0;
      final isDebit = debitPaise != null && debitPaise > 0;
      if (!isCredit && !isDebit) continue;

      final amountPaise = isCredit ? creditPaise : debitPaise!;
      final direction = isCredit ? 'credit' : 'debit';
      final rawDesc = narrationParts.join('\n').trim();
      final cleanMerchant = MerchantExtractor.extractCleanMerchant(rawDesc);
      final bankRef = BankReferenceExtractor.extract(rawDescription: rawDesc);

      final occKey =
          '$isoDate|$direction|$amountPaise|${cleanMerchant.toLowerCase()}|${balancePaise ?? ''}';
      final occIdx = occurrenceCounter[occKey] ?? 0;
      occurrenceCounter[occKey] = occIdx + 1;

      final catResult = CategorizerService.categorize(
        cleanMerchant: cleanMerchant,
        rawDescription: rawDesc,
        direction: direction,
      );
      final fp = DeduplicationService.generateFingerprint(
        date: isoDate,
        direction: direction,
        amount: amountPaise,
        cleanMerchantName: cleanMerchant,
        bankReference: bankRef,
        balance: balancePaise,
        rawDescription: rawDesc,
        occurrenceIndex: occIdx,
      );

      transactions.add(
        TransactionModel(
          id: UuidGenerator.v4(),
          date: isoDate,
          amount: amountPaise,
          direction: direction,
          rawDescription: rawDesc,
          cleanMerchantName: cleanMerchant,
          categoryId: catResult.categoryId,
          categoryName: catResult.categoryName,
          confidence: catResult.confidence,
          reviewStatus: catResult.reviewStatus,
          hash: fp,
          fingerprint: fp,
          bankReference: bankRef,
          balance: balancePaise,
          bankFormat: (forceFormat ?? BankFormat.sbi).name.toUpperCase(),
        ),
      );
    }

    return transactions;
  }
}
