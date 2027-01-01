import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../main.dart';
import '../models/wallet.dart';
import '../services/wallet_service.dart';
import '../widgets/wallet_widgets.dart';

class ProviderWalletPage extends StatefulWidget {
  final String accessToken;

  const ProviderWalletPage({super.key, required this.accessToken});

  @override
  State<ProviderWalletPage> createState() => _ProviderWalletPageState();
}

class _ProviderWalletPageState extends State<ProviderWalletPage> {
  WalletSummary? _summary;
  List<WalletTransaction> _transactions = [];
  List<WalletTransaction> _commissions = [];
  List<WalletTopup> _topups = [];
  String? _error;
  bool _busy = false;
  final Set<String> _checkingTopups = <String>{};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final token = widget.accessToken;
      final results = await Future.wait<Object>([
        WalletService.getSummary(token),
        WalletService.getTransactions(token),
        WalletService.getTransactions(token, kind: 'commission'),
        WalletService.getTopups(token),
      ]);
      if (!mounted) return;
      setState(() {
        _summary = results[0] as WalletSummary;
        _transactions = results[1] as List<WalletTransaction>;
        _commissions = results[2] as List<WalletTransaction>;
        _topups = results[3] as List<WalletTopup>;
        _error = null;
      });
    } on WalletServiceException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  void _say(String message) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _topUp() async {
    final summary = _summary;
    if (summary == null || _busy) return;
    final amount = await showDialog<String>(context: context, builder: (_) => _AmountDialog(summary));
    if (amount == null || !mounted) return;

    setState(() => _busy = true);
    try {
      final start = await WalletService.startTopup(widget.accessToken, amount);
      if (!mounted) return;
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => _EsewaTopupPage(start),
        ),
      );
      // However the page was closed, the server asks eSewa what happened.
      await _check(start.id);
    } on WalletServiceException catch (e) {
      _say(e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _check(String topupId) async {
    if (_checkingTopups.contains(topupId)) return;
    setState(() => _checkingTopups.add(topupId));
    try {
      final topup = await WalletService.verifyTopup(widget.accessToken, topupId);
      if (!mounted) return;
      _say(switch (topup.status) {
        'completed' => '${topup.amountLabel} added to your wallet.',
        'pending' => 'eSewa has not confirmed this payment yet. Please try again shortly.',
        'canceled' => 'This payment was canceled. Nothing was added.',
        'expired' => 'This payment attempt has expired. Please start a new top-up.',
        'refunded' => 'This payment was refunded. Nothing was added.',
        _ => 'Payment status: ${topup.status}. Your wallet has not been credited.',
      });
    } on WalletServiceException catch (e) {
      if (mounted) _say(e.message);
    } finally {
      if (mounted) {
        setState(() => _checkingTopups.remove(topupId));
        await _load();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final summary = _summary;
    return DefaultTabController(
      length: 3,
      child: Scaffold(
        backgroundColor: const Color(0xFFF7F9F8),
        appBar: AppBar(
          title: const Text('Wallet', style: TextStyle(fontWeight: FontWeight.w700)),
          backgroundColor: kPrimaryGreen,
          foregroundColor: Colors.white,
          actions: [IconButton(tooltip: 'Refresh', onPressed: _load, icon: const Icon(Icons.refresh_rounded))],
          bottom: const TabBar(
            labelColor: Colors.white,
            unselectedLabelColor: Colors.white70,
            indicatorColor: Colors.white,
            tabs: [Tab(text: 'Transactions'), Tab(text: 'Top-ups'), Tab(text: 'Commission')],
          ),
        ),
        body: summary == null
            ? Center(
          child: _error == null
              ? const CircularProgressIndicator(color: kPrimaryGreen)
              : Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_error!, textAlign: TextAlign.center),
              TextButton(onPressed: _load, child: const Text('Retry')),
            ],
          ),
        )
            : Column(
          children: [
            _balanceCard(summary),
            if (_error != null) Text(_error!, style: TextStyle(color: Colors.orange.shade800, fontSize: 13)),
            Expanded(
              child: TabBarView(
                children: [
                  _list([for (final t in _transactions) WalletTransactionTile(t)], 'No transactions yet.'),
                  _list([
                    for (final t in _topups)
                      WalletTopupTile(
                        t,
                        isChecking: _checkingTopups.contains(t.id),
                        onCheck: () => _check(t.id),
                      ),
                  ], 'No top-ups yet.'),
                  _list([for (final t in _commissions) WalletTransactionTile(t)], 'No commission charged yet.'),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _balanceCard(WalletSummary s) {
    final owing = s.balance < 0;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.all(16),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(16)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Wallet balance', style: TextStyle(fontSize: 13, color: Colors.grey.shade700)),
          Text(s.balanceLabel,
              style: TextStyle(
                  fontSize: 30, fontWeight: FontWeight.w800, color: owing ? Colors.red.shade600 : kDarkText)),
          if (owing)
            Text('You owe commission. Top up to clear it.', style: TextStyle(color: Colors.red.shade600, fontSize: 13)),
          const SizedBox(height: 6),
          Text('Topped up: ${s.totalTopupLabel}   •   Commission: ${s.totalCommissionLabel}',
              style: const TextStyle(fontSize: 13)),
          Text('${s.commissionRateLabel} is deducted from each completed job.',
              style: TextStyle(fontSize: 12, color: Colors.grey.shade700)),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton.icon(
              onPressed: _busy ? null : _topUp,
              style: ElevatedButton.styleFrom(backgroundColor: kPrimaryGreen, foregroundColor: Colors.white),
              icon: const Icon(Icons.add_rounded),
              label: Text(_busy ? 'Please wait…' : 'Top up with eSewa'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _list(List<Widget> rows, String empty) {
    return RefreshIndicator(
      color: kPrimaryGreen,
      onRefresh: _load,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 24),
        children: rows.isEmpty
            ? [Padding(padding: const EdgeInsets.all(32), child: Text(empty, textAlign: TextAlign.center))]
            : rows,
      ),
    );
  }
}

/// Returns the amount as typed, once it is within the server's limits.
class _AmountDialog extends StatefulWidget {
  final WalletSummary summary;
  const _AmountDialog(this.summary);

  @override
  State<_AmountDialog> createState() => _AmountDialogState();
}

class _AmountDialogState extends State<_AmountDialog> {
  final _controller = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final s = widget.summary;
    final value = double.tryParse(_controller.text);
    if (value == null || value < s.minTopup || value > s.maxTopup) {
      setState(() => _error = 'Enter Rs. ${s.minTopup.toInt()} to ${s.maxTopup.toInt()}');
      return;
    }
    Navigator.pop(context, _controller.text);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Top up wallet'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _controller,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'^\d{0,6}(\.\d{0,2})?'))],
            decoration: InputDecoration(prefixText: 'Rs. ', labelText: 'Amount', errorText: _error),
            onSubmitted: (_) => _submit(),
          ),
          Wrap(
            spacing: 8,
            children: [
              for (final quick in const [100, 500, 1000])
                ActionChip(label: Text('$quick'), onPressed: () => _controller.text = '$quick'),
            ],
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        TextButton(onPressed: _submit, child: const Text('Continue')),
      ],
    );
  }
}

/// eSewa's checkout. It closes itself when eSewa redirects back; the wallet
/// page then asks our server what really happened.
class _EsewaTopupPage extends StatefulWidget {
  final WalletTopupStart start;
  const _EsewaTopupPage(this.start);

  @override
  State<_EsewaTopupPage> createState() => _EsewaTopupPageState();
}

class _EsewaTopupPageState extends State<_EsewaTopupPage> {
  late final WebViewController _controller;
  bool _returned = false;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(
        NavigationDelegate(
          onPageStarted: (_) {
            if (mounted) setState(() => _loading = true);
          },
          onPageFinished: (_) {
            if (mounted) setState(() => _loading = false);
          },
          onNavigationRequest: (request) {
            final path = Uri.tryParse(request.url)?.path ?? '';
            if (!path.endsWith('/api/wallet/esewa/success') && !path.endsWith('/api/wallet/esewa/failure')) {
              return NavigationDecision.navigate;
            }
            if (!_returned && mounted) {
              _returned = true;
              Navigator.pop(context);
            }
            return NavigationDecision.prevent;
          },
        ),
      )
      ..loadRequest(
        Uri.parse(widget.start.formUrl),
        method: LoadRequestMethod.post,
        headers: const {'Content-Type': 'application/x-www-form-urlencoded'},
        body: utf8.encode(Uri(queryParameters: widget.start.fields).query),
      );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Pay with eSewa'),
        backgroundColor: Colors.white,
        foregroundColor: kDarkText,
        elevation: 0,
      ),
      body: Column(
        children: [
          if (_loading) const LinearProgressIndicator(),
          Expanded(child: WebViewWidget(controller: _controller)),
        ],
      ),
    );
  }
}
