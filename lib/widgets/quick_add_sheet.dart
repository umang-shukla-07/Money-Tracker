import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../models/category_model.dart';
import '../providers/finance_provider.dart';
import '../services/categorizer.dart';
import '../services/statement_parser.dart';
import '../theme/app_theme.dart';

class QuickAddSheet extends StatefulWidget {
  const QuickAddSheet({super.key});

  @override
  State<QuickAddSheet> createState() => _QuickAddSheetState();
}

class _QuickAddSheetState extends State<QuickAddSheet> {
  final _amountCtrl = TextEditingController();
  final _merchantCtrl = TextEditingController();
  final _notesCtrl = TextEditingController();

  String _direction = 'debit';
  CategoryModel _selectedCategory = CategoryModel.defaultCategories.first;
  bool _categoryManuallyPicked = false;
  DateTime _selectedDate = DateTime.now();
  bool _isSaving = false;
  String? _errorText;

  @override
  void dispose() {
    _amountCtrl.dispose();
    _merchantCtrl.dispose();
    _notesCtrl.dispose();
    super.dispose();
  }

  void _autoSuggestCategory(String merchantText) {
    if (_categoryManuallyPicked || merchantText.trim().length < 2) return;
    final suggestion = CategorizerService.categorize(
      cleanMerchant: merchantText.trim(),
      rawDescription: merchantText.trim(),
      direction: _direction,
    );
    final match = CategoryModel.defaultCategories.where(
      (c) => c.name == suggestion.categoryName,
    );
    if (match.isNotEmpty) {
      setState(() => _selectedCategory = match.first);
    }
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _selectedDate,
      firstDate: DateTime(2020),
      lastDate: DateTime.now().add(const Duration(days: 1)),
    );
    if (picked != null && mounted) {
      setState(() => _selectedDate = picked);
    }
  }

  Future<void> _save() async {
    final amountPaise =
        IndianNumberParser.parseToPaise(_amountCtrl.text.trim());
    if (amountPaise == null || amountPaise <= 0) {
      setState(() => _errorText = 'Enter a valid amount greater than ₹0.');
      return;
    }

    final merchant = _merchantCtrl.text.trim();
    if (merchant.isEmpty) {
      setState(() =>
          _errorText = 'Enter a merchant or description (e.g. Chai, Auto).');
      return;
    }

    setState(() {
      _isSaving = true;
      _errorText = null;
    });

    final isoDate =
        '${_selectedDate.year}-${_selectedDate.month.toString().padLeft(2, '0')}-${_selectedDate.day.toString().padLeft(2, '0')}';

    try {
      await context.read<FinanceProvider>().addManualTransaction(
            amountPaise: amountPaise,
            direction: _direction,
            merchant: merchant,
            categoryName: _selectedCategory.name,
            categoryId: _selectedCategory.id,
            dateIso: isoDate,
            notes: _notesCtrl.text.trim(),
          );
      if (mounted) {
        Navigator.pop(context, true);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isSaving = false;
          _errorText = 'Could not save entry: $e';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    final formattedDate =
        '${_selectedDate.day.toString().padLeft(2, '0')}/${_selectedDate.month.toString().padLeft(2, '0')}/${_selectedDate.year}';

    return Padding(
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        top: 20,
        bottom: bottomInset + 20,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Expanded(
                  child: Text(
                    'Quick-Add Entry',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                  ),
                ),
                TextButton.icon(
                  onPressed: _pickDate,
                  icon: const Icon(Icons.calendar_today, size: 14),
                  label:
                      Text(formattedDate, style: const TextStyle(fontSize: 12)),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: ChoiceChip(
                    label: const Center(
                      child: Text(
                        'Expense (Cash/UPI)',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    selected: _direction == 'debit',
                    selectedColor: AppTheme.expense.withOpacity(0.22),
                    onSelected: (_) {
                      setState(() {
                        _direction = 'debit';
                        if (!_categoryManuallyPicked &&
                            _selectedCategory.id == 'cat_income') {
                          _selectedCategory =
                              CategoryModel.defaultCategories.first;
                        }
                      });
                    },
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: ChoiceChip(
                    label: const Center(
                      child: Text(
                        'Income / Credit',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    selected: _direction == 'credit',
                    selectedColor: AppTheme.income.withOpacity(0.22),
                    onSelected: (_) {
                      setState(() {
                        _direction = 'credit';
                        if (!_categoryManuallyPicked) {
                          _selectedCategory = CategoryModel.defaultCategories
                              .firstWhere((c) => c.id == 'cat_income');
                        }
                      });
                    },
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _amountCtrl,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              autofocus: true,
              style: const TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.bold,
                fontFamily: 'monospace',
              ),
              decoration: InputDecoration(
                prefixText: '₹ ',
                labelText: 'Amount',
                hintText: '0.00',
                filled: true,
                fillColor: AppTheme.surfaceSubtle,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: const BorderSide(color: AppTheme.border),
                ),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _merchantCtrl,
              onChanged: _autoSuggestCategory,
              textCapitalization: TextCapitalization.words,
              decoration: InputDecoration(
                labelText: 'Merchant / Paid For',
                hintText: 'e.g. Auto Rickshaw, Tea Stall, Groceries',
                filled: true,
                fillColor: AppTheme.surfaceSubtle,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: const BorderSide(color: AppTheme.border),
                ),
              ),
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<CategoryModel>(
              value: _selectedCategory,
              isExpanded: true,
              dropdownColor: AppTheme.surface,
              decoration: InputDecoration(
                labelText: 'Category',
                filled: true,
                fillColor: AppTheme.surfaceSubtle,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: const BorderSide(color: AppTheme.border),
                ),
              ),
              items: CategoryModel.defaultCategories.map((cat) {
                return DropdownMenuItem<CategoryModel>(
                  value: cat,
                  child: Row(
                    children: [
                      Icon(cat.icon, size: 16, color: cat.color),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          cat.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 13),
                        ),
                      ),
                    ],
                  ),
                );
              }).toList(),
              onChanged: (val) {
                if (val != null) {
                  setState(() {
                    _selectedCategory = val;
                    _categoryManuallyPicked = true;
                  });
                }
              },
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _notesCtrl,
              decoration: InputDecoration(
                labelText: 'Notes (Optional)',
                hintText: 'e.g. Cash paid at market',
                filled: true,
                fillColor: AppTheme.surfaceSubtle,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: const BorderSide(color: AppTheme.border),
                ),
              ),
            ),
            if (_errorText != null) ...[
              const SizedBox(height: 10),
              Text(
                _errorText!,
                style: const TextStyle(fontSize: 12, color: AppTheme.expense),
              ),
            ],
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppTheme.primary,
                  foregroundColor: Colors.black,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                onPressed: _isSaving ? null : _save,
                icon: _isSaving
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.black,
                        ),
                      )
                    : const Icon(Icons.check, size: 18),
                label: Text(
                  _isSaving ? 'Saving...' : 'Save Transaction',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
