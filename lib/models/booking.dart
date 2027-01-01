import '../utils/nepal_time.dart';
import 'booking_change.dart';
import 'emergency_request.dart';
import 'service_job.dart';

class Booking {
  final String id;
  final String customerId;
  final String customerName;
  final String? customerPhone;
  final String? serviceCategory;

  /// The specific job booked under that category, e.g. "Fan Installation"
  /// under "Electrical". Null for a booking made at category level (a
  /// category with no jobs listed), or one made before jobs had prices.
  final String? jobTitle;

  /// What the job was priced at *when it was booked*, in NPR — a snapshot
  /// taken server-side, so it stays correct even if that job is repriced
  /// later. Null whenever [jobTitle] is null.
  final double? price;
  final PriceType? priceType;

  /// Server-formatted display string for [price], e.g. "Rs. 600" or
  /// "From Rs. 2,500".
  final String? priceLabel;
  final double extraCharges;
  final String? extraChargeNote;
  final double? totalAmount;
  final String paymentStatus; // unpaid | pending | paid | failed | cancelled | refunded
  final String? paymentReference;
  final String? paymentMethod; // esewa | cash (once paid)
  final String address;
  final double? latitude;
  final double? longitude;
  final String? problemDescription;
  final String? notes;
  final DateTime? preferredDate;

  /// [preferredDate] as Nepal (Asia/Kathmandu) wall-clock time. Use this, not
  /// [preferredDate], whenever the scheduled date or time is shown, so the
  /// customer and the provider always see the same value.
  DateTime? get preferredDateNepal => preferredDate == null ? null : toNepalTime(preferredDate!);
  final String status; // pending | accepted | rejected | on_the_way | arrived | completed | cancelled
  final DateTime createdAt;
  final DateTime updatedAt;

  /// The provider's own live position while navigating to the customer.
  /// Both null before the provider taps "I'm on my way" and again once
  /// the job is marked completed — see [providerLatitude].
  final double? providerLatitude;
  final double? providerLongitude;
  final DateTime? providerLocationUpdatedAt;

  final int? ratingStars; // 1-5 once the customer has rated the service for this booking, else null
  final String? ratingComment;
  final DateTime? ratedAt;

  /// Set once the booking is cancelled: why, by whom ('customer' or
  /// 'provider') and when.
  final String? cancellationReason;
  final String? cancelledBy;
  final DateTime? cancelledAt;

  /// The reschedule / cancellation request waiting for an answer, if any.
  final BookingChangeRequest? pendingRequest;

  /// For a booking that began as an emergency request: who accepted it.
  final AssignedProvider? emergencyProvider;
  final bool isEmergency;

  Booking({
    required this.id,
    required this.customerId,
    required this.customerName,
    required this.address,
    required this.status,
    required this.createdAt,
    required this.updatedAt,
    this.customerPhone,
    this.serviceCategory,
    this.jobTitle,
    this.price,
    this.priceType,
    this.priceLabel,
    this.extraCharges = 0,
    this.extraChargeNote,
    this.totalAmount,
    this.paymentStatus = 'unpaid',
    this.paymentReference,
    this.paymentMethod,
    this.latitude,
    this.longitude,
    this.problemDescription,
    this.notes,
    this.preferredDate,
    this.providerLatitude,
    this.providerLongitude,
    this.providerLocationUpdatedAt,
    this.ratingStars,
    this.ratingComment,
    this.ratedAt,
    this.cancellationReason,
    this.cancelledBy,
    this.cancelledAt,
    this.pendingRequest,
    this.emergencyProvider,
    this.isEmergency = false,
  });

  /// True when this booking has a price to display.
  bool get hasPrice => priceLabel != null;

  /// Whether the Payment Summary should be shown at all. Payment information
  /// is only relevant for bookings that can still be (or have been) paid, so
  /// it is hidden completely for cancelled and rejected bookings.
  bool get showPaymentSummary => hasPrice && status != 'cancelled' && status != 'rejected';

