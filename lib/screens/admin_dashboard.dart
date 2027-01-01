import 'package:flutter/material.dart';

import '../main.dart';
import '../models/admin_models.dart';
import '../services/admin_service.dart';
import 'admin_earnings_tab.dart';
import 'admin_prices_tab.dart';
import 'admin_wallets_tab.dart';
import '../services/api_config.dart';
import '../utils/date_format.dart';
import 'admin_login.dart';
import 'help_support_page.dart';
import 'login.dart';
import 'admin_provider_detail.dart';

/// The Admin Dashboard's home screen: three tabs (Overview, Customers,
/// Providers) behind a bottom NavigationBar, each fetching its own data on
/// first view and via pull-to-refresh after that. Unlike the customer/
/// provider home pages' bottom navs (which mostly just push separate
/// pages), these tabs genuinely swap the body via an IndexedStack, since
/// there's real, different content — and its own search/filter state — to
/// keep alive in each one.
class AdminDashboardPage extends StatefulWidget {
  final String accessToken;
  final String adminEmail;

  const AdminDashboardPage({super.key, required this.accessToken, required this.adminEmail});

  @override
  State<AdminDashboardPage> createState() => _AdminDashboardPageState();
}

class _AdminDashboardPageState extends State<AdminDashboardPage> {
  int _tabIndex = 0;

  void _goToProvidersTab({String? verificationStatus}) {
    setState(() => _tabIndex = 2);
    if (verificationStatus != null) {
      _providersTabKey.currentState?.applyFilter(verificationStatus);
    }
  }

  final _providersTabKey = GlobalKey<_ProvidersTabState>();

