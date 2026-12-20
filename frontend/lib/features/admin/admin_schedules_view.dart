import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/errors/api_exception.dart';
import '../../models/doctor.dart';
import '../../models/schedule.dart';
import '../../providers/live_queue_provider.dart';

String _formatIsoDate(DateTime dt) {
  final y = dt.year.toString().padLeft(4, '0');
  final m = dt.month.toString().padLeft(2, '0');
  final d = dt.day.toString().padLeft(2, '0');
  return '$y-$m-$d';
}

bool _isValidIsoDate(String value) {
  final match = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(value);
  if (match == null) return false;
  final y = int.parse(match.group(1)!);
  final m = int.parse(match.group(2)!);
  final d = int.parse(match.group(3)!);
  final dt = DateTime(y, m, d);
  return dt.year == y && dt.month == m && dt.day == d;
}

int? _parseTimeMinutes(String value) {
  final match = RegExp(r'^(\d{2}):(\d{2})$').firstMatch(value);
  if (match == null) return null;
  final h = int.parse(match.group(1)!);
  final m = int.parse(match.group(2)!);
  if (h < 0 || h > 23 || m < 0 || m > 59) return null;
  return h * 60 + m;
}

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
  List<Doctor> _doctors = const [];
  List<Schedule> _schedules = const [];
  final Set<String> _busyScheduleIds = {};
  int _requestId = 0;

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  @override
  void didUpdateWidget(covariant AdminSchedulesView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.refreshSignal != widget.refreshSignal) {
      _loadData(showLoader: _schedules.isEmpty);
    }
  }

  Future<void> _loadData({bool showLoader = true}) async {
    final reqId = ++_requestId;
    if (showLoader || _schedules.isEmpty) {
      setState(() {
        _isLoading = true;
        _errorMessage = null;
      });
    } else {
      setState(() {
        _errorMessage = null;
      });
    }

    try {
      final api = ref.read(apiServiceProvider);
      final results = await Future.wait<Object>([
        api.fetchDoctors(),
        api.fetchSchedules(),
      ]);
      if (!mounted || reqId != _requestId) return;
      setState(() {
        _doctors = results[0] as List<Doctor>;
        _schedules = results[1] as List<Schedule>;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted || reqId != _requestId) return;
      final message = e is ApiException ? e.message : e.toString();
      if (_schedules.isNotEmpty && !showLoader) {
        setState(() => _isLoading = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(message)),
        );
      } else {
        setState(() {
          _isLoading = false;
          _errorMessage = message;
        });
      }
    }
  }

  String _doctorNameById(String doctorId) {
    for (final doc in _doctors) {
      if (doc.doctorId == doctorId && doc.name.isNotEmpty) {
        return doc.name;
      }
    }
    return doctorId;
  }

  Future<void> _openCreateScheduleDialog() async {
    if (_isLoading) return;

    var activeDoctors =
        _doctors.where((d) => d.isActive && d.doctorId.isNotEmpty).toList();

    if (activeDoctors.isEmpty) {
      await _loadData();
      if (!mounted || _errorMessage != null) return;
      activeDoctors =
          _doctors.where((d) => d.isActive && d.doctorId.isNotEmpty).toList();
    }

    if (activeDoctors.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Tambahkan minimal 1 dokter aktif terlebih dahulu.'),
        ),
      );
      return;
    }

    final created = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _CreateScheduleDialog(activeDoctors: activeDoctors),
    );

    if (created == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Jadwal praktik berhasil dibuat.')),
      );
      await _loadData(showLoader: false);
    }
  }

  Future<void> _toggleScheduleStatus(Schedule schedule) async {
    final scheduleId = schedule.scheduleId;
    if (scheduleId.isEmpty || _busyScheduleIds.contains(scheduleId)) return;

    final isClosing = schedule.status.toUpperCase() == 'OPEN';
    final nextStatus = isClosing ? 'CLOSED' : 'OPEN';

    if (isClosing) {
      final doctorName = schedule.doctorName.isNotEmpty
          ? schedule.doctorName
          : _doctorNameById(schedule.doctorId);
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Tutup Jadwal Praktik?'),
          content: Text(
            'Jadwal $doctorName (${schedule.serviceDate}, ${schedule.startTime} - ${schedule.endTime}) tidak akan menerima tiket baru hingga dibuka kembali.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Batal'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('Ya, Tutup Jadwal'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
    }

    setState(() => _busyScheduleIds.add(scheduleId));
    try {
      await ref
          .read(apiServiceProvider)
          .updateSchedule(scheduleId, {'status': nextStatus});
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            isClosing ? 'Jadwal berhasil ditutup.' : 'Jadwal berhasil dibuka.',
          ),
        ),
      );
      await _loadData(showLoader: false);
    } catch (e) {
      if (!mounted) return;
      final message = e is ApiException ? e.message : e.toString();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(message), backgroundColor: Colors.red.shade700),
      );
    } finally {
      if (mounted) {
        setState(() => _busyScheduleIds.remove(scheduleId));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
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
              Text(
                'Jadwal Praktik Dokter',
                style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
              ),
              Wrap(
                spacing: 12,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    onPressed: _isLoading ? null : () => _loadData(),
                    icon: const Icon(Icons.refresh),
                    label: const Text('Muat Ulang'),
                  ),
                  FilledButton.icon(
                    onPressed: _isLoading ? null : _openCreateScheduleDialog,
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
                onPressed: () => _loadData(),
                icon: const Icon(Icons.refresh),
                label: const Text('Coba Lagi'),
              ),
            ],
          ),
        ),
      );
    }

    if (_schedules.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.calendar_month_outlined,
              size: 56,
              color: Colors.grey,
            ),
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

    return RefreshIndicator(
      onRefresh: () => _loadData(showLoader: false),
      child: ListView.separated(
        physics: const AlwaysScrollableScrollPhysics(),
        itemCount: _schedules.length,
        separatorBuilder: (_, __) => const SizedBox(height: 10),
        itemBuilder: (context, index) {
          final s = _schedules[index];
          final doctorName = s.doctorName.isNotEmpty
              ? s.doctorName
              : _doctorNameById(s.doctorId);
          final serviceDate = s.serviceDate.isEmpty ? '-' : s.serviceDate;
          final startTime = s.startTime.isEmpty ? '--:--' : s.startTime;
          final endTime = s.endTime.isEmpty ? '--:--' : s.endTime;
          final isOpen = s.status == 'OPEN';
          final isBusy = _busyScheduleIds.contains(s.scheduleId);

          return Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 12,
                runSpacing: 12,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const CircleAvatar(child: Icon(Icons.schedule)),
                      const SizedBox(width: 12),
                      Flexible(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '$doctorName — $serviceDate ($startTime - $endTime)',
                              style:
                                  const TextStyle(fontWeight: FontWeight.bold),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              'Terisi: ${s.issuedCount} / ${s.quota} kuota tiket (sisa ${s.remainingQuota})',
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Chip(
                        label: Text(s.status),
                        backgroundColor: isOpen
                            ? Colors.green.shade100
                            : Colors.orange.shade100,
                      ),
                      OutlinedButton(
                        onPressed: (isBusy || s.scheduleId.isEmpty)
                            ? null
                            : () => _toggleScheduleStatus(s),
                        child: isBusy
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2),
                              )
                            : Text(isOpen ? 'Tutup Jadwal' : 'Buka Jadwal'),
                      ),
                    ],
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

class _CreateScheduleDialog extends ConsumerStatefulWidget {
  final List<Doctor> activeDoctors;

  const _CreateScheduleDialog({required this.activeDoctors});

  @override
  ConsumerState<_CreateScheduleDialog> createState() =>
      _CreateScheduleDialogState();
}

class _CreateScheduleDialogState extends ConsumerState<_CreateScheduleDialog> {
  final _formKey = GlobalKey<FormState>();
  late String _selectedDoctorId;
  late final TextEditingController _dateCtrl;
  late final TextEditingController _startCtrl;
  late final TextEditingController _endCtrl;
  late final TextEditingController _quotaCtrl;
  bool _isSaving = false;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _selectedDoctorId = widget.activeDoctors.first.doctorId;
    _dateCtrl = TextEditingController(text: _formatIsoDate(DateTime.now()));
    _startCtrl = TextEditingController(text: '08:00');
    _endCtrl = TextEditingController(text: '12:00');
    _quotaCtrl = TextEditingController(text: '20');
  }

  @override
  void dispose() {
    _dateCtrl.dispose();
    _startCtrl.dispose();
    _endCtrl.dispose();
    _quotaCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final first = DateTime(2024);
    final last = DateTime(2035, 12, 31);
    var initial = DateTime.tryParse(_dateCtrl.text.trim()) ?? DateTime.now();
    if (initial.isBefore(first)) initial = first;
    if (initial.isAfter(last)) initial = last;

    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: first,
      lastDate: last,
    );
    if (picked != null && mounted) {
      setState(() {
        _dateCtrl.text = _formatIsoDate(picked);
      });
    }
  }

  Future<void> _save() async {
    if (_isSaving) return;
    if (!(_formKey.currentState?.validate() ?? false)) return;

    final quota = int.parse(_quotaCtrl.text.trim());
    setState(() {
      _isSaving = true;
      _errorMessage = null;
    });

    try {
      await ref.read(apiServiceProvider).createSchedule(
            doctorId: _selectedDoctorId,
            serviceDate: _dateCtrl.text.trim(),
            startTime: _startCtrl.text.trim(),
            endTime: _endCtrl.text.trim(),
            quota: quota,
            status: 'OPEN',
          );
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isSaving = false;
        _errorMessage = e is ApiException ? e.message : e.toString();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return PopScope(
      canPop: !_isSaving,
      child: AlertDialog(
        title: const Text('Buat Jadwal Praktik Baru'),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(
            child: Form(
              key: _formKey,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_errorMessage != null) ...[
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.errorContainer,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        _errorMessage!,
                        style: TextStyle(
                          color: theme.colorScheme.onErrorContainer,
                          fontSize: 13,
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                  ],
                  const Text(
                    'Pilih Dokter',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: widget.activeDoctors.map((doc) {
                      final label = doc.name.isNotEmpty ? doc.name : doc.doctorId;
                      return ChoiceChip(
                        label: Text(label),
                        selected: _selectedDoctorId == doc.doctorId,
                        onSelected: _isSaving
                            ? null
                            : (_) {
                                setState(() => _selectedDoctorId = doc.doctorId);
                              },
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 16),
                  TextFormField(
                    controller: _dateCtrl,
                    enabled: !_isSaving,
                    decoration: InputDecoration(
                      labelText: 'Tanggal Layanan (YYYY-MM-DD)',
                      border: const OutlineInputBorder(),
                      suffixIcon: IconButton(
                        tooltip: 'Pilih Tanggal',
                        onPressed: _isSaving ? null : _pickDate,
                        icon: const Icon(Icons.calendar_today),
                      ),
                    ),
                    validator: (value) {
                      final v = (value ?? '').trim();
                      if (!_isValidIsoDate(v)) {
                        return 'Gunakan tanggal valid format YYYY-MM-DD.';
                      }
                      return null;
                    },
                  ),
                  const SizedBox(height: 12),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: TextFormField(
                          controller: _startCtrl,
                          enabled: !_isSaving,
                          decoration: const InputDecoration(
                            labelText: 'Jam Mulai (HH:MM)',
                            border: OutlineInputBorder(),
                          ),
                          validator: (value) {
                            if (_parseTimeMinutes((value ?? '').trim()) == null) {
                              return 'Format HH:MM.';
                            }
                            return null;
                          },
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: TextFormField(
                          controller: _endCtrl,
                          enabled: !_isSaving,
                          decoration: const InputDecoration(
                            labelText: 'Jam Selesai (HH:MM)',
                            border: OutlineInputBorder(),
                          ),
                          validator: (value) {
                            final endMin =
                                _parseTimeMinutes((value ?? '').trim());
                            if (endMin == null) {
                              return 'Format HH:MM.';
                            }
                            final startMin =
                                _parseTimeMinutes(_startCtrl.text.trim());
                            if (startMin != null && endMin <= startMin) {
                              return 'Harus > jam mulai.';
                            }
                            return null;
                          },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _quotaCtrl,
                    enabled: !_isSaving,
                    keyboardType: TextInputType.number,
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                    decoration: const InputDecoration(
                      labelText: 'Kuota Maksimal Pasien',
                      border: OutlineInputBorder(),
                    ),
                    validator: (value) {
                      final quota = int.tryParse((value ?? '').trim()) ?? 0;
                      if (quota < 1) {
                        return 'Kuota minimal 1 pasien.';
                      }
                      return null;
                    },
                  ),
                ],
              ),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: _isSaving ? null : () => Navigator.of(context).pop(false),
            child: const Text('Batal'),
          ),
          FilledButton(
            onPressed: _isSaving ? null : _save,
            child: _isSaving
                ? SizedBox(
                    height: 18,
                    width: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: theme.colorScheme.onPrimary,
                    ),
                  )
                : const Text('Simpan Jadwal'),
          ),
        ],
      ),
    );
  }
}
