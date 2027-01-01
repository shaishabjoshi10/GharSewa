import 'package:flutter/material.dart';

import '../main.dart';
import '../models/booking.dart';
import '../models/service_job.dart';
import '../services/booking_service.dart';
import '../services/payment_service.dart';
import 'booking_change_widgets.dart';
import 'booking_detail_widgets.dart';
import 'provider_navigation_map.dart';

/// Full detail view for one of the provider's own bookings, organized into
/// clearly labeled sections — Booking Status (live tracking map, once the
/// job's underway), Booking Information (the customer's phone number,
/// address, date/time, problem description, notes, and when the request was
/// made), and Payment Summary (price, charges, customer total and payment
/// status) — followed by whichever accept/decline/journey/complete action
/// applies to the booking's current status. Mirrors [BookingDetailsPage]
/// (the customer-side equivalent) in layout, spacing, and button styling;
/// only the information shown and the available actions differ, since a
/// provider needs to see who booked them (and their phone number) and needs
/// to move the booking through its lifecycle rather than cancel or rate it.
///
/// This page keeps its own local copy of the booking so accept/decline/
/// journey/complete reflect immediately without waiting on the list to
/// reload; the list re-fetches from the server itself once the provider
/// navigates back, so it always ends up showing the current state regardless.
class ProviderBookingDetailsPage extends StatefulWidget {
  final String accessToken;
  final Booking booking;

  /// Whether an admin has verified the *current provider's own* account —
  /// not anything about this booking. Passed in by the caller (which
  /// already has the provider's profile loaded) rather than fetched here,
  /// so this page doesn't need its own extra network round-trip just to
  /// know whether to let the Accept button through. See
  /// ProviderProfile.isVerified for where that value comes from.
  final bool isVerified;

  const ProviderBookingDetailsPage({
    super.key,
    required this.accessToken,
    required this.booking,
    required this.isVerified,
  });

  @override
  State<ProviderBookingDetailsPage> createState() => _ProviderBookingDetailsPageState();
}

class _ProviderBookingDetailsPageState extends State<ProviderBookingDetailsPage> {
  late Booking _booking;
  bool _updating = false;

  @override
  void initState() {
    super.initState();
    _booking = widget.booking;
  }