  /// The "More" menu. Each entry's number is its position in the IndexedStack.
  Future<void> _showMoreMenu() async {
    const sections = [
      (1, Icons.people_alt_outlined, 'Customers'),
      (2, Icons.engineering_outlined, 'Providers'),
      (3, Icons.sell_outlined, 'Pricing'),
      (4, Icons.support_agent_outlined, 'Reports'),
      (5, Icons.account_balance_wallet_outlined, 'Wallets'),
      (6, Icons.payments_outlined, 'Platform Earnings'),
    ];
    final picked = await showModalBottomSheet<int>(
      context: context,
      backgroundColor: Colors.white,
      isScrollControlled: true,
      builder: (context) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final (index, icon, label) in sections)
                ListTile(
                  leading: Icon(icon, color: kDarkText),
                  title: Text(label),
                  selected: _tabIndex == index,
                  selectedColor: kPrimaryGreen,
                  onTap: () => Navigator.pop(context, index),
                ),
            ],
          ),
        ),
      ),
    );
    if (picked != null && mounted) setState(() => _tabIndex = picked);
  }

  Future<void> _confirmLogout() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Log out?'),
        content: const Text('You will need to sign in again to access the Admin Dashboard.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Log Out', style: TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );

    if (confirmed == true && mounted) {
      // Put the main login screen underneath, so Back from the admin login has
      // somewhere to go instead of leaving a blank screen.
      final navigator = Navigator.of(context);
      navigator.pushAndRemoveUntil(
        MaterialPageRoute(builder: (_) => const LoginPage()),
            (route) => false,
      );
      navigator.push(MaterialPageRoute(builder: (_) => const AdminLoginPage()));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF7F8FA),
      appBar: AppBar(
        automaticallyImplyLeading: false,
        backgroundColor: kDarkText,
        foregroundColor: Colors.white,
        scrolledUnderElevation: 0,
        title: const Text('Admin Dashboard', style: TextStyle(fontWeight: FontWeight.w700)),
        actions: [
          IconButton(
            tooltip: 'Log out',
            onPressed: _confirmLogout,
            icon: const Icon(Icons.logout_rounded),
          ),
        ],
      ),
      body: IndexedStack(
        index: _tabIndex,
        children: [
          _OverviewTab(
            accessToken: widget.accessToken,
            adminEmail: widget.adminEmail,
            onViewPendingProviders: () => _goToProvidersTab(verificationStatus: 'pending'),
          ),
          _CustomersTab(accessToken: widget.accessToken),
          _ProvidersTab(key: _providersTabKey, accessToken: widget.accessToken),
          AdminPricesTab(accessToken: widget.accessToken),
          // Built only while selected, so it reloads each time it is opened.
          if (_tabIndex == 4) AdminReportsTab(accessToken: widget.accessToken) else const SizedBox.shrink(),
          if (_tabIndex == 5) AdminWalletsTab(accessToken: widget.accessToken) else const SizedBox.shrink(),
          if (_tabIndex == 6) AdminEarningsTab(accessToken: widget.accessToken) else const SizedBox.shrink(),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        backgroundColor: Colors.white,
        indicatorColor: kLightGreenBg,
        // Every section other than Overview lives under "More".
        selectedIndex: _tabIndex == 0 ? 0 : 1,
        onDestinationSelected: (i) {
          if (i == 0) {
            setState(() => _tabIndex = 0);
          } else {
            _showMoreMenu();
          }
        },
        destinations: const [
          NavigationDestination(icon: Icon(Icons.dashboard_outlined), selectedIcon: Icon(Icons.dashboard_rounded), label: 'Overview'),
          NavigationDestination(icon: Icon(Icons.menu_rounded), label: 'More'),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Overview tab
// ---------------------------------------------------------------------------

class _OverviewTab extends StatefulWidget {
  final String accessToken;
  final String adminEmail;
  final VoidCallback onViewPendingProviders;

  const _OverviewTab({required this.accessToken, required this.adminEmail, required this.onViewPendingProviders});

  @override
  State<_OverviewTab> createState() => _OverviewTabState();
}

class _OverviewTabState extends State<_OverviewTab> {
  Future<AdminStats>? _future;

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _load() {
    // A block body, not `=> _future = ...`: an arrow body is that
    // assignment *expression*, which evaluates to the assigned Future
    // itself — making the closure implicitly return a Future, which
    // setState explicitly rejects ("callback argument returned a
    // Future"). The block body below returns void instead.
    setState(() {
      _future = AdminService.getStats(accessToken: widget.accessToken);
    });
  }

  @override
  Widget build(BuildContext context) {
    return RefreshIndicator(
      onRefresh: () async {
        _load();
        await _future;
      },
      child: FutureBuilder<AdminStats>(
        future: _future,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snapshot.hasError) {
            return _ErrorState(message: _errorText(snapshot.error), onRetry: _load);
          }

          return _overview(snapshot.data!);
        },
      ),
    );
  }

  Widget _overview(AdminStats stats) {
    // Every provider is in exactly one of these four groups.
    final notSubmitted =
        (stats.totalProviders - stats.verifiedProviders - stats.rejectedProviders - stats.pendingVerifications)
            .clamp(0, stats.totalProviders);
    final pending = stats.pendingVerifications;

    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        _OverviewHeader(email: widget.adminEmail, stats: stats),
        if (pending > 0)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
            child: _ReviewBanner(count: pending, onTap: widget.onViewPendingProviders),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
          child: _VerificationPanel(
            total: stats.totalProviders,
            groups: [
              ('Verified', stats.verifiedProviders, kPrimaryGreen),
              ('Pending review', pending, const Color(0xFFE8890C)),
              ('Rejected', stats.rejectedProviders, const Color(0xFFD64545)),
              ('Form not submitted', notSubmitted, const Color(0xFFB8C2C7)),
            ],
          ),
        ),
      ],
    );
  }
}

/// Continues the dark app bar: bookings first, then who is on the platform.
class _OverviewHeader extends StatelessWidget {
  final String email;
  final AdminStats stats;
  const _OverviewHeader({required this.email, required this.stats});

  @override
  Widget build(BuildContext context) {
    const soft = Color(0xFFA9BBC4);
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
      decoration: const BoxDecoration(
        color: kDarkText,
        borderRadius: BorderRadius.vertical(bottom: Radius.circular(28)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Signed in as $email', style: const TextStyle(fontSize: 13, color: soft)),
          const SizedBox(height: 18),
          Text(
            '${stats.totalBookings}',
            style: const TextStyle(fontSize: 56, height: 1, fontWeight: FontWeight.w700, color: Colors.white),
          ),
          const SizedBox(height: 4),
          const Text('Total bookings', style: TextStyle(fontSize: 14, color: soft)),
          const SizedBox(height: 20),
          Row(
            children: [
              Expanded(child: _count(Icons.people_alt_rounded, stats.totalCustomers, 'Customers')),
              const SizedBox(width: 12),
              Expanded(child: _count(Icons.engineering_rounded, stats.totalProviders, 'Providers')),
            ],
          ),
        ],
      ),
    );
  }

  Widget _count(IconData icon, int value, String label) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        children: [
          Icon(icon, color: const Color(0xFF7FD1A2), size: 24),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('$value',
                    style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700, color: Colors.white)),
                Text(label,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 13, color: Color(0xFFA9BBC4))),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The one thing on this screen that needs the admin to act.
