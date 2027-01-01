import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../main.dart';
import '../models/wallet.dart';
import '../services/wallet_service.dart';
import '../widgets/wallet_widgets.dart';

/// Admin Dashboard → Wallets: company totals and every provider's balance.
class AdminWalletsTab extends StatefulWidget {
  final String accessToken;
  const AdminWalletsTab({super.key, required this.accessToken});

  @override
  State<AdminWalletsTab> createState() => _AdminWalletsTabState();
}

class _AdminWalletsTabState extends State<AdminWalletsTab> {
  final _search = TextEditingController();
  AdminWalletList? _data;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final data = await WalletService.adminList(widget.accessToken, _search.text);
      if (mounted) {
        setState(() {
          _data = data;
          _error = null;
        });
      }
    } on WalletServiceException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Widget _total(String label, String value) => Expanded(
        child: Card(
          elevation: 0,
          color: Colors.white,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(value, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                Text(label, style: TextStyle(fontSize: 12, color: Colors.grey.shade700)),
              ],
            ),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final data = _data;
    if (data == null) {
      return Center(
        child: _error == null
            ? const CircularProgressIndicator()
            : TextButton(onPressed: _load, child: Text('$_error\nTap to retry', textAlign: TextAlign.center)),
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(12),
        children: [
          Row(children: [
            _total('Commission collected', data.totalCommissionLabel),
            _total('eSewa top-ups', data.totalTopupLabel),
          ]),
          Row(children: [
            _total('Held in wallets', data.totalBalanceLabel),
            _total('Owed by providers', data.totalOwedLabel),
          ]),
          const SizedBox(height: 8),
          TextField(
            controller: _search,
            textInputAction: TextInputAction.search,
            onSubmitted: (_) => _load(),
            decoration: const InputDecoration(
              hintText: 'Search by name or phone',
              prefixIcon: Icon(Icons.search_rounded),
              filled: true,
              fillColor: Colors.white,
            ),
          ),
          if (_error != null) Text(_error!, style: TextStyle(color: Colors.red.shade600)),
          if (data.wallets.isEmpty)
            const Padding(padding: EdgeInsets.all(32), child: Text('No providers found.', textAlign: TextAlign.center)),
          for (final wallet in data.wallets)
            Card(
              elevation: 0,
              color: Colors.white,
              child: ListTile(
                title: Text(wallet.name),
                subtitle: Text(wallet.phone ?? ''),
                trailing: Text(wallet.balanceLabel,
                    style: TextStyle(
                        fontWeight: FontWeight.w700,
                        color: wallet.balance < 0 ? Colors.red.shade600 : kPrimaryGreen)),
                onTap: () async {
                  await Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) =>
                          AdminWalletDetailPage(accessToken: widget.accessToken, providerId: wallet.providerId),
                    ),
                  );
                  _load();
                },
              ),
            ),
        ],
      ),
    );
  }
}

/// One provider's wallet: history, manual adjustment, re-checking payments.
class AdminWalletDetailPage extends StatefulWidget {
  final String accessToken;
  final String providerId;
  const AdminWalletDetailPage({super.key, required this.accessToken, required this.providerId});

  @override
  State<AdminWalletDetailPage> createState() => _AdminWalletDetailPageState();
}

class _AdminWalletDetailPageState extends State<AdminWalletDetailPage> {
  AdminWalletDetail? _detail;
  String? _error;

