/// The provider who accepted an emergency request, as shown to the customer.
class AssignedProvider {
  final String name;
  final String? phone;
  final String? experience;
  final String? profilePictureUrl;
  final double? distanceKm;

  const AssignedProvider({
    required this.name,
    this.phone,
    this.experience,
    this.profilePictureUrl,
    this.distanceKm,
  });

  factory AssignedProvider.fromJson(Map<String, dynamic> json) {
    return AssignedProvider(
      name: json['name'] as String,
      phone: json['phone'] as String?,
      experience: json['experience'] as String?,
      profilePictureUrl: json['profile_picture_url'] as String?,
      distanceKm: (json['distance_km'] as num?)?.toDouble(),
    );
  }
}

/// The customer's emergency request. [status] is open, accepted, cancelled,
/// expired or unfilled (every nearby provider declined).
class EmergencyRequest {
  final String id;
  final String status;
  final String serviceCategory;
  final String? jobTitle;
  final String address;
  final String problemDescription;
  final String? notes;
  final double minimumVisitCharge;
  final int secondsRemaining;
  final String? bookingId;
  final AssignedProvider? assignedProvider;
  final int? providersNotified;

  const EmergencyRequest({
    required this.id,
    required this.status,
    required this.serviceCategory,
    required this.address,
    required this.problemDescription,
    this.notes,
    required this.minimumVisitCharge,
    required this.secondsRemaining,
    this.jobTitle,
    this.bookingId,
    this.assignedProvider,
    this.providersNotified,
  });


  factory EmergencyRequest.fromJson(Map<String, dynamic> json) {
    return EmergencyRequest(
      id: json['id'].toString(),
      status: json['status'] as String,
      serviceCategory: json['service_category'] as String,
      jobTitle: json['job_title'] as String?,
      address: json['address'] as String,
      problemDescription: json['problem_description'] as String? ?? '',
      notes: json['notes'] as String?,
      minimumVisitCharge: (json['minimum_visit_charge'] as num?)?.toDouble() ?? 0,
      secondsRemaining: json['seconds_remaining'] as int? ?? 0,
      bookingId: json['booking_id']?.toString(),
      assignedProvider: json['assigned_provider'] != null
          ? AssignedProvider.fromJson(json['assigned_provider'] as Map<String, dynamic>)
          : null,
      providersNotified: json['providers_notified'] as int?,
    );
  }
}

/// An open emergency request offered to a provider. It carries no customer
/// name or phone; those come with the booking once the provider accepts.
class IncomingEmergency {
  final String id;
  final String customerName;
  final String? customerPhone;
  final String? notes;
  final DateTime createdAt;
  final String serviceCategory;
  final String? jobTitle;
  final String address;
  final double? latitude;
  final double? longitude;
  final double minimumVisitCharge;
  final String problemDescription;
  final double distanceKm;
  final int secondsRemaining;

  const IncomingEmergency({
    required this.id,
    required this.customerName,
    this.customerPhone,
    this.notes,
    required this.createdAt,
    required this.serviceCategory,
    required this.address,
    this.latitude,
    this.longitude,
    required this.minimumVisitCharge,
    required this.problemDescription,
    required this.distanceKm,
    required this.secondsRemaining,
    this.jobTitle,
  });

  String get title => jobTitle ?? serviceCategory;

  factory IncomingEmergency.fromJson(Map<String, dynamic> json) {
    return IncomingEmergency(
      id: json['id'].toString(),
      customerName: json['customer_name'] as String? ?? 'Customer',
      customerPhone: json['customer_phone'] as String?,
      notes: json['notes'] as String?,
      createdAt: DateTime.parse(json['created_at'] as String),
      serviceCategory: json['service_category'] as String,
      jobTitle: json['job_title'] as String?,
      address: json['address'] as String,
      latitude: (json['latitude'] as num?)?.toDouble(),
      longitude: (json['longitude'] as num?)?.toDouble(),
      minimumVisitCharge: (json['minimum_visit_charge'] as num?)?.toDouble() ?? 0,
      problemDescription: json['problem_description'] as String,
      distanceKm: (json['distance_km'] as num).toDouble(),
      secondsRemaining: json['seconds_remaining'] as int? ?? 0,
    );
  }
}