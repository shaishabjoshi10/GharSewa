import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../main.dart';
import '../services/support_service.dart';
import '../utils/date_format.dart';

// All Help & Support screens: the user's page, the report form and the
// admin's list of reports.

const _customerFaqs = [
  (
  'How do I book a service?',
  'Choose a service on the Home tab, pick the job, then set the time and location and confirm your booking.',
  ),
  (
  'Can I cancel a booking?',
  'Yes, while it is pending or accepted. It cannot be cancelled once the provider is on the way, or after a payment has been started.',
  ),
  (
  'Can I change the time of a booking?',
  'You can request a new time while the booking is pending or accepted. The provider has to approve it.',
  ),
  (
  'How can I pay?',
  'Pay online with eSewa from your booking details, or pay the provider in cash. The provider confirms cash payments.',
  ),
  (
  'I forgot my password. What do I do?',
  'Tap "Forgot Password?" on the login screen. We will text a code to your registered mobile number.',
  ),
];

const _providerFaqs = [
  (
  'Why am I not receiving bookings?',
  'An admin has to verify your profile first. Also check your availability and working hours.',
  ),
  (
  'How do I get verified?',
  'Complete your profile with all required details and citizenship documents. An admin will then review it.',
  ),
  (
  'Can I cancel a job I accepted?',
  'You can ask the customer to cancel before you set out. The booking is cancelled only if the customer approves.',
  ),
  (
  'I was paid in cash. What should I do?',
  'Open the booking and confirm that you received the cash.',
  ),
  (
  'I forgot my password. What do I do?',
  'Tap "Forgot Password?" on the login screen. We will text a code to your registered mobile number.',
  ),
];

/// FAQs, contact details and a link to report a problem.
class HelpSupportPage extends StatelessWidget {
  final String accessToken;
  final bool isProvider;

  const HelpSupportPage({super.key, required this.accessToken, this.isProvider = false});

