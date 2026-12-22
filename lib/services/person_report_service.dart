import 'dart:io';
import 'dart:typed_data';
import 'package:csv/csv.dart';
import 'package:flutter/material.dart' show Rect;
import 'package:path_provider/path_provider.dart';
import 'share_service.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart';
import '../models/people_models.dart';
import '../models/transaction_model.dart';
import 'person_identity_service.dart';

class PersonReportService {
  static String _pdfSafeText(String input) {
    return input
        .replaceAll('₹', 'INR ')
        .replaceAll('—', '-')
        .replaceAll('–', '-')
        .replaceAll('•', '|')
        .replaceAll(RegExp(r'[^\x20-\x7E\n]'), ' ');
  }

  static String _pdfAmount(int paise) => _pdfSafeText(formatInrPaise(paise));

  static String generateCsv(
    PersonInsightsReport report, {
    bool maskSensitiveIdentifiers = false,
  }) {
    String maskIfNeeded(String? val) {
      if (val == null || val.isEmpty) return '';
      return maskSensitiveIdentifiers
          ? PersonIdentityService.maskIdentifier(val)
          : val;
    }

    final rows = <List<dynamic>>[
      ['LedgerLens Person-Wise Statement'],
      ['Person', report.person.name],
      [
        'Period',
        '${report.startDate ?? 'All Time'} to ${report.endDate ?? 'Present'}'
      ],
      [
        'Total Received (INR)',
        (report.totalReceivedPaise / 100.0).toStringAsFixed(2),
        'Count',
        report.receivedCount,
      ],
      [
        'Total Sent (INR)',
        (report.totalSentPaise / 100.0).toStringAsFixed(2),
        'Count',
        report.sentCount,
      ],
      [
        'Net Transfer Difference (INR)',
        (report.netTransferPaise / 100.0).toStringAsFixed(2),
      ],
      [
        'Explicit Obligation Balance (INR)',
        (report.balanceSummary.netOwedToYou / 100.0).toStringAsFixed(2),
        report.balanceSummary.netOwedToYou >= 0 ? 'Owes you' : 'You owe',
      ],
      if (report.overallConclusion.isNotEmpty)
        ['Overall Conclusion', report.overallConclusion],
      [],
      [
        'Section',
        'Date',
        'Time',
        'Counterparty/Details',
        'Ref/ID',
        'Status',
        'Purpose',
        'Amount (INR)'
      ],
    ];

    void addTxRows(String label, List<TransactionModel> txns) {
      for (final t in txns) {
        rows.add([
          label,
          t.date,
          t.txTime ?? '',
          maskSensitiveIdentifiers
              ? t.cleanMerchantName
              : '${t.cleanMerchantName} (${t.rawDescription})',
          maskIfNeeded(t.bankReference),
          t.paymentStatus,
          t.purpose,
          (t.amount / 100.0).toStringAsFixed(2),
        ]);
      }
    }

    addTxRows('RECEIVED', report.receivedTransactions);
    addTxRows('SENT', report.sentTransactions);

    return const ListToCsvConverter().convert(rows);
  }

