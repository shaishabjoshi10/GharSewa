import 'package:flutter/material.dart';

import '../main.dart';
import '../models/booking.dart';
import '../models/booking_change.dart';
import '../models/provider_schedule.dart';
import '../services/booking_service.dart';
import '../utils/nepal_time.dart';
import 'booking_detail_widgets.dart';

// Shared by the customer's and the provider's booking screens: asking for a
// reason, picking a new time, showing a pending request and the booking's
// history. Who may do what is decided by the server; these only present it.

/// The times a booking can be made for (the same window the booking form
/// enforces): 8:00 AM to 5:00 PM.
const kBookingEarliestMinutes = 8 * 60;
const kBookingLatestMinutes = 17 * 60;

/// What every place that checks the window says when it isn't met.
const kBookingHoursMessage = 'Choose a time between 8:00 AM and 5:00 PM';

/// Whether a booking can be made for this time of day (both ends included).
/// The server enforces the same hours; this is only so the app can say so
/// before anything is sent.
bool isBookableTime(int hour, int minute) {
  final minutes = hour * 60 + minute;
  return minutes >= kBookingEarliestMinutes && minutes <= kBookingLatestMinutes;
}

/// The ways to say why a booking is being cancelled. Choosing "Other" asks for
/// the reason in words. The server stores the reason as plain text and doesn't
/// check it against these, so they're only wording to pick from.
const kOtherReason = 'Other';
const kCustomerCancelReasons = <String>['Changed my mind', 'Found another provider', 'Wrong booking', kOtherReason];
const kProviderCancelReasons = <String>[
  'Schedule conflict',
  'Unable to reach the location',
  'Personal emergency',
  kOtherReason,
];

const _kCustomer = 'customer';
const _kProvider = 'provider';

/// "2027-03-07 · 10:00 AM" for Nepal wall-clock [t].
String formatBookingDateTime(DateTime t) =>
    '${t.year}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}'
        ' · ${formatMinutes(t.hour * 60 + t.minute)}';

String _formatStamp(DateTime t) {
  const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  return '${t.day} ${months[t.month - 1]} ${t.year}, ${formatMinutes(t.hour * 60 + t.minute)}';
}

// ───────────────────────── Dialogs ─────────────────────────

/// Asks for a reason in a dialog and returns it trimmed, or null if the
/// person backed out.
///
/// With [options] the person picks one; only [kOtherReason] opens a text box,
/// and what they type is then the reason. Without them it is a plain text box
/// (used for optional notes). When [mandatory], the dialog won't close until
/// there is a reason (at least 3 characters, as the server requires).
Future<String?> showReasonDialog(
    BuildContext context, {
      required String title,
      required String message,
      required String hint,
      required String confirmLabel,
      List<String>? options,
      bool mandatory = true,
      bool destructive = true,
    }) {
  return showDialog<String>(
    context: context,
    builder: (_) => _ReasonDialog(
      title: title,
      message: message,
      hint: hint,
      confirmLabel: confirmLabel,
      options: options,
      mandatory: mandatory,
      destructive: destructive,
    ),
  );
}

class _ReasonDialog extends StatefulWidget {
  final String title;
  final String message;
  final String hint;
  final String confirmLabel;
  final List<String>? options;
  final bool mandatory;
  final bool destructive;

  const _ReasonDialog({
    required this.title,
    required this.message,
    required this.hint,
    required this.confirmLabel,
    required this.options,
    required this.mandatory,
    required this.destructive,
  });

  @override
  State<_ReasonDialog> createState() => _ReasonDialogState();
}

class _ReasonDialogState extends State<_ReasonDialog> {
  final _controller = TextEditingController();
  String? _selected;
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  /// The text box is shown for a plain reason, or once "Other" is chosen.
  bool get _showTextBox => widget.options == null || _selected == kOtherReason;

  void _submit() {
    final options = widget.options;
    if (options != null && _selected == null) {
      setState(() => _error = 'Please choose a reason.');
      return;
    }
    final text = _showTextBox ? _controller.text.trim() : _selected!;
    if (widget.mandatory && text.length < 3) {
      setState(() => _error = options == null ? 'Please give a reason.' : 'Please describe your reason.');
      return;
    }
    Navigator.pop(context, text);
  }

  void _select(String option) {
    setState(() {
      _selected = option;
      _error = null;
    });
  }

