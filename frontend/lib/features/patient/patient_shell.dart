import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/live_queue_provider.dart';
import 'active_ticket_screen.dart';
import 'doctor_list_screen.dart';

class PatientShell extends ConsumerStatefulWidget {
  const PatientShell({super.key});

  @override
  ConsumerState<PatientShell> createState() => _PatientShellState();
}

class _PatientShellState extends ConsumerState<PatientShell>
    with WidgetsBindingObserver {
  bool _isRestoring = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    Future.microtask(_initialRestore);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _tryRestoreOnResume();
    }
  }

  /// Restore awal saat aplikasi pertama dibuka — menampilkan splash
  /// sampai percobaan selesai.
  Future<void> _initialRestore() async {
    try {
      await ref.read(patientQueueProvider.notifier).restoreSavedTicket();
    } finally {
      if (mounted) {
        setState(() => _isRestoring = false);
      }
    }
  }

  /// Restore saat aplikasi kembali ke foreground (mis. setelah keluar
  /// atau setelah jaringan pulih). Hanya jalan jika belum ada tiket aktif
  /// dan tidak sedang ada proses restore lain.
  Future<void> _tryRestoreOnResume() async {
    if (_isRestoring) return; // masih splash awal
    final current = ref.read(patientQueueProvider);
    if (current.isLoading || current.hasActiveTicket) return;

    await ref.read(patientQueueProvider.notifier).restoreSavedTicket();
  }

  @override
  Widget build(BuildContext context) {
    final queueState = ref.watch(patientQueueProvider);

    if (_isRestoring) {
      return const Scaffold(
        body: Center(
          child: CircularProgressIndicator(),
        ),
      );
    }

    if (queueState.hasActiveTicket) {
      return const ActiveTicketScreen();
    }

    return const DoctorListScreen();
  }
}