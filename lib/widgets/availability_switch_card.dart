import 'package:flutter/material.dart';

import '../main.dart';
import '../models/provider_profile.dart';
import '../services/provider_service.dart';

/// The provider's main Available / Unavailable switch. While Unavailable they
/// aren't assigned or offered any new booking; bookings they already hold are
/// not affected. It saves straight away through the existing profile update,
/// and is shared by the home screen and the availability page.
class AvailabilitySwitchCard extends StatefulWidget {
  final String accessToken;
  final bool available;

  /// Called with the saved profile once the server has confirmed the change.
  final ValueChanged<ProviderProfile> onUpdated;

  /// Optional extra row under the switch (the home screen puts working hours here).
  final Widget? footer;

  const AvailabilitySwitchCard({
    super.key,
    required this.accessToken,
    required this.available,
    required this.onUpdated,
    this.footer,
  });

  @override
  State<AvailabilitySwitchCard> createState() => _AvailabilitySwitchCardState();
}

class _AvailabilitySwitchCardState extends State<AvailabilitySwitchCard> {
  bool _saving = false;

  Future<void> _set(bool value) async {
    setState(() => _saving = true);
    try {
      final profile = await ProviderService.updateMyProfile(accessToken: widget.accessToken, availability: value);
      if (!mounted) return;
      widget.onUpdated(profile);
    } on ProviderServiceException catch (e) {
      _showError(e.message);
    } catch (_) {
      _showError('Could not update your availability. Please try again.');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _showError(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final available = widget.available;
    final color = available ? kPrimaryGreen : Colors.grey.shade700;
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: available ? kPrimaryGreen.withValues(alpha: 0.35) : Colors.grey.shade300),
      ),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
            child: Row(
              children: [
                Container(
                  width: 42,
                  height: 42,
                  decoration: BoxDecoration(
                    color: available ? kLightGreenBg : Colors.grey.shade200,
                    shape: BoxShape.circle,
                  ),
                  child: Icon(available ? Icons.event_available_rounded : Icons.event_busy_rounded, color: color),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        available ? 'Available for bookings' : 'Unavailable',
                        style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: color),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        available
                            ? 'Customers can book you.'
                            : 'You won\'t get new bookings until you switch back.',
                        style: TextStyle(fontSize: 13, color: Colors.grey.shade700),
                      ),
                    ],
                  ),
                ),
                if (_saving)
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 14),
                    child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
                  )
                else
                  Switch(value: available, activeThumbColor: kPrimaryGreen, onChanged: _set),
              ],
            ),
          ),
          if (widget.footer != null) ...[Divider(height: 1, color: Colors.grey.shade200), widget.footer!],
        ],
      ),
    );
  }
}
