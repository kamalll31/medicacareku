import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/queue_ticket.dart';
import '../../services/ticket_history_service.dart';

class TicketHistoryScreen extends ConsumerStatefulWidget {
  const TicketHistoryScreen({super.key});

  @override
  ConsumerState<TicketHistoryScreen> createState() =>
      _TicketHistoryScreenState();
}

class _TicketHistoryScreenState extends ConsumerState<TicketHistoryScreen> {
  bool _isLoading = true;
  String? _errorMessage;
  List<QueueTicket> _items = const [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({bool showLoader = true}) async {
    if (showLoader) {
      setState(() {
        _isLoading = true;
        _errorMessage = null;
      });
    }
    try {
      final list = await ref.read(ticketHistoryServiceProvider).loadHistory();
      if (!mounted) return;
      setState(() {
        _items = list;
        _isLoading = false;
        _errorMessage = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _errorMessage = e.toString();
      });
    }
  }

  Future<void> _confirmDeleteItem(QueueTicket ticket) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Hapus dari Riwayat?'),
        content: Text(
          'Catatan tiket nomor ${ticket.queueNumber} (${ticket.queueDate}) akan dihapus dari perangkat ini. Tiket aktif di server tidak ikut terbatalkan.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Batal'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Hapus'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    await ref.read(ticketHistoryServiceProvider).removeTicket(ticket.queueId);
    if (!mounted) return;
    await _load(showLoader: false);
  }

  Future<void> _confirmClearAll() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Bersihkan Semua Riwayat?'),
        content: const Text(
          'Seluruh catatan riwayat lokal di perangkat ini akan dihapus. Tiket aktif yang sedang berjalan tetap aman.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Batal'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Ya, Bersihkan'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    await ref.read(ticketHistoryServiceProvider).clearHistory();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Riwayat lokal berhasil dibersihkan.')),
    );
    await _load(showLoader: false);
  }

  String _statusLabel(String status) {
    switch (status.toUpperCase()) {
      case 'BOOKED':
        return 'Terdaftar';
      case 'CHECKED_IN':
        return 'Sudah Check-in';
      case 'CALLED':
        return 'Dipanggil';
      case 'IN_SERVICE':
        return 'Dilayani';
      case 'SKIPPED':
        return 'Terlewat';
      case 'COMPLETED':
        return 'Selesai';
      case 'CANCELLED':
        return 'Dibatalkan';
      default:
        return status;
    }
  }

  Color _statusColor(String status) {
    switch (status.toUpperCase()) {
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

  String _formatStamp(String? raw) {
    if (raw == null || raw.trim().isEmpty) return '';
    return raw.replaceFirst('T', ' ').split('.').first;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Riwayat Tiket Lokal'),
        actions: [
          IconButton(
            tooltip: 'Muat Ulang',
            onPressed: _isLoading ? null : () => _load(),
            icon: const Icon(Icons.refresh),
          ),
          IconButton(
            tooltip: 'Bersihkan Riwayat',
            onPressed: _items.isEmpty ? null : _confirmClearAll,
            icon: const Icon(Icons.delete_sweep_outlined),
          ),
        ],
      ),
      body: Column(
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            color: theme.colorScheme.surfaceContainerHighest,
            child: const Row(
              children: [
                Icon(Icons.info_outline, size: 18),
                SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Riwayat hanya tersimpan lokal di perangkat ini (maks. 50 tiket) tanpa menyimpan token tiket.',
                    style: TextStyle(fontSize: 12),
                  ),
                ),
              ],
            ),
          ),
          Expanded(child: _buildBody()),
        ],
      ),
    );
  }

  Widget _buildBody() {
    if (_isLoading) {
      return const Center(child: CircularProgressIndicator());
    }

    if (_errorMessage != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.error_outline, size: 48, color: Colors.red),
              const SizedBox(height: 12),
              Text(_errorMessage!, textAlign: TextAlign.center),
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: () => _load(),
                icon: const Icon(Icons.refresh),
                label: const Text('Coba Lagi'),
              ),
            ],
          ),
        ),
      );
    }

    if (_items.isEmpty) {
      return RefreshIndicator(
        onRefresh: () => _load(showLoader: false),
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.all(24),
          children: const [
            SizedBox(height: 60),
            Icon(Icons.history, size: 56, color: Colors.grey),
            SizedBox(height: 12),
            Text(
              'Belum ada riwayat tiket di perangkat ini.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
            ),
            SizedBox(height: 8),
            Text(
              'Tiket yang Anda ambil pada perangkat ini akan otomatis tercatat di sini.',
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.black54),
            ),
          ],
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: () => _load(showLoader: false),
      child: ListView.separated(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        itemCount: _items.length,
        separatorBuilder: (_, __) => const SizedBox(height: 10),
        itemBuilder: (context, index) {
          final ticket = _items[index];
          final color = _statusColor(ticket.status);
          final doctorLabel = ticket.doctorName.trim().isNotEmpty
              ? ticket.doctorName.trim()
              : (ticket.doctorId.isNotEmpty
                  ? ticket.doctorId
                  : 'Dokter Klinik');
          final latestStamp = _formatStamp(
            ticket.completedAt ??
                ticket.cancelledAt ??
                ticket.startedAt ??
                ticket.calledAt ??
                ticket.checkedInAt ??
                ticket.bookedAt,
          );

          return Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  CircleAvatar(
                    radius: 22,
                    backgroundColor: color.withValues(alpha: 0.14),
                    child: Text(
                      ticket.queueNumber > 0 ? '${ticket.queueNumber}' : '-',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        color: color,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          doctorLabel,
                          style: const TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 15,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Tanggal: ${ticket.queueDate.isEmpty ? '-' : ticket.queueDate}',
                          style: const TextStyle(fontSize: 13),
                        ),
                        if (ticket.patientName.trim().isNotEmpty)
                          Text(
                            'Pasien: ${ticket.patientName}',
                            style: const TextStyle(fontSize: 13),
                          ),
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 3,
                              ),
                              decoration: BoxDecoration(
                                color: color.withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(14),
                              ),
                              child: Text(
                                _statusLabel(ticket.status),
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.bold,
                                  color: color,
                                ),
                              ),
                            ),
                            if (latestStamp.isNotEmpty)
                              Text(
                                latestStamp,
                                style: const TextStyle(
                                  fontSize: 11,
                                  color: Colors.black54,
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'ID: ${ticket.queueId}',
                          style: const TextStyle(
                            fontSize: 11,
                            color: Colors.black54,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Hapus Catatan',
                    onPressed: () => _confirmDeleteItem(ticket),
                    icon: const Icon(Icons.delete_outline),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}
