import 'package:flutter/material.dart';

import '../main.dart';
import '../models/provider_schedule.dart';
import '../services/provider_service.dart';
import '../widgets/availability_switch_card.dart';

/// Where a provider manages when they can be booked: the Available /
/// Unavailable switch, and the days and hours they work. Customers can only
/// book them inside those hours (and never while they are Unavailable).
class ProviderAvailabilityPage extends StatefulWidget {
  final String accessToken;

  /// The switch's current value, from the profile the caller already loaded.
  final bool initialAvailable;

  const ProviderAvailabilityPage({super.key, required this.accessToken, required this.initialAvailable});

  @override
  State<ProviderAvailabilityPage> createState() => _ProviderAvailabilityPageState();
}

/// The editable state of one weekday.
class _DayEdit {
  bool working;
  int start;
  int end;
  _DayEdit({required this.working, required this.start, required this.end});

  bool get valid => !working || end > start;
}

class _ProviderAvailabilityPageState extends State<ProviderAvailabilityPage> {
  // Suggested starting point for a provider who hasn't set hours yet.
  static const _defaultStart = 8 * 60;
  static const _defaultEnd = 17 * 60;
  static const _defaultOffDay = 5; // Saturday, Nepal's weekly day off

  late bool _available = widget.initialAvailable;
  late List<_DayEdit> _days; // indexed by day_of_week (0 = Monday)
  bool _loading = true;
  bool _saving = false;
  bool _dirty = false;
  bool _isConfigured = false;
  String? _loadError;

  @override
  void initState() {
    super.initState();
    _days = _defaults();
    _load();
  }

