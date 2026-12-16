import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/errors/api_exception.dart';
import '../../providers/live_queue_provider.dart';
import '../../services/api_service.dart';
import '../../services/websocket_service.dart';

class AdminQueueBoard extends ConsumerStatefulWidget {
  const AdminQueueBoard({super.key});

  @override
  ConsumerState<AdminQueueBoard> createState() => _AdminQueueBoardState();
}

class _AdminQueueBoardState extends ConsumerState<AdminQueueBoard> {
  JsonList _schedules = const [];
  JsonList _doctors = const [];
  String _selectedScheduleId = '';

  @override
  void initState() {
    super.initState();
    Future.microtask(_initBoard);
  }

  String _todayIso() {
    final now = DateTime.now();
    final y = now.year.toString().padLeft(4, '0');
    final m = now.month.toString().padLeft(2, '0');
    final d = now.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }

  Future<void> _initBoard() async {
    final api = ref.read(apiServiceProvider);
    try {
      final docs = await api.getDoctors();
      final scheds = await api.getSchedules();
      if (!mounted) return;
      setState(() {
        _doctors = docs;
        _schedules = scheds;
        if (_selectedScheduleId.isEmpty && scheds.isNotEmpty) {
          _selectedScheduleId =
              (scheds.first['scheduleId'] ?? scheds.first['id'] ?? '')
                  .toString();
        }
      });
    } catch (_) {}

    await ref.read(adminQueueProvider.notifier).loadQueues(
          scheduleId: _selectedScheduleId,
          date: _todayIso(),
        );
  }

  String _scheduleLabel(JsonMap s) {
    final docId = (s['doctorId'] ?? '').toString();
    String docName = (s['doctorName'] ?? '').toString();
    if (docName.isEmpty) {
      for (final d in _doctors) {
        if ((d['doctorId'] ?? d['id']).toString() == docId) {
          docName = (d['name'] ?? docId).toString();
          break;
        }
      }
    }
    final date = (s['serviceDate'] ?? '').toString();
    final start = (s['startTime'] ?? '').toString();
    final end = (s['endTime'] ?? '').toString();
    final timeRange = end.isNotEmpty ? '$start - $end' : start;
    return '$docName ($date $timeRange)';
  }

