import 'package:flutter/material.dart';

import '../models/provider_schedule.dart';
import '../services/booking_service.dart';

/// Under the date and time in the booking form: tells the customer whether
/// the time they picked can be booked, before they send the request. It only
/// informs — the server checks again when the booking is created, so a failed
/// or slow check never blocks anything. Shows nothing until both date and
/// time are chosen.
class SlotAvailabilityHint extends StatefulWidget {
  final String accessToken;
  final String serviceCategory;

  /// The chosen date and time, as Nepal wall-clock time; null until both are picked.
  final DateTime? when;

  const SlotAvailabilityHint({
    super.key,
    required this.accessToken,
    required this.serviceCategory,
    required this.when,
  });

  @override
  State<SlotAvailabilityHint> createState() => _SlotAvailabilityHintState();
}

class _SlotAvailabilityHintState extends State<SlotAvailabilityHint> {
  SlotAvailability? _result;
  bool _checking = false;
  int _requestId = 0; // ignores answers for a time the customer has since changed

  @override
  void initState() {
    super.initState();
    _check();
  }

  @override
  void didUpdateWidget(SlotAvailabilityHint old) {
    super.didUpdateWidget(old);
    if (old.when != widget.when) _check();
  }

  Future<void> _check() async {
    final when = widget.when;
    final requestId = ++_requestId;
    if (when == null) {
      setState(() {
        _result = null;
        _checking = false;
      });
      return;
    }
    setState(() => _checking = true);
    SlotAvailability? result;
    try {
      result = await BookingService.checkSlotAvailability(
        accessToken: widget.accessToken,
        serviceCategory: widget.serviceCategory,
        preferredDate: when,
      );
    } catch (_) {
      result = null; // couldn't check: say nothing, the server decides on submit
    }
    if (!mounted || requestId != _requestId) return;
    setState(() {
      _result = result;
      _checking = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (widget.when == null) return const SizedBox.shrink();
    if (_checking) {
      return const Padding(
        padding: EdgeInsets.only(top: 10),
        child: Row(
          children: [
            SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
            SizedBox(width: 8),
            Text('Checking availability...', style: TextStyle(fontSize: 13.5)),
          ],
        ),
      );
    }
    final result = _result;
    if (result == null) return const SizedBox.shrink();

    final ok = result.available;
    final color = ok ? Colors.green.shade700 : Colors.orange.shade800;
    final text = ok
        ? 'Professionals are available at this time.'
        : (result.message ?? 'Not available at this time.');
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(ok ? Icons.check_circle_outline_rounded : Icons.info_outline_rounded, size: 18, color: color),
          const SizedBox(width: 8),
          Expanded(child: Text(text, style: TextStyle(fontSize: 13.5, color: color, fontWeight: FontWeight.w700))),
        ],
      ),
    );
  }
}
