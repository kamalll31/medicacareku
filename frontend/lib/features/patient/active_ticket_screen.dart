import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/errors/api_exception.dart';
import '../../providers/live_queue_provider.dart';
import '../../services/websocket_service.dart';
import 'ticket_history_screen.dart';

class ActiveTicketScreen extends ConsumerWidget {
  const ActiveTicketScreen({super.key});

  String _formatStatusLabel(String status) {
    switch (status) {
      case 'BOOKED':
        return 'Terdaftar (Silakan Check-in di Klinik)';
      case 'CHECKED_IN':
        return 'Sudah Check-in (Menunggu Dipanggil)';
      case 'CALLED':
        return 'SEDANG DIPANGGIL — Menuju Ruang Periksa';
      case 'IN_SERVICE':
        return 'Sedang Dilayani Dokter';
      case 'SKIPPED':
        return 'Terlewat (Hubungi Petugas Klinik)';
      case 'COMPLETED':
        return 'Pelayanan Selesai';
      case 'CANCELLED':
        return 'Tiket Dibatalkan';
      default:
        return status;
    }
  }

  Color _statusColor(String status) {
    switch (status) {
      case 'CALLED':
        return Colors.orange.shade800;
      case 'IN_SERVICE':
        return Colors.blue.shade700;
      case 'COMPLETED':
        return Colors.green.shade700;
      case 'CANCELLED':
      case 'SKIPPED':
        return Colors.red.shade700;
      default:
        return Colors.teal.shade700;
    }
  }

  Color _wsBadgeColor(WsConnectionState wsState) {
    switch (wsState) {
      case WsConnectionState.connected:
        return Colors.green;
      case WsConnectionState.reconnecting:
      case WsConnectionState.connecting:
        return Colors.orange;
      case WsConnectionState.disconnected:
        return Colors.red.shade600;
    }
  }

  String _wsBadgeText(WsConnectionState wsState) {
    switch (wsState) {
      case WsConnectionState.connected:
        return 'Live Real-Time Aktif';
      case WsConnectionState.reconnecting:
      case WsConnectionState.connecting:
        return 'Menghubungkan Ulang...';
      case WsConnectionState.disconnected:
        return 'Offline (Tarik untuk Sinkronisasi)';
    }
  }