class _ReviewBanner extends StatelessWidget {
  final int count;
  final VoidCallback onTap;
  const _ReviewBanner({required this.count, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: const Color(0xFFFFF1DC),
      borderRadius: BorderRadius.circular(18),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              const CircleAvatar(
                radius: 22,
                backgroundColor: Color(0xFFE8890C),
                child: Icon(Icons.pending_actions_rounded, color: Colors.white),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '$count provider${count == 1 ? '' : 's'} awaiting review',
                      style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: kDarkText),
                    ),
                    const Text('Tap to review their documents',
                        style: TextStyle(fontSize: 13, color: Color(0xFF7A5A2B))),
                  ],
                ),
              ),
              const Icon(Icons.chevron_right_rounded, color: kDarkText),
            ],
          ),
        ),
      ),
    );
  }
}

/// Where providers stand in verification, as one bar with its key.
class _VerificationPanel extends StatelessWidget {
  final int total;
  final List<(String, int, Color)> groups;
  const _VerificationPanel({required this.total, required this.groups});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(20)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Provider verification',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: kDarkText)),
          const SizedBox(height: 14),
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: Container(
              height: 14,
              color: const Color(0xFFEDF0F2),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final (_, count, color) in groups)
                    if (count > 0)
                      Expanded(
                        flex: count,
                        child: Container(color: color, margin: const EdgeInsets.only(right: 2)),
                      ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),
          for (final (label, count, color) in groups)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 7),
              child: Row(
                children: [
                  Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(color: color, shape: BoxShape.circle),
                  ),
                  const SizedBox(width: 10),
                  Expanded(child: Text(label, style: const TextStyle(fontSize: 14, color: kDarkText))),
                  Text('$count',
                      style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: kDarkText)),
                  SizedBox(
                    width: 48,
                    child: Text(
                      total == 0 ? '0%' : '${(count * 100 / total).round()}%',
                      textAlign: TextAlign.right,
                      style: TextStyle(fontSize: 13, color: Colors.grey.shade700),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Customers tab
// ---------------------------------------------------------------------------

class _CustomersTab extends StatefulWidget {
  final String accessToken;
  const _CustomersTab({required this.accessToken});

  @override
  State<_CustomersTab> createState() => _CustomersTabState();
}

class _CustomersTabState extends State<_CustomersTab> {
  Future<List<AdminCustomer>>? _future;
  final _searchController = TextEditingController();
  String _query = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  void _load() {
    setState(() {
      _future = AdminService.getCustomers(accessToken: widget.accessToken, query: _query);
    });
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: _SearchField(
            controller: _searchController,
            hint: 'Search by name, email or phone',
            onSubmitted: (v) {
              _query = v;
              _load();
            },
            onCleared: () {
              _query = '';
              _load();
            },
          ),
        ),
        Expanded(
          child: RefreshIndicator(
            onRefresh: () async {
              _load();
              await _future;
            },
            child: FutureBuilder<List<AdminCustomer>>(
              future: _future,
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return const Center(child: CircularProgressIndicator());
                }
                if (snapshot.hasError) {
                  return _ErrorState(message: _errorText(snapshot.error), onRetry: _load);
                }

                final customers = snapshot.data!;
                if (customers.isEmpty) {
                  return _EmptyState(
                    icon: Icons.people_outline_rounded,
                    message: _query.isEmpty ? 'No customers yet.' : 'No customers match "$_query".',
                  );
                }

                return ListView.separated(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                  itemCount: customers.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 10),
                  itemBuilder: (context, i) => _CustomerCard(customer: customers[i]),
                );
              },
            ),
          ),
        ),
      ],
    );
  }
}

class _CustomerCard extends StatelessWidget {
  final AdminCustomer customer;
  const _CustomerCard({required this.customer});