  List<_DayEdit> _defaults() => List.generate(
    7,
    (day) => _DayEdit(working: day != _defaultOffDay, start: _defaultStart, end: _defaultEnd),
  );

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      final schedule = await ProviderService.getMySchedule(widget.accessToken);
      if (!mounted) return;
      setState(() {
        _applySchedule(schedule);
        _dirty = false;
        _loading = false;
      });
    } on ProviderServiceException catch (e) {
      _failLoad(e.message);
    } catch (_) {
      _failLoad('Could not load your working hours. Please try again.');
    }
  }

  void _failLoad(String message) {
    if (!mounted) return;
    setState(() {
      _loadError = message;
      _loading = false;
    });
  }

  void _applySchedule(WorkingSchedule schedule) {
    _isConfigured = schedule.isConfigured;
    if (!schedule.isConfigured) {
      _days = _defaults();
      return;
    }
    _days = List.generate(7, (_) => _DayEdit(working: false, start: _defaultStart, end: _defaultEnd));
    for (final day in schedule.days) {
      _days[day.dayOfWeek] = _DayEdit(working: true, start: day.startMinutes, end: day.endMinutes);
    }
  }

  bool get _hasWorkingDay => _days.any((d) => d.working);
  bool get _allValid => _days.every((d) => d.valid);
  bool get _canSave => _dirty && !_saving && _hasWorkingDay && _allValid;

  Future<void> _pickTime(_DayEdit day, {required bool start}) async {
    final current = start ? day.start : day.end;
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: current ~/ 60, minute: current % 60),
    );
    if (picked == null || !mounted) return;
    setState(() {
      final minutes = picked.hour * 60 + picked.minute;
      if (start) {
        day.start = minutes;
      } else {
        day.end = minutes;
      }
      _dirty = true;
    });
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      final saved = await ProviderService.updateMySchedule(
        accessToken: widget.accessToken,
        days: [
          for (var i = 0; i < 7; i++)
            if (_days[i].working) WorkingDay(dayOfWeek: i, startMinutes: _days[i].start, endMinutes: _days[i].end),
        ],
      );
      if (!mounted) return;
      setState(() {
        _applySchedule(saved);
        _dirty = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Working hours saved.')));
    } on ProviderServiceException catch (e) {
      _showError(e.message);
    } catch (_) {
      _showError('Could not save your working hours. Please try again.');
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
    return Scaffold(
      backgroundColor: const Color(0xFFF7F9F8),
      appBar: AppBar(
        title: const Text('Availability'),
        backgroundColor: Colors.white,
        foregroundColor: kDarkText,
        elevation: 0,
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 30),
        children: [
          AvailabilitySwitchCard(
            accessToken: widget.accessToken,
            available: _available,
            onUpdated: (profile) => setState(() => _available = profile.availability),
          ),
          const SizedBox(height: 24),
          const Text(
            'Working days & hours',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: kDarkText),
          ),
          const SizedBox(height: 4),
          Text(
            _isConfigured
                ? 'Customers can only book you inside these times.'
                : 'You haven\'t set working hours, so you can be booked at any time. '
                      'These are suggested hours — adjust them and save.',
            style: TextStyle(fontSize: 13.5, color: Colors.grey.shade700),
          ),
          const SizedBox(height: 14),
          if (_loading)
            const Padding(padding: EdgeInsets.all(30), child: Center(child: CircularProgressIndicator()))
          else if (_loadError != null)
            _LoadError(message: _loadError!, onRetry: _load)
          else ...[
            for (final dayOfWeek in kDisplayDayOrder) _dayRow(dayOfWeek, _days[dayOfWeek]),
            if (!_hasWorkingDay)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  'Choose at least one working day. To stop getting bookings, switch to Unavailable instead.',
                  style: TextStyle(fontSize: 13.5, color: Colors.red.shade700),
                ),
              ),
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: _canSave ? _save : null,
                style: FilledButton.styleFrom(
                  backgroundColor: kPrimaryGreen,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
                child: _saving
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                      )
                    : const Text('Save working hours'),
              ),
            ),
            const SizedBox(height: 10),
            Text(
              'Changes apply to new bookings only. Bookings you already have stay as they are.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: Colors.grey.shade700),
            ),
          ],
        ],
      ),
    );
  }

  Widget _dayRow(int dayOfWeek, _DayEdit day) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.fromLTRB(14, 6, 14, 6),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: day.valid ? Colors.grey.shade200 : Colors.red.shade200),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  kDayNames[dayOfWeek],
                  style: TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w700,
                    color: day.working ? kDarkText : Colors.grey.shade700,
                  ),
                ),
              ),
              if (!day.working) Text('Day off', style: TextStyle(fontSize: 13.5, color: Colors.grey.shade700)),
              Switch(
                value: day.working,
                activeThumbColor: kPrimaryGreen,
                onChanged: _saving
                    ? null
                    : (value) => setState(() {
                        day.working = value;
                        _dirty = true;
                      }),
              ),
            ],
          ),
          if (day.working)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                children: [
                  Expanded(child: _timeButton('From', day.start, () => _pickTime(day, start: true))),
                  const SizedBox(width: 10),
                  Expanded(child: _timeButton('To', day.end, () => _pickTime(day, start: false))),
                ],
              ),
            ),
          if (!day.valid)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                'The end time must be after the start time.',
                style: TextStyle(fontSize: 13, color: Colors.red.shade700),
              ),
            ),
        ],
      ),
    );
  }

  Widget _timeButton(String label, int minutes, VoidCallback onTap) {
    return OutlinedButton(
      onPressed: _saving ? null : onTap,
      style: OutlinedButton.styleFrom(
        foregroundColor: kDarkText,
        side: BorderSide(color: Colors.grey.shade300),
        padding: const EdgeInsets.symmetric(vertical: 10),
      ),
      child: Text('$label  ${formatMinutes(minutes)}', style: const TextStyle(fontSize: 14)),
    );
  }
}

class _LoadError extends StatelessWidget {
  final String message;
  final VoidCallback onRetry;
  const _LoadError({required this.message, required this.onRetry});

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(18),
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(18),
      border: Border.all(color: Colors.red.shade100),
    ),
    child: Column(
      children: [
        Text(message, textAlign: TextAlign.center, style: TextStyle(fontSize: 14, color: Colors.grey.shade800)),
        const SizedBox(height: 8),
        TextButton(onPressed: onRetry, child: const Text('Try Again')),
      ],
    ),
  );
}
