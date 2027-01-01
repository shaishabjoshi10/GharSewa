class CustomerProfile {
  final String id;
  final String userId;
  final String name;
  final String? address;
  final double? latitude;
  final double? longitude;
  final String? profilePictureUrl;
  final String? email;
  final String? phone;
  final DateTime? dateOfBirth;

  /// 'male', 'female', 'other', or null if not chosen.
  final String? gender;

  CustomerProfile({
    required this.id,
    required this.userId,
    required this.name,
    this.address,
    this.latitude,
    this.longitude,
    this.profilePictureUrl,
    this.email,
    this.phone,
    this.dateOfBirth,
    this.gender,
  });

  factory CustomerProfile.fromJson(Map<String, dynamic> json) {
    return CustomerProfile(
      id: json['id'].toString(),
      userId: json['user_id'].toString(),
      name: json['name'] as String,
      address: json['address'] as String?,
      latitude: (json['latitude'] as num?)?.toDouble(),
      longitude: (json['longitude'] as num?)?.toDouble(),
      profilePictureUrl: json['profile_picture_url'] as String?,
      email: json['email'] as String?,
      phone: json['phone'] as String?,
      dateOfBirth: DateTime.tryParse(json['date_of_birth'] as String? ?? ''),
      gender: json['gender'] as String?,
    );
  }
}