  void _showDetail(BuildContext context) {
    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  _Avatar(url: customer.profilePictureUrl, fallbackIcon: Icons.person_rounded, radius: 28),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(customer.fullName, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
                        Text('Customer', style: TextStyle(fontSize: 13, color: Colors.grey.shade700)),
                      ],
                    ),
                  ),
                ],
              ),
              const Divider(height: 28),
              _DetailRow(icon: Icons.email_outlined, label: 'Email', value: customer.email ?? '—'),
              _DetailRow(icon: Icons.phone_outlined, label: 'Phone', value: customer.phone ?? '—'),
              _DetailRow(icon: Icons.location_on_outlined, label: 'Address', value: customer.address ?? 'Not set'),
              _DetailRow(icon: Icons.event_note_outlined, label: 'Total Bookings', value: '${customer.totalBookings}'),
              _DetailRow(icon: Icons.calendar_today_outlined, label: 'Joined', value: formatShortDate(customer.createdAt)),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => _showDetail(context),
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(borderRadius: BorderRadius.circular(16), border: Border.all(color: Colors.grey.shade200)),
          child: Row(
            children: [
              _Avatar(url: customer.profilePictureUrl, fallbackIcon: Icons.person_rounded, radius: 22),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(customer.fullName, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
                    const SizedBox(height: 2),
                    Text(
                      customer.email ?? customer.phone ?? 'No contact info',
                      style: TextStyle(fontSize: 13, color: Colors.grey.shade700),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text('${customer.totalBookings}', style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: kPrimaryGreen)),
                  Text('bookings', style: TextStyle(fontSize: 11.5, color: Colors.grey.shade700)),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Providers tab
// ---------------------------------------------------------------------------

class _ProvidersTab extends StatefulWidget {
  final String accessToken;
  const _ProvidersTab({super.key, required this.accessToken});

  @override
  State<_ProvidersTab> createState() => _ProvidersTabState();
}

class _ProvidersTabState extends State<_ProvidersTab> {
  Future<List<AdminProvider>>? _future;
  final _searchController = TextEditingController();
  String _query = '';
  // Narrows the "Verification Form Submitted" section only (null = All).
  // Providers who haven't submitted have no meaningful status to filter on.
  String? _statusFilter;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  void _load() {
    setState(() {
      // Always fetch every provider (matching the search): the list is
      // split into its two sections from each provider's backend-computed
      // verificationFormSubmitted flag, so neither section needs its own
      // request and a provider can't appear in both.
      _future = AdminService.getProviders(
        accessToken: widget.accessToken,
        query: _query,
      );
    });
  }

  /// Called by the parent dashboard (via GlobalKey) when the admin taps
  /// the "pending review" shortcut on the Overview tab.
  void applyFilter(String status) {
    setState(() => _statusFilter = status);
  }

  Future<void> _openProvider(AdminProvider provider) async {
    final changed = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => AdminProviderDetailPage(
          accessToken: widget.accessToken,
          providerId: provider.id,
        ),
      ),
    );
    if (changed == true) _load();
  }

  Widget _statusFilterChips() {
    Widget chip(String label, String? value) => Padding(
      padding: const EdgeInsets.only(right: 8),
      child: _FilterChip(
        label: label,
        selected: _statusFilter == value,
        onTap: () => setState(() => _statusFilter = value),
      ),
    );

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          chip('All', null),
          chip('Pending', 'pending'),
          chip('Verified', 'verified'),
          chip('Rejected', 'rejected'),
        ],
      ),
    );
  }

  List<Widget> _buildSections(List<AdminProvider> all) {
    final submittedAll = all.where((p) => p.verificationFormSubmitted).toList();
    // Forms waiting on a decision first, then the already-decided ones,
    // each group keeping the server's newest-first order.
    final submitted = [
      ...submittedAll.where((p) => p.isPending),
      ...submittedAll.where((p) => !p.isPending),
    ];
    final notSubmitted = all.where((p) => !p.verificationFormSubmitted).toList();

    final shownSubmitted =
    _statusFilter == null ? submitted : submitted.where((p) => p.verificationStatus == _statusFilter).toList();

    return [
      _SectionHeader(
        icon: Icons.fact_check_rounded,
        color: Colors.green.shade700,
        title: 'Verification Form Submitted',
        countLabel: _statusFilter == null
            ? '${submitted.length}'
            : '${shownSubmitted.length} of ${submitted.length}',
      ),
      const SizedBox(height: 8),
      _statusFilterChips(),
      const SizedBox(height: 10),
      if (shownSubmitted.isEmpty)
        _SectionEmpty(
          message: submitted.isEmpty
              ? 'No providers have submitted their verification form.'
              : 'No submitted forms match this filter.',
        )
      else
        for (final p in shownSubmitted) ...[
          _ProviderCard(provider: p, onTap: () => _openProvider(p)),
          const SizedBox(height: 10),
        ],
      const SizedBox(height: 14),
      _SectionHeader(
        icon: Icons.assignment_late_outlined,
        color: Colors.grey.shade700,
        title: 'Verification Form Not Submitted',
        countLabel: '${notSubmitted.length}',
      ),
      const SizedBox(height: 10),
      if (notSubmitted.isEmpty)
        const _SectionEmpty(message: 'Every provider has submitted their verification form.')
      else
        for (final p in notSubmitted) ...[
          _ProviderCard(provider: p, onTap: () => _openProvider(p)),
          const SizedBox(height: 10),
        ],
    ];
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: _SearchField(
            controller: _searchController,
            hint: 'Search by name, email or service',
            onSubmitted: (v) {
              _query = v;
              _load();
            },
            onCleared: () {
              _query = '';
              _load();
            },
          ),
        ),
        Expanded(
          child: RefreshIndicator(
            onRefresh: () async {
              _load();
              await _future;
            },
            child: FutureBuilder<List<AdminProvider>>(
              future: _future,
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return const Center(child: CircularProgressIndicator());
                }
                if (snapshot.hasError) {
                  return _ErrorState(message: _errorText(snapshot.error), onRetry: _load);
                }

                final providers = snapshot.data!;
                if (providers.isEmpty) {
                  return _EmptyState(
                    icon: Icons.engineering_outlined,
                    message: _query.isEmpty ? 'No providers yet.' : 'No providers match "$_query".',
                  );
                }

                return ListView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                  children: _buildSections(providers),
                );
              },
            ),
          ),
        ),
      ],
    );
  }
}