  Future<void> _editCharges() async {
    final amountController = TextEditingController(
      text: _booking.extraCharges > 0 ? _booking.extraCharges.toStringAsFixed(2) : '',
    );
    final noteController = TextEditingController(text: _booking.extraChargeNote ?? '');
    final result = await showDialog<(double, String?)>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(_booking.isEmergency ? 'Additional expenses after work' : 'Additional charges'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: amountController,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(labelText: _booking.isEmergency ? 'Total additional expenses (Rs.)' : 'Extra charge (Rs.)', helperText: _booking.isEmergency ? 'Enter one combined amount for all expenses after completing the work.' : null),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: noteController,
              maxLength: 500,
              decoration: const InputDecoration(labelText: 'Reason / note (optional)'),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel')),
          FilledButton(
            onPressed: () {
              final amount = double.tryParse(amountController.text.trim());
              if (amount == null || amount < 0) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Enter a valid non-negative amount.')),
                );
                return;
              }
              Navigator.pop(dialogContext, (amount, noteController.text.trim().isEmpty ? null : noteController.text.trim()));
            },
            style: FilledButton.styleFrom(backgroundColor: kPrimaryGreen),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    // Dispose after the dialog's closing animation has finished; disposing
    // immediately leaves the dialog's TextFields listening to dead controllers.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      amountController.dispose();
      noteController.dispose();
    });
    if (result == null) return;

    setState(() => _updating = true);
    try {
      final updated = await PaymentService.updateCharges(
        accessToken: widget.accessToken,
        bookingId: _booking.id,
        extraCharges: result.$1,
        note: result.$2,
      );
      if (mounted) setState(() => _booking = updated);
    } on PaymentServiceException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.message), backgroundColor: Colors.red.shade600),
      );
    } finally {
      if (mounted) setState(() => _updating = false);
    }
  }

  /// "Received in Cash": the provider confirms the customer handed over the
  /// money. The server marks the booking paid, which unlocks completion.
  Future<void> _markCashReceived() async {
    if (_updating) return;
    final b = _booking;
    final total = b.totalAmount ?? (b.price != null ? b.price! + b.extraCharges : null);
    final amountText = total != null ? 'Rs. ${total.toStringAsFixed(2)}' : 'the payment';

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Received in cash?'),
        content: Text(
          'Confirm that ${b.customerName} has paid you $amountText in cash. '
              'This marks the booking as paid and cannot be undone.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Not yet')),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            style: FilledButton.styleFrom(backgroundColor: kPrimaryGreen),
            child: const Text('Yes, received'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _updating = true);
    try {
      final updated = await PaymentService.markCashReceived(
        accessToken: widget.accessToken,
        bookingId: b.id,
      );
      if (!mounted) return;
      setState(() => _booking = updated);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Cash payment recorded. You can now mark the job as completed.'),
          backgroundColor: kPrimaryGreen,
        ),
      );
    } on PaymentServiceException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.message), backgroundColor: Colors.red.shade600),
      );
    } finally {
      if (mounted) setState(() => _updating = false);
    }
  }

  /// Runs one booking change and shows the booking as the server now has it,
  /// or the server's reason for refusing.
  Future<void> _run(Future<Booking> Function() action, {String? success}) async {
    if (_updating) return;
    setState(() => _updating = true);
    try {
      final updated = await action();
      if (!mounted) return;
      setState(() => _booking = updated);
      if (success != null) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(success)));
      }
    } on BookingServiceException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.message), backgroundColor: Colors.red.shade600),
      );
    } finally {
      if (mounted) setState(() => _updating = false);
    }
  }

  Future<void> _respond(String status) => _run(
        () => BookingService.updateStatus(accessToken: widget.accessToken, bookingId: _booking.id, status: status),
  );

  Future<void> _requestCancellation() async {
    final reason = await showReasonDialog(
      context,
      title: 'Request Cancellation',
      message: 'The customer has to approve this before the booking is cancelled. Please tell them why.',
      hint: 'Tell the customer why you need to cancel',
      confirmLabel: 'Send Request',
      options: kProviderCancelReasons,
    );
    if (reason == null) return;
    await _run(
          () => BookingService.requestCancellation(
        accessToken: widget.accessToken,
        bookingId: _booking.id,
        reason: reason,
      ),
      success: 'Request sent to the customer.',
    );
  }

  /// Approves or rejects the customer's request for a different time.
  Future<void> _answerReschedule({required bool approve}) async {
    final request = _booking.pendingRequest;
    if (request == null) return;
    String? note;
    if (!approve) {
      note = await showReasonDialog(
        context,
        title: 'Reject New Time',
        message: 'The booking stays at its current time. You can tell the customer why.',
        hint: 'Message (optional)',
        confirmLabel: 'Reject',
        mandatory: false,
      );
      if (note == null) return;
    }
    await _run(
          () => BookingService.respondToRequest(
        accessToken: widget.accessToken,
        bookingId: _booking.id,
        requestId: request.id,
        approve: approve,
        note: note,
      ),
      success: approve ? 'Booking moved to the new time.' : null,
    );
  }

  Future<void> _withdrawRequest() async {
    final request = _booking.pendingRequest;
    if (request == null) return;
    await _run(
          () => BookingService.withdrawRequest(
        accessToken: widget.accessToken,
        bookingId: _booking.id,
        requestId: request.id,
      ),
    );
  }

  String _formatDate(DateTime date) {
    return '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final b = _booking;
    final showLiveMap = (b.status == 'accepted' || b.status == 'on_the_way' || b.status == 'arrived') &&
        b.latitude != null &&
        b.longitude != null;

    return Scaffold(
      backgroundColor: Colors.grey.shade50,
      appBar: AppBar(
        title: const Text('Booking Details'),
        backgroundColor: Colors.white,
        foregroundColor: kDarkText,
        elevation: 0,
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(b.customerName,
                      style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 18, color: kDarkText)),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: bookingStatusColor(b.status).withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    bookingStatusLabel(b.status),
                    style: TextStyle(fontSize: 12, color: bookingStatusColor(b.status), fontWeight: FontWeight.w700),
                  ),
                ),
              ],
            ),
            // The job, then the service it sits under — so the provider sees
            // what the work actually is ("Fan Installation") before the
            // broader category.
            if (b.jobTitle != null || b.serviceCategory != null) ...[
              const SizedBox(height: 4),
              Text(
                b.jobTitle != null && b.serviceCategory != null
                    ? '${b.jobTitle} · ${b.serviceCategory}'
                    : b.displayTitle,
                style: TextStyle(fontSize: 14, color: Colors.grey.shade700),
              ),
            ],
            const SizedBox(height: 16),
            // A request waiting for an answer (the customer's time change,
            // or this provider's own cancellation request).
            if (b.pendingRequest != null) ...[
              PendingRequestCard(
                request: b.pendingRequest!,
                role: 'provider',
                busy: _updating,
                onWithdraw: _withdrawRequest,
                onApprove: () => _answerReschedule(approve: true),
                onReject: () => _answerReschedule(approve: false),
              ),
              const SizedBox(height: 14),
            ],
            if (b.status == 'cancelled') ...[
              CancellationInfoCard(booking: b, role: 'provider'),
              const SizedBox(height: 14),
            ],
            // The navigation map: the customer's pin shows as soon as the
            // job is accepted; the provider's own live position and the
            // route between the two join it once they're on the way, and
            // both disappear again the moment the job is marked completed
            // (this whole block simply stops being included in the tree,
            // which is what tears the map's State — and its GPS stream —
            // down; see ProviderNavigationMap).
            if (showLiveMap) ...[
              BookingSectionCard(
                title: 'Booking Status',
                icon: Icons.checklist_rtl_rounded,
                child: ProviderNavigationMap(
                  key: ValueKey(b.id),
                  accessToken: widget.accessToken,
                  bookingId: b.id,
                  status: b.status,
                  customerLatitude: b.latitude!,
                  customerLongitude: b.longitude!,
                  customerAddress: b.address,
                ),
              ),
              const SizedBox(height: 14),
            ],
            BookingSectionCard(
              title: 'Booking Information',
              icon: Icons.info_outline_rounded,
              child: Column(
                children: [
                  if (b.customerPhone != null && b.customerPhone!.isNotEmpty)
                    BookingDetailRow(icon: Icons.phone_outlined, label: 'Phone', value: b.customerPhone!),
                  AddressInfoRow(booking: b),
                  if (b.preferredDateNepal != null)
                    BookingDetailRow(
                      icon: Icons.event_outlined,
                      label: 'Date & Time',
                      value: '${_formatDate(b.preferredDateNepal!)}'
                          ' · ${TimeOfDay.fromDateTime(b.preferredDateNepal!).format(context)}',
                    ),
                  if (b.problemDescription != null && b.problemDescription!.isNotEmpty)
                    BookingDetailRow(
                      icon: Icons.report_problem_outlined,
                      label: 'Problem Description',
                      value: b.problemDescription!,
                    ),
                  if (b.notes != null && b.notes!.isNotEmpty)
                    BookingDetailRow(icon: Icons.notes_rounded, label: 'Notes', value: b.notes!),
                  BookingDetailRow(
                    icon: Icons.access_time_rounded,
                    label: 'Requested On',
                    value: _formatDate(b.createdAt),
                    isLast: true,
                  ),
                ],
              ),
            ),
            // What this job was booked at, any extra charges, the resulting
            // customer total, and whether it's been paid. The provider sees
            // the same figure the customer agreed to, so there's no
            // discrepancy to argue about on the doorstep.
            if (b.showPaymentSummary) ...[
              const SizedBox(height: 14),
              BookingSectionCard(
                title: 'Payment Summary',
                icon: Icons.receipt_long_rounded,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    PaymentSummaryRow(
                      label: b.isEmergency ? 'Minimum visit charge' : (b.priceType == PriceType.startingFrom ? 'Price (starting from)' : 'Price'),
                      value: b.priceLabel!,
                      note: b.priceType == PriceType.startingFrom ? 'Final price depends on the work needed' : null,
                    ),
                    PaymentSummaryRow(
                      label: b.isEmergency ? 'Additional expenses' : 'Additional charges',
                      value: b.extraCharges > 0 ? 'Rs. ${b.extraCharges.toStringAsFixed(2)}' : 'None',
                      note: b.extraCharges > 0 ? b.extraChargeNote : null,
                    ),
                    // Charges can be set as soon as the job is accepted (not
                    // only once the provider has arrived), right where the
                    // amount is shown, until the booking is paid.
                    if (b.canEditExtraCharges)
                      Align(
                        alignment: Alignment.centerRight,
                        child: TextButton.icon(
                          onPressed: _updating ? null : _editCharges,
                          icon: const Icon(Icons.add_card_outlined, size: 18),
                          label: Text(b.isEmergency ? 'Enter additional expenses' : (b.extraCharges > 0 ? 'Edit charges' : 'Add charges')),
                          style: TextButton.styleFrom(foregroundColor: kPrimaryGreen),
                        ),
                      ),
                    const Divider(height: 22),
                    PaymentSummaryRow(
                      label: 'Customer Total',
                      value: 'Rs. ${(b.totalAmount ?? ((b.price ?? 0) + b.extraCharges)).toStringAsFixed(2)}',
                      emphasize: true,
                      isLast: true,
                    ),
                    const SizedBox(height: 14),
                    PaymentStatusBadge(booking: b),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 14),
            BookingHistoryCard(
              accessToken: widget.accessToken,
              bookingId: b.id,
              role: 'provider',
              reloadKey: '${b.status}|${b.updatedAt.toIso8601String()}|${b.preferredDate?.toIso8601String()}|${b.pendingRequest?.id}',
            ),
            if (b.status == 'pending') ...[
              // An unverified provider can still decline a request (that
              // just gives it up, no harm done) but can't accept one — an
              // admin has to verify their account first. This mirrors the
              // 403 the backend itself would return if this button were
              // somehow bypassed (see update_booking_status).
              if (!widget.isVerified) ...[
                const SizedBox(height: 14),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: Colors.orange.shade50,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: Colors.orange.shade200),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(Icons.hourglass_top_rounded, color: Colors.orange.shade800, size: 20),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Pending Verification',
                              style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: Colors.orange.shade900),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              "You can't accept bookings until an admin verifies your account.",
                              style: TextStyle(fontSize: 13, color: Colors.orange.shade800),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 14),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton(
                  onPressed: _updating ? null : () => _respond('rejected'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.red.shade600,
                    side: BorderSide(color: Colors.red.shade200),
                    padding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                  child: const Text('Decline'),
                ),
              ),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: (_updating || !widget.isVerified || b.hasPendingRequest) ? null : () => _respond('accepted'),
                  style: FilledButton.styleFrom(
                    backgroundColor: kPrimaryGreen,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                  child: _updating
                      ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                  )
                      : const Text('Accept'),
                ),
              ),
            ],
            if (b.canEditExtraCharges) ...[
              const SizedBox(height: 14),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: _updating ? null : _editCharges,
                  icon: const Icon(Icons.add_card_outlined, size: 18),
                  label: Text(b.isEmergency ? 'Enter Additional Expenses' : (b.extraCharges > 0 ? 'Update Additional Charges' : 'Add Additional Charges')),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: kPrimaryGreen,
                    side: BorderSide(color: kPrimaryGreen.withValues(alpha: 0.45)),
                    padding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                ),
              ),
            ],
            if (b.status == 'accepted') ...[
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: (_updating || b.hasPendingRequest) ? null : () => _respond('on_the_way'),
                  style: FilledButton.styleFrom(
                    backgroundColor: Colors.blue.shade600,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                  icon: const Icon(Icons.directions_car_filled_outlined, size: 18),
                  label: const Text("I'm on My Way"),
                ),
              ),
            ],
            if (b.status == 'on_the_way') ...[
              const SizedBox(height: 14),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: (_updating || b.hasPendingRequest) ? null : () => _respond('arrived'),
                  style: FilledButton.styleFrom(
                    backgroundColor: Colors.purple.shade600,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                  icon: const Icon(Icons.location_on_outlined, size: 18),
                  label: const Text("I've Arrived"),
                ),
              ),
            ],
            if (b.status == 'arrived' && b.paymentStatus != 'paid') ...[
              const SizedBox(height: 14),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: _updating ? null : _markCashReceived,
                  icon: const Icon(Icons.payments_outlined, size: 18),
                  label: const Text('Received in Cash'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: kPrimaryGreen,
                    side: const BorderSide(color: kPrimaryGreen),
                    padding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                ),
              ),
            ],
            if (b.status == 'arrived') ...[
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: (b.paymentStatus == 'paid' && !_updating && !b.hasPendingRequest) ? () => _respond('completed') : null,
                  style: FilledButton.styleFrom(
                    backgroundColor: kPrimaryGreen,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                  icon: const Icon(Icons.check_circle_outline_rounded, size: 18),
                  label: Text(b.paymentStatus == 'paid' ? 'Mark as Completed' : 'Waiting for Payment'),
                ),
              ),
            ],
            // Once accepted a provider can't just walk away: they ask the
            // customer to cancel, with a reason. Only while the booking is
            // still 'accepted' — from "I'm on my way" onward (on the way,
            // arrived) there is no cancellation option at all. Not once
            // payment has been taken or started either (the server refuses
            // both).
            if (b.status == 'accepted' &&
                !b.hasPendingRequest &&
                b.paymentStatus != 'paid' &&
                b.paymentStatus != 'pending') ...[
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: _updating ? null : _requestCancellation,
                  icon: const Icon(Icons.event_busy_outlined, size: 18),
                  label: const Text('Request Cancellation'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.red.shade600,
                    side: BorderSide(color: Colors.red.shade200),
                    padding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}