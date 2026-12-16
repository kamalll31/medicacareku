import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/errors/api_exception.dart';
import '../../providers/live_queue_provider.dart';
import '../../services/api_service.dart';

class AdminSchedulesView extends ConsumerStatefulWidget {
  final int refreshSignal;

  const AdminSchedulesView({
    super.key,
    this.refreshSignal = 0,
  });

  @override
  ConsumerState<AdminSchedulesView> createState() => _AdminSchedulesViewState();
}

class _AdminSchedulesViewState extends ConsumerState<AdminSchedulesView> {
  bool _isLoading = true;
  String? _errorMessage;
  JsonList _doctors = const [];
  JsonList _schedules = const [];

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  @override
  void didUpdateWidget(covariant AdminSchedulesView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.refreshSignal != widget.refreshSignal) {
      _loadData();
    }
  }

  String _todayIso() {
    final now = DateTime.now();
    final y = now.year.toString().padLeft(4, '0');
    final m = now.month.toString().padLeft(2, '0');
    final d = now.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }

  Future<void> _loadData() async {
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      final api = ref.read(apiServiceProvider);
      final docs = await api.getDoctors();
      final scheds = await api.getSchedules();
      if (!mounted) return;
      setState(() {
        _doctors = docs;
        _schedules = scheds;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _errorMessage = e is ApiException ? e.message : e.toString();
      });
    }
  }

  String _doctorNameById(String doctorId) {
    for (final doc in _doctors) {
      final id = (doc['doctorId'] ?? doc['id'] ?? '').toString();
      if (id == doctorId) {
        return (doc['name'] ?? doctorId).toString();
      }
    }
    return doctorId;
  }

  Future<void> _openCreateScheduleDialog() async {
    var activeDoctors =
        _doctors.where((d) => d['isActive'] != false).toList();

    if (activeDoctors.isEmpty) {
      await _loadData();
      if (!mounted) return;
      activeDoctors = _doctors.where((d) => d['isActive'] != false).toList();
    }

    if (activeDoctors.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Tambahkan minimal 1 dokter aktif terlebih dahulu.'),
        ),
      );
      return;
    }

    String selectedDoctorId =
        (activeDoctors.first['doctorId'] ?? activeDoctors.first['id'])
            .toString();
    final dateCtrl = TextEditingController(text: _todayIso());
    final startCtrl = TextEditingController(text: '08:00');
    final endCtrl = TextEditingController(text: '12:00');
    final quotaCtrl = TextEditingController(text: '20');

    final created = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Buat Jadwal Praktik Baru'),
          content: SizedBox(
            width: 440,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'Pilih Dokter',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: activeDoctors.map((doc) {
                    final id = (doc['doctorId'] ?? doc['id']).toString();
                    final label = (doc['name'] ?? id).toString();
                    return ChoiceChip(
                      label: Text(label),
                      selected: selectedDoctorId == id,
                      onSelected: (_) {
                        setDialogState(() {
                          selectedDoctorId = id;
                        });
                      },
                    );
                  }).toList(),
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: dateCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Tanggal Layanan (YYYY-MM-DD)',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: startCtrl,
                        decoration: const InputDecoration(
                          labelText: 'Jam Mulai (HH:MM)',
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: TextField(
                        controller: endCtrl,
                        decoration: const InputDecoration(
                          labelText: 'Jam Selesai (HH:MM)',
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: quotaCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'Kuota Maksimal Pasien',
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
                final quota = int.tryParse(quotaCtrl.text.trim()) ?? 0;
                if (quota < 1) return;
                try {
                  await ref.read(apiServiceProvider).createSchedule(
                        doctorId: selectedDoctorId,
                        serviceDate: dateCtrl.text.trim(),
                        startTime: startCtrl.text.trim(),
                        endTime: endCtrl.text.trim(),
                        quota: quota,
                        status: 'OPEN',
                      );
                  if (ctx.mounted) Navigator.of(ctx).pop(true);
                } catch (e) {
                  if (!ctx.mounted) return;
                  ScaffoldMessenger.of(ctx).showSnackBar(
                    SnackBar(content: Text(e.toString())),
                  );
                }
              },
              child: const Text('Simpan Jadwal'),
            ),
          ],
        ),
      ),
    );

    dateCtrl.dispose();
    startCtrl.dispose();
    endCtrl.dispose();
    quotaCtrl.dispose();

    if (created == true) {
      await _loadData();
    }
  }

  Future<void> _toggleScheduleStatus(JsonMap schedule) async {
    final scheduleId =
        (schedule['scheduleId'] ?? schedule['id'] ?? '').toString();
    if (scheduleId.isEmpty) return;

    final current = (schedule['status'] ?? 'OPEN').toString().toUpperCase();
    final nextStatus = current == 'OPEN' ? 'CLOSED' : 'OPEN';

    try {
      await ref
          .read(apiServiceProvider)
          .updateSchedule(scheduleId, {'status': nextStatus});
      await _loadData();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.toString())),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Jadwal Praktik Dokter',
                style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
              ),
              Row(
                children: [
                  OutlinedButton.icon(
                    onPressed: _loadData,
                    icon: const Icon(Icons.refresh),
                    label: const Text('Muat Ulang'),
                  ),
                  const SizedBox(width: 12),
                  FilledButton.icon(
                    onPressed: _openCreateScheduleDialog,
                    icon: const Icon(Icons.add),
                    label: const Text('Buat Jadwal'),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 16),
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
      return Center(child: Text(_errorMessage!));
    }

    if (_schedules.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.calendar_month_outlined,
                size: 56, color: Colors.grey),
            const SizedBox(height: 12),
            const Text(
              'Belum ada jadwal praktik terdaftar.',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: _openCreateScheduleDialog,
              icon: const Icon(Icons.add),
              label: const Text('Buat Jadwal Pertama'),
            ),
          ],
        ),
      );
    }

    return ListView.separated(
      itemCount: _schedules.length,
      separatorBuilder: (_, __) => const SizedBox(height: 10),
      itemBuilder: (context, index) {
        final s = _schedules[index];
        final doctorId = (s['doctorId'] ?? '').toString();
        final doctorName =
            (s['doctorName'] ?? _doctorNameById(doctorId)).toString();
        final serviceDate = (s['serviceDate'] ?? '-').toString();
        final startTime = (s['startTime'] ?? '--:--').toString();
        final endTime = (s['endTime'] ?? '--:--').toString();
        final quota = (s['quota'] as num?)?.toInt() ?? 0;
        final issued = (s['issuedCount'] as num?)?.toInt() ??
            (s['bookedCount'] as num?)?.toInt() ??
            0;
        final status = (s['status'] ?? 'OPEN').toString().toUpperCase();

        return Card(
          child: ListTile(
            leading: const CircleAvatar(child: Icon(Icons.schedule)),
            title: Text(
              '$doctorName — $serviceDate ($startTime - $endTime)',
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
            subtitle: Text('Terisi: $issued / $quota kuota tiket'),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Chip(
                  label: Text(status),
                  backgroundColor: status == 'OPEN'
                      ? Colors.green.shade100
                      : Colors.orange.shade100,
                ),
                const SizedBox(width: 8),
                OutlinedButton(
                  onPressed: () => _toggleScheduleStatus(s),
                  child: Text(status == 'OPEN' ? 'Tutup Jadwal' : 'Buka Jadwal'),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
