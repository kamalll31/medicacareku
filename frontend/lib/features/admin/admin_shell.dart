import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/live_queue_provider.dart';
import 'admin_dashboard_view.dart';
import 'admin_doctors_view.dart';
import 'admin_queue_board.dart';
import 'admin_schedules_view.dart';

class AdminShell extends ConsumerStatefulWidget {
  final VoidCallback onLogout;

  const AdminShell({
    super.key,
    required this.onLogout,
  });

  @override
  ConsumerState<AdminShell> createState() => _AdminShellState();
}

class _AdminShellState extends ConsumerState<AdminShell> {
  int _selectedIndex = 0;
  int _dashboardRefreshTick = 0;
  int _scheduleRefreshTick = 0;
  bool _isLoggingOut = false;

  @override
  void initState() {
    super.initState();
    Future.microtask(() {
      if (!mounted) return;
      ref.read(adminQueueProvider.notifier).connectRealtime();
    });
  }

  Future<void> _handleLogout() async {
    if (_isLoggingOut) return;
    setState(() => _isLoggingOut = true);
    try {
      await ref.read(adminQueueProvider.notifier).disconnectRealtime();
      await ref.read(authServiceProvider).logout();
      if (mounted) {
        widget.onLogout();
      }
    } finally {
      if (mounted) {
        setState(() => _isLoggingOut = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final auth = ref.watch(authServiceProvider);
    final showEmail =
        auth.adminEmail != null && MediaQuery.sizeOf(context).width >= 680;

    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'MedicaCareku — Dashboard Admin Klinik',
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          if (showEmail)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 220),
                  child: Text(
                    auth.adminEmail!,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            ),
          IconButton(
            tooltip: 'Keluar',
            icon: _isLoggingOut
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.logout),
            onPressed: _isLoggingOut ? null : _handleLogout,
          ),
        ],
      ),
      body: Row(
        children: [
          NavigationRail(
            selectedIndex: _selectedIndex,
            onDestinationSelected: (index) {
              setState(() {
                _selectedIndex = index;
                if (index == 1) {
                  _dashboardRefreshTick++;
                } else if (index == 3) {
                  _scheduleRefreshTick++;
                }
              });
            },
            labelType: NavigationRailLabelType.all,
            destinations: const [
              NavigationRailDestination(
                icon: Icon(Icons.queue_outlined),
                selectedIcon: Icon(Icons.queue),
                label: Text('Antrean'),
              ),
              NavigationRailDestination(
                icon: Icon(Icons.bar_chart_outlined),
                selectedIcon: Icon(Icons.bar_chart),
                label: Text('Statistik'),
              ),
              NavigationRailDestination(
                icon: Icon(Icons.medical_services_outlined),
                selectedIcon: Icon(Icons.medical_services),
                label: Text('Dokter'),
              ),
              NavigationRailDestination(
                icon: Icon(Icons.calendar_month_outlined),
                selectedIcon: Icon(Icons.calendar_month),
                label: Text('Jadwal'),
              ),
            ],
          ),
          const VerticalDivider(width: 1),
          Expanded(
            child: IndexedStack(
              index: _selectedIndex,
              children: [
                const AdminQueueBoard(),
                AdminDashboardView(refreshSignal: _dashboardRefreshTick),
                const AdminDoctorsView(),
                AdminSchedulesView(refreshSignal: _scheduleRefreshTick),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