  // Kept until the server confirms, so retrying the same adjustment after a
  // lost reply cannot apply it twice.
  _Adjustment? _unconfirmed;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final detail = await WalletService.adminDetail(widget.accessToken, widget.providerId);
      if (mounted) {
        setState(() {
          _detail = detail;
          _error = null;
        });
      }
    } on WalletServiceException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  void _say(String message) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _adjust() async {
    final entered = await showDialog<_Adjustment>(
      context: context,
      builder: (_) => _AdjustDialog(initial: _unconfirmed),
    );
    if (entered == null) return;
    final previous = _unconfirmed;
    final same = previous != null && previous.amount == entered.amount && previous.reason == entered.reason;
    final adjustment = same ? previous : entered;
    _unconfirmed = adjustment;
    try {
      final detail = await WalletService.adminAdjust(
        widget.accessToken,
        widget.providerId,
        amount: adjustment.amount,
        reason: adjustment.reason,
        requestId: adjustment.requestId,
      );
      _unconfirmed = null;
      if (mounted) setState(() => _detail = detail);
      _say('Wallet updated.');
    } on WalletServiceException catch (e) {
      _say(e.message);
    }
  }

  Future<void> _check(String topupId) async {
    try {
      await WalletService.adminVerifyTopup(widget.accessToken, topupId);
    } on WalletServiceException catch (e) {
      _say(e.message);
    }
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final d = _detail;
    return Scaffold(
      backgroundColor: const Color(0xFFF7F8FA),
      appBar: AppBar(
        title: Text(d?.name ?? 'Wallet'),
        backgroundColor: kDarkText,
        foregroundColor: Colors.white,
      ),
      body: d == null
          ? Center(
              child: _error == null
                  ? const CircularProgressIndicator()
                  : TextButton(onPressed: _load, child: Text('$_error\nTap to retry', textAlign: TextAlign.center)),
            )
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.all(12),
                children: [
                  Card(
                    elevation: 0,
                    color: Colors.white,
                    child: ListTile(
                      title: Text('Balance: ${d.summary.balanceLabel}',
                          style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
                      subtitle: Text('${d.phone ?? ''}\nTop-ups: ${d.summary.totalTopupLabel}   •   '
                          'Commission: ${d.summary.totalCommissionLabel}'),
                    ),
                  ),
                  OutlinedButton.icon(
                    onPressed: _adjust,
                    icon: const Icon(Icons.tune_rounded),
                    label: const Text('Adjust balance'),
                  ),
                  const _Heading('Top-up history'),
                  if (d.topups.isEmpty) const Text('No top-ups yet.'),
                  for (final t in d.topups) WalletTopupTile(t, onCheck: () => _check(t.id)),
                  const _Heading('Transactions and commission'),
                  if (d.transactions.isEmpty) const Text('No transactions yet.'),
                  for (final t in d.transactions) WalletTransactionTile(t),
                ],
              ),
            ),
    );
  }
}

class _Heading extends StatelessWidget {
  final String text;
  const _Heading(this.text);

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 16, 4, 8),
        child: Text(text, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
      );
}

class _Adjustment {
  final String amount; // signed
  final String reason;
  final String requestId;
  _Adjustment(this.amount, this.reason) : requestId = _newId();

  /// A random version-4 UUID.
  static String _newId() {
    final random = Random.secure();
    final bytes = List.generate(16, (_) => random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-'
        '${hex.substring(16, 20)}-${hex.substring(20)}';
  }
}

class _AdjustDialog extends StatefulWidget {
  final _Adjustment? initial;
  const _AdjustDialog({this.initial});

  @override
  State<_AdjustDialog> createState() => _AdjustDialogState();
}

class _AdjustDialogState extends State<_AdjustDialog> {
  late final _amount = TextEditingController(text: widget.initial?.amount.replaceFirst('-', '') ?? '');
  late final _reason = TextEditingController(text: widget.initial?.reason ?? '');
  late bool _credit = !(widget.initial?.amount.startsWith('-') ?? false);
  String? _error;

  @override
  void dispose() {
    _amount.dispose();
    _reason.dispose();
    super.dispose();
  }

  void _submit() {
    final value = double.tryParse(_amount.text);
    if (value == null || value <= 0 || _reason.text.trim().length < 3) {
      setState(() => _error = 'Enter an amount and a reason.');
      return;
    }
    Navigator.pop(context, _Adjustment('${_credit ? '' : '-'}${_amount.text}', _reason.text.trim()));
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Adjust balance'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SegmentedButton<bool>(
              segments: const [
                ButtonSegment(value: true, label: Text('Add money')),
                ButtonSegment(value: false, label: Text('Deduct')),
              ],
              selected: {_credit},
              onSelectionChanged: (s) => setState(() => _credit = s.first),
            ),
            TextField(
              controller: _amount,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'^\d{0,7}(\.\d{0,2})?'))],
              decoration: const InputDecoration(prefixText: 'Rs. ', labelText: 'Amount'),
            ),
            TextField(
              controller: _reason,
              maxLength: 300,
              decoration: InputDecoration(labelText: 'Reason', errorText: _error),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        TextButton(onPressed: _submit, child: const Text('Save')),
      ],
    );
  }
}
