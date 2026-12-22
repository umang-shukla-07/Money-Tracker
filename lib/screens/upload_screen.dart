import 'dart:io';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../models/transaction_model.dart';
import '../providers/finance_provider.dart';
import '../services/ooxml_decryptor.dart';
import '../services/statement_parser.dart';
import '../theme/app_theme.dart';

class UploadScreen extends StatefulWidget {
  const UploadScreen({super.key});

  @override
  State<UploadScreen> createState() => _UploadScreenState();
}

class _UploadScreenState extends State<UploadScreen> {
  String _selectedBank = 'Auto';
  bool _isProcessing = false;
  String? _statusMessage;
  bool _isError = false;

  final List<String> _banks = [
    'Auto',
    'HDFC',
    'SBI',
    'ICICI',
    'Axis',
    'Kotak',
    'Generic'
  ];

  static const String _demoSampleCsv =
      '''Date,Narration,Chq./Ref.No.,Value Dt,Withdrawal Amt.,Deposit Amt.,Closing Balance
01/10/24,SALARY CREDIT - OCT 2024 - GOOGLE INDIA PVT LTD,0001001,01/10/24,,215000.00,285400.50
02/10/24,ACH Dr-ZERODHA BROKING-MUTUAL FUND SIP 12345,ACH892182,02/10/24,25000.00,,260400.50
03/10/24,UPI/428381928391/Swiggy/swiggy@icici/Order 92831,428381928391,03/10/24,642.50,,259758.00''';

  BankFormat? _getBankFormat(String bank) {
    switch (bank.toUpperCase()) {
      case 'AUTO':
        return null;
      case 'HDFC':
        return BankFormat.hdfc;
      case 'SBI':
        return BankFormat.sbi;
      case 'ICICI':
        return BankFormat.icici;
      case 'AXIS':
        return BankFormat.axis;
      default:
        return BankFormat.generic;
    }
  }

  Future<(Uint8List bytes, String ext)> _readPickedFileBytes(
      PlatformFile picked) async {
    final ext = (picked.extension ?? '').toLowerCase();
    const supported = {'csv', 'txt', 'xlsx', 'xls', 'pdf'};
    if (ext.isNotEmpty && !supported.contains(ext)) {
      throw FormatException(
        'Unsupported file type ".$ext". Supported formats: CSV, TXT, XLSX, XLS, PDF.',
      );
    }

    if (picked.bytes != null && picked.bytes!.isNotEmpty) {
      return (picked.bytes!, ext);
    }
    if (picked.path != null && picked.path!.isNotEmpty) {
      final bytes = await File(picked.path!).readAsBytes();
      return (bytes, ext);
    }
    throw const FileSystemException(
        'Unable to read the selected file from device storage.');
  }

