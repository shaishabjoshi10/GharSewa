import '../utils/nepal_time.dart';

/// The two kinds of request that have to be answered by the other party.
const kRequestReschedule = 'reschedule'; // customer asks for a different time; the provider decides

/// A reschedule or cancellation request on a booking (see the backend's
/// BookingChangeRequest). Only one can be pending per booking.
class BookingChangeRequest {
  final String id;
  final String kind; // reschedule | cancellation
  final String requestedByRole; // customer | provider
  final String? reason;

  /// Reschedule only: the time asked for, and the booking's time when it was
  /// asked. Already Nepal wall-clock time (the server sends the +05:45 offset).
  final DateTime? proposedDate;
  final DateTime? originalDate;
  final String status; // pending | approved | rejected | withdrawn
  final String? responseNote;
  final DateTime createdAt;
  final DateTime? respondedAt;

  const BookingChangeRequest({
    required this.id,
    required this.kind,
    required this.requestedByRole,
    required this.status,
    required this.createdAt,
    this.reason,
    this.proposedDate,
    this.originalDate,
    this.responseNote,
    this.respondedAt,
  });

  bool get isReschedule => kind == kRequestReschedule;
  bool get isPending => status == 'pending';

  factory BookingChangeRequest.fromJson(Map<String, dynamic> json) => BookingChangeRequest(
    id: json['id'].toString(),
    kind: json['kind'] as String,
    requestedByRole: json['requested_by_role'] as String,
    reason: json['reason'] as String?,
    proposedDate: _nepal(json['proposed_date']),
    originalDate: _nepal(json['original_date']),
    status: json['status'] as String,
    responseNote: json['response_note'] as String?,
    createdAt: DateTime.parse(json['created_at'] as String),
    respondedAt: json['responded_at'] != null ? DateTime.parse(json['responded_at'] as String) : null,
  );
}

/// One entry in a booking's history: a status change or a request event.
class BookingHistoryEntry {
  final String id;

  /// created | status_changed | reschedule_requested | reschedule_approved |
  /// reschedule_rejected | cancellation_requested | cancellation_approved |
  /// cancellation_declined | request_withdrawn
  final String event;
  final String? fromStatus;
  final String? toStatus;
  final String actorRole; // customer | provider | system
  final String? note;
  final DateTime? fromDate;
  final DateTime? toDate;
  final DateTime createdAt;

  const BookingHistoryEntry({
    required this.id,
    required this.event,
    required this.actorRole,
    required this.createdAt,
    this.fromStatus,
    this.toStatus,
    this.note,
    this.fromDate,
    this.toDate,
  });

  /// When it happened, as Nepal wall-clock time.
  DateTime get createdAtNepal => toNepalTime(createdAt);

  factory BookingHistoryEntry.fromJson(Map<String, dynamic> json) => BookingHistoryEntry(
    id: json['id'].toString(),
    event: json['event'] as String,
    fromStatus: json['from_status'] as String?,
    toStatus: json['to_status'] as String?,
    actorRole: json['actor_role'] as String,
    note: json['note'] as String?,
    fromDate: _nepal(json['from_date']),
    toDate: _nepal(json['to_date']),
    createdAt: DateTime.parse(json['created_at'] as String),
  );
}

/// The server sends scheduled times with an explicit +05:45 offset; read them
/// as Nepal wall-clock time like Booking.preferredDateNepal does.
DateTime? _nepal(Object? value) => value == null ? null : toNepalTime(DateTime.parse(value as String));