  /// Whether the provider may still set/update additional charges: any time
  /// from acceptance until the booking is paid (not only after arriving).
  bool get canEditExtraCharges => isEmergency
      ? status == 'arrived' && paymentStatus != 'paid'
      : (status == 'accepted' || status == 'on_the_way' || status == 'arrived') && paymentStatus != 'paid';

  /// What to headline the booking with: the specific job where there is
  /// one, otherwise the service category.
  String get displayTitle => jobTitle ?? serviceCategory ?? 'Service';

  /// True once this booking has been marked completed and the customer
  /// hasn't rated it yet — i.e. the "Rate" button should show.
  bool get canBeRated => status == 'completed' && ratingStars == null;

  /// True while a reschedule or cancellation request is waiting for an answer.
  bool get hasPendingRequest => pendingRequest != null;

  /// The scheduled date and time as a Nepal wall-clock value, used by both
  /// Schedule views.
  DateTime? get scheduledAt {
    final d = preferredDateNepal;
    if (d == null) return null;
    return DateTime.utc(d.year, d.month, d.day, d.hour, d.minute);
  }

  factory Booking.fromJson(Map<String, dynamic> json) {
    return Booking(
      id: json['id'].toString(),
      customerId: json['customer_id'].toString(),
      customerName: json['customer_name'] as String,
      customerPhone: json['customer_phone'] as String?,
      serviceCategory: json['service_category'] as String?,
      jobTitle: json['job_title'] as String?,
      price: (json['price'] as num?)?.toDouble(),
      priceType: json['price_type'] != null
          ? PriceType.fromJson(json['price_type'] as String)
          : null,
      priceLabel: json['price_label'] as String?,
      extraCharges: (json['extra_charges'] as num?)?.toDouble() ?? 0,
      extraChargeNote: json['extra_charge_note'] as String?,
      totalAmount: (json['total_amount'] as num?)?.toDouble(),
      paymentStatus: json['payment_status'] as String? ?? 'unpaid',
      paymentReference: json['payment_reference'] as String?,
      paymentMethod: json['payment_method'] as String?,
      address: json['address'] as String,
      latitude: (json['latitude'] as num?)?.toDouble(),
      longitude: (json['longitude'] as num?)?.toDouble(),
      problemDescription: json['problem_description'] as String?,
      notes: json['notes'] as String?,
      preferredDate: json['preferred_date'] != null ? DateTime.parse(json['preferred_date'] as String) : null,
      status: json['status'] as String,
      createdAt: DateTime.parse(json['created_at'] as String),
      updatedAt: DateTime.parse(json['updated_at'] as String),
      providerLatitude: (json['provider_latitude'] as num?)?.toDouble(),
      providerLongitude: (json['provider_longitude'] as num?)?.toDouble(),
      providerLocationUpdatedAt: json['provider_location_updated_at'] != null
          ? DateTime.parse(json['provider_location_updated_at'] as String)
          : null,
      ratingStars: json['rating_stars'] as int?,
      ratingComment: json['rating_comment'] as String?,
      ratedAt: json['rated_at'] != null ? DateTime.parse(json['rated_at'] as String) : null,
      cancellationReason: json['cancellation_reason'] as String?,
      cancelledBy: json['cancelled_by'] as String?,
      cancelledAt: json['cancelled_at'] != null ? DateTime.parse(json['cancelled_at'] as String) : null,
      pendingRequest: json['pending_request'] != null
          ? BookingChangeRequest.fromJson(json['pending_request'] as Map<String, dynamic>)
          : null,
      isEmergency: json['is_emergency'] as bool? ?? (json['emergency_provider'] != null),
      emergencyProvider: json['emergency_provider'] != null
          ? AssignedProvider.fromJson(json['emergency_provider'] as Map<String, dynamic>)
          : null,
    );
  }
}