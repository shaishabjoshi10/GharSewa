import 'dart:async';

import 'package:flutter/material.dart';

import '../main.dart';
import '../models/emergency_request.dart';
import '../services/emergency_request_service.dart';
import '../screens/incoming_emergency_details_page.dart';

/// Emergency requests waiting for this provider to accept or reject. It polls
/// every few seconds (the app has no push channel) and shows nothing when
/// there are none. Once a request is taken, by this provider or another, it
/// disappears from the list.
class IncomingEmergencyList extends StatefulWidget {
  final String accessToken;

  /// Called after this provider accepts, so the home screen can reload its bookings.
  final VoidCallback onAccepted;
  final bool canAccept;

  const IncomingEmergencyList({super.key, required this.accessToken, required this.onAccepted, this.canAccept = true});

  @override
  State<IncomingEmergencyList> createState() => _IncomingEmergencyListState();
}

class _IncomingEmergencyListState extends State<IncomingEmergencyList> {
  List<IncomingEmergency> _items = const [];
  Timer? _timer;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    _load();
    _timer = Timer.periodic(const Duration(seconds: 5), (_) => _load());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    if (_loading) return;
    _loading = true;
    try {
      final items = await EmergencyRequestService.incoming(widget.accessToken);
      if (mounted) setState(() => _items = items);
    } catch (_) {
      // Keep what is on screen; the next poll will try again.
    } finally {
      _loading = false;
    }
  }


  Future<void> _openDetails(IncomingEmergency item) async {
    final result = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => IncomingEmergencyDetailsPage(
          accessToken: widget.accessToken,
          request: item,
          canAccept: widget.canAccept,
        ),
      ),
    );
    if (!mounted) return;
    if (result == true) widget.onAccepted();
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    if (_items.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.emergency_rounded, color: Colors.red.shade700, size: 20),
              const SizedBox(width: 8),
              Text('Emergency Requests',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: Colors.red.shade700)),
            ],
          ),
          const SizedBox(height: 12),
          for (final item in _items) _card(item),
        ],
      ),
    );
  }

  Widget _card(IncomingEmergency item) {
    return InkWell(
      onTap: () => _openDetails(item),
      borderRadius: BorderRadius.circular(16),
      child: Container(
        width: double.infinity,
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: Colors.red.shade50,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: Colors.red.shade200),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(item.title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: kDarkText)),
            const SizedBox(height: 4),
            Text('${item.serviceCategory} · ${item.distanceKm.toStringAsFixed(1)} km away',
                style: TextStyle(fontSize: 13.5, color: Colors.grey.shade800)),
            const SizedBox(height: 6),
            Text('Minimum visit charge: Rs. ${item.minimumVisitCharge.toStringAsFixed(2)}',
                style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: kDarkText)),
            const SizedBox(height: 8),
            Text(item.problemDescription, maxLines: 2, overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 14, color: kDarkText)),
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerRight,
              child: Text('View Details  →', style: TextStyle(color: Colors.red.shade700, fontWeight: FontWeight.w700)),
            ),
          ],
        ),
      ),
    );
  }
}