  Widget _option(String option) {
    final selected = _selected == option;
    return Semantics(
      inMutuallyExclusiveGroup: true,
      selected: selected,
      button: true,
      child: InkWell(
        onTap: () => _select(option),
        borderRadius: BorderRadius.circular(10),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
          child: Row(
            children: [
              Icon(
                selected ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                size: 22,
                color: selected ? kPrimaryGreen : Colors.grey.shade500,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  option,
                  style: TextStyle(fontSize: 14.5, fontWeight: selected ? FontWeight.w700 : FontWeight.w500),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.message, style: TextStyle(fontSize: 14, color: Colors.grey.shade800)),
            const SizedBox(height: 10),
            if (widget.options != null) ...widget.options!.map(_option),
            if (_showTextBox) ...[
              SizedBox(height: widget.options == null ? 4 : 8),
              TextField(
                controller: _controller,
                autofocus: widget.options != null,
                maxLines: 3,
                maxLength: 500,
                textCapitalization: TextCapitalization.sentences,
                decoration: InputDecoration(
                  hintText: widget.hint,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                ),
                onChanged: (_) {
                  if (_error != null) setState(() => _error = null);
                },
              ),
            ],
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(_error!, style: TextStyle(fontSize: 13.5, color: Colors.red.shade700)),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Back')),
        TextButton(
          onPressed: _submit,
          style: TextButton.styleFrom(foregroundColor: widget.destructive ? Colors.red.shade600 : kPrimaryGreen),
          child: Text(widget.confirmLabel),
        ),
      ],
    );
  }
}

/// What the customer chose when asking for a different time.
class RescheduleChoice {
  final DateTime when; // Nepal wall-clock time
  final String? reason;
  const RescheduleChoice(this.when, this.reason);
}

/// Lets the customer pick a new date and time (within the booking hours) and
/// optionally say why. Null if they back out.
Future<RescheduleChoice?> showRescheduleDialog(BuildContext context, {required DateTime current}) {
  return showDialog<RescheduleChoice>(context: context, builder: (_) => _RescheduleDialog(current: current));
}

class _RescheduleDialog extends StatefulWidget {
  final DateTime current;
  const _RescheduleDialog({required this.current});

  @override
  State<_RescheduleDialog> createState() => _RescheduleDialogState();
}

class _RescheduleDialogState extends State<_RescheduleDialog> {
  final _reason = TextEditingController();
  DateTime? _date;
  TimeOfDay? _time;
  String? _error;

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final today = nepalNow();
    final picked = await showDatePicker(
      context: context,
      initialDate: _date ?? DateTime(today.year, today.month, today.day),
      firstDate: DateTime(today.year, today.month, today.day),
      lastDate: DateTime(today.year, today.month, today.day).add(const Duration(days: 60)),
    );
    if (picked != null) setState(() => _date = picked);
  }

  Future<void> _pickTime() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: _time ?? const TimeOfDay(hour: 9, minute: 0),
    );
    if (picked != null) setState(() => _time = picked);
  }

  void _submit() {
    final date = _date;
    final time = _time;
    if (date == null || time == null) {
      setState(() => _error = 'Choose a date and a time.');
      return;
    }
    if (!isBookableTime(time.hour, time.minute)) {
      setState(() => _error = '$kBookingHoursMessage.');
      return;
    }
    final when = DateTime(date.year, date.month, date.day, time.hour, time.minute);
    if (!when.isAfter(nepalNow())) {
      setState(() => _error = 'Choose a time in the future.');
      return;
    }
    final reason = _reason.text.trim();
    Navigator.pop(context, RescheduleChoice(when, reason.isEmpty ? null : reason));
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Request a different time'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Currently: ${formatBookingDateTime(widget.current)}',
              style: TextStyle(fontSize: 14, color: Colors.grey.shade800),
            ),
            const SizedBox(height: 4),
            Text(
              'Your service professional has to approve the new time.',
              style: TextStyle(fontSize: 13.5, color: Colors.grey.shade700),
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _pickDate,
                    icon: const Icon(Icons.calendar_today_outlined, size: 16),
                    label: Text(_date == null ? 'Date' : '${_date!.year}-${_date!.month.toString().padLeft(2, '0')}-${_date!.day.toString().padLeft(2, '0')}'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _pickTime,
                    icon: const Icon(Icons.schedule_rounded, size: 16),
                    label: Text(_time == null ? 'Time' : formatMinutes(_time!.hour * 60 + _time!.minute)),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _reason,
              maxLines: 2,
              maxLength: 500,
              textCapitalization: TextCapitalization.sentences,
              decoration: InputDecoration(
                hintText: 'Reason (optional)',
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
              ),
            ),
            if (_error != null)
              Text(_error!, style: TextStyle(fontSize: 13.5, color: Colors.red.shade700)),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Back')),
        TextButton(
          onPressed: _submit,
          style: TextButton.styleFrom(foregroundColor: kPrimaryGreen),
          child: const Text('Send Request'),
        ),
      ],
    );
  }
}

// ───────────────────────── Pending request ─────────────────────────