class _ProviderCard extends StatelessWidget {
  final AdminProvider provider;
  final VoidCallback onTap;
  const _ProviderCard({required this.provider, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(borderRadius: BorderRadius.circular(16), border: Border.all(color: Colors.grey.shade200)),
          child: Row(
            children: [
              _Avatar(url: provider.profilePictureUrl, fallbackIcon: Icons.engineering_rounded, radius: 22),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(provider.fullName, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
                    const SizedBox(height: 2),
                    Text(
                      provider.serviceCategory ?? 'No service set',
                      style: TextStyle(fontSize: 13, color: Colors.grey.shade700),
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 6),
                    VerificationStatusChip(
                      status: provider.verificationStatus,
                      formSubmitted: provider.verificationFormSubmitted,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Icon(Icons.chevron_right_rounded, color: Colors.grey.shade400),
            ],
          ),
        ),
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String title;
  final String countLabel;
  const _SectionHeader({required this.icon, required this.color, required this.title, required this.countLabel});

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Icon(icon, size: 20, color: color),
        const SizedBox(width: 8),
        Expanded(
          child: Text(title, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: color)),
        ),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
          decoration: BoxDecoration(color: color.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(20)),
          child: Text(countLabel, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: color)),
        ),
      ],
    );
  }
}

class _SectionEmpty extends StatelessWidget {
  final String message;
  const _SectionEmpty({required this.message});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.grey.shade200),
      ),
      child: Text(message, textAlign: TextAlign.center, style: TextStyle(fontSize: 13, color: Colors.grey.shade700)),
    );
  }
}

// ---------------------------------------------------------------------------
// Shared small widgets, reused by the provider detail page too.
// ---------------------------------------------------------------------------

class VerificationStatusChip extends StatelessWidget {
  final String status;
  // False = the provider never submitted the verification form, so their
  // 'pending' status isn't "awaiting review" — show that instead.
  final bool formSubmitted;
  const VerificationStatusChip({super.key, required this.status, this.formSubmitted = true});

  Color get _color {
    if (!formSubmitted) return Colors.grey.shade600;
    switch (status) {
      case 'verified':
        return Colors.green.shade600;
      case 'rejected':
        return Colors.red.shade600;
      default:
        return Colors.orange.shade700;
    }
  }

