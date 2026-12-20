import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' show Rect;
import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ledgerlens/services/database_service.dart';
import 'package:ledgerlens/services/ooxml_decryptor.dart';
import 'package:ledgerlens/services/statement_file_reader.dart';
import 'package:ledgerlens/services/statement_parser.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart';

Uint8List _buildSyntheticXlsx({
  required List<List<String>> sheet1Rows,
  List<List<String>>? sheet2Rows,
}) {
  final archive = Archive();
  final shared = <String>[];
  final sharedMap = <String, int>{};

  int intern(String val) {
    return sharedMap.putIfAbsent(val, () {
      shared.add(val);
      return shared.length - 1;
    });
  }

  String buildSheetXml(List<List<String>> rows) {
    final buf = StringBuffer(
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>');
    for (int r = 0; r < rows.length; r++) {
      buf.write('<row r="${r + 1}">');
      for (int c = 0; c < rows[r].length; c++) {
        final colLetter = String.fromCharCode(65 + c);
        final idx = intern(rows[r][c]);
        buf.write('<c r="$colLetter${r + 1}" t="s"><v>$idx</v></c>');
      }
      buf.write('</row>');
    }
    buf.write('</sheetData></worksheet>');
    return buf.toString();
  }

  final s1Bytes = utf8.encode(buildSheetXml(sheet1Rows));
  archive.addFile(
      ArchiveFile('xl/worksheets/sheet1.xml', s1Bytes.length, s1Bytes));

  if (sheet2Rows != null) {
    final s2Bytes = utf8.encode(buildSheetXml(sheet2Rows));
    archive.addFile(
        ArchiveFile('xl/worksheets/sheet2.xml', s2Bytes.length, s2Bytes));
  }

  final ssBuf = StringBuffer(
      '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
      '<sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">');
  for (final s in shared) {
    final escaped = s
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;');
    ssBuf.write('<si><t>$escaped</t></si>');
  }
  ssBuf.write('</sst>');
  final ssBytes = utf8.encode(ssBuf.toString());
  archive.addFile(ArchiveFile('xl/sharedStrings.xml', ssBytes.length, ssBytes));

  return Uint8List.fromList(ZipEncoder().encode(archive));
}

Uint8List _buildSyntheticPdf(List<String> lines, {String? password}) {
  final doc = PdfDocument();
  if (password != null && password.isNotEmpty) {
    doc.security.userPassword = password;
    doc.security.algorithm = PdfEncryptionAlgorithm.aesx256Bit;
  }
  final page = doc.pages.add();
  final font = PdfStandardFont(PdfFontFamily.helvetica, 10);
  double y = 30;
  for (final line in lines) {
    page.graphics.drawString(
      line,
      font,
      bounds: Rect.fromLTWH(24, y, 520, 16),
    );
    y += 18;
  }
  final out = Uint8List.fromList(doc.saveSync());
  doc.dispose();
  return out;
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  group('StatementFileReader — Excel & PDF & Password Prompts', () {
    test('parses multi-sheet XLSX picking Sheet 2 transaction table', () async {
      final xlsxBytes = _buildSyntheticXlsx(
        sheet1Rows: [
          ['Cover Summary'],
          ['Account Holder', 'Test User'],
        ],
        sheet2Rows: [
          ['Date', 'Transaction Details', 'Amount', 'UPI Ref No.'],
          ['01/12/2026', 'Paid to Demo Cafe', '-150.00', '633567712574'],
          [
            '02/12/2026',
            'Cashback Received from Demo',
            '+10.00',
            '170695060896'
          ],
        ],
      );

      final txns = await StatementFileReader.parseBytes(
        bytes: xlsxBytes,
        extension: 'xlsx',
      );
      expect(txns.length, 2);
      expect(txns[0].date, '2026-12-01');
      expect(txns[0].direction, 'debit');
      expect(txns[0].amount, 15000);
      expect(txns[0].bankReference, '633567712574');

      expect(txns[1].date, '2026-12-02');
      expect(txns[1].direction, 'credit');
      expect(txns[1].amount, 1000);
    });

    test('parses disguised HTML table exported with .xls extension', () async {
      const htmlXls = '''
      <html><body><table>
        <tr><th>Date</th><th>Details</th><th>Debit</th><th>Credit</th><th>Balance</th></tr>
        <tr><td>05/12/2026</td><td>UPI/DR/428381928391/Swiggy/swiggy@icici</td><td>450.00</td><td>-</td><td>9550.00</td></tr>
      </table></body></html>''';

      final txns = await StatementFileReader.parseBytes(
        bytes: Uint8List.fromList(utf8.encode(htmlXls)),
        extension: 'xls',
      );
      expect(txns.length, 1);
      expect(txns.first.cleanMerchantName, 'Swiggy');
      expect(txns.first.amount, 45000);
      expect(txns.first.bankReference, '428381928391');
    });

    test(
        'decrypts password-protected PDF cleanly and rejects empty/wrong passwords',
        () async {
      final pdfBytes = _buildSyntheticPdf(
        [
          '03/08/2026 03/08/2026 WDL TFR UPI/DR/558101708326/DemoCafe/YESB/Sub - 250.00 - 4750.00',
          '04/08/2026 04/08/2026 DEP TFR UPI/CR/521566405201/TestSender/ICIC/UPI - - 1000.00 5750.00',
          'Statement Summary : 01-08-2026 To 31-08-2026',
          '0.00 250.00 1000.00 5750.00',
        ],
        password: 'test-pass-123',
      );

      await expectLater(
        () => StatementFileReader.parseBytes(bytes: pdfBytes, extension: 'pdf'),
        throwsA(isA<StatementPasswordRequiredException>()),
      );

      await expectLater(
        () => StatementFileReader.parseBytes(
          bytes: pdfBytes,
          extension: 'pdf',
          password: 'wrong',
        ),
        throwsA(isA<StatementWrongPasswordException>()),
      );

      final txns = await StatementFileReader.parseBytes(
        bytes: pdfBytes,
        extension: 'pdf',
        password: 'test-pass-123',
      );
      // Summary row after "Statement Summary" must NOT corrupt transaction #2!
      expect(txns.length, 2);
      expect(txns[0].direction, 'debit');
      expect(txns[0].amount, 25000);
      expect(txns[0].bankReference, '558101708326');
      expect(txns[1].direction, 'credit');
      expect(txns[1].amount, 100000);
      expect(txns[1].balance, 575000);
      expect(txns[1].bankReference, '521566405201');
    });

    test(
        'deduplicates overlapping UPI app & bank statement entries via 12-digit RRN',
        () async {
      final db = await openDatabase(
        inMemoryDatabasePath,
        version: DatabaseService.schemaVersion,
        onCreate: (d, _) => DatabaseService.createSchema(d),
      );
      final dbService = DatabaseService.withDatabase(db);

      const phonePeCsv =
          'Date,Time,Transaction Details,Transaction ID,UTR,Transaction Type,Credit/debit instrument,Amount\n'
          '"Dec 01, 2026","10:00 am","Paid to Demo Cafe","T1","633567712574","DEBIT","Paid by XX01","150"\n';
      final sbiCsv = 'Date,Details,Ref No/Cheque No,Debit,Credit,Balance\n'
          '01/12/2026,WDL TFR UPI/DR/633567712574/Demo Cafe/YESB/pay,,150.00,,5000.00\n'
          '02/12/2026,CDM DEPOSIT,,,1000.00,6000.00\n';

      final r1 = await dbService.insertTransactionsBatch(
        StatementParserService.parseCsv(phonePeCsv),
        userId: 'u1',
      );
      final r2 = await dbService.insertTransactionsBatch(
        StatementParserService.parseCsv(sbiCsv),
        userId: 'u1',
      );

      expect(r1['imported'], 1);
      expect(r2['duplicates'], 1); // Matching UPI RRN 633567712574 deduped!
      expect(r2['imported'], 1); // CDM DEPOSIT imported!
      await db.close();
    });
  });
}
