import 'package:flutter/material.dart';

import '../main.dart';
import '../models/wallet.dart';
import '../utils/nepal_time.dart';

/// Rows shared by the provider's wallet and the admin's view of it.
String walletDate(DateTime instant) {
  const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  final n = toNepalTime(instant);
  final hour = n.hour % 12 == 0 ? 12 : n.hour % 12;
  final minute = n.minute.toString().padLeft(2, '0');
  return '${n.day} ${months[n.month - 1]} ${n.year}, $hour:$minute ${n.hour >= 12 ? 'PM' : 'AM'}';
}

class WalletTransactionTile extends StatelessWidget {
  final WalletTransaction transaction;
  const WalletTransactionTile(this.transaction, {super.key});

  @override
  Widget build(BuildContext context) {
    final t = transaction;
    final color = t.amount < 0 ? Colors.red.shade600 : kPrimaryGreen;
    final icon = switch (t.kind) {
      'topup' => Icons.add_circle_outline_rounded,
      'commission' => Icons.percent_rounded,
      _ => Icons.tune_rounded,
    };
    return Card(
      elevation: 0,
      color: Colors.white,
      child: ListTile(
        leading: Icon(icon, color: color),
        title: Text(t.description, style: const TextStyle(fontSize: 14)),
        subtitle: Text('${walletDate(t.createdAt)}\nBalance after: ${t.balanceAfterLabel}',
            style: const TextStyle(fontSize: 12)),
        trailing: Text(t.amountLabel, style: TextStyle(color: color, fontWeight: FontWeight.w700)),
      ),
    );
  }
}

class WalletTopupTile extends StatelessWidget {
  final WalletTopup topup;

  /// Offered for a pending payment: ask eSewa again.
  final VoidCallback? onCheck;
  final bool isChecking;

  const WalletTopupTile(this.topup, {super.key, this.onCheck, this.isChecking = false});

  @override
  Widget build(BuildContext context) {
    final color = switch (topup.status) {
      'completed' => kPrimaryGreen,
      'pending' => Colors.orange.shade800,
      _ => Colors.red.shade600,
    };
    final id = topup.transactionId;
    return Card(
      elevation: 0,
      color: Colors.white,
      child: ListTile(
        leading: Icon(Icons.account_balance_wallet_outlined, color: color),
        title: Text(topup.amountLabel, style: const TextStyle(fontWeight: FontWeight.w700)),
        subtitle: Text('${walletDate(topup.createdAt)}${id == null ? '' : '\nTxn: $id'}',
            style: const TextStyle(fontSize: 12)),
        trailing: topup.status == 'pending' && onCheck != null
            ? (isChecking
            ? const SizedBox(
          width: 22,
          height: 22,
          child: CircularProgressIndicator(strokeWidth: 2),
        )
            : TextButton(onPressed: onCheck, child: const Text('Check status')))
            : Text(topup.status.toUpperCase(),
            style: TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.w700)),
      ),
    );
  }
}