  IconData get _icon {
    if (!formSubmitted) return Icons.assignment_late_outlined;
    switch (status) {
      case 'verified':
        return Icons.verified_rounded;
      case 'rejected':
        return Icons.cancel_rounded;
      default:
        return Icons.pending_rounded;
    }
  }

  String get _label {
    if (!formSubmitted) return 'Form Not Submitted';
    switch (status) {
      case 'verified':
        return 'Verified';
      case 'rejected':
        return 'Rejected';
      default:
        return 'Pending Review';
    }
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(color: _color.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(20)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(_icon, size: 12, color: _color),
          const SizedBox(width: 4),
          Text(_label, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: _color)),
        ],
      ),
    );
  }
}

class _Avatar extends StatelessWidget {
  final String? url;
  final IconData fallbackIcon;
  final double radius;
  const _Avatar({required this.url, required this.fallbackIcon, required this.radius});

  @override
  Widget build(BuildContext context) {
    if (url == null) {
      return CircleAvatar(
        radius: radius,
        backgroundColor: kLightGreenBg,
        child: Icon(fallbackIcon, color: kPrimaryGreen, size: radius * 0.9),
      );
    }
    return CircleAvatar(
      radius: radius,
      backgroundColor: kLightGreenBg,
      backgroundImage: NetworkImage('$apiBaseUrl$url'),
    );
  }
}

class _SearchField extends StatelessWidget {
  final TextEditingController controller;
  final String hint;
  final ValueChanged<String> onSubmitted;
  final VoidCallback onCleared;

  const _SearchField({required this.controller, required this.hint, required this.onSubmitted, required this.onCleared});

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: controller,
      textInputAction: TextInputAction.search,
      onSubmitted: onSubmitted,
      decoration: InputDecoration(
        hintText: hint,
        prefixIcon: const Icon(Icons.search_rounded, color: kDarkText),
        suffixIcon: ValueListenableBuilder<TextEditingValue>(
          valueListenable: controller,
          builder: (context, value, _) {
            if (value.text.isEmpty) return const SizedBox.shrink();
            return IconButton(
              icon: const Icon(Icons.close_rounded, size: 18),
              onPressed: () {
                controller.clear();
                onCleared();
              },
            );
          },
        ),
        filled: true,
        fillColor: Colors.white,
        contentPadding: const EdgeInsets.symmetric(vertical: 0, horizontal: 16),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide(color: Colors.grey.shade300)),
        enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide(color: Colors.grey.shade300)),
        focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: kDarkText)),
      ),
    );
  }
}

class _FilterChip extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;
  const _FilterChip({required this.label, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return ChoiceChip(
      label: Text(label),
      selected: selected,
      onSelected: (_) => onTap(),
      selectedColor: kDarkText,
      labelStyle: TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w700,
        color: selected ? Colors.white : kDarkText,
      ),
      backgroundColor: Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20), side: BorderSide(color: Colors.grey.shade300)),
    );
  }
}

class _DetailRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final String value;
  const _DetailRow({required this.icon, required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: Colors.grey.shade500),
          const SizedBox(width: 10),
          SizedBox(width: 110, child: Text(label, style: TextStyle(fontSize: 13, color: Colors.grey.shade700))),
          Expanded(child: Text(value, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: kDarkText))),
        ],
      ),
    );
  }
}

class _ErrorState extends StatelessWidget {
  final String message;
  final VoidCallback onRetry;
  const _ErrorState({required this.message, required this.onRetry});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.error_outline_rounded, size: 40, color: Colors.red.shade400),
            const SizedBox(height: 12),
            Text(message, textAlign: TextAlign.center, style: TextStyle(color: Colors.grey.shade800)),
            const SizedBox(height: 12),
            OutlinedButton(onPressed: onRetry, child: const Text('Retry')),
          ],
        ),
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  final IconData icon;
  final String message;
  const _EmptyState({required this.icon, required this.message});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 40, color: Colors.grey.shade400),
            const SizedBox(height: 12),
            Text(message, textAlign: TextAlign.center, style: TextStyle(color: Colors.grey.shade700)),
          ],
        ),
      ),
    );
  }
}

String _errorText(Object? error) {
  if (error is AdminServiceException) return error.message;
  return 'Something went wrong. Please try again.';
}