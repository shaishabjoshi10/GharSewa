/// What the Earnings screen shows, as worked out by the server. Every money
/// value arrives already formatted (e.g. "Rs. 1,600"); the app does no money
/// arithmetic of its own.
class EarningTransaction {
  final String id;
  final String serviceName;
  final DateTime earnedAt;
  final String amountPaidLabel;
  final String platformFeeLabel;
  final String netEarningLabel;
  final String paymentStatus;
  final String? paymentMethod;

  const EarningTransaction({
    required this.id,
    required this.serviceName,
    required this.earnedAt,
    required this.amountPaidLabel,
    required this.platformFeeLabel,
    required this.netEarningLabel,
    required this.paymentStatus,
    this.paymentMethod,
  });

  factory EarningTransaction.fromJson(Map<String, dynamic> json) {
    return EarningTransaction(
      id: json['id'] as String,
      serviceName: json['service_name'] as String,
      earnedAt: DateTime.parse(json['earned_at'] as String),
      amountPaidLabel: json['amount_paid_label'] as String,
      platformFeeLabel: json['platform_fee_label'] as String,
      netEarningLabel: json['net_earning_label'] as String,
      paymentStatus: json['payment_status'] as String,
      paymentMethod: json['payment_method'] as String?,
    );
  }
}

class EarningsDetails {
  final String totalEarningsLabel;
  final String platformCommissionLabel;
  final String commissionRateLabel;
  final String todayLabel;
  final String weekLabel;
  final String monthLabel;
  final List<EarningTransaction> recent;

  const EarningsDetails({
    required this.totalEarningsLabel,
    required this.platformCommissionLabel,
    required this.commissionRateLabel,
    required this.todayLabel,
    required this.weekLabel,
    required this.monthLabel,
    required this.recent,
  });

  factory EarningsDetails.fromJson(Map<String, dynamic> json) {
    return EarningsDetails(
      totalEarningsLabel: json['total_earnings_label'] as String,
      platformCommissionLabel: json['platform_commission_label'] as String,
      commissionRateLabel: json['commission_rate_label'] as String,
      todayLabel: json['today_label'] as String,
      weekLabel: json['week_label'] as String,
      monthLabel: json['month_label'] as String,
      recent: (json['recent'] as List<dynamic>)
          .map((e) => EarningTransaction.fromJson(e as Map<String, dynamic>))
          .toList(),
    );
  }
}