  Future<String?> _promptForPassword({String? errorHint}) async {
    final ctrl = TextEditingController();
    bool obscure = true;
    final password = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          backgroundColor: AppTheme.surface,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: const Row(
            children: [
              Icon(Icons.lock_outline, color: AppTheme.primary, size: 20),
              SizedBox(width: 8),
              Text('Statement Password',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                errorHint ??
                    'This statement file is encrypted. Enter its password to unlock and import locally on your device.',
                style: TextStyle(
                  fontSize: 12,
                  color:
                      errorHint != null ? AppTheme.expense : AppTheme.textMuted,
                  height: 1.4,
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: ctrl,
                obscureText: obscure,
                autofocus: true,
                decoration: InputDecoration(
                  labelText: 'Password',
                  border: const OutlineInputBorder(),
                  suffixIcon: IconButton(
                    icon: Icon(
                        obscure ? Icons.visibility_off : Icons.visibility,
                        size: 18),
                    onPressed: () => setDialogState(() => obscure = !obscure),
                  ),
                ),
                onSubmitted: (v) {
                  if (v.trim().isNotEmpty) Navigator.pop(ctx, v.trim());
                },
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, null),
              child: const Text('Cancel',
                  style: TextStyle(color: AppTheme.textMuted)),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: AppTheme.primary,
                foregroundColor: Colors.black,
              ),
              onPressed: () {
                final v = ctrl.text.trim();
                if (v.isNotEmpty) Navigator.pop(ctx, v);
              },
              child: const Text('Unlock & Import',
                  style: TextStyle(fontWeight: FontWeight.bold)),
            ),
          ],
        ),
      ),
    );
    ctrl.dispose();
    return password;
  }

  Future<void> _handleFilePick() async {
    setState(() {
      _isProcessing = true;
      _isError = false;
      _statusMessage = 'Opening file selector...';
    });

    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['csv', 'txt', 'xlsx', 'xls', 'pdf'],
        withData: true,
      );

      if (result == null || result.files.isEmpty) {
        if (mounted) {
          setState(() {
            _isError = false;
            _statusMessage =
                'File selection canceled. No transactions were imported.';
          });
        }
        return;
      }

      final picked = result.files.single;
      final (bytes, ext) = await _readPickedFileBytes(picked);
      if (!mounted) return;

      final finance = context.read<FinanceProvider>();
      final format = _getBankFormat(_selectedBank);
      String? password;
      String? wrongHint;
      List<TransactionModel>? parsed;

      while (true) {
        try {
          parsed = await finance.previewStatementBytes(
            bytes: bytes,
            extension: ext,
            format: format,
            password: password,
          );
          break;
        } on StatementPasswordRequiredException {
          if (!mounted) return;
          password = await _promptForPassword();
          if (password == null) {
            if (mounted) {
              setState(() {
                _isError = false;
                _statusMessage =
                    'Password entry canceled. No transactions were imported.';
              });
            }
            return;
          }
        } on StatementWrongPasswordException catch (e) {
          if (!mounted) return;
          wrongHint = e.message;
          password = await _promptForPassword(errorHint: wrongHint);
          if (password == null) {
            if (mounted) {
              setState(() {
                _isError = false;
                _statusMessage =
                    'Password entry canceled. No transactions were imported.';
              });
            }
            return;
          }
        }
      }

      if (!mounted) return;
      final approved = await _showImportPreviewSheet(
        fileName: picked.name,
        parsed: parsed,
      );
      if (approved != true) {
        if (mounted) {
          setState(() {
            _isError = false;
            _statusMessage =
                'Import preview canceled. No transactions were saved.';
          });
        }
        return;
      }

      final stats = await finance.commitPreviewedImport(
        parsed,
        fileName: picked.name,
        fileType: ext.isEmpty ? 'unknown' : ext,
      );

      if (!mounted) return;
      final total = stats['total'] ?? 0;
      final imported = stats['imported'] ?? 0;
      final duplicates = stats['duplicates'] ?? 0;
      final flagged = stats['flaggedForReview'] ?? 0;
      final reviewSuffix = flagged > 0
          ? ' ($flagged potential duplicate(s) sent to Review Queue).'
          : '';

      setState(() {
        _isError = false;
        _statusMessage =
            '✓ Confirmed in database: $imported of $total transactions saved ($duplicates duplicates skipped).$reviewSuffix';
      });
    } on FormatException catch (e) {
      if (mounted) {
        setState(() {
          _isError = true;
          _statusMessage = 'Import failed: ${e.message}';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isError = true;
          _statusMessage =
              'Import failed: Unable to parse or save statement (${e.toString()}). No partial data was saved.';
        });
      }
    } finally {
      if (mounted) {
        setState(() => _isProcessing = false);
      }
    }
  }

  Future<bool?> _showImportPreviewSheet({
    required String fileName,
    required List<TransactionModel> parsed,
  }) {
    final bank = parsed.first.bankFormat ?? 'Statement';
    final credits = parsed.where((t) => t.isCredit).length;
    final debits = parsed.where((t) => t.isDebit).length;
    final needsReview = parsed
        .where((t) => t.reviewStatus == ReviewStatuses.needsReview)
        .length;

    return showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppTheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Statement Preview',
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 4),
              Text(
                '$fileName • $bank • ${parsed.length} rows ($credits incoming, $debits outgoing${needsReview > 0 ? ', $needsReview review' : ''})',
                style: const TextStyle(fontSize: 12, color: AppTheme.textMuted),
              ),
              const SizedBox(height: 12),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 240),
                child: ListView.separated(
                  shrinkWrap: true,
                  itemCount: parsed.length > 8 ? 8 : parsed.length,
                  separatorBuilder: (_, __) => const Divider(height: 10),
                  itemBuilder: (_, idx) {
                    final t = parsed[idx];
                    return Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                t.cleanMerchantName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600),
                              ),
                              Text(
                                '${t.date}${t.txTime != null ? ' ${t.txTime}' : ''} • ${t.paymentStatus}',
                                style: const TextStyle(
                                    fontSize: 10.5, color: AppTheme.textFaint),
                              ),
                            ],
                          ),
                        ),
                        Text(
                          t.formattedAmount,
                          style: TextStyle(
                            fontSize: 12,
                            fontFamily: 'monospace',
                            fontWeight: FontWeight.bold,
                            color:
                                t.isCredit ? AppTheme.income : AppTheme.expense,
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () => Navigator.pop(ctx, false),
                      child: const Text('Cancel'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppTheme.primary,
                        foregroundColor: Colors.black,
                      ),
                      onPressed: () => Navigator.pop(ctx, true),
                      child: Text(
                        'Save ${parsed.length}',
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _confirmAndLoadDemoData() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppTheme.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Row(
          children: [
            Icon(Icons.science_outlined, color: AppTheme.warning, size: 20),
            SizedBox(width: 8),
            Text('Load Demo Mode Data?',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
          ],
        ),
        content: const Text(
          'Demo Mode inserts 3 sample HDFC transactions into your local ledger for trying out LedgerLens. These are fictional sample records, not your real bank data.',
          style:
              TextStyle(fontSize: 13, color: AppTheme.textMuted, height: 1.4),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel',
                style: TextStyle(color: AppTheme.textMuted)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppTheme.warning,
              foregroundColor: Colors.black,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Load Demo Data',
                style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    setState(() {
      _isProcessing = true;
      _isError = false;
      _statusMessage = 'Loading Demo Mode sample transactions...';
    });

    try {
      final finance = context.read<FinanceProvider>();
      final stats = await finance.importStatement(
        _demoSampleCsv,
        format: BankFormat.hdfc,
      );

      if (!mounted) return;
      final imported = stats['imported'] ?? 0;
      final duplicates = stats['duplicates'] ?? 0;

      setState(() {
        _isError = false;
        _statusMessage =
            'Demo Mode: $imported sample transactions saved to local database ($duplicates duplicates skipped).';
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _isError = true;
          _statusMessage = 'Demo Mode failed: ${e.toString()}';
        });
      }
    } finally {
      if (mounted) {
        setState(() => _isProcessing = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Import Bank Statement'),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          // Bank selector
          const Text(
            'SELECT BANK FORMAT',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.6,
              color: AppTheme.textMuted,
            ),
          ),
          const SizedBox(height: 8),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: _banks.map((bank) {
                final isSelected = _selectedBank == bank;
                return Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    label: Text(bank),
                    selected: isSelected,
                    selectedColor: AppTheme.primary,
                    backgroundColor: AppTheme.surface,
                    labelStyle: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: isSelected ? Colors.black : AppTheme.textMuted,
                    ),
                    side: BorderSide(
                      color: isSelected ? AppTheme.primary : AppTheme.border,
                    ),
                    onSelected: (val) {
                      if (val) setState(() => _selectedBank = bank);
                    },
                  ),
                );
              }).toList(),
            ),
          ),

          const SizedBox(height: 24),

          // Upload card
          InkWell(
            onTap: _isProcessing ? null : _handleFilePick,
            borderRadius: BorderRadius.circular(20),
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: 40, horizontal: 20),
              decoration: BoxDecoration(
                color: AppTheme.surface,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(
                  color: AppTheme.border,
                  style: BorderStyle.solid,
                ),
              ),
              child: Column(
                children: [
                  Container(
                    width: 56,
                    height: 56,
                    decoration: BoxDecoration(
                      color: AppTheme.primary.withOpacity(0.12),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(
                      Icons.cloud_upload_outlined,
                      size: 28,
                      color: AppTheme.primary,
                    ),
                  ),
                  const SizedBox(height: 16),
                  const Text(
                    'Tap to select statement file',
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 4),
                  const Text(
                    'Supported: CSV, TXT, Excel (.xlsx/.xls), PDF statements',
                    style: TextStyle(fontSize: 11, color: AppTheme.textFaint),
                  ),
                  const SizedBox(height: 16),
                  if (_isProcessing)
                    const CircularProgressIndicator(color: AppTheme.primary)
                  else
                    ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppTheme.primary,
                        foregroundColor: Colors.black,
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10)),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 20, vertical: 10),
                      ),
                      onPressed: _handleFilePick,
                      child: const Text('Browse Files',
                          style: TextStyle(fontWeight: FontWeight.bold)),
                    ),
                ],
              ),
            ),
          ),

          if (_statusMessage != null) ...[
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: _isError
                    ? AppTheme.expense.withOpacity(0.12)
                    : AppTheme.surfaceSubtle,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: _isError ? AppTheme.expense : AppTheme.primaryDark,
                ),
              ),
              child: Text(
                _statusMessage!,
                style: TextStyle(
                  fontSize: 12,
                  color: _isError ? AppTheme.expense : AppTheme.primary,
                ),
                textAlign: TextAlign.center,
              ),
            ),
          ],

          const SizedBox(height: 24),

          // Security Guarantee
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: AppTheme.surface,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: AppTheme.border),
            ),
            child: const Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Row(
                  children: [
                    Icon(Icons.shield_outlined,
                        size: 16, color: AppTheme.primary),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '100% Local Privacy Guarantee',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 12, fontWeight: FontWeight.bold),
                      ),
                    ),
                  ],
                ),
                SizedBox(height: 6),
                Text(
                  'Your financial data never leaves your device. Parsing and deduplication are executed directly on your smartphone inside local SQLite storage.',
                  style: TextStyle(
                      fontSize: 11, color: AppTheme.textMuted, height: 1.4),
                ),
              ],
            ),
          ),

          const SizedBox(height: 16),

          // Explicit Demo Mode Section
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: AppTheme.surface,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: AppTheme.warning.withOpacity(0.35)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    const Icon(Icons.science_outlined,
                        size: 16, color: AppTheme.warning),
                    const Text(
                      'Demo Mode',
                      style:
                          TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: AppTheme.warning.withOpacity(0.15),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: const Text(
                        'SAMPLE DATA',
                        style: TextStyle(
                          fontSize: 9,
                          fontWeight: FontWeight.bold,
                          color: AppTheme.warning,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                const Text(
                  'Want to preview the app without uploading a real bank file? Explicitly load 3 sample HDFC transactions here. Failed imports never load sample data.',
                  style: TextStyle(
                      fontSize: 11, color: AppTheme.textMuted, height: 1.4),
                ),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppTheme.warning,
                      side:
                          BorderSide(color: AppTheme.warning.withOpacity(0.5)),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10)),
                    ),
                    onPressed: _isProcessing ? null : _confirmAndLoadDemoData,
                    icon: const Icon(Icons.dataset_outlined, size: 16),
                    label: const Text('Load Demo Mode Transactions',
                        style: TextStyle(
                            fontSize: 12, fontWeight: FontWeight.w600)),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
