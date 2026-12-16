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

  @override
  void initState() {
    super.initState();
    Future.microtask(() {
      ref.read(adminQueueProvider.notifier).connectRealtime();
    });
  }

  @override
  Widget build(BuildContext context) {
    final auth = ref.watch(authServiceProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('MedicaCareku — Dashboard Admin Klinik'),
        actions: [
          if (auth.adminEmail != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Center(child: Text(auth.adminEmail!)),
            ),
          IconButton(
            tooltip: 'Keluar',
            icon: const Icon(Icons.logout),
            onPressed: () async {
              await ref.read(authServiceProvider).logout();
              widget.onLogout();
            },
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