  Future<void> _confirmCancel(BuildContext context, WidgetRef ref) async {
    if (ref.read(patientQueueProvider).isLoading) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Batalkan Tiket Antrean?'),
        content: const Text(
          'Nomor antrean yang dibatalkan tidak dapat dikembalikan dan Anda harus mengambil nomor baru jika ingin mendaftar kembali.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Kembali'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Ya, Batalkan Tiket'),
          ),
        ],
      ),
    );

    if (confirmed != true) return;

    try {
      await ref.read(patientQueueProvider.notifier).cancelActiveTicket();
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Tiket antrean berhasil dibatalkan.')),
      );
    } catch (e) {
      if (!context.mounted) return;
      final msg = e is ApiException ? e.message : e.toString();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(msg), backgroundColor: Colors.red.shade700),
      );
    }
  }

  Future<void> _confirmClearSkipped(BuildContext context, WidgetRef ref) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Tutup Tiket Terlewat?'),
        content: const Text(
          'Jika Anda masih ingin dilayani menggunakan nomor ini, hubungi petugas klinik terlebih dahulu sebelum menghapus tiket dari perangkat.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Kembali'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Tutup & Ambil Baru'),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      await ref.read(patientQueueProvider.notifier).clearTicket();
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final state = ref.watch(patientQueueProvider);
    final ticket = state.ticketData ?? const {};
    final progress = state.scheduleProgress ?? const {};

    final queueNumber = ticket['queueNumber']?.toString() ?? '-';
    final status = (ticket['status'] ?? 'BOOKED').toString().toUpperCase();
    final patientName = (ticket['patientName'] ?? '-').toString();
    final doctorName = (ticket['doctorName'] ?? '').toString().trim();
    final queueDate = (ticket['queueDate'] ?? '-').toString();

    final isSkipped = status == 'SKIPPED';
    final canCancel = status == 'BOOKED' || status == 'CHECKED_IN';
    final isTerminal =
        status == 'COMPLETED' || status == 'CANCELLED' || isSkipped;

    final rawCurrent = (progress['currentNumber'] as num?)?.toInt() ??
        (ticket['currentNumber'] as num?)?.toInt();
    final currentNumber =
        (rawCurrent != null && rawCurrent > 0) ? '$rawCurrent' : '-';

    final explicitAhead = (ticket['patientsAhead'] as num?)?.toInt();
    final waitingCount = (progress['waitingCount'] as num?)?.toInt();
    final useWaitingFallback =
        explicitAhead == null && !isTerminal && waitingCount != null;
    final aheadLabel = useWaitingFallback ? 'Total Menunggu' : 'Antrean di Depan';
    final aheadValue = explicitAhead != null
        ? '$explicitAhead'
        : (useWaitingFallback ? '$waitingCount' : '-');

    final estimatedWait = (ticket['estimatedWaitMinutes'] as num?)?.toInt();
    final errorMsg = state.errorMessage?.trim() ?? '';

    return Scaffold(
      appBar: AppBar(
        title: const Text('Tiket Antrean Anda'),
        actions: [
          IconButton(
            onPressed: () {
              Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => const TicketHistoryScreen(),
                ),
              );
            },
            icon: const Icon(Icons.history),
            tooltip: 'Riwayat Tiket',
          ),
          IconButton(
            onPressed: state.isLoading
                ? null
                : () =>
                    ref.read(patientQueueProvider.notifier).resyncFromHttp(),
            icon: const Icon(Icons.sync),
            tooltip: 'Sinkronisasi Status',
          ),
        ],
      ),
      body: Column(
        children: [
          if (state.isLoading) const LinearProgressIndicator(minHeight: 3),
          Expanded(
            child: RefreshIndicator(
              onRefresh: () =>
                  ref.read(patientQueueProvider.notifier).resyncFromHttp(),
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.all(16),
                children: [
                  // Indikator WebSocket Real-Time
                  Row(
                    children: [
                      Icon(
                        Icons.circle,
                        size: 12,
                        color: _wsBadgeColor(state.wsState),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _wsBadgeText(state.wsState),
                          style: const TextStyle(fontWeight: FontWeight.w500),
                        ),
                      ),
                    ],
                  ),
                  if (errorMsg.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.errorContainer,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.warning_amber_rounded,
                            size: 20,
                            color: theme.colorScheme.onErrorContainer,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              errorMsg,
                              style: TextStyle(
                                fontSize: 13,
                                color: theme.colorScheme.onErrorContainer,
                              ),
                            ),
                          ),
                          TextButton(
                            onPressed: () => ref
                                .read(patientQueueProvider.notifier)
                                .resyncFromHttp(),
                            child: const Text('Coba Lagi'),
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 12),

                  // Kartu Nomor Antrean Utama
                  Card(
                    elevation: 2,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        vertical: 28,
                        horizontal: 16,
                      ),
                      child: Column(
                        children: [
                          const Text(
                            'NOMOR ANTREAN ANDA',
                            style: TextStyle(
                              letterSpacing: 1.2,
                              fontWeight: FontWeight.w600,
                              color: Colors.black54,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            queueNumber,
                            style: theme.textTheme.displayLarge?.copyWith(
                              fontWeight: FontWeight.bold,
                              color: _statusColor(status),
                            ),
                          ),
                          const SizedBox(height: 12),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 8,
                            ),
                            decoration: BoxDecoration(
                              color:
                                  _statusColor(status).withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: Text(
                              _formatStatusLabel(status),
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontWeight: FontWeight.bold,
                                color: _statusColor(status),
                              ),
                            ),
                          ),
                          const Divider(height: 32),
                          Text('Pasien: $patientName'),
                          if (doctorName.isNotEmpty) ...[
                            const SizedBox(height: 4),
                            Text('Dokter: $doctorName'),
                          ],
                          const SizedBox(height: 4),
                          Text('Tanggal Layanan: $queueDate'),
                          if (state.queueId != null) ...[
                            const SizedBox(height: 4),
                            Text(
                              'ID Tiket: ${state.queueId}',
                              style: const TextStyle(
                                fontSize: 12,
                                color: Colors.black54,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),

                  // Kartu Progres Antrean & Estimasi Waktu Tunggu
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Progres Antrean Saat Ini',
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 16,
                            ),
                          ),
                          const SizedBox(height: 12),
                          Row(
                            children: [
                              Expanded(
                                child: _MetricTile(
                                  label: 'Sedang Dipanggil',
                                  value: currentNumber,
                                ),
                              ),
                              Expanded(
                                child: _MetricTile(
                                  label: aheadLabel,
                                  value: aheadValue,
                                ),
                              ),
                              Expanded(
                                child: _MetricTile(
                                  label: 'Estimasi Tunggu',
                                  value: estimatedWait != null
                                      ? '$estimatedWait mnt'
                                      : '-',
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          const Text(
                            '*Waktu tunggu merupakan estimasi berdasarkan rata-rata durasi pelayanan dan bukan jaminan waktu pasti.',
                            style: TextStyle(
                              fontSize: 12,
                              color: Colors.black54,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 24),

                  if (canCancel)
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.red,
                        side: const BorderSide(color: Colors.red),
                      ),
                      onPressed: state.isLoading
                          ? null
                          : () => _confirmCancel(context, ref),
                      icon: const Icon(Icons.cancel_outlined),
                      label: const Text('Batalkan Tiket Antrean'),
                    ),

                  if (isTerminal) ...[
                    const SizedBox(height: 12),
                    FilledButton.icon(
                      onPressed: isSkipped
                          ? () => _confirmClearSkipped(context, ref)
                          : () => ref
                              .read(patientQueueProvider.notifier)
                              .clearTicket(),
                      icon: const Icon(Icons.add_circle_outline),
                      label: Text(
                        isSkipped
                            ? 'Tutup Tiket & Ambil Baru'
                            : 'Selesai & Ambil Tiket Baru',
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _MetricTile extends StatelessWidget {
  final String label;
  final String value;

  const _MetricTile({
    required this.label,
    required this.value,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Column(
        children: [
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              value,
              style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
            ),
          ),
          const SizedBox(height: 4),
          Text(
            label,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 12, color: Colors.black54),
          ),
        ],
      ),
    );
  }
}