  Future<void> _runQueueAction(Future<JsonMap> Function() action) async {
    try {
      await action();
      await ref.read(adminQueueProvider.notifier).refreshQueues();
    } catch (e) {
      if (!mounted) return;
      final msg = e is ApiException ? e.message : e.toString();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(msg), backgroundColor: Colors.red.shade700),
      );
    }
  }

  Future<void> _openWalkInDialog() async {
    if (_selectedScheduleId.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Pilih atau buat jadwal praktik terlebih dahulu.'),
        ),
      );
      return;
    }

    final nameCtrl = TextEditingController();
    final phoneCtrl = TextEditingController();

    final created = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Daftarkan Pasien Walk-In'),
        content: SizedBox(
          width: 400,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: nameCtrl,
                decoration: const InputDecoration(
                  labelText: 'Nama Pasien',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: phoneCtrl,
                keyboardType: TextInputType.phone,
                decoration: const InputDecoration(
                  labelText: 'Nomor Telepon',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Batal'),
          ),
          FilledButton(
            onPressed: () async {
              if (nameCtrl.text.trim().length < 2) return;
              try {
                await ref.read(apiServiceProvider).createWalkInTicket(
                      scheduleId: _selectedScheduleId,
                      patientName: nameCtrl.text,
                      patientPhone: phoneCtrl.text,
                    );
                if (ctx.mounted) Navigator.of(ctx).pop(true);
              } catch (e) {
                if (!ctx.mounted) return;
                ScaffoldMessenger.of(ctx).showSnackBar(
                  SnackBar(content: Text(e.toString())),
                );
              }
            },
            child: const Text('Terbitkan Tiket'),
          ),
        ],
      ),
    );

    nameCtrl.dispose();
    phoneCtrl.dispose();

    if (created == true) {
      await ref.read(adminQueueProvider.notifier).refreshQueues();
    }
  }

  Color _statusBadgeColor(String status) {
    switch (status) {
      case 'BOOKED':
        return Colors.blueGrey.shade100;
      case 'CHECKED_IN':
        return Colors.teal.shade100;
      case 'CALLED':
        return Colors.orange.shade200;
      case 'IN_SERVICE':
        return Colors.blue.shade200;
      case 'COMPLETED':
        return Colors.green.shade200;
      case 'SKIPPED':
      case 'CANCELLED':
        return Colors.red.shade100;
      default:
        return Colors.grey.shade200;
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(adminQueueProvider);
    final api = ref.read(apiServiceProvider);
    final progress = state.scheduleProgress ?? const {};
    final currentNumber = progress['currentNumber']?.toString() ?? '-';
    final waitingCount = progress['waitingCount']?.toString() ?? '-';

    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 12,
            runSpacing: 12,
            children: [
              Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 12,
                runSpacing: 8,
                children: [
                  Text(
                    'Kontrol Antrean Real-Time',
                    style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                  ),
                  Chip(
                    avatar: Icon(
                      Icons.circle,
                      size: 12,
                      color: state.wsState == WsConnectionState.connected
                          ? Colors.green
                          : Colors.orange,
                    ),
                    label: Text('WS: ${state.wsState.name}'),
                  ),
                ],
              ),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    onPressed: _initBoard,
                    icon: const Icon(Icons.refresh),
                    label: const Text('Sinkronisasi'),
                  ),
                  OutlinedButton.icon(
                    onPressed: _openWalkInDialog,
                    icon: const Icon(Icons.person_add_alt_1),
                    label: const Text('Daftar Walk-In'),
                  ),
                  FilledButton.icon(
                    onPressed: _selectedScheduleId.isEmpty
                        ? null
                        : () => _runQueueAction(
                              () => api.callNextQueue(_selectedScheduleId),
                            ),
                    icon: const Icon(Icons.campaign),
                    label: const Text('Panggil Berikutnya'),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 16),

          if (_schedules.isNotEmpty)
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: _schedules.map((s) {
                  final id = (s['scheduleId'] ?? s['id'] ?? '').toString();
                  return Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text(_scheduleLabel(s)),
                      selected: _selectedScheduleId == id,
                      onSelected: (_) {
                        setState(() {
                          _selectedScheduleId = id;
                        });
                        ref.read(adminQueueProvider.notifier).loadQueues(
                              scheduleId: id,
                              date: _todayIso(),
                            );
                      },
                    ),
                  );
                }).toList(),
              ),
            ),
          const SizedBox(height: 16),

          Row(
            children: [
              Expanded(
                child: Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('Nomor Sedang Dipanggil'),
                        const SizedBox(height: 4),
                        Text(
                          currentNumber,
                          style: Theme.of(context)
                              .textTheme
                              .headlineMedium
                              ?.copyWith(fontWeight: FontWeight.bold),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('Sisa Menunggu'),
                        const SizedBox(height: 4),
                        Text(
                          waitingCount,
                          style: Theme.of(context)
                              .textTheme
                              .headlineMedium
                              ?.copyWith(fontWeight: FontWeight.bold),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('Total Tiket Jadwal'),
                        const SizedBox(height: 4),
                        Text(
                          '${state.queues.length}',
                          style: Theme.of(context)
                              .textTheme
                              .headlineMedium
                              ?.copyWith(fontWeight: FontWeight.bold),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),

          Expanded(
            child: state.isLoading
                ? const Center(child: CircularProgressIndicator())
                : state.queues.isEmpty
                    ? const Center(
                        child: Text(
                          'Belum ada tiket antrean pada jadwal ini. Silakan ambil tiket dari Aplikasi Pasien atau tombol Daftar Walk-In.',
                        ),
                      )
                    : ListView.separated(
                        itemCount: state.queues.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 8),
                        itemBuilder: (context, index) {
                          final q = state.queues[index];
                          final queueId =
                              (q['queueId'] ?? q['id'] ?? '').toString();
                          final number =
                              (q['queueNumber'] ?? '-').toString();
                          final patientName =
                              (q['patientName'] ?? '-').toString();
                          final patientPhone =
                              (q['patientPhone'] ?? '-').toString();
                          final status = (q['status'] ?? 'BOOKED')
                              .toString()
                              .toUpperCase();

                          return Card(
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 16,
                                vertical: 12,
                              ),
                              child: Row(
                                children: [
                                  CircleAvatar(
                                    radius: 24,
                                    child: Text(
                                      number,
                                      style: const TextStyle(
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 16),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          patientName,
                                          style: const TextStyle(
                                            fontWeight: FontWeight.bold,
                                            fontSize: 16,
                                          ),
                                        ),
                                        Text('Telp: $patientPhone'),
                                      ],
                                    ),
                                  ),
                                  Chip(
                                    label: Text(status),
                                    backgroundColor: _statusBadgeColor(status),
                                  ),
                                  const SizedBox(width: 12),
                                  Wrap(
                                    spacing: 6,
                                    children: [
                                      if (status == 'BOOKED')
                                        OutlinedButton(
                                          onPressed: () => _runQueueAction(
                                            () => api.checkInQueue(queueId),
                                          ),
                                          child: const Text('Check-in'),
                                        ),
                                      if (status == 'BOOKED' ||
                                          status == 'CHECKED_IN' ||
                                          status == 'SKIPPED')
                                        FilledButton.tonal(
                                          onPressed: () => _runQueueAction(
                                            () => api.callQueue(queueId),
                                          ),
                                          child: const Text('Panggil'),
                                        ),
                                      if (status == 'CALLED')
                                        FilledButton(
                                          onPressed: () => _runQueueAction(
                                            () => api.startQueue(queueId),
                                          ),
                                          child: const Text('Mulai'),
                                        ),
                                      if (status == 'CALLED')
                                        OutlinedButton(
                                          onPressed: () => _runQueueAction(
                                            () => api.skipQueue(queueId),
                                          ),
                                          child: const Text('Lewati'),
                                        ),
                                      if (status == 'IN_SERVICE' ||
                                          status == 'CALLED')
                                        FilledButton(
                                          style: FilledButton.styleFrom(
                                            backgroundColor:
                                                Colors.green.shade700,
                                          ),
                                          onPressed: () => _runQueueAction(
                                            () => api.completeQueue(queueId),
                                          ),
                                          child: const Text('Selesai'),
                                        ),
                                      if (status == 'BOOKED' ||
                                          status == 'CHECKED_IN' ||
                                          status == 'CALLED')
                                        TextButton(
                                          style: TextButton.styleFrom(
                                            foregroundColor: Colors.red,
                                          ),
                                          onPressed: () => _runQueueAction(
                                            () =>
                                                api.cancelQueueByAdmin(queueId),
                                          ),
                                          child: const Text('Batal'),
                                        ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
          ),
        ],
      ),
    );
  }
}
