/// Wallet data as sent by the server. Money is worked out and formatted there.
class WalletSummary {
  final double balance;
  final String balanceLabel;
  final String totalTopupLabel;
  final String totalCommissionLabel;
  final String commissionRateLabel;
  final double minTopup;
  final double maxTopup;

  WalletSummary.fromJson(Map<String, dynamic> json)
      : balance = (json['balance'] as num).toDouble(),
        balanceLabel = json['balance_label'] as String,
        totalTopupLabel = json['total_topup_label'] as String,
        totalCommissionLabel = json['total_commission_label'] as String,
        commissionRateLabel = json['commission_rate_label'] as String,
        minTopup = (json['min_topup'] as num).toDouble(),
        maxTopup = (json['max_topup'] as num).toDouble();
}

class WalletTransaction {
  final String kind; // topup, commission or adjustment
  final double amount;
  final String amountLabel;
  final String balanceAfterLabel;
  final String description;
  final DateTime createdAt;

  WalletTransaction.fromJson(Map<String, dynamic> json)
      : kind = json['kind'] as String,
        amount = (json['amount'] as num).toDouble(),
        amountLabel = json['amount_label'] as String,
        balanceAfterLabel = json['balance_after_label'] as String,
        description = json['description'] as String,
        createdAt = DateTime.parse(json['created_at'] as String);
}

class WalletTopup {
  final String id;
  final String amountLabel;
  final String status; // pending, completed, canceled, expired or refunded
  final String? transactionId;
  final DateTime createdAt;

  WalletTopup.fromJson(Map<String, dynamic> json)
      : id = json['id'] as String,
        amountLabel = json['amount_label'] as String,
        status = json['status'] as String,
        transactionId = json['reference_id'] as String?,
        createdAt = DateTime.parse(json['created_at'] as String);
}

class WalletTopupStart {
  final String id;
  final String formUrl;
  final Map<String, String> fields;

  WalletTopupStart.fromJson(Map<String, dynamic> json)
      : id = json['id'] as String,
        formUrl = json['form_url'] as String,
        fields = Map<String, String>.from(json['fields'] as Map);
}

class AdminWallet {
  final String providerId;
  final String name;
  final String? phone;
  final double balance;
  final String balanceLabel;

  AdminWallet.fromJson(Map<String, dynamic> json)
      : providerId = json['provider_id'] as String,
        name = json['name'] as String,
        phone = json['phone'] as String?,
        balance = (json['balance'] as num).toDouble(),
        balanceLabel = json['balance_label'] as String;
}

class AdminWalletList {
  final String totalCommissionLabel;
  final String totalTopupLabel;
  final String totalBalanceLabel;
  final String totalOwedLabel;
  final List<AdminWallet> wallets;

  AdminWalletList.fromJson(Map<String, dynamic> json)
      : totalCommissionLabel = json['total_commission_label'] as String,
        totalTopupLabel = json['total_topup_label'] as String,
        totalBalanceLabel = json['total_balance_label'] as String,
        totalOwedLabel = json['total_owed_label'] as String,
        wallets = (json['wallets'] as List).map((e) => AdminWallet.fromJson(e as Map<String, dynamic>)).toList();
}

class AdminWalletDetail {
  final String name;
  final String? phone;
  final WalletSummary summary;
  final List<WalletTransaction> transactions;
  final List<WalletTopup> topups;

  AdminWalletDetail.fromJson(Map<String, dynamic> json)
      : name = json['name'] as String,
        phone = json['phone'] as String?,
        summary = WalletSummary.fromJson(json['summary'] as Map<String, dynamic>),
        transactions =
            (json['transactions'] as List).map((e) => WalletTransaction.fromJson(e as Map<String, dynamic>)).toList(),
        topups = (json['topups'] as List).map((e) => WalletTopup.fromJson(e as Map<String, dynamic>)).toList();
}
