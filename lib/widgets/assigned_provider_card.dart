import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../main.dart';
import '../models/emergency_request.dart';
import '../services/api_config.dart';

/// Who is coming for an emergency request: shown once a provider accepts, on
/// the request screen and again on the booking's details.
class AssignedProviderCard extends StatelessWidget {
  final AssignedProvider provider;

  const AssignedProviderCard({super.key, required this.provider});

  @override
  Widget build(BuildContext context) {
    final picture = provider.profilePictureUrl;
    final phone = provider.phone;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: kLightGreenBg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: kPrimaryGreen.withValues(alpha: 0.25)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              CircleAvatar(
                radius: 28,
                backgroundColor: Colors.white,
                backgroundImage: picture != null && picture.isNotEmpty
                    ? NetworkImage(picture.startsWith('http') ? picture : '$apiBaseUrl$picture')
                    : null,
                child: picture == null || picture.isEmpty
                    ? const Icon(Icons.person_rounded, color: kPrimaryGreen, size: 30)
                    : null,
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(provider.name,
                        style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: kDarkText)),
                    const SizedBox(height: 2),
                    Text(
                      [
                        if (provider.experience != null) '${provider.experience} experience',
                        if (provider.distanceKm != null) '${provider.distanceKm!.toStringAsFixed(1)} km away',
                      ].join(' · '),
                      style: TextStyle(fontSize: 13.5, color: Colors.grey.shade800),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (phone != null && phone.isNotEmpty) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                const Icon(Icons.phone_rounded, size: 18, color: kPrimaryGreen),
                const SizedBox(width: 8),
                Expanded(
                  child: SelectableText(phone,
                      style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: kDarkText)),
                ),
                TextButton.icon(
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: phone));
                    ScaffoldMessenger.of(context)
                        .showSnackBar(const SnackBar(content: Text('Phone number copied')));
                  },
                  icon: const Icon(Icons.copy_rounded, size: 16),
                  label: const Text('Copy'),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