  Widget _heading(String text) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 20, 4, 10),
    child: Text(text, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: kDarkText)),
  );

  Widget _card(List<Widget> children) => Card(
    margin: EdgeInsets.zero,
    color: Colors.white,
    elevation: 0,
    clipBehavior: Clip.antiAlias,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(14),
      side: BorderSide(color: Colors.grey.shade200),
    ),
    child: Column(children: children),
  );

  Widget _contact(BuildContext context, IconData icon, String label, String value) => ListTile(
    leading: Icon(icon, color: kPrimaryGreen),
    title: Text(label),
    subtitle: Text(value),
    trailing: const Icon(Icons.copy_rounded, size: 18),
    onTap: () async {
      await Clipboard.setData(ClipboardData(text: value));
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$label copied.')));
    },
  );

  @override
  Widget build(BuildContext context) {
    final faqs = isProvider ? _providerFaqs : _customerFaqs;
    return Scaffold(
      backgroundColor: const Color(0xFFF7F8FA),
      appBar: AppBar(title: const Text('Help & Support')),
      body: SafeArea(
        child: Center(
          // Keeps lines readable on tablets and in landscape.
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
              children: [
                _heading('Frequently Asked Questions'),
                _card([
                  for (final (question, answer) in faqs)
                    ExpansionTile(
                      title: Text(question, style: const TextStyle(fontSize: 14, color: kDarkText)),
                      iconColor: kPrimaryGreen,
                      shape: const Border(),
                      childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                      expandedCrossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(answer, style: TextStyle(fontSize: 14, color: Colors.grey.shade800)),
                      ],
                    ),
                ]),
                _heading('Contact Us'),
                _card([
                  _contact(context, Icons.email_outlined, 'Email', kSupportEmail),
                  _contact(context, Icons.phone_outlined, 'Phone', kSupportPhone),
                ]),
                _heading('Still need help?'),
                FilledButton.icon(
                  onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => ReportProblemPage(accessToken: accessToken)),
                  ),
                  style: FilledButton.styleFrom(
                    backgroundColor: kPrimaryGreen,
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                  ),
                  icon: const Icon(Icons.report_problem_outlined),
                  label: const Text('Report a Problem', style: TextStyle(fontWeight: FontWeight.w700)),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

const reportCategories = {
  'booking': 'Booking',
  'payment': 'Payment',
  'account': 'Account',
  'app': 'App problem',
  'other': 'Other',
};

class ReportProblemPage extends StatefulWidget {
  final String accessToken;

  const ReportProblemPage({super.key, required this.accessToken});

  @override
  State<ReportProblemPage> createState() => _ReportProblemPageState();
}

class _ReportProblemPageState extends State<ReportProblemPage> {
  final _formKey = GlobalKey<FormState>();
  final _messageController = TextEditingController();
  String? _category;
  bool _sending = false;
  String? _error;

  @override
  void dispose() {
    _messageController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_sending || !_formKey.currentState!.validate()) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _sending = true;
      _error = null;
    });
    final messenger = ScaffoldMessenger.of(context);
    try {
      await SupportService.sendReport(
        accessToken: widget.accessToken,
        category: _category!,
        message: _messageController.text,
      );
      if (!mounted) return;
      messenger.showSnackBar(const SnackBar(content: Text('Your report has been sent.')));
      Navigator.pop(context);
    } on SupportException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  InputDecoration _decoration(String label) => InputDecoration(
    labelText: label,
    filled: true,
    fillColor: Colors.white,
    alignLabelWithHint: true,
    border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
    focusedBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(14),
      borderSide: const BorderSide(color: kPrimaryGreen),
    ),
  );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF7F8FA),
      appBar: AppBar(title: const Text('Report a Problem')),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Form(
                key: _formKey,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    DropdownButtonFormField<String>(
                      decoration: _decoration('What is it about?'),
                      items: [
                        for (final entry in reportCategories.entries)
                          DropdownMenuItem(value: entry.key, child: Text(entry.value)),
                      ],
                      onChanged: _sending ? null : (value) => _category = value,
                      validator: (value) => value == null ? 'Choose a category' : null,
                    ),
                    const SizedBox(height: 16),
                    TextFormField(
                      controller: _messageController,
                      enabled: !_sending,
                      minLines: 5,
                      maxLines: 8,
                      maxLength: 1000,
                      textCapitalization: TextCapitalization.sentences,
                      decoration: _decoration('Describe the problem'),
                      validator: (value) =>
                      (value ?? '').trim().length < 10 ? 'Write at least 10 characters' : null,
                    ),
                    if (_error != null) ...[
                      const SizedBox(height: 8),
                      Text(_error!, style: TextStyle(color: Colors.red.shade700)),
                    ],
                    const SizedBox(height: 16),
                    FilledButton(
                      onPressed: _sending ? null : _submit,
                      style: FilledButton.styleFrom(
                        backgroundColor: kPrimaryGreen,
                        padding: const EdgeInsets.symmetric(vertical: 16),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                      ),
                      child: _sending
                          ? const SizedBox(
                        height: 20,
                        width: 20,
                        child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                      )
                          : const Text('Submit', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Admin view of the problems users have reported.
class AdminReportsTab extends StatefulWidget {
  final String accessToken;

  const AdminReportsTab({super.key, required this.accessToken});

  @override
  State<AdminReportsTab> createState() => _AdminReportsTabState();
}

class _AdminReportsTabState extends State<AdminReportsTab> {
  String _status = 'open';
  List<Map<String, dynamic>>? _reports;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final status = _status;
    setState(() => _error = null);
    try {
      final reports = await SupportService.getReports(accessToken: widget.accessToken, status: status);
      // Ignore a reply for a list the admin has already switched away from.
      if (mounted && status == _status) setState(() => _reports = reports);
    } on SupportException catch (e) {
      if (mounted && status == _status) setState(() => _error = e.message);
    }
  }

  void _showList(String status) {
    setState(() {
      _status = status;
      _reports = null;
    });
    _load();
  }

  Future<void> _toggle(Map<String, dynamic> report) async {
    try {
      await SupportService.setStatus(
        accessToken: widget.accessToken,
        reportId: report['id'] as String,
        status: _status == 'open' ? 'resolved' : 'open',
      );
      if (mounted) _load();
    } on SupportException catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  Widget _reportCard(Map<String, dynamic> report) {
    final created = DateTime.parse(report['created_at'] as String).toLocal();
    final role = report['user_role'] == 'provider' ? 'Provider' : 'Customer';
    return Card(
      color: Colors.white,
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${reportCategories[report['category']] ?? report['category']} · ${formatShortDate(created)}',
              style: const TextStyle(fontWeight: FontWeight.w700, color: kDarkText),
            ),
            const SizedBox(height: 4),
            SelectableText(
              '${report['user_name']} ($role) · ${report['user_phone'] ?? 'no phone'}',
              style: TextStyle(fontSize: 13, color: Colors.grey.shade700),
            ),
            const SizedBox(height: 10),
            SelectableText(report['message'] as String),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: () => _toggle(report),
                child: Text(_status == 'open' ? 'Mark resolved' : 'Reopen'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _body() {
    if (_error != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_error!, textAlign: TextAlign.center),
            TextButton(onPressed: _load, child: const Text('Try again')),
          ],
        ),
      );
    }
    final reports = _reports;
    if (reports == null) return const Center(child: CircularProgressIndicator(color: kPrimaryGreen));
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        children: [
          if (reports.isEmpty) Center(child: Text('No $_status reports.')),
          for (final report in reports) _reportCard(report),
        ],
      ),
    );
  }

  // No Scaffold: this sits inside the Admin Dashboard, under its app bar.
  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Wrap(
            spacing: 8,
            children: [
              for (final status in ['open', 'resolved'])
                ChoiceChip(
                  label: Text(status == 'open' ? 'Open' : 'Resolved'),
                  selected: _status == status,
                  onSelected: (_) => _showList(status),
                ),
            ],
          ),
        ),
        Expanded(child: _body()),
      ],
    );
  }
}