import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';

import '../main.dart';
import '../models/emergency_provider.dart';
import '../models/emergency_request.dart';
import '../services/emergency_request_service.dart';
import '../utils/device_location.dart';
import '../widgets/assigned_provider_card.dart';
import 'location_picker.dart';
import 'my_bookings.dart';

/// Emergency service. The customer describes the problem and sends it; every
/// nearby available provider is notified, and the first to accept is assigned.
/// Nobody is picked from a list.
class EmergencyRequestPage extends StatefulWidget {
  final String accessToken;

  const EmergencyRequestPage({super.key, required this.accessToken});

  @override
  State<EmergencyRequestPage> createState() => _EmergencyRequestPageState();
}

class _EmergencyRequestPageState extends State<EmergencyRequestPage> {
  final _formKey = GlobalKey<FormState>();
  final _problem = TextEditingController();
  final _notes = TextEditingController();

  String _category = kEmergencyCategories.first;
  PickedLocation? _location;
  String? _locationError;
  bool _locating = false;
  double? _minimumVisitCharge;
  bool _loadingMinimumCharge = true;

  bool _checking = true; // looking for a request that is already open
  bool _submitting = false;
  String? _error;

  EmergencyRequest? _request;
  Timer? _poll;
  Timer? _tick;
  int _secondsLeft = 0;

  @override
  void initState() {
    super.initState();
    _resumeOpenRequest();
    _detectLocation();
    _loadMinimumVisitCharge();
  }

  @override
  void dispose() {
    _poll?.cancel();
    _tick?.cancel();
    _problem.dispose();
    _notes.dispose();
    super.dispose();
  }

  /// Reopening the screen while a request is still out goes straight back to waiting.
  Future<void> _resumeOpenRequest() async {
    try {
      final open = await EmergencyRequestService.getActive(widget.accessToken);
      if (!mounted) return;
      if (open != null) {
        _track(open);
      } else if (await EmergencyRequestService.hasActiveBooking(widget.accessToken)) {
        if (!mounted) return;
        await _showBlocked();
        if (mounted) Navigator.pop(context);
        return;
      }
    } catch (_) {
      // Fall through to the form; the server refuses a second open request anyway.
    }
    if (mounted) setState(() => _checking = false);
  }