  static Uint8List generatePdfBytes(
    PersonInsightsReport report, {
    bool maskSensitiveIdentifiers = false,
  }) {
    final document = PdfDocument();
    document.pageSettings.size = PdfPageSize.a4;
    document.pageSettings.margins.all = 32;

    final page = document.pages.add();
    final graphics = page.graphics;
    final pageWidth = page.getClientSize().width;

    final titleFont =
        PdfStandardFont(PdfFontFamily.helvetica, 16, style: PdfFontStyle.bold);
    final sectionFont =
        PdfStandardFont(PdfFontFamily.helvetica, 11, style: PdfFontStyle.bold);
    final bodyFont = PdfStandardFont(PdfFontFamily.helvetica, 9.5);
    final smallFont = PdfStandardFont(PdfFontFamily.helvetica, 8.5);
    final headerBrush = PdfSolidBrush(PdfColor(15, 23, 42));
    final accentBrush = PdfSolidBrush(PdfColor(0, 170, 200));
    final mutedBrush = PdfSolidBrush(PdfColor(100, 116, 139));
    final greenBrush = PdfSolidBrush(PdfColor(16, 120, 70));
    final redBrush = PdfSolidBrush(PdfColor(185, 28, 28));

    double y = 0;

    // Header
    graphics.drawString(
      'LedgerLens - Person-Wise Financial Report',
      titleFont,
      brush: headerBrush,
      bounds: Rect.fromLTWH(0, y, pageWidth, 24),
    );
    y += 24;

    final idLabels = report.identifiers
        .map((i) => maskSensitiveIdentifiers
            ? PersonIdentityService.maskIdentifier(i.identifierValue)
            : i.identifierValue)
        .join(', ');
    graphics.drawString(
      _pdfSafeText(
          'Person: ${report.person.name}${idLabels.isNotEmpty ? ' ($idLabels)' : ''}'),
      sectionFont,
      brush: accentBrush,
      bounds: Rect.fromLTWH(0, y, pageWidth, 16),
    );
    y += 18;

    graphics.drawString(
      _pdfSafeText(
          'Period: ${report.startDate ?? 'All Time'} to ${report.endDate ?? 'Present'} | Direction: ${report.directionFilter.toUpperCase()}'),
      smallFont,
      brush: mutedBrush,
      bounds: Rect.fromLTWH(0, y, pageWidth, 14),
    );
    y += 20;

    // Summary row
    graphics.drawString(
      'Received (${report.receivedCount}): ${_pdfAmount(report.totalReceivedPaise)}',
      sectionFont,
      brush: greenBrush,
      bounds: Rect.fromLTWH(0, y, pageWidth / 2, 16),
    );
    graphics.drawString(
      'Sent (${report.sentCount}): ${_pdfAmount(report.totalSentPaise)}',
      sectionFont,
      brush: redBrush,
      bounds: Rect.fromLTWH(pageWidth / 2, y, pageWidth / 2, 16),
    );
    y += 18;

    final debtNet = report.balanceSummary.netOwedToYou;
    final debtLabel = debtNet == 0
        ? 'Settled (INR 0.00)'
        : (debtNet > 0
            ? 'Owes you ${_pdfAmount(debtNet)}'
            : 'You owe ${_pdfAmount(debtNet.abs())}');
    graphics.drawString(
      'Net Cashflow Difference: ${_pdfAmount(report.netTransferPaise)}  |  Explicit Debt Balance: $debtLabel',
      bodyFont,
      brush: headerBrush,
      bounds: Rect.fromLTWH(0, y, pageWidth, 16),
    );
    y += 22;

    PdfPage currentPage = page;

    void drawTxTable(String title, List<TransactionModel> txns) {
      if (y > currentPage.getClientSize().height - 90) {
        currentPage = document.pages.add();
        y = 0;
      }
      currentPage.graphics.drawString(
        title,
        sectionFont,
        brush: headerBrush,
        bounds: Rect.fromLTWH(0, y, pageWidth, 16),
      );
      y += 18;

      if (txns.isEmpty) {
        currentPage.graphics.drawString(
          'No transactions in this section for the selected filters.',
          smallFont,
          brush: mutedBrush,
          bounds: Rect.fromLTWH(0, y, pageWidth, 14),
        );
        y += 20;
        return;
      }

      final grid = PdfGrid();
      grid.columns.add(count: 6);
      grid.headers.add(1);
      final hdr = grid.headers[0];
      hdr.cells[0].value = 'Date/Time';
      hdr.cells[1].value = 'Details';
      hdr.cells[2].value = 'Ref/ID';
      hdr.cells[3].value = 'Status';
      hdr.cells[4].value = 'Purpose';
      hdr.cells[5].value = 'Amount';

      for (int c = 0; c < 6; c++) {
        hdr.cells[c].style.backgroundBrush = headerBrush;
        hdr.cells[c].style.textBrush = PdfBrushes.white;
        hdr.cells[c].style.font = PdfStandardFont(
          PdfFontFamily.helvetica,
          8.5,
          style: PdfFontStyle.bold,
        );
      }

      for (final t in txns) {
        final r = grid.rows.add();
        r.cells[0].value = t.txTime != null ? '${t.date}\n${t.txTime}' : t.date;
        r.cells[1].value = _pdfSafeText(maskSensitiveIdentifiers
            ? t.cleanMerchantName
            : '${t.cleanMerchantName}\n${t.rawDescription}');
        final rawRef = t.bankReference ?? '-';
        r.cells[2].value = _pdfSafeText(
            maskSensitiveIdentifiers && rawRef != '-'
                ? PersonIdentityService.maskIdentifier(rawRef)
                : rawRef);
        r.cells[3].value = _pdfSafeText(t.paymentStatus);
        r.cells[4].value = _pdfSafeText(t.purpose);
        r.cells[5].value = _pdfAmount(t.amount);
        r.cells[5].stringFormat = PdfStringFormat(
          alignment: PdfTextAlignment.right,
        );
      }

      grid.style.font = smallFont;
      grid.style.cellPadding =
          PdfPaddings(left: 4, right: 4, top: 3, bottom: 3);

      final layoutResult = grid.draw(
        page: currentPage,
        bounds: Rect.fromLTWH(0, y, pageWidth, 0),
      );
      if (layoutResult != null) {
        currentPage = layoutResult.page;
        y = layoutResult.bounds.bottom + 18;
      }
    }

    drawTxTable('MONEY RECEIVED (${report.receivedCount})',
        report.receivedTransactions);
    drawTxTable('MONEY SENT (${report.sentCount})', report.sentTransactions);

    if (report.overallConclusion.isNotEmpty) {
      if (y > currentPage.getClientSize().height - 60) {
        currentPage = document.pages.add();
        y = 0;
      }
      currentPage.graphics.drawString(
        _pdfSafeText('Summary: ${report.overallConclusion}'),
        bodyFont,
        brush: headerBrush,
        bounds: Rect.fromLTWH(0, y, pageWidth, 32),
      );
      y += 34;
    }

    if (y > currentPage.getClientSize().height - 30) {
      currentPage = document.pages.add();
      y = 0;
    }
    currentPage.graphics.drawString(
      'Generated locally by LedgerLens. Confirmed person links only; unconfirmed suggestions are excluded.',
      smallFont,
      brush: mutedBrush,
      bounds: Rect.fromLTWH(0, y, pageWidth, 16),
    );

    final List<int> bytes = document.saveSync();
    document.dispose();
    return Uint8List.fromList(bytes);
  }

