/// Day numbering matches the API (Python's weekday()): 0 = Monday ... 6 =
/// Sunday. Dart's DateTime.weekday is 1 = Monday ... 7 = Sunday, so subtract 1.
const kDayNames = <String>['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];

/// Order the days are shown in: the week starts on Sunday in Nepal.
const kDisplayDayOrder = <int>[6, 0, 1, 2, 3, 4, 5];

/// Minutes after midnight (Nepal time) -> "8:00 AM". Matches the labels the
/// server builds, so both read the same.
String formatMinutes(int minutes) {
  final hour24 = minutes ~/ 60;
  final minute = minutes % 60;
  final hour12 = hour24 % 12 == 0 ? 12 : hour24 % 12;
  return '$hour12:${minute.toString().padLeft(2, '0')} ${hour24 < 12 ? 'AM' : 'PM'}';
}

int _parseMinutes(String hhmm) {
  final parts = hhmm.split(':');
  return int.parse(parts[0]) * 60 + int.parse(parts[1]);
}

String _toHhMm(int minutes) =>
    '${(minutes ~/ 60).toString().padLeft(2, '0')}:${(minutes % 60).toString().padLeft(2, '0')}';

/// One day a provider works, and from when to when (Nepal time).
class WorkingDay {
  final int dayOfWeek;
  final int startMinutes;
  final int endMinutes;

  const WorkingDay({required this.dayOfWeek, required this.startMinutes, required this.endMinutes});

  factory WorkingDay.fromJson(Map<String, dynamic> json) => WorkingDay(
    dayOfWeek: json['day_of_week'] as int,
    startMinutes: _parseMinutes(json['start_time'] as String),
    endMinutes: _parseMinutes(json['end_time'] as String),
  );

  Map<String, dynamic> toJson() => {
    'day_of_week': dayOfWeek,
    'start_time': _toHhMm(startMinutes),
    'end_time': _toHhMm(endMinutes),
  };
}

/// The provider's weekly working schedule. Until they save one
/// ([isConfigured] is false) they are not restricted by working hours.
class WorkingSchedule {
  final bool isConfigured;
  final List<WorkingDay> days;

  /// Server-formatted summary, e.g. "Sun–Fri 8:00 AM – 5:00 PM".
  final String? workingHoursLabel;

  const WorkingSchedule({required this.isConfigured, required this.days, this.workingHoursLabel});

  factory WorkingSchedule.fromJson(Map<String, dynamic> json) => WorkingSchedule(
    isConfigured: json['is_configured'] as bool,
    days: (json['days'] as List<dynamic>).map((e) => WorkingDay.fromJson(e as Map<String, dynamic>)).toList(),
    workingHoursLabel: json['working_hours_label'] as String?,
  );
}

/// Whether a booking could be placed at a chosen time (customer side).
class SlotAvailability {
  final bool available;
  final String? message;

  const SlotAvailability({required this.available, this.message});

  factory SlotAvailability.fromJson(Map<String, dynamic> json) =>
      SlotAvailability(available: json['available'] as bool, message: json['message'] as String?);
}