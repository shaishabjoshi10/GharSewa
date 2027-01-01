import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../main.dart';
import '../models/booking.dart';
import '../models/emergency_provider.dart';
import '../models/provider_profile.dart';
import '../models/provider_schedule.dart';
import '../models/service_rating.dart';
import '../services/api_config.dart';
import 'provider_earnings_page.dart';
import 'provider_wallet_page.dart';
import '../services/booking_service.dart';
import '../services/provider_service.dart';
import '../services/service_rating_service.dart';
import '../services/wallet_service.dart';
import '../models/wallet.dart';
import '../utils/device_location.dart';
import '../utils/nepal_time.dart';
import '../widgets/availability_switch_card.dart';
import '../widgets/incoming_emergency_card.dart';
import '../widgets/profile_picture_picker.dart';
import '../widgets/notification_bell.dart';
import '../widgets/profile_menu_tile.dart';
import 'provider_booking_details_page.dart';
import 'complete_profile.dart';
import 'provider_availability_page.dart';
import 'provider_bookings.dart';
import 'schedule_details_page.dart';
import 'help_support_page.dart';
import 'login.dart';

class ServiceProviderHomePage extends StatefulWidget {
  final String providerName;
  final String accessToken;

  const ServiceProviderHomePage({
    super.key,
    required this.accessToken,
    this.providerName = 'Provider Name',
  });

  @override
  State<ServiceProviderHomePage> createState() => _ServiceProviderHomePageState();
}

class _ServiceProviderHomePageState extends State<ServiceProviderHomePage> with WidgetsBindingObserver {
  int _navIndex = 0;
  static const int _profileTabIndex = 2;

  ProviderProfile? _profile;
  WorkingSchedule? _schedule;
  bool _loadingProfile = true;
  String? _profileError;

  // Customers rate the overall service, not individual providers, so what a
  // provider sees here is the overall rating of the service they offer.
  List<ServiceRating> _serviceRatings = [];
  bool _loadingServiceRatings = true;
  Timer? _locationTimer;
  Timer? _bookingsTimer;
  bool _updatingLocation = false;
  // Last successful live-location report, or why the last attempt failed —
  // shown under the availability switch so a provider can see whether they
  // are really discoverable.
  DateTime? _lastLocationSync;
  String? _locationSyncError;

  ServiceRating? get _serviceRating {
    final category = _profile?.serviceCategory;
    if (category == null) return null;
    for (final r in _serviceRatings) {
      if (r.serviceCategory == category) return r;
    }
    return null;
  }

  bool _togglingAvailability = false;

  List<Booking> _allBookings = [];
  List<Booking> _pendingBookings = [];
  List<Booking> _acceptedBookings = [];
  bool _loadingBookings = true;
  WalletSummary? _walletSummary;

