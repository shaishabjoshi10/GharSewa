import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../main.dart';
import '../models/emergency_request.dart';
import '../services/emergency_request_service.dart';
import 'booking_detail_widgets.dart';

/// Full request review shown before a provider chooses to accept or reject.
class IncomingEmergencyDetailsPage extends StatefulWidget {
  final String accessToken;
  final IncomingEmergency request;
  final bool canAccept;

  const IncomingEmergencyDetailsPage({
    super.key,
    required this.accessToken,
    required this.request,
    this.canAccept = true,
  });

  @override
  State<IncomingEmergencyDetailsPage> createState() => _IncomingEmergencyDetailsPageState();
}

class _IncomingEmergencyDetailsPageState extends State<IncomingEmergencyDetailsPage> {
  bool _busy = false;

  Future<void> _respond({required bool accept}) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      if (accept) {
        await EmergencyRequestService.accept(widget.accessToken, widget.request.id);
      } else {
        await EmergencyRequestService.reject(widget.accessToken, widget.request.id);
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(accept ? 'Emergency accepted. The customer has been notified.' : 'Emergency request rejected.'),
      ));
      Navigator.pop(context, accept);
    } on EmergencyRequestException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.message), backgroundColor: Colors.red.shade600),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Uses the customer's coordinates. If the server sent none, looks the
  /// address up instead and labels the pin as approximate.
  Future<void> _openMap() async {
    final r = widget.request;
    var latitude = r.latitude;
    var longitude = r.longitude;
    var label = r.address;
    if (latitude == null || longitude == null) {
      try {
        final response = await http.get(
          Uri.https('nominatim.openstreetmap.org', '/search', {'q': r.address, 'format': 'json', 'limit': '1'}),
          headers: {'User-Agent': 'GharSewaApp/1.0'},
        ).timeout(const Duration(seconds: 8));
        final first = (jsonDecode(response.body) as List<dynamic>).first as Map<String, dynamic>;
        latitude = double.parse(first['lat'] as String);
        longitude = double.parse(first['lon'] as String);
        label = 'Approximate location: ${r.address}';
      } catch (_) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not find this address on the map.')),
        );
        return;
      }
    }
    if (!mounted) return;
    showBookingLocationMap(context, address: label, latitude: latitude, longitude: longitude);
  }

  String _formatDate(DateTime value) {
    final local = value.toLocal();
    return '${local.day.toString().padLeft(2, '0')}/${local.month.toString().padLeft(2, '0')}/${local.year}  '
        '${TimeOfDay.fromDateTime(local).format(context)}';
  }

  Widget _section(String title, IconData icon, List<Widget> children) => Container(
    width: double.infinity,
    padding: const EdgeInsets.all(16),
    margin: const EdgeInsets.only(bottom: 14),
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(16),
      border: Border.all(color: Colors.grey.shade200),
    ),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [Icon(icon, size: 18, color: kPrimaryGreen), const SizedBox(width: 8),
        Text(title.toUpperCase(), style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: Colors.grey.shade700, letterSpacing: .4))]),
      const SizedBox(height: 14),
      ...children,
    ]),
  );

  Widget _detail(String label, String value, {IconData? icon}) => Padding(
    padding: const EdgeInsets.only(bottom: 13),
    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (icon != null) ...[Icon(icon, size: 17, color: Colors.grey.shade600), const SizedBox(width: 9)],
      SizedBox(width: icon == null ? 0 : 0),
      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label, style: TextStyle(fontSize: 13, color: Colors.grey.shade700)),
        const SizedBox(height: 3),
        SelectableText(value, style: const TextStyle(fontSize: 14, color: kDarkText, fontWeight: FontWeight.w500)),
      ])),
    ]),
  );

  @override
  Widget build(BuildContext context) {
    final r = widget.request;
    return Scaffold(
      backgroundColor: const Color(0xFFF7F9F8),
      appBar: AppBar(title: const Text('Emergency Request Details'), backgroundColor: Colors.white),
      body: SafeArea(child: ListView(padding: const EdgeInsets.all(18), children: [
        Container(
          padding: const EdgeInsets.all(16),
          margin: const EdgeInsets.only(bottom: 14),
          decoration: BoxDecoration(color: Colors.red.shade50, borderRadius: BorderRadius.circular(16), border: Border.all(color: Colors.red.shade200)),
          child: Row(children: [Icon(Icons.emergency_rounded, color: Colors.red.shade700, size: 28), const SizedBox(width: 12),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(r.title, style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w800, color: kDarkText)),
              Text('${r.serviceCategory} · ${r.distanceKm.toStringAsFixed(1)} km away', style: TextStyle(color: Colors.grey.shade800)),
            ])),
          ]),
        ),
        _section('Customer Information', Icons.person_outline_rounded, [
          _detail('Customer name', r.customerName),
          if (r.customerPhone?.isNotEmpty == true) _detail('Phone', r.customerPhone!, icon: Icons.phone_outlined),
        ]),
        _section('Service Information', Icons.home_repair_service_outlined, [
          _detail('Service category', r.serviceCategory),
          _detail('Problem description', r.problemDescription, icon: Icons.report_problem_outlined),
          if (r.notes?.isNotEmpty == true) _detail('Additional notes', r.notes!, icon: Icons.notes_rounded),
        ]),
        _section('Location & Pricing', Icons.location_on_outlined, [
          _detail('Customer address', r.address, icon: Icons.location_on_outlined),
          Padding(
            padding: const EdgeInsets.only(bottom: 13),
            child: SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: _openMap,
                icon: const Icon(Icons.map_outlined),
                label: const Text('View Map'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: kPrimaryGreen,
                  padding: const EdgeInsets.symmetric(vertical: 12),
                ),
              ),
            ),
          ),
          _detail('Distance from you', '${r.distanceKm.toStringAsFixed(1)} km'),
          _detail('Minimum visit charge', 'Rs. ${r.minimumVisitCharge.toStringAsFixed(2)}'),
        ]),
        _section('Request Timing', Icons.access_time_rounded, [
          _detail('Requested on', _formatDate(r.createdAt)),
          _detail('Time remaining', '${(r.secondsRemaining ~/ 60)} min ${r.secondsRemaining % 60} sec'),
        ]),
        if (!widget.canAccept)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Text(
              'Your wallet has reached Rs. -500. Recharge until the balance is above Rs. -500 to accept this request.',
              style: TextStyle(color: Colors.red.shade700, fontWeight: FontWeight.w600),
            ),
          ),
        const SizedBox(height: 2),
        Row(children: [
          Expanded(child: OutlinedButton(
            onPressed: _busy ? null : () => _respond(accept: false),
            style: OutlinedButton.styleFrom(foregroundColor: Colors.red.shade700, padding: const EdgeInsets.symmetric(vertical: 15)),
            child: const Text('Reject Request'),
          )),
          const SizedBox(width: 12),
          Expanded(child: FilledButton(
            onPressed: (_busy || !widget.canAccept) ? null : () => _respond(accept: true),
            style: FilledButton.styleFrom(backgroundColor: kPrimaryGreen, padding: const EdgeInsets.symmetric(vertical: 15)),
            child: _busy ? const SizedBox(width: 19, height: 19, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white)) : const Text('Accept Request'),
          )),
        ]),
        const SizedBox(height: 18),
      ])),
    );
  }
}