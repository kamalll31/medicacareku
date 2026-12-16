import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/errors/api_exception.dart';
import '../../providers/live_queue_provider.dart';
import '../../services/websocket_service.dart';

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

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(patientQueueProvider);
    final ticket = state.ticketData ?? const {};
    final progress = state.scheduleProgress ?? const {};

    final queueNumber = ticket['queueNumber']?.toString() ?? '-';
    final status = (ticket['status'] ?? 'BOOKED').toString().toUpperCase();
    final patientName = (ticket['patientName'] ?? '-').toString();
    final queueDate = (ticket['queueDate'] ?? '-').toString();

    final currentNumber = progress['currentNumber']?.toString() ??
        ticket['currentNumber']?.toString() ??
        '-';
    final patientsAhead = (ticket['patientsAhead'] as num?)?.toInt() ??
        (progress['waitingCount'] as num?)?.toInt();
    final estimatedWait = (ticket['estimatedWaitMinutes'] as num?)?.toInt();

    final canCancel = status == 'BOOKED' || status == 'CHECKED_IN';
    final isTerminal =
        status == 'COMPLETED' || status == 'CANCELLED' || status == 'SKIPPED';

    return Scaffold(
      appBar: AppBar(
        title: const Text('Tiket Antrean Anda'),
        actions: [
          IconButton(
            onPressed: () =>
                ref.read(patientQueueProvider.notifier).resyncFromHttp(),
            icon: const Icon(Icons.sync),
            tooltip: 'Sinkronisasi Status',
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () =>
            ref.read(patientQueueProvider.notifier).resyncFromHttp(),
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            // Indikator WebSocket Real-Time
            Row(
              children: [
                Icon(
                  Icons.circle,
                  size: 12,
                  color: state.wsState == WsConnectionState.connected
                      ? Colors.green
                      : Colors.orange,
                ),
                const SizedBox(width: 8),
                Text(
                  _wsBadgeText(state.wsState),
                  style: const TextStyle(fontWeight: FontWeight.w500),
                ),
              ],
            ),
            const SizedBox(height: 12),

            // Kartu Nomor Antrean Utama
            Card(
              elevation: 2,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 16),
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
                      style: Theme.of(context).textTheme.displayLarge?.copyWith(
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
                        color: _statusColor(status).withValues(alpha: 0.12),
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
                      mainAxisAlignment: MainAxisAlignment.spaceAround,
                      children: [
                        _MetricTile(
                          label: 'Sedang Dipanggil',
                          value: currentNumber,
                        ),
                        _MetricTile(
                          label: 'Antrean di Depan',
                          value: patientsAhead != null ? '$patientsAhead' : '-',
                        ),
                        _MetricTile(
                          label: 'Estimasi Tunggu',
                          value: estimatedWait != null
                              ? '$estimatedWait mnt'
                              : '-',
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    const Text(
                      '*Waktu tunggu merupakan estimasi berdasarkan rata-rata durasi pelayanan dan bukan jaminan waktu pasti.',
                      style: TextStyle(fontSize: 12, color: Colors.black54),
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
                onPressed: () =>
                    ref.read(patientQueueProvider.notifier).clearTicket(),
                icon: const Icon(Icons.add_circle_outline),
                label: const Text('Selesai & Ambil Tiket Baru'),
              ),
            ],
          ],
        ),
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
    return Column(
      children: [
        Text(
          value,
          style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                fontWeight: FontWeight.bold,
              ),
        ),
        const SizedBox(height: 4),
        Text(
          label,
          style: const TextStyle(fontSize: 12, color: Colors.black54),
        ),
      ],
    );
  }
}
