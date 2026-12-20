import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/live_queue_provider.dart';
import '../../services/websocket_service.dart';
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
    if (!mounted) return;
    try {
      await ref.read(patientQueueProvider.notifier).restoreSavedTicket();
    } finally {
      if (mounted) {
        setState(() => _isRestoring = false);
      }
    }

    if (!mounted) return;
    final postRestore = ref.read(patientQueueProvider);
    final errorMsg = postRestore.errorMessage?.trim() ?? '';
    if (!postRestore.hasActiveTicket && errorMsg.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Tiket tersimpan belum dapat dimuat: $errorMsg'),
            duration: const Duration(seconds: 6),
            action: SnackBarAction(
              label: 'Coba Lagi',
              onPressed: _retryRestore,
            ),
          ),
        );
      });
    }
  }

  Future<void> _retryRestore() async {
    if (!mounted) return;
    final current = ref.read(patientQueueProvider);
    if (current.isLoading || current.hasActiveTicket) return;
    await ref.read(patientQueueProvider.notifier).restoreSavedTicket();
  }

  /// Saat kembali ke foreground:
  /// - Jika tiket aktif sudah ada: resync HTTP dan reconnect WS bila disconnected.
  /// - Jika belum ada tiket aktif: coba restore ulang dari SharedPreferences.
  Future<void> _tryRestoreOnResume() async {
    if (_isRestoring || !mounted) return;
    final current = ref.read(patientQueueProvider);
    final notifier = ref.read(patientQueueProvider.notifier);

    if (current.hasActiveTicket) {
      if (!current.isLoading) {
        await notifier.resyncFromHttp();
      }
      if (!mounted) return;
      final latest = ref.read(patientQueueProvider);
      if (latest.hasActiveTicket &&
          latest.wsState == WsConnectionState.disconnected) {
        await notifier.connectRealtime();
      }
      return;
    }

    if (current.isLoading) return;
    await notifier.restoreSavedTicket();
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