  static Future<void> shareCsvReport(
    PersonInsightsReport report, {
    bool maskSensitiveIdentifiers = false,
  }) async {
    final csv = generateCsv(
      report,
      maskSensitiveIdentifiers: maskSensitiveIdentifiers,
    );
    final dir = await getTemporaryDirectory();
    final safeName =
        report.person.name.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '_');
    final file = File('${dir.path}/ledgerlens_${safeName}_report.csv');
    await file.writeAsString(csv);
    await ShareService.shareFile(
      filePath: file.path,
      mimeType: 'text/csv',
      name: 'ledgerlens_${safeName}_report.csv',
      subject: 'LedgerLens Report — ${report.person.name}',
      text: 'LedgerLens Person-Wise Report — ${report.person.name}',
    );
  }

  static Future<void> sharePdfReport(
    PersonInsightsReport report, {
    bool maskSensitiveIdentifiers = false,
  }) async {
    final pdfBytes = generatePdfBytes(
      report,
      maskSensitiveIdentifiers: maskSensitiveIdentifiers,
    );
    final dir = await getTemporaryDirectory();
    final safeName =
        report.person.name.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '_');
    final file = File('${dir.path}/ledgerlens_${safeName}_report.pdf');
    await file.writeAsBytes(pdfBytes, flush: true);
    await ShareService.shareFile(
      filePath: file.path,
      mimeType: 'application/pdf',
      name: 'ledgerlens_${safeName}_report.pdf',
      subject: 'LedgerLens PDF Report — ${report.person.name}',
      text: 'LedgerLens Person-Wise PDF Report — ${report.person.name}',
    );
  }
}