  // See _respondToBooking — guards against a double-tap firing a second
  // status-change request for a booking whose first request hasn't
  // finished yet.
  final Set<String> _updatingBookingIds = {};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _loadProfile();
    _loadSchedule();
    _loadBookings();
    _loadServiceRatings();
    _loadWalletSummary();
    // While emergency-available, the provider re-sends their position every
    // 30 seconds so nearby customers can find them.
    _locationTimer = Timer.periodic(const Duration(seconds: 30), (_) => _syncCurrentLocation());
    // Requests can be time-critical, so quietly poll for new ones instead
    // of waiting for the provider to reopen the screen.
    _bookingsTimer = Timer.periodic(const Duration(seconds: 15), (_) {
      if (mounted && !_loadingBookings) _loadBookings(silent: true);
      if (mounted) _loadWalletSummary();
    });
  }

  Future<void> _syncCurrentLocation() async {
    // Only providers switched on for emergencies publish a live location;
    // everyone else's position is never sent or stored.
    final profile = _profile;
    if (profile == null ||
        !profile.emergencyAvailable ||
        !kEmergencyCategories.contains(profile.serviceCategory)) {
      return;
    }
    if (_updatingLocation) return;
    _updatingLocation = true;
    try {
      final position = await DeviceLocation.getBest();
      await ProviderService.updateCurrentLocation(
        accessToken: widget.accessToken,
        latitude: position.latitude,
        longitude: position.longitude,
      );
      if (!mounted) return;
      setState(() {
        _lastLocationSync = DateTime.now();
        _locationSyncError = null;
      });
    } catch (e) {
      // A temporary GPS or network failure must not break the app, but it is
      // recorded so the provider can see their location is not being shared.
      if (!mounted) return;
      setState(() => _locationSyncError = e.toString());
    } finally {
      _updatingLocation = false;
    }
  }

  // Timers do not run while the app is backgrounded or the screen is locked,
  // so report the position again the moment the provider comes back.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) {
      _syncCurrentLocation();
      if (!_loadingBookings) _loadBookings(silent: true);
      _loadWalletSummary();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _locationTimer?.cancel();
    _bookingsTimer?.cancel();
    super.dispose();
  }

  Future<void> _loadServiceRatings() async {
    try {
      final ratings = await ServiceRatingService.getServiceRatings(widget.accessToken);
      if (!mounted) return;
      setState(() {
        _serviceRatings = ratings;
        _loadingServiceRatings = false;
      });
    } catch (_) {
      // The rating is informational — if it can't load, the tile just shows
      // a dash rather than an error banner.
      if (!mounted) return;
      setState(() => _loadingServiceRatings = false);
    }
  }

  Future<void> _loadWalletSummary() async {
    try {
      final summary = await WalletService.getSummary(widget.accessToken);
      if (mounted) setState(() => _walletSummary = summary);
    } catch (_) {
      // Wallet availability is also enforced by the API; keep the last known
      // value if a transient refresh fails.
    }
  }

  bool get _walletBlocked => (_walletSummary?.balance ?? 0) <= -500;

  Future<void> _loadBookings({bool silent = false}) async {
    // Bookings are refreshed on open, every 15s, on app resume and after
    // returning from a booking screen.
    if (!silent) {
      setState(() {
        _loadingBookings = true;
      });
    }

    try {
      final bookings = await BookingService.getMyBookings(accessToken: widget.accessToken);
      if (!mounted) return;
      setState(() {
        _allBookings = bookings;
        _pendingBookings = bookings.where((b) => b.status == 'pending').toList();
        _acceptedBookings = bookings.where((b) => b.status == 'accepted').toList();
        _loadingBookings = false;
      });
    } on BookingServiceException {
      if (!mounted) return;
      setState(() {
        _loadingBookings = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loadingBookings = false;
      });
    }
  }

  Future<void> _respondToBooking(Booking booking, String status) async {
    // Without this guard, a double-tap (or a slow connection) can fire a
    // second status-change request after the first has already succeeded;
    // the backend correctly rejects that redundant transition, which would
    // otherwise surface as a confusing error even though the original
    // action worked.
    if (_updatingBookingIds.contains(booking.id)) return;
    setState(() => _updatingBookingIds.add(booking.id));
    try {
      await BookingService.updateStatus(
        accessToken: widget.accessToken,
        bookingId: booking.id,
        status: status,
      );
      await _loadBookings();
      await _loadWalletSummary();
    } on BookingServiceException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.message), backgroundColor: Colors.red.shade600),
      );
    } finally {
      if (mounted) setState(() => _updatingBookingIds.remove(booking.id));
    }
  }

  int _todayAcceptedCount() {
    final now = nepalNow();
    return _acceptedBookings.where((b) {
      final d = b.preferredDateNepal;
      return d != null && d.year == now.year && d.month == now.month && d.day == now.day;
    }).length;
  }

  Future<void> _loadProfile() async {
    setState(() {
      _loadingProfile = true;
      _profileError = null;
    });

    try {
      final profile = await ProviderService.getMyProfile(widget.accessToken);
      if (!mounted) return;
      setState(() {
        _profile = profile;
        _loadingProfile = false;
      });
      // Already switched ON from an earlier session: refresh the live
      // position straight away instead of waiting for the next tick.
      _syncCurrentLocation();
    } on ProviderServiceException catch (e) {
      if (!mounted) return;
      setState(() {
        _profileError = e.message;
        _loadingProfile = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _profileError = 'Something went wrong loading your profile.';
        _loadingProfile = false;
      });
    }
  }

  /// Full, absolute URL for the current profile picture, or null.
  String? get _profilePictureFullUrl =>
      _profile?.profilePictureUrl != null ? '$apiBaseUrl${_profile!.profilePictureUrl}' : null;

  Future<String?> _uploadOwnProfilePicture(File file) async {
    final updated = await ProviderService.uploadProfilePicture(
      accessToken: widget.accessToken,
      file: file,
    );
    return updated.profilePictureUrl;
  }

  void _onProfilePictureUpdated(String? newUrl) {
    if (_profile == null) return;
    setState(() => _profile = _profile!.copyWithProfilePicture(newUrl));
  }

  void _onNavTap(int index) {
    if (index == _profileTabIndex) {
      _showProfileMenu(context);
      return;
    }
    if (index == 1) {
      // "Bookings" — pushes the full list instead of switching an in-page tab.
      Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => ProviderBookingsPage(accessToken: widget.accessToken)),
      ).then((_) => _loadBookings());
      return;
    }
    setState(() => _navIndex = index);
  }

  void _showProfileMenu(BuildContext context) {
    final pageContext = context; // outer page context, stays valid after the sheet closes
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.white,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (context) {
        // Wrapped in a StatefulBuilder so the avatar reflects a picture
        // change immediately, without needing to close and reopen the sheet.
        return StatefulBuilder(
          builder: (context, setSheetState) {
            return SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 40,
                        height: 4,
                        margin: const EdgeInsets.only(bottom: 16),
                        decoration: BoxDecoration(
                          color: Colors.grey.shade300,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                      Row(
                        children: [
                          ProfilePictureAvatar(
                            radius: 26,
                            placeholderIcon: Icons.engineering_rounded,
                            imageUrl: _profilePictureFullUrl,
                            uploadPicture: _uploadOwnProfilePicture,
                            onPictureUpdated: (newUrl) {
                              _onProfilePictureUpdated(newUrl);
                              setSheetState(() {});
                            },
                          ),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(widget.providerName,
                                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                                Row(
                                  children: [
                                    const Icon(Icons.star_rounded, size: 14, color: Colors.amber),
                                    const SizedBox(width: 2),
                                    Text(
                                      _loadingProfile || _loadingServiceRatings
                                          ? 'Loading…'
                                          : _serviceRating?.hasReviews == true
                                          ? '${_serviceRating!.rating.toStringAsFixed(1)} Service rating (${_serviceRating!.reviewsCount})'
                                          : '— Service rating',
                                      style: TextStyle(fontSize: 14, color: Colors.grey.shade700),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const Divider(height: 32),
                      ProfileMenuTile(
                        icon: Icons.person_outline_rounded,
                        label: 'Edit Profile',
                        onTap: () async {
                          Navigator.pop(context);
                          if (_profile == null) return;
                          final updated = await Navigator.push<bool>(
                            context,
                            MaterialPageRoute(
                              builder: (_) => CompleteProfilePage(
                                accessToken: widget.accessToken,
                                currentProfile: _profile!,
                              ),
                            ),
                          );
                          if (updated == true) {
                            _loadProfile();
                          }
                        },
                      ),
                      ProfileMenuTile(
                        icon: Icons.event_available_outlined,
                        label: 'Availability',
                        onTap: () {
                          Navigator.pop(context);
                          _openAvailability();
                        },
                      ),
                      ProfileMenuTile(
                        icon: Icons.account_balance_wallet_outlined,
                        label: 'Earnings',
                        onTap: () {
                          Navigator.pop(context);
                          Navigator.push(
                            pageContext,
                            MaterialPageRoute(
                              builder: (_) => ProviderEarningsPage(accessToken: widget.accessToken),
                            ),
                          );
                        },
                      ),
                      ProfileMenuTile(
                        icon: Icons.wallet_rounded,
                        label: 'Wallet',
                        onTap: () {
                          Navigator.pop(context);
                          Navigator.push(
                            pageContext,
                            MaterialPageRoute(
                              builder: (_) => ProviderWalletPage(accessToken: widget.accessToken),
                            ),
                          ).then((_) {
                            _loadWalletSummary();
                            _loadBookings(silent: true);
                          });
                        },
                      ),
                      ProfileMenuTile(
                        icon: Icons.help_outline_rounded,
                        label: 'Help & Support',
                        onTap: () {
                          Navigator.pop(context);
                          Navigator.push(
                            pageContext,
                            MaterialPageRoute(
                              builder: (_) => HelpSupportPage(
                                accessToken: widget.accessToken,
                                isProvider: true,
                              ),
                            ),
                          );
                        },
                      ),
                      ProfileMenuTile(
                        icon: Icons.settings_outlined,
                        label: 'Settings',
                        onTap: () {
                          Navigator.pop(context);
                          // TODO: navigate to settings page
                        },
                      ),
                      const Divider(height: 24),
                      ProfileMenuTile(
                        icon: Icons.logout_rounded,
                        label: 'Log Out',
                        isDestructive: true,
                        onTap: () {
                          Navigator.pop(context);
                          _confirmLogout(pageContext);
                        },
                      ),
                      const SizedBox(height: 8),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  Future<void> _confirmLogout(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Log Out'),
        content: const Text('Are you sure you want to logout?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            style: TextButton.styleFrom(foregroundColor: Colors.red.shade600),
            child: const Text('Log Out'),
          ),
        ],
      ),
    );

    if (confirmed == true && context.mounted) {
      // TODO: clear auth session before navigating back
      Navigator.pushAndRemoveUntil(
        context,
        MaterialPageRoute(builder: (_) => const LoginPage(role: UserRole.provider)),
            (route) => false,
      );
    }
  }

  // ── Small helpers ──────────────────────────────────────────────────

  static const _cardBorder = Color(0xFFE9EFEB);
  static const _pageBg = Color(0xFFF7F9F8);

  String _greeting() {
    final h = DateTime.now().hour;
    if (h < 12) return 'Good morning';
    if (h < 17) return 'Good afternoon';
    return 'Good evening';
  }

  String get _firstName {
    final full = (_profile?.name.isNotEmpty == true ? _profile!.name : widget.providerName).trim();
    return full.isEmpty ? 'there' : full.split(RegExp(r'\s+')).first;
  }

  String _timeAgo(DateTime t) {
    final d = DateTime.now().difference(t.toLocal());
    if (d.inMinutes < 1) return 'Just now';
    if (d.inMinutes < 60) return '${d.inMinutes}m ago';
    if (d.inHours < 24) return '${d.inHours}h ago';
    if (d.inDays < 7) return '${d.inDays}d ago';
    return '${(d.inDays / 7).floor()}w ago';
  }

  /// Latest finished bookings (completed, declined or cancelled), newest first.
  List<Booking> get _recentActivity {
    const finished = {'completed', 'rejected', 'cancelled'};
    final done = _allBookings.where((b) => finished.contains(b.status)).toList()
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return done.take(4).toList();
  }

  Future<void> _openBooking(Booking b) async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ProviderBookingDetailsPage(
          accessToken: widget.accessToken,
          booking: b,
          isVerified: _profile?.isVerified ?? false,
        ),
      ),
    );
    if (!mounted) return;
    _loadBookings();
  }

  void _openAllBookings() {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => ProviderBookingsPage(accessToken: widget.accessToken)),
    ).then((_) {
      if (mounted) _loadBookings();
    });
  }

  /// Schedule → "View All": a dedicated Schedule Details page listing every
  /// scheduled job. (Not the Bookings page — that is [_openAllBookings].)
  void _openScheduleDetails() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ScheduleDetailsPage(
          accessToken: widget.accessToken,
          isVerified: _profile?.isVerified ?? false,
        ),
      ),
    ).then((_) {
      if (mounted) _loadBookings();
    });
  }

  // ── Header ─────────────────────────────────────────────────────────

  /// Small avatar; tapping opens the profile menu, which holds the
  /// picture uploader (same pattern as the customer home).
  Widget _buildProfileButton() {
    final url = _profilePictureFullUrl;
    return GestureDetector(
      onTap: () => _showProfileMenu(context),
      child: Container(
        padding: const EdgeInsets.all(2),
        decoration: const BoxDecoration(color: Colors.white, shape: BoxShape.circle),
        child: CircleAvatar(
          radius: 22,
          backgroundColor: kLightGreenBg,
          backgroundImage: url != null ? NetworkImage(url) : null,
          onBackgroundImageError: url != null ? (_, _) {} : null,
          child: url == null
              ? const Icon(Icons.engineering_rounded, color: kPrimaryGreen, size: 22)
              : null,
        ),
      ),
    );
  }

  Widget _buildNotificationButton() {
    return NotificationBell(
      accessToken: widget.accessToken,
      size: 42,
      iconSize: 23,
    );
  }

  /// Switches emergency availability (emergency service only; normal bookings
  /// are unaffected). ON only takes effect once the provider's real GPS
  /// position has been saved together with it; OFF removes them from
  /// customers' nearby list immediately.
  Future<void> _toggleAvailability(bool value) async {
    if (_togglingAvailability || _profile == null) return;
    setState(() => _togglingAvailability = true);
    try {
      final position = value ? await DeviceLocation.getBest() : null;
      final updated = await ProviderService.setEmergencyAvailability(
        accessToken: widget.accessToken,
        available: value,
        latitude: position?.latitude,
        longitude: position?.longitude,
      );
      if (!mounted) return;
      setState(() {
        _profile = updated;
        _lastLocationSync = value ? DateTime.now() : null;
        _locationSyncError = null;
      });
    } on DeviceLocationException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.message), backgroundColor: Colors.red.shade600),
      );
    } on ProviderServiceException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.message), backgroundColor: Colors.red.shade600),
      );
    } finally {
      if (mounted) setState(() => _togglingAvailability = false);
    }
  }

  Widget _buildAvailabilityToggle() {
    if (_loadingProfile || _profile == null) return const SizedBox.shrink();
    // Only Electrical and Plumbing providers can be found by location, so
    // only they share a position and see this switch.
    if (!kEmergencyCategories.contains(_profile!.serviceCategory)) return const SizedBox.shrink();
    final available = _profile!.emergencyAvailable;
    return Container(
      margin: const EdgeInsets.only(top: 12),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        children: [
          Icon(available ? Icons.circle : Icons.circle_outlined, size: 10, color: available ? Colors.lightGreenAccent : Colors.white70),
          const SizedBox(width: 7),
          Expanded(
            child: Text(
              _togglingAvailability
                  ? 'Updating...'
                  : (available ? 'Available for emergency requests' : 'Unavailable for emergency requests'),
              style: const TextStyle(fontSize: 13, color: Colors.white, fontWeight: FontWeight.w700),
            ),
          ),
          Switch.adaptive(
            value: available,
            onChanged: _togglingAvailability ? null : _toggleAvailability,
            activeThumbColor: Colors.white,
            activeTrackColor: Colors.lightGreen,
            inactiveThumbColor: Colors.white70,
            inactiveTrackColor: Colors.white24,
          ),
        ],
      ),
    );
  }

  /// Working hours, for the summary on the availability card. Failing to load
  /// them only leaves that line generic.
  Future<void> _loadSchedule() async {
    try {
      final schedule = await ProviderService.getMySchedule(widget.accessToken);
      if (mounted) setState(() => _schedule = schedule);
    } catch (_) {
      // keep whatever was shown before
    }
  }

  Future<void> _openAvailability() async {
    final profile = _profile;
    if (profile == null) return;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ProviderAvailabilityPage(
          accessToken: widget.accessToken,
          initialAvailable: profile.availability,
        ),
      ),
    );
    if (!mounted) return;
    _loadProfile();
    _loadSchedule();
  }

  /// Quick Available / Unavailable switch, with the working hours underneath
  /// and a way into the full availability page.
  Widget _buildAvailabilityCard() {
    final profile = _profile;
    if (_loadingProfile || profile == null) return const SizedBox.shrink();
    final schedule = _schedule;
    final hours = schedule == null
        ? 'Working days & hours'
        : (schedule.workingHoursLabel ?? 'Set your working days & hours');
    return AvailabilitySwitchCard(
      accessToken: widget.accessToken,
      available: profile.availability,
      onUpdated: (updated) => setState(() => _profile = updated),
      footer: InkWell(
        onTap: _openAvailability,
        borderRadius: const BorderRadius.vertical(bottom: Radius.circular(18)),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 14, 12),
          child: Row(
            children: [
              Icon(Icons.schedule_rounded, size: 18, color: Colors.grey.shade700),
              const SizedBox(width: 10),
              Expanded(
                child: Text(hours, style: TextStyle(fontSize: 14, color: Colors.grey.shade800)),
              ),
              const Text('Manage', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: kPrimaryGreen)),
              const Icon(Icons.chevron_right_rounded, size: 20, color: kPrimaryGreen),
            ],
          ),
        ),
      ),
    );
  }

  /// Small line under the switch saying whether the provider can actually be
  /// found right now (verified? location being shared?).
  Widget _buildAvailabilityStatus() {
    final profile = _profile;
    if (_loadingProfile || profile == null || !profile.emergencyAvailable) return const SizedBox.shrink();
    if (!kEmergencyCategories.contains(profile.serviceCategory)) return const SizedBox.shrink();

    String? text;
    Color color = Colors.white70;
    if (profile.verificationStatus != 'verified') {
      text = 'Not visible to customers until an admin verifies your profile.';
      color = Colors.amberAccent;
    } else if (!profile.availability) {
      text = 'Hidden from customers while you are set to Unavailable.';
      color = Colors.amberAccent;
    } else if (_locationSyncError != null) {
      text = 'Location not being shared: $_locationSyncError';
      color = Colors.amberAccent;
    } else if (_lastLocationSync != null) {
      final secs = DateTime.now().difference(_lastLocationSync!).inSeconds;
      text = secs < 60 ? 'Location shared just now' : 'Location shared ${secs ~/ 60} min ago';
    }
    if (text == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 6, left: 4),
      child: Text(text, style: TextStyle(fontSize: 12, color: color)),
    );
  }

  Widget _buildStatusLine() {
    if (_loadingProfile) {
      return Text('Loading your profile…',
          style: TextStyle(fontSize: 14, color: Colors.white.withValues(alpha: 0.8)));
    }
    if (_profileError != null) {
      return Row(
        children: [
          const Icon(Icons.error_outline_rounded, size: 16, color: Colors.white),
          const SizedBox(width: 6),
          Flexible(
            child: Text(_profileError!,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 13, color: Colors.white)),
          ),
          TextButton(
            onPressed: _loadProfile,
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: const Text('Retry',
                style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
          ),
        ],
      );
    }
    final verified = _profile?.verificationStatus == 'verified';
    return Row(
      children: [
        Flexible(
          child: Text(
            _profile?.displayRole ?? 'Service Provider',
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 14, color: Colors.white.withValues(alpha: 0.85)),
          ),
        ),
        if (_profile != null) ...[
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
            decoration: BoxDecoration(
              color: verified ? Colors.white : Colors.orange.shade50,
              borderRadius: BorderRadius.circular(20),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  verified ? Icons.verified_rounded : Icons.hourglass_top_rounded,
                  size: 12,
                  color: verified ? kPrimaryGreen : Colors.orange.shade800,
                ),
                const SizedBox(width: 4),
                Text(
                  verified ? 'Verified' : 'Pending Verification',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: verified ? kPrimaryGreen : Colors.orange.shade800,
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  // Extra bottom padding leaves room for the stats card to overlap the
  // header's lower edge.
  Widget _buildHeader(double topInset) {
    return Container(
      padding: EdgeInsets.fromLTRB(20, topInset + 12, 20, 60),
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          colors: [kPrimaryGreen, kAccentGreen],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.only(
          bottomLeft: Radius.circular(28),
          bottomRight: Radius.circular(28),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _buildProfileButton(),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _greeting(),
                      style: TextStyle(fontSize: 13, color: Colors.white.withValues(alpha: 0.8)),
                    ),
                    Text(
                      _firstName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                        color: Colors.white,
                      ),
                    ),
                  ],
                ),
              ),
              _buildNotificationButton(),
            ],
          ),
          const SizedBox(height: 22),
          const Text(
            'Ready to serve today?',
            style: TextStyle(
              fontSize: 28,
              fontWeight: FontWeight.w800,
              color: Colors.white,
              height: 1.2,
              letterSpacing: -0.4,
            ),
          ),
          const SizedBox(height: 8),
          _buildStatusLine(),
          _buildAvailabilityToggle(),
          _buildAvailabilityStatus(),
        ],
      ),
    );
  }

  // ── Floating stats card ────────────────────────────────────────────

  static const double _statsCardMinHeight = 104;
  static const double _statsOverhang = 48; // how far the card hangs below the header

  Widget _buildStatsCard() {
    Widget divider() => Container(width: 1, margin: const EdgeInsets.symmetric(vertical: 6), color: _cardBorder);
    final completed = _allBookings.where((b) => b.status == 'completed').length;

    // The card sizes itself to its content (with a minimum height) instead
    // of a fixed height, and caps the system text scale, so large-font
    // settings can't push the stats past the card's edge.
    return MediaQuery(
      data: MediaQuery.of(context).copyWith(
        textScaler: MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.15),
      ),
      child: Container(
        constraints: const BoxConstraints(minHeight: _statsCardMinHeight),
        padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 8),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(22),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.10),
              blurRadius: 24,
              offset: const Offset(0, 10),
            ),
          ],
        ),
        child: IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _StatItem(
                icon: Icons.assignment_outlined,
                value: _loadingBookings ? '…' : '${_pendingBookings.length}',
                label: 'Requests',
              ),
              divider(),
              _StatItem(
                icon: Icons.calendar_today_outlined,
                value: _loadingBookings ? '…' : '${_todayAcceptedCount()}',
                label: 'Today',
              ),
              divider(),
              _StatItem(
                icon: Icons.check_circle_outline_rounded,
                value: _loadingBookings ? '…' : '$completed',
                label: 'Completed',
              ),
              divider(),
              _StatItem(
                icon: Icons.star_outline_rounded,
                value: _loadingProfile || _loadingServiceRatings
                    ? '…'
                    : _serviceRating?.hasReviews == true
                    ? _serviceRating!.rating.toStringAsFixed(1)
                    : '—',
                label: 'Rating',
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ── Profile / verification notices ─────────────────────────────────

  Widget _noticeBox({required Widget child}) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.orange.shade50,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: Colors.orange.shade200),
      ),
      child: child,
    );
  }

  Widget _buildCompleteProfileNotice() {
    return InkWell(
      borderRadius: BorderRadius.circular(18),
      onTap: () async {
        final updated = await Navigator.push<bool>(
          context,
          MaterialPageRoute(
            builder: (_) => CompleteProfilePage(
              accessToken: widget.accessToken,
              currentProfile: _profile!,
            ),
          ),
        );
        if (updated == true) _loadProfile();
      },
      child: _noticeBox(
        child: Row(
          children: [
            Icon(Icons.info_outline_rounded, color: Colors.orange.shade800),
            const SizedBox(width: 10),
            const Expanded(
              child: Text(
                'Complete your profile to start getting bookings.',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
              ),
            ),
            Icon(Icons.chevron_right_rounded, color: Colors.orange.shade800),
          ],
        ),
      ),
    );
  }

  Widget _buildPendingVerificationNotice() {
    return _noticeBox(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.hourglass_top_rounded, color: Colors.orange.shade800),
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
                  "An admin is reviewing your documents. You'll be able to accept booking "
                      "requests as soon as your account is verified.",
                  style: TextStyle(fontSize: 13, color: Colors.orange.shade800),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ── Sections ───────────────────────────────────────────────────────

  Widget _sectionHeader(String title, {VoidCallback? onViewAll}) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(title, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: kDarkText)),
        if (onViewAll != null)
          TextButton(
            onPressed: onViewAll,
            style: TextButton.styleFrom(
              padding: EdgeInsets.zero,
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: const Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('View All', style: TextStyle(color: kPrimaryGreen, fontWeight: FontWeight.w700)),
                SizedBox(width: 2),
                Icon(Icons.arrow_forward_ios_rounded, size: 12, color: kPrimaryGreen),
              ],
            ),
          ),
      ],
    );
  }

  BoxDecoration get _sectionDecoration => BoxDecoration(
    color: Colors.white,
    borderRadius: BorderRadius.circular(20),
    border: Border.all(color: _cardBorder),
  );

  Widget _emptyState(IconData icon, String message) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 30, horizontal: 16),
      decoration: _sectionDecoration,
      child: Column(
        children: [
          Container(
            width: 48,
            height: 48,
            decoration: const BoxDecoration(color: kLightGreenBg, shape: BoxShape.circle),
            child: Icon(icon, size: 24, color: kPrimaryGreen),
          ),
          const SizedBox(height: 12),
          Text(message, style: TextStyle(fontSize: 14, color: Colors.grey.shade700)),
        ],
      ),
    );
  }

  /// "Job · Category" line with the price on the right, shared by the
  /// request cards and the schedule rows.
  Widget _jobLine(Booking b) {
    if (b.jobTitle == null && b.serviceCategory == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Row(
        children: [
          Flexible(
            child: Text(
              b.jobTitle != null && b.serviceCategory != null
                  ? '${b.jobTitle} · ${b.serviceCategory}'
                  : b.displayTitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 13, color: Colors.grey.shade700),
            ),
          ),
          if (b.hasPrice) ...[
            const SizedBox(width: 8),
            Text(
              b.priceLabel!,
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: kPrimaryGreen),
            ),
          ],
        ],
      ),
    );
  }

  Widget _addressLine(Booking b) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(Icons.location_on_outlined, size: 13, color: Colors.grey.shade600),
        const SizedBox(width: 4),
        Expanded(
          child: Text(b.address, style: TextStyle(fontSize: 13, color: Colors.grey.shade700)),
        ),
      ],
    );
  }

  Widget _buildRequestCard(Booking b) {
    final isUpdating = _updatingBookingIds.contains(b.id);
    final verified = _profile?.isVerified == true;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: isUpdating ? null : () => _openBooking(b),
        child: Opacity(
          opacity: isUpdating ? 0.5 : 1,
          child: Container(
            padding: const EdgeInsets.all(16),
            decoration: _sectionDecoration,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(b.customerName, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
                    ),
                  ],
                ),
                // The job requested and what it pays, so a provider can
                // judge an incoming request before accepting it.
                _jobLine(b),
                const SizedBox(height: 8),
                _addressLine(b),
                const SizedBox(height: 14),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: isUpdating ? null : () => _respondToBooking(b, 'rejected'),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: Colors.red.shade600,
                          side: BorderSide(color: Colors.red.shade200),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                        ),
                        child: const Text('Decline'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: FilledButton(
                        // Declining never needs verification — only accepting a
                        // job does, so that's the only action gated here.
                        onPressed: (isUpdating || !verified || _walletBlocked) ? null : () => _respondToBooking(b, 'accepted'),
                        style: FilledButton.styleFrom(
                          backgroundColor: kPrimaryGreen,
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                        ),
                        child: isUpdating
                            ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                        )
                            : const Text('Accept'),
                      ),
                    ),
                  ],
                ),
                if (_walletBlocked) ...[
                  const SizedBox(height: 8),
                  Text(
                    'New bookings are paused: wallet limit reached (Rs. -500). Recharge until your balance is above Rs. -500.',
                    style: TextStyle(fontSize: 12, color: Colors.red.shade700, fontWeight: FontWeight.w600),
                  ),
                ],
                if (!verified) ...[
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Icon(Icons.hourglass_top_rounded, size: 13, color: Colors.orange.shade800),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Text(
                          'Verification required to accept new jobs.',
                          style: TextStyle(fontSize: 12, color: Colors.orange.shade800, fontWeight: FontWeight.w500),
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  static const _weekdayNames = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  static const _monthNames = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

  /// Confirmed bookings ordered by their scheduled date and time. Bookings
  /// with no date at all go last.
  List<Booking> get _scheduledBookings {
    final list = List<Booking>.of(_acceptedBookings);
    list.sort((a, b) {
      final x = a.scheduledAt;
      final y = b.scheduledAt;
      if (x == null && y == null) return a.id.compareTo(b.id);
      if (x == null) return 1;
      if (y == null) return -1;
      final byTime = x.compareTo(y);
      return byTime != 0 ? byTime : a.id.compareTo(b.id);
    });
    return list;
  }

  String _dayLabel(DateTime day) {
    switch (daysFromTodayInNepal(day)) {
      case 0:
        return 'Today';
      case 1:
        return 'Tomorrow';
      case -1:
        return 'Yesterday';
    }
    final weekday = _weekdayNames[day.weekday - 1];
    return '$weekday, ${day.day} ${_monthNames[day.month - 1]} ${day.year}';
  }

  Widget _buildScheduleSection() {
    final bookings = _scheduledBookings;
    if (bookings.isEmpty) {
      return _emptyState(Icons.event_available_outlined, 'No appointments scheduled.');
    }

    // Group by each booking's own date, so a booking appears once, under the
    // day it is actually scheduled for. The list is already in date/time
    // order, so groups come out in order too.
    final groups = <DateTime?, List<Booking>>{};
    for (final b in bookings) {
      final at = b.scheduledAt;
      final day = at == null ? null : DateTime.utc(at.year, at.month, at.day);
      groups.putIfAbsent(day, () => []).add(b);
    }

    return Container(
      decoration: _sectionDecoration,
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          for (final entry in groups.entries) ...[
            _buildScheduleDayHeader(entry.key),
            for (var i = 0; i < entry.value.length; i++) ...[
              _buildScheduleRow(entry.value[i]),
              if (i != entry.value.length - 1) const Divider(height: 1, color: _cardBorder),
            ],
          ],
        ],
      ),
    );
  }

  Widget _buildScheduleDayHeader(DateTime? day) {
    final overdue = day != null && daysFromTodayInNepal(day) < 0;
    return Container(
      width: double.infinity,
      color: const Color(0xFFF4F7F5),
      padding: const EdgeInsets.fromLTRB(14, 9, 14, 8),
      child: Row(
        children: [
          Text(
            day == null ? 'Date not set' : _dayLabel(day),
            style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: kDarkText),
          ),
          if (overdue) ...[
            const SizedBox(width: 8),
            Text('Overdue', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Colors.orange.shade800)),
          ],
        ],
      ),
    );
  }

  Widget _buildScheduleRow(Booking b) {
    final at = b.scheduledAt;
    return InkWell(
      onTap: () => _openBooking(b),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 42,
              height: 42,
              decoration: BoxDecoration(
                color: kLightGreenBg,
                borderRadius: BorderRadius.circular(13),
              ),
              child: const Icon(Icons.handyman_outlined, size: 20, color: kPrimaryGreen),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(b.customerName, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
                  _jobLine(b),
                  const SizedBox(height: 4),
                  _addressLine(b),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                if (at != null)
                  Text(
                    TimeOfDay(hour: at.hour, minute: at.minute).format(context),
                    style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: kDarkText),
                  ),
                if (at != null) const SizedBox(height: 5),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: kLightGreenBg,
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: const Text('Confirmed',
                      style: TextStyle(fontSize: 12, color: kPrimaryGreen, fontWeight: FontWeight.w700)),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildActivitySection() {
    final items = _recentActivity;
    if (items.isEmpty) {
      return _emptyState(Icons.history_rounded, 'No recent activity yet.');
    }
    return Container(
      decoration: _sectionDecoration,
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: List.generate(items.length, (i) {
          final b = items[i];
          final (IconData icon, Color color, String label) = switch (b.status) {
            'completed' => (Icons.check_circle_rounded, kPrimaryGreen, 'Completed'),
            'rejected' => (Icons.cancel_rounded, Colors.red.shade600, 'Declined'),
            _ => (Icons.remove_circle_rounded, Colors.grey.shade600, 'Cancelled'),
          };
          return Column(
            children: [
              InkWell(
                onTap: () => _openBooking(b),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                  child: Row(
                    children: [
                      Icon(icon, size: 26, color: color),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(b.customerName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
                            const SizedBox(height: 2),
                            Text(b.displayTitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 13, color: Colors.grey.shade700)),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Text(label,
                              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: color)),
                          const SizedBox(height: 2),
                          Text(_timeAgo(b.updatedAt),
                              style: TextStyle(fontSize: 12, color: Colors.grey.shade700)),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              if (i != items.length - 1) const Divider(height: 1, color: _cardBorder),
            ],
          );
        }),
      ),
    );
  }

  // ── Build ──────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final topInset = MediaQuery.of(context).padding.top;
    final showCompleteNotice = !_loadingProfile && _profile != null && !_profile!.isComplete;
    final showPendingNotice =
        !_loadingProfile && _profile != null && _profile!.isComplete && !_profile!.isVerified;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      // Green header runs up under the status bar, so use light icons.
      value: SystemUiOverlayStyle.light.copyWith(statusBarColor: Colors.transparent),
      child: Scaffold(
        backgroundColor: _pageBg,
        body: CustomScrollView(
          slivers: [
            // Gradient header with the stats card floating over its lower edge.
            SliverToBoxAdapter(
              child: Stack(
                clipBehavior: Clip.none,
                fit: StackFit.passthrough,
                children: [
                  _buildHeader(topInset),
                  Positioned(
                    left: 20,
                    right: 20,
                    bottom: -_statsOverhang,
                    child: _buildStatsCard(),
                  ),
                ],
              ),
            ),
            const SliverToBoxAdapter(child: SizedBox(height: _statsOverhang + 32)),

            // Complete-profile nudge — and, once the profile itself is
            // complete, a "Pending Verification" nudge instead. The two
            // are mutually exclusive on purpose: an admin can't verify an
            // incomplete submission, so a provider is always in exactly
            // one of these states until they're actually verified.
            if (showCompleteNotice)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
                  child: _buildCompleteProfileNotice(),
                ),
              )
            else if (showPendingNotice)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
                  child: _buildPendingVerificationNotice(),
                ),
              ),

            // Available / Unavailable switch and working hours
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
                child: _buildAvailabilityCard(),
              ),
            ),

            if (_walletBlocked)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
                  child: Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: Colors.red.shade50,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: Colors.red.shade200),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.account_balance_wallet_outlined, color: Colors.red.shade700),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'Booking paused. Your wallet is at ${_walletSummary?.balanceLabel ?? "Rs. -500"}; recharge until it is above Rs. -500 to accept normal or emergency bookings.',
                            style: TextStyle(color: Colors.red.shade800, fontWeight: FontWeight.w600),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),

            // Emergency requests offered to this provider (accept / reject)
            SliverToBoxAdapter(
              child: IncomingEmergencyList(
                accessToken: widget.accessToken,
                canAccept: !_walletBlocked,
                onAccepted: () {
                  _loadBookings();
                  _loadWalletSummary();
                },
              ),
            ),

            // New requests — pending bookings awaiting a response
            if (!_loadingBookings && _pendingBookings.isNotEmpty) ...[
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                sliver: SliverToBoxAdapter(child: _sectionHeader('New Requests')),
              ),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                sliver: SliverList(
                  delegate: SliverChildBuilderDelegate(
                        (context, index) => _buildRequestCard(_pendingBookings[index]),
                    childCount: _pendingBookings.length,
                  ),
                ),
              ),
            ],

            // Schedule
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
              sliver: SliverToBoxAdapter(
                child: _sectionHeader('Schedule', onViewAll: _openScheduleDetails),
              ),
            ),
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 28),
              sliver: SliverToBoxAdapter(child: _buildScheduleSection()),
            ),

            // Recent activity
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
              sliver: SliverToBoxAdapter(
                child: _sectionHeader('Recent Activity', onViewAll: _openAllBookings),
              ),
            ),
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 32),
              sliver: SliverToBoxAdapter(child: _buildActivitySection()),
            ),
          ],
        ),
        bottomNavigationBar: NavigationBar(
          selectedIndex: _navIndex,
          onDestinationSelected: _onNavTap,
          backgroundColor: Colors.white,
          indicatorColor: kLightGreenBg,
          destinations: const [
            NavigationDestination(icon: Icon(Icons.home_outlined), selectedIcon: Icon(Icons.home_rounded, color: kPrimaryGreen), label: 'Home'),
            NavigationDestination(icon: Icon(Icons.calendar_today_outlined), selectedIcon: Icon(Icons.calendar_today_rounded, color: kPrimaryGreen), label: 'Bookings'),
            NavigationDestination(icon: Icon(Icons.person_outline_rounded), selectedIcon: Icon(Icons.person_rounded, color: kPrimaryGreen), label: 'Profile'),
          ],
        ),
      ),
    );
  }
}

class _StatItem extends StatelessWidget {
  final IconData icon;
  final String value;
  final String label;

  const _StatItem({required this.icon, required this.value, required this.label});

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, color: kPrimaryGreen, size: 20),
          const SizedBox(height: 6),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              value,
              style: const TextStyle(color: kDarkText, fontSize: 20, fontWeight: FontWeight.w800, height: 1.1),
            ),
          ),
          const SizedBox(height: 2),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              label,
              maxLines: 1,
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.grey.shade700, fontSize: 12, height: 1.2),
            ),
          ),
        ],
      ),
    );
  }
}