/// The reschedule / cancellation request waiting for an answer, with the
/// buttons that apply to the person looking at it: whoever made it can
/// withdraw it; the other party can approve or reject it. [role] is the
/// viewer's role ("customer" or "provider").
class PendingRequestCard extends StatelessWidget {
  final BookingChangeRequest request;
  final String role;
  final bool busy;
  final VoidCallback onWithdraw;
  final VoidCallback onApprove;
  final VoidCallback onReject;

  const PendingRequestCard({
    super.key,
    required this.request,
    required this.role,
    required this.busy,
    required this.onWithdraw,
    required this.onApprove,
    required this.onReject,
  });

  @override
  Widget build(BuildContext context) {
    final mine = request.requestedByRole == role;
    final reschedule = request.isReschedule;

    final String title;
    final String body;
    if (reschedule) {
      title = mine ? 'Time change requested' : 'Customer asked for a different time';
      body = mine
          ? 'Waiting for your service professional to answer.'
          : 'They would like to move this booking.';
    } else {
      title = mine ? 'Cancellation requested' : 'Your service professional asked to cancel';
      body = mine ? 'Waiting for the customer to answer.' : 'Please approve or decline.';
    }

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.orange.shade50,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.orange.shade200),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(reschedule ? Icons.event_repeat_rounded : Icons.event_busy_rounded,
                  size: 20, color: Colors.orange.shade800),
              const SizedBox(width: 10),
              Expanded(
                child: Text(title,
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: Colors.orange.shade900)),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(body, style: TextStyle(fontSize: 13.5, color: Colors.orange.shade900)),
          if (reschedule && request.proposedDate != null) ...[
            const SizedBox(height: 8),
            _line('From', request.originalDate == null ? '—' : formatBookingDateTime(request.originalDate!)),
            _line('To', formatBookingDateTime(request.proposedDate!)),
          ],
          if (request.reason != null && request.reason!.isNotEmpty) _line('Reason', request.reason!),
          const SizedBox(height: 12),
          if (mine)
            SizedBox(
              width: double.infinity,
              child: OutlinedButton(
                onPressed: busy ? null : onWithdraw,
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.orange.shade900,
                  side: BorderSide(color: Colors.orange.shade300),
                ),
                child: const Text('Withdraw Request'),
              ),
            )
          else
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: busy ? null : onReject,
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.red.shade600,
                      side: BorderSide(color: Colors.red.shade200),
                    ),
                    child: Text(reschedule ? 'Reject' : 'Decline'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: FilledButton(
                    onPressed: busy ? null : onApprove,
                    style: FilledButton.styleFrom(backgroundColor: kPrimaryGreen),
                    child: Text(reschedule ? 'Approve' : 'Approve Cancellation'),
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _line(String label, String value) => Padding(
    padding: const EdgeInsets.only(top: 3),
    child: Text.rich(
      TextSpan(
        children: [
          TextSpan(text: '$label: ', style: const TextStyle(fontWeight: FontWeight.w700)),
          TextSpan(text: value),
        ],
      ),
      style: TextStyle(fontSize: 13.5, color: Colors.orange.shade900),
    ),
  );
}

/// A small tag for the booking lists: this booking has a request waiting.
class PendingRequestChip extends StatelessWidget {
  final Booking booking;
  const PendingRequestChip({super.key, required this.booking});

  @override
  Widget build(BuildContext context) {
    final request = booking.pendingRequest;
    if (request == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(color: Colors.orange.shade50, borderRadius: BorderRadius.circular(20)),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.hourglass_top_rounded, size: 12, color: Colors.orange.shade800),
            const SizedBox(width: 4),
            Text(
              request.isReschedule ? 'Time change requested' : 'Cancellation requested',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Colors.orange.shade800),
            ),
          ],
        ),
      ),
    );
  }
}

// ───────────────────────── Cancelled ─────────────────────────

/// Why a cancelled booking was cancelled, by whom and when.
class CancellationInfoCard extends StatelessWidget {
  final Booking booking;
  final String role; // the viewer: "customer" or "provider"
  const CancellationInfoCard({super.key, required this.booking, required this.role});

  @override
  Widget build(BuildContext context) {
    final by = booking.cancelledBy;
    final who = by == null
        ? 'This booking was cancelled'
        : by == role
        ? 'You cancelled this booking'
        : by == _kCustomer
        ? 'The customer cancelled this booking'
        : 'Your service professional cancelled this booking';
    final at = booking.cancelledAt == null ? null : _formatStamp(toNepalTime(booking.cancelledAt!));

    return BookingSectionCard(
      title: 'Cancellation',
      icon: Icons.cancel_outlined,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          BookingDetailRow(
            icon: Icons.info_outline_rounded,
            label: at == null ? 'Status' : 'Cancelled on $at',
            value: who,
            isLast: booking.cancellationReason == null,
          ),
          if (booking.cancellationReason != null)
            BookingDetailRow(
              icon: Icons.chat_bubble_outline_rounded,
              label: 'Reason',
              value: booking.cancellationReason!,
              isLast: true,
            ),
        ],
      ),
    );
  }
}

// ───────────────────────── History ─────────────────────────

/// Every status change and request on the booking, oldest first, with when
/// each happened. Loads itself, and reloads whenever [reloadKey] changes
/// (the page passes something that changes when the booking does).
class BookingHistoryCard extends StatefulWidget {
  final String accessToken;
  final String bookingId;
  final String role; // the viewer: "customer" or "provider"
  final Object reloadKey;

  const BookingHistoryCard({
    super.key,
    required this.accessToken,
    required this.bookingId,
    required this.role,
    required this.reloadKey,
  });

  @override
  State<BookingHistoryCard> createState() => _BookingHistoryCardState();
}

class _BookingHistoryCardState extends State<BookingHistoryCard> {
  List<BookingHistoryEntry>? _entries;
  bool _failed = false;
  int _requestId = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(BookingHistoryCard old) {
    super.didUpdateWidget(old);
    if (old.reloadKey != widget.reloadKey || old.bookingId != widget.bookingId) _load();
  }

  Future<void> _load() async {
    final requestId = ++_requestId;
    try {
      final entries = await BookingService.getHistory(accessToken: widget.accessToken, bookingId: widget.bookingId);
      if (!mounted || requestId != _requestId) return;
      setState(() {
        _entries = entries;
        _failed = false;
      });
    } catch (_) {
      if (!mounted || requestId != _requestId) return;
      setState(() => _failed = _entries == null); // keep what is already shown if a refresh fails
    }
  }

  String _who(String actorRole) {
    if (actorRole == widget.role) return 'You';
    if (actorRole == _kCustomer) return 'Customer';
    if (actorRole == _kProvider) return 'Service professional';
    return 'System';
  }

  String _statusText(BookingHistoryEntry e) {
    switch (e.toStatus) {
      case 'accepted':
        return 'Booking accepted';
      case 'rejected':
        return 'Request declined';
      case 'on_the_way':
        return 'Service professional on the way';
      case 'arrived':
        return 'Service professional arrived';
      case 'completed':
        return 'Work completed';
      case 'cancelled':
        return 'Booking cancelled by ${_who(e.actorRole).toLowerCase()}';
      default:
        return 'Status changed to ${e.toStatus}';
    }
  }

  String _title(BookingHistoryEntry e) {
    final to = e.toDate == null ? '' : formatBookingDateTime(e.toDate!);
    switch (e.event) {
      case 'created':
        return 'Booking requested';
      case 'status_changed':
        return _statusText(e);
      case 'reschedule_requested':
        return '${_who(e.actorRole)} asked to move it to $to';
      case 'reschedule_approved':
        return 'Time change approved — now $to';
      case 'reschedule_rejected':
        return 'Time change rejected';
      case 'cancellation_requested':
        return '${_who(e.actorRole)} asked to cancel';
      case 'cancellation_approved':
        return 'Cancellation approved';
      case 'cancellation_declined':
        return 'Cancellation declined';
      case 'request_withdrawn':
        return e.actorRole == _kCustomer || e.actorRole == _kProvider
            ? '${_who(e.actorRole)} withdrew the request'
            : 'Request closed';
      default:
        return e.event;
    }
  }

  @override
  Widget build(BuildContext context) {
    final entries = _entries;
    return BookingSectionCard(
      title: 'Booking History',
      icon: Icons.history_rounded,
      child: entries == null
          ? (_failed
          ? Row(
        children: [
          Expanded(
            child: Text('Could not load the history.', style: TextStyle(color: Colors.grey.shade700)),
          ),
          TextButton(onPressed: _load, child: const Text('Retry')),
        ],
      )
          : const Center(
        child: Padding(
          padding: EdgeInsets.all(8),
          child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
        ),
      ))
          : entries.isEmpty
          ? Text('No history recorded.', style: TextStyle(color: Colors.grey.shade700))
          : Column(
        children: [
          for (var i = 0; i < entries.length; i++) _row(entries[i], isLast: i == entries.length - 1),
        ],
      ),
    );
  }

  Widget _row(BookingHistoryEntry e, {required bool isLast}) {
    return Padding(
      padding: EdgeInsets.only(bottom: isLast ? 0 : 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 3),
            child: Icon(Icons.circle, size: 9, color: isLast ? kPrimaryGreen : Colors.grey.shade400),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(_title(e), style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
                if (e.note != null && e.note!.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text('“${e.note}”', style: TextStyle(fontSize: 13.5, color: Colors.grey.shade800)),
                  ),
                const SizedBox(height: 2),
                Text(_formatStamp(e.createdAtNepal), style: TextStyle(fontSize: 12.5, color: Colors.grey.shade700)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}