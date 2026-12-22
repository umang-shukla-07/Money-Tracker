import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../providers/finance_provider.dart';
import '../services/query_engine.dart';
import '../theme/app_theme.dart';
import 'people_screen.dart';
import 'transactions_screen.dart';

class AskScreen extends StatefulWidget {
  const AskScreen({super.key});

  @override
  State<AskScreen> createState() => _AskScreenState();
}

class _ChatMessage {
  final String text;
  final bool isUser;
  final DateTime time;
  final QueryResult? result;

  _ChatMessage({
    required this.text,
    required this.isUser,
    required this.time,
    this.result,
  });
}

class _AskScreenState extends State<AskScreen> {
  final TextEditingController _controller = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  bool _isAsking = false;

  @override
  void dispose() {
    _controller.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  final List<_ChatMessage> _messages = [
    _ChatMessage(
      text:
          'Ask LedgerLens Intelligence about spending changes, unusual payments, who owes you, group settlements, unmatched refunds, or net savings gaps.',
      isUser: false,
      time: DateTime.now(),
    ),
  ];

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        _scrollController.animateTo(
          _scrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
        );
      }
    });
  }

  Future<void> _sendMessage([String? textToSend]) async {
    if (_isAsking) return;
    final text = textToSend ?? _controller.text.trim();
    if (text.isEmpty) return;

    setState(() {
      _isAsking = true;
      _messages
          .add(_ChatMessage(text: text, isUser: true, time: DateTime.now()));
      _controller.clear();
    });
    _scrollToBottom();

    try {
      final finance = context.read<FinanceProvider>();
      final detailed = await finance.askQueryDetailed(text);
      if (mounted) {
        setState(() {
          _messages.add(_ChatMessage(
            text: detailed.answer,
            isUser: false,
            time: DateTime.now(),
            result: detailed,
          ));
        });
        _scrollToBottom();
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _messages.add(_ChatMessage(
            text: 'Could not process query: $e',
            isUser: false,
            time: DateTime.now(),
          ));
        });
        _scrollToBottom();
      }
    } finally {
      if (mounted) {
        setState(() => _isAsking = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final finance = context.watch<FinanceProvider>();
    final bubbleMaxWidth = MediaQuery.of(context).size.width * 0.82;

    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            const Flexible(
              child: Text(
                'LedgerLens Intelligence',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: finance.hasGeminiApiKey
                    ? Colors.purple.withOpacity(0.18)
                    : AppTheme.primary.withOpacity(0.15),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(
                  color: finance.hasGeminiApiKey
                      ? Colors.purple.withOpacity(0.35)
                      : AppTheme.primary.withOpacity(0.35),
                ),
              ),
              child: Text(
                finance.hasGeminiApiKey ? 'Gemini + Verified' : 'Offline Intel',
                style: TextStyle(
                  fontSize: 10,
                  fontFamily: 'monospace',
                  color: finance.hasGeminiApiKey
                      ? Colors.purpleAccent
                      : AppTheme.primary,
                ),
              ),
            ),
          ],
        ),
      ),
      body: Column(
        children: [
          // Prompt suggestions
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            color: AppTheme.surfaceSubtle,
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  _SuggestionChip(
                    label: 'Who owes me?',
                    onTap: () => _sendMessage('Who owes me money?'),
                  ),
                  const SizedBox(width: 8),
                  _SuggestionChip(
                    label: 'Why did spending change?',
                    onTap: () => _sendMessage('Why did spending change?'),
                  ),
                  const SizedBox(width: 8),
                  _SuggestionChip(
                    label: 'Did I receive salary?',
                    onTap: () => _sendMessage('Did I receive salary?'),
                  ),
                  const SizedBox(width: 8),
                  _SuggestionChip(
                    label: 'Unmatched refunds',
                    onTap: () => _sendMessage('Show unmatched refunds'),
                  ),
                  const SizedBox(width: 8),
                  _SuggestionChip(
                    label: 'Explain savings gap',
                    onTap: () => _sendMessage(
                        'Why is my available balance different from my net savings?'),
                  ),
                  const SizedBox(width: 8),
                  _SuggestionChip(
                    label: 'Group settlements',
                    onTap: () => _sendMessage('How much does everyone owe?'),
                  ),
                ],
              ),
            ),
          ),

          if (finance.hasGeminiApiKey)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 5),
              color: Colors.purple.withOpacity(0.08),
              child: const Text(
                'Privacy: Only locally verified totals & records matched for your question are shared with Gemini.',
                style: TextStyle(fontSize: 10.5, color: AppTheme.textMuted),
              ),
            ),

          // Chat messages list
          Expanded(
            child: ListView.builder(
              controller: _scrollController,
              padding: const EdgeInsets.all(16),
              itemCount: _messages.length + (_isAsking ? 1 : 0),
              itemBuilder: (context, index) {
                if (_isAsking && index == _messages.length) {
                  return Align(
                    alignment: Alignment.centerLeft,
                    child: Container(
                      margin: const EdgeInsets.only(bottom: 12),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 14, vertical: 10),
                      decoration: BoxDecoration(
                        color: AppTheme.surface,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: AppTheme.border),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          SizedBox(
                            width: 12,
                            height: 12,
                            child: CircularProgressIndicator(
                                strokeWidth: 2, color: AppTheme.primary),
                          ),
                          SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              'Investigating records...',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                  fontSize: 12, color: AppTheme.textMuted),
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                }

                final msg = _messages[index];
                final res = msg.result;
                final hasEvidence = res != null &&
                    (res.matchedPeople.isNotEmpty ||
                        res.matchedGroups.isNotEmpty ||
                        res.matchedTransactions.isNotEmpty);

                return Align(
                  alignment:
                      msg.isUser ? Alignment.centerRight : Alignment.centerLeft,
                  child: Container(
                    margin: const EdgeInsets.only(bottom: 12),
                    padding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 10),
                    constraints: BoxConstraints(maxWidth: bubbleMaxWidth),
                    decoration: BoxDecoration(
                      color: msg.isUser ? AppTheme.primary : AppTheme.surface,
                      borderRadius: BorderRadius.circular(16).copyWith(
                        bottomRight: msg.isUser
                            ? const Radius.circular(2)
                            : const Radius.circular(16),
                        bottomLeft: msg.isUser
                            ? const Radius.circular(16)
                            : const Radius.circular(2),
                      ),
                      border: msg.isUser
                          ? null
                          : Border.all(color: AppTheme.border),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          msg.text,
                          style: TextStyle(
                            fontSize: 12.5,
                            color: msg.isUser
                                ? Colors.black
                                : AppTheme.textPrimary,
                            fontWeight: msg.isUser
                                ? FontWeight.w600
                                : FontWeight.normal,
                            height: 1.4,
                          ),
                        ),
                        if (!msg.isUser && hasEvidence) ...[
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              ...res.matchedPeople.take(3).map(
                                    (p) => ActionChip(
                                      visualDensity: VisualDensity.compact,
                                      avatar: const Icon(Icons.person_outline,
                                          size: 14, color: AppTheme.primary),
                                      label: ConstrainedBox(
                                        constraints: BoxConstraints(
                                            maxWidth: bubbleMaxWidth - 72),
                                        child: Text(
                                          p.name,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(fontSize: 11),
                                        ),
                                      ),
                                      backgroundColor: AppTheme.surfaceSubtle,
                                      side: const BorderSide(
                                          color: AppTheme.border),
                                      onPressed: () {
                                        Navigator.of(context).push(
                                          MaterialPageRoute(
                                            builder: (_) => PeopleScreen(
                                              initialPersonId: p.id,
                                            ),
                                          ),
                                        );
                                      },
                                    ),
                                  ),
                              ...res.matchedGroups.take(2).map(
                                    (g) => ActionChip(
                                      visualDensity: VisualDensity.compact,
                                      avatar: const Icon(Icons.group_outlined,
                                          size: 14, color: AppTheme.income),
                                      label: ConstrainedBox(
                                        constraints: BoxConstraints(
                                            maxWidth: bubbleMaxWidth - 72),
                                        child: Text(
                                          g.name,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(fontSize: 11),
                                        ),
                                      ),
                                      backgroundColor: AppTheme.surfaceSubtle,
                                      side: const BorderSide(
                                          color: AppTheme.border),
                                      onPressed: () {
                                        Navigator.of(context).push(
                                          MaterialPageRoute(
                                            builder: (_) => const PeopleScreen(
                                              initialSegment: 1,
                                            ),
                                          ),
                                        );
                                      },
                                    ),
                                  ),
                              ...res.matchedTransactions.take(4).map(
                                    (t) => ActionChip(
                                      visualDensity: VisualDensity.compact,
                                      avatar: Icon(
                                        t.isCredit
                                            ? Icons.arrow_downward
                                            : Icons.arrow_upward,
                                        size: 13,
                                        color: t.isCredit
                                            ? AppTheme.income
                                            : AppTheme.expense,
                                      ),
                                      label: ConstrainedBox(
                                        constraints: BoxConstraints(
                                            maxWidth: bubbleMaxWidth - 72),
                                        child: Text(
                                          '${t.cleanMerchantName} ${t.formattedAmount}',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(fontSize: 11),
                                        ),
                                      ),
                                      backgroundColor: AppTheme.surfaceSubtle,
                                      side: const BorderSide(
                                          color: AppTheme.border),
                                      onPressed: () => TransactionsScreen
                                          .showTransactionDetailSheet(
                                        context,
                                        t,
                                      ),
                                    ),
                                  ),
                              if (res.matchedTransactions.length > 4)
                                Padding(
                                  padding: const EdgeInsets.only(top: 6),
                                  child: Text(
                                    '+${res.matchedTransactions.length - 4} more matching records',
                                    style: const TextStyle(
                                      fontSize: 10.5,
                                      color: AppTheme.textMuted,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                );
              },
            ),
          ),

          // Input bar
          Container(
            padding: const EdgeInsets.all(12),
            decoration: const BoxDecoration(
              color: AppTheme.surface,
              border: Border(top: BorderSide(color: AppTheme.border)),
            ),
            child: SafeArea(
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _controller,
                      style: const TextStyle(fontSize: 13),
                      decoration: InputDecoration(
                        hintText:
                            'Search txns, ask about people, groups, or spikes...',
                        hintStyle: const TextStyle(
                            fontSize: 12.5, color: AppTheme.textFaint),
                        contentPadding: const EdgeInsets.symmetric(
                            horizontal: 14, vertical: 10),
                        filled: true,
                        fillColor: AppTheme.background,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: const BorderSide(color: AppTheme.border),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: const BorderSide(color: AppTheme.border),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: const BorderSide(color: AppTheme.primary),
                        ),
                      ),
                      onSubmitted: (_) => _sendMessage(),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton(
                    style: IconButton.styleFrom(
                      backgroundColor: AppTheme.primary,
                      foregroundColor: Colors.black,
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12)),
                    ),
                    icon: const Icon(Icons.arrow_upward, size: 20),
                    onPressed: _isAsking ? null : () => _sendMessage(),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SuggestionChip extends StatelessWidget {
  final String label;
  final VoidCallback onTap;

  const _SuggestionChip({required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return ActionChip(
      label: Text(label,
          style: const TextStyle(fontSize: 11, color: AppTheme.textMuted)),
      backgroundColor: AppTheme.surface,
      side: const BorderSide(color: AppTheme.border),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      onPressed: onTap,
    );
  }
}