  Future<void> _showBlocked() => showDialog<void>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text('Active Emergency Booking'),
      content: const Text('You cannot request another emergency service without the previous service being completed.'),
      actions: [TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('OK'))],
    ),
  );

  Future<void> _loadMinimumVisitCharge() async {
    try {
      final charge = await EmergencyRequestService.getMinimumVisitCharge(widget.accessToken);
      if (!mounted) return;
      setState(() {
        _minimumVisitCharge = charge;
        _loadingMinimumCharge = false;
        _error = null;
      });
    } on EmergencyRequestException catch (e) {
      if (!mounted) return;
      setState(() {
        _minimumVisitCharge = null;
        _loadingMinimumCharge = false;
        _error = 'Could not load the emergency minimum charge. Please try again. ($e)';
      });
    }
  }

  // ── Location ──

  Future<void> _detectLocation() async {
    setState(() {
      _locating = true;
      _locationError = null;
    });
    try {
      final position = await DeviceLocation.getBest();
      final address = await _reverseGeocode(position.latitude, position.longitude);
      if (!mounted) return;
      setState(() => _location = PickedLocation(
        latitude: position.latitude,
        longitude: position.longitude,
        address: address,
      ));
    } on DeviceLocationException catch (e) {
      if (mounted) setState(() => _locationError = e.message);
    } catch (_) {
      if (mounted) setState(() => _locationError = 'Could not find your location.');
    } finally {
      if (mounted) setState(() => _locating = false);
    }
  }

  Future<String> _reverseGeocode(double lat, double lon) async {
    try {
      final uri = Uri.parse('https://nominatim.openstreetmap.org/reverse'
          '?format=json&lat=$lat&lon=$lon&zoom=18&addressdetails=0');
      final response =
      await http.get(uri, headers: {'User-Agent': 'GharSewaApp/1.0'}).timeout(const Duration(seconds: 8));
      if (response.statusCode == 200) {
        final name = (jsonDecode(response.body) as Map<String, dynamic>)['display_name'] as String?;
        if (name != null && name.trim().isNotEmpty) return name;
      }
    } catch (_) {
      // fall back to coordinates
    }
    return '${lat.toStringAsFixed(5)}, ${lon.toStringAsFixed(5)}';
  }

  Future<void> _changeLocation() async {
    final here = _location;
    final picked = await Navigator.push<PickedLocation>(
      context,
      MaterialPageRoute(
        builder: (_) => LocationPickerPage(
          initialLocation: here == null ? null : LatLng(here.latitude, here.longitude),
        ),
      ),
    );
    if (picked != null && mounted) setState(() => _location = picked);
  }

  // ── Sending and tracking ──

  Future<void> _send() async {
    if (_submitting) return;
    // Fast client-side guard for a better message; the backend independently
    // enforces this rule to cover races, retries, and multiple devices.
    try {
      final active = await EmergencyRequestService.getActive(widget.accessToken);
      if (!mounted) return;
      if (active != null) {
        _track(active);
        setState(() => _error = 'You already have an active emergency booking. You can send another request after your provider marks it completed.');
        return;
      }
      if (await EmergencyRequestService.hasActiveBooking(widget.accessToken)) {
        if (mounted) await _showBlocked();
        return;
      }
    } on EmergencyRequestException catch (e) {
      if (mounted) setState(() => _error = e.message);
      return;
    }
    if (_minimumVisitCharge == null) {
      setState(() => _error = 'The minimum emergency charge is not available yet. Please retry.');
      await _loadMinimumVisitCharge();
      return;
    }
    if (!_formKey.currentState!.validate()) return;
    final location = _location;
    if (location == null) {
      setState(() => _error = 'We need your location to find providers near you.');
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      final request = await EmergencyRequestService.create(
        accessToken: widget.accessToken,
        serviceCategory: _category,
        jobTitle: null,
        address: location.address,
        latitude: location.latitude,
        longitude: location.longitude,
        problemDescription: _problem.text.trim(),
        notes: _notes.text.trim(),
      );
      if (mounted) _track(request);
    } on EmergencyRequestException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  void _track(EmergencyRequest request) {
    _poll?.cancel();
    _tick?.cancel();
    setState(() {
      _request = request;
      _secondsLeft = request.secondsRemaining;
    });
    if (request.status == 'open') {
      _tick = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted && _secondsLeft > 0) setState(() => _secondsLeft--);
      });
    }
    // Keep polling accepted emergency bookings too. The backend reports
    // status=completed once the provider completes the linked booking.
    if (request.status == 'open' || request.status == 'accepted') {
      _poll = Timer.periodic(const Duration(seconds: 4), (_) => _refresh());
    }
  }

  Future<void> _refresh() async {
    final current = _request;
    if (current == null) return;
    try {
      final latest = await EmergencyRequestService.get(widget.accessToken, current.id);
      if (!mounted) return;
      if (latest.status != current.status) {
        _track(latest);
      } else {
        setState(() {
          _request = latest;
          _secondsLeft = latest.secondsRemaining;
        });
      }
    } catch (_) {
      // Try again on the next poll.
    }
  }

  Future<void> _cancel() async {
    final current = _request;
    if (current == null) return;
    try {
      _track(await EmergencyRequestService.cancel(widget.accessToken, current.id));
    } on EmergencyRequestException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
      _refresh(); // most likely someone accepted just now
    }
  }

  void _startOver() {
    _poll?.cancel();
    _tick?.cancel();
    setState(() {
      _request = null;
      _error = null;
    });
  }

  // ── UI ──

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF7F9F8),
      appBar: AppBar(
        title: const Text('Emergency Service'),
        backgroundColor: Colors.white,
        foregroundColor: kDarkText,
        elevation: 0,
      ),
      body: SafeArea(
        child: _checking
            ? const Center(child: CircularProgressIndicator(color: kPrimaryGreen))
            : _request == null
            ? _form()
            : _status(_request!),
      ),
    );
  }

  Widget _form() {
    return Form(
      key: _formKey,
      child: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(color: Colors.red.shade50, borderRadius: BorderRadius.circular(14)),
            child: Row(
              children: [
                Icon(Icons.emergency_rounded, color: Colors.red.shade700),
                const SizedBox(width: 10),
                const Expanded(
                  child: Text(
                    'We notify every available provider near you. The first to accept is assigned to you.',
                    style: TextStyle(fontSize: 14, color: kDarkText),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),
          const Text('What do you need?', style: TextStyle(fontWeight: FontWeight.w700, color: kDarkText)),
          const SizedBox(height: 8),
          Wrap(
            spacing: 10,
            children: [
              for (final name in kEmergencyCategories)
                ChoiceChip(
                  label: Text(name),
                  selected: _category == name,
                  selectedColor: kLightGreenBg,
                  onSelected: (_) => setState(() {
                    _category = name;
                  }),
                ),
            ],
          ),
          const SizedBox(height: 18),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: kLightGreenBg,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: kPrimaryGreen.withValues(alpha: 0.25)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Minimum emergency visit charge',
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: kDarkText),
                ),
                const SizedBox(height: 4),
                Text(
                  _loadingMinimumCharge
                      ? 'Loading...'
                      : _minimumVisitCharge == null
                      ? 'Unavailable'
                      : 'Rs. ${_minimumVisitCharge!.toStringAsFixed(2)}',
                  style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w800, color: kDarkText),
                ),
                const SizedBox(height: 4),
                Text(
                  'This is the minimum call-out charge. Any additional expenses are added by the provider after the work is completed.',
                  style: TextStyle(fontSize: 13, color: Colors.grey.shade800),
                ),
                if (!_loadingMinimumCharge && _minimumVisitCharge == null)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton(
                      onPressed: _loadMinimumVisitCharge,
                      child: const Text('Retry loading price'),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 20),
          const Text('Your location', style: TextStyle(fontWeight: FontWeight.w700, color: kDarkText)),
          const SizedBox(height: 8),
          _locationTile(),
          const SizedBox(height: 20),
          const Text('Problem description *', style: TextStyle(fontWeight: FontWeight.w700, color: kDarkText)),
          const SizedBox(height: 8),
          TextFormField(
            controller: _problem,
            maxLines: 3,
            autovalidateMode: AutovalidateMode.onUserInteraction,
            decoration: _decoration('e.g. Pipe burst in the kitchen'),
            validator: (value) {
              final text = value?.trim() ?? '';
              if (text.isEmpty) return 'Please describe the problem';
              if (text.length < 10) return 'Please add a few more details (at least 10 characters)';
              return null;
            },
          ),
          const SizedBox(height: 16),
          TextFormField(
            controller: _notes,
            maxLines: 2,
            decoration: _decoration('Anything else the provider should know (optional)'),
          ),
          if (_error != null) ...[
            const SizedBox(height: 16),
            Text(_error!, style: TextStyle(color: Colors.red.shade700, fontSize: 14)),
          ],
          const SizedBox(height: 24),
          FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: Colors.red.shade700,
              padding: const EdgeInsets.symmetric(vertical: 16),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
            ),
            onPressed: (_submitting || _loadingMinimumCharge || _minimumVisitCharge == null) ? null : _send,
            icon: _submitting
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                : const Icon(Icons.emergency_rounded),
            label: const Text('Request emergency help'),
          ),
        ],
      ),
    );
  }

  InputDecoration _decoration(String hint) => InputDecoration(
    hintText: hint,
    filled: true,
    fillColor: Colors.white,
    border: OutlineInputBorder(
      borderRadius: BorderRadius.circular(14),
      borderSide: BorderSide(color: Colors.grey.shade300),
    ),
  );

  Widget _locationTile() {
    final location = _location;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.grey.shade300),
      ),
      child: Row(
        children: [
          const Icon(Icons.my_location_rounded, color: kPrimaryGreen),
          const SizedBox(width: 10),
          Expanded(
            child: _locating
                ? const Text('Finding your location...')
                : location != null
                ? Text(location.address, maxLines: 3, overflow: TextOverflow.ellipsis)
                : Text(_locationError ?? 'Location not set', style: TextStyle(color: Colors.red.shade700)),
          ),
          TextButton(
            onPressed: _locating ? null : (location == null ? _detectLocation : _changeLocation),
            child: Text(location == null ? 'Retry' : 'Change'),
          ),
        ],
      ),
    );
  }

  Widget _status(EmergencyRequest request) {
    switch (request.status) {
      case 'open':
        return _waiting(request);
      case 'accepted':
        return _accepted(request);
      default:
        return _closed(request);
    }
  }

  Widget _waiting(EmergencyRequest request) {
    final minutes = _secondsLeft ~/ 60;
    final seconds = (_secondsLeft % 60).toString().padLeft(2, '0');
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        const SizedBox(height: 12),
        const Center(
          child: SizedBox(
            width: 56,
            height: 56,
            child: CircularProgressIndicator(color: kPrimaryGreen, strokeWidth: 4),
          ),
        ),
        const SizedBox(height: 20),
        Text(
          'Contacting nearby ${request.serviceCategory.toLowerCase()} providers',
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: kDarkText),
        ),
        const SizedBox(height: 8),
        Text(
          request.providersNotified != null
              ? '${request.providersNotified} notified. Waiting for the first to accept.'
              : 'Waiting for the first provider to accept.',
          textAlign: TextAlign.center,
          style: TextStyle(color: Colors.grey.shade800),
        ),
        const SizedBox(height: 8),
        Text(
          'Closes in $minutes:$seconds',
          textAlign: TextAlign.center,
          style: TextStyle(color: Colors.grey.shade700, fontSize: 14),
        ),
        const SizedBox(height: 16),
        _requestDetailsCard(request),
        const SizedBox(height: 16),
        OutlinedButton(
          onPressed: _cancel,
          child: const Text('Cancel request'),
        ),
      ],
    );
  }

  Widget _requestDetailsCard(EmergencyRequest request) {
    Widget detail(String label, String value, IconData icon) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 14),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, size: 19, color: kPrimaryGreen),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label, style: TextStyle(fontSize: 13, color: Colors.grey.shade700)),
                  const SizedBox(height: 3),
                  Text(value, style: const TextStyle(fontSize: 14, color: kDarkText)),
                ],
              ),
            ),
          ],
        ),
      );
    }

    return Card(
      elevation: 0,
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: Colors.grey.shade200),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Your emergency request',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: kDarkText)),
            const SizedBox(height: 16),
            detail('Service', request.jobTitle ?? request.serviceCategory, Icons.build_outlined),
            detail('Address', request.address, Icons.location_on_outlined),
            detail('Problem description', request.problemDescription, Icons.description_outlined),
            if (request.notes != null && request.notes!.trim().isNotEmpty)
              detail('Additional notes', request.notes!.trim(), Icons.notes_outlined),
            const Divider(height: 8),
            const SizedBox(height: 10),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Expanded(
                  child: Text('Minimum visit charge',
                      style: TextStyle(fontWeight: FontWeight.w700, color: kDarkText)),
                ),
                Text(
                  'Rs. ${request.minimumVisitCharge.toStringAsFixed(2)}',
                  style: const TextStyle(fontWeight: FontWeight.w700, color: kDarkText),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _accepted(EmergencyRequest request) {
    final provider = request.assignedProvider;
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        const Icon(Icons.check_circle_rounded, color: kPrimaryGreen, size: 56),
        const SizedBox(height: 12),
        const Text('A provider is on it',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: kDarkText)),
        const SizedBox(height: 4),
        Text('Your ${request.jobTitle ?? request.serviceCategory} request was accepted.',
            textAlign: TextAlign.center, style: TextStyle(color: Colors.grey.shade800)),
        const SizedBox(height: 16),
        _requestDetailsCard(request),
        const SizedBox(height: 8),
        const Text('After the work, the provider enters one combined amount for all extra expenses. The final total is minimum visit charge + additional expenses.',
            textAlign: TextAlign.center, style: TextStyle(fontSize: 13, color: Colors.black87)),
        const SizedBox(height: 12),
        if (provider != null) AssignedProviderCard(provider: provider),
        const SizedBox(height: 20),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: kPrimaryGreen,
            padding: const EdgeInsets.symmetric(vertical: 16),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          ),
          onPressed: () => Navigator.pushReplacement(
            context,
            MaterialPageRoute(builder: (_) => MyBookingsPage(accessToken: widget.accessToken)),
          ),
          child: const Text('View booking'),
        ),
      ],
    );
  }

  Widget _closed(EmergencyRequest request) {
    final message = switch (request.status) {
      'completed' => 'Your previous emergency booking has been completed. You can now send a new emergency request.',
      'cancelled' => 'Your request was cancelled.',
      'expired' => 'No provider accepted in time.',
      _ => 'Nearby providers could not take your request.',
    };
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.info_outline_rounded, color: Colors.orange.shade800, size: 52),
            const SizedBox(height: 16),
            Text(message,
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: kDarkText)),
            const SizedBox(height: 24),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: kPrimaryGreen),
              onPressed: _startOver,
              child: const Text('Try again'),
            ),
          ],
        ),
      ),
    );
  }
}