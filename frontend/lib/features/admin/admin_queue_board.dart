import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/errors/api_exception.dart';
import '../../models/doctor.dart';
import '../../models/queue_ticket.dart';
import '../../models/schedule.dart';
import '../../providers/live_queue_provider.dart';
import '../../services/websocket_service.dart';

class AdminQueueBoard extends ConsumerStatefulWidget {
  const AdminQueueBoard({super.key});

  @override
  ConsumerState<AdminQueueBoard> createState() => _AdminQueueBoardState();
}

class _AdminQueueBoardState extends ConsumerState<AdminQueueBoard> {
  List<Schedule> _schedules = const [];
  List<Doctor> _doctors = const [];
  String _selectedScheduleId = '';

  bool _isInitializing = true;
  String? _initError;
  bool _isCallingNext = false;
  final Set<String> _busyQueueIds = {};
  int _requestId = 0;

  @override
  void initState() {
    super.initState();
    Future.microtask(_initBoard);
  }

  String _formatIsoDate(DateTime dt) {
    final y = dt.year.toString().padLeft(4, '0');
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }

  String _dateForSchedule(String scheduleId) {
    for (final s in _schedules) {
      if (s.scheduleId == scheduleId && s.serviceDate.isNotEmpty) {
        return s.serviceDate;
      }
    }
    return _formatIsoDate(DateTime.now());
  }

  String _scheduleLabel(Schedule s) {
    String docName = s.doctorName;
    if (docName.isEmpty) {
      for (final d in _doctors) {
        if (d.doctorId == s.doctorId && d.name.isNotEmpty) {
          docName = d.name;
          break;
        }
      }
    }
    if (docName.isEmpty) docName = s.doctorId;
    final timeRange =
        s.endTime.isNotEmpty ? '${s.startTime} - ${s.endTime}' : s.startTime;
    return '$docName (${s.serviceDate} $timeRange)';
  }

  Future<void> _initBoard() async {
    if (!mounted) return;
    final reqId = ++_requestId;
    final hasCached = _schedules.isNotEmpty;

    setState(() {
      if (!hasCached) _isInitializing = true;
      _initError = null;
    });

    final api = ref.read(apiServiceProvider);
    try {
      final results = await Future.wait<Object>([
        api.fetchDoctors(),
        api.fetchSchedules(),
      ]);
      if (!mounted || reqId != _requestId) return;

      final docs = results[0] as List<Doctor>;
      final scheds = results[1] as List<Schedule>;

      String nextSelected = _selectedScheduleId;
      final stillExists =
          scheds.any((s) => s.scheduleId == nextSelected && nextSelected.isNotEmpty);
      if (!stillExists) {
        nextSelected = scheds.isNotEmpty ? scheds.first.scheduleId : '';
      }

      setState(() {
        _doctors = docs;
        _schedules = scheds;
        _selectedScheduleId = nextSelected;
        _isInitializing = false;
      });
    } catch (e) {
      if (!mounted || reqId != _requestId) return;
      final message = e is ApiException ? e.message : e.toString();
      setState(() {
        _isInitializing = false;
        if (!hasCached) {
          _initError = message;
        }
      });
      if (hasCached) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(message), backgroundColor: Colors.red.shade700),
        );
      }
    }

    if (!mounted || reqId != _requestId) return;
    if (_selectedScheduleId.isNotEmpty || _initError == null) {
      await ref.read(adminQueueProvider.notifier).loadQueues(
            scheduleId: _selectedScheduleId,
            date: _dateForSchedule(_selectedScheduleId),
          );
    }
  }

  Future<void> _selectSchedule(Schedule s) async {
    if (s.scheduleId.isEmpty || s.scheduleId == _selectedScheduleId) return;
    setState(() {
      _selectedScheduleId = s.scheduleId;
    });
    await ref.read(adminQueueProvider.notifier).loadQueues(
          scheduleId: s.scheduleId,
          date: s.serviceDate.isNotEmpty
              ? s.serviceDate
              : _formatIsoDate(DateTime.now()),
        );
  }

  Future<void> _callNext() async {
    if (_selectedScheduleId.isEmpty || _isCallingNext) return;
    setState(() => _isCallingNext = true);
    try {
      final res =
          await ref.read(apiServiceProvider).callNextQueue(_selectedScheduleId);
      if (!mounted) return;
      final numCalled = res['queueNumber'];
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            numCalled != null
                ? 'Memanggil nomor antrean $numCalled.'
                : 'Memanggil pasien berikutnya.',
          ),
        ),
      );
      await ref.read(adminQueueProvider.notifier).refreshQueues();
    } catch (e) {
      if (!mounted) return;
      final msg = e is ApiException ? e.message : e.toString();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(msg), backgroundColor: Colors.red.shade700),
      );
    } finally {
      if (mounted) {
        setState(() => _isCallingNext = false);
      }
    }
  }

  Future<void> _runQueueAction(
    String queueId,
    Future<Object?> Function() action, {
    String? successMessage,
  }) async {
    if (queueId.isEmpty ||
        _isCallingNext ||
        _busyQueueIds.contains(queueId)) {
      return;
    }

    setState(() => _busyQueueIds.add(queueId));
    try {
      await action();
      if (!mounted) return;
      if (successMessage != null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(successMessage)),
        );
      }
      await ref.read(adminQueueProvider.notifier).refreshQueues();
    } catch (e) {
      if (!mounted) return;
      final msg = e is ApiException ? e.message : e.toString();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(msg), backgroundColor: Colors.red.shade700),
      );
    } finally {
      if (mounted) {
        setState(() => _busyQueueIds.remove(queueId));
      }
    }
  }

  Future<void> _confirmCancel(QueueTicket ticket) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Batalkan Tiket Pasien?'),
        content: Text(
          'Tiket nomor ${ticket.queueNumber} (${ticket.patientName}) akan dibatalkan secara permanen.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Kembali'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Ya, Batalkan'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;
    final api = ref.read(apiServiceProvider);
    await _runQueueAction(
      ticket.queueId,
      () => api.cancelQueueByAdmin(ticket.queueId),
      successMessage: 'Tiket nomor ${ticket.queueNumber} dibatalkan.',
    );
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

    final selectedSchedule = _schedules.firstWhere(
      (s) => s.scheduleId == _selectedScheduleId,
      orElse: () => Schedule(
        scheduleId: _selectedScheduleId,
        doctorId: '',
        serviceDate: _formatIsoDate(DateTime.now()),
        startTime: '',
        endTime: '',
        quota: 0,
        remainingQuota: 0,
      ),
    );

    final created = await showDialog<Map<String, dynamic>>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _WalkInDialog(
        scheduleId: _selectedScheduleId,
        scheduleLabel: _scheduleLabel(selectedSchedule),
      ),
    );

    if (created != null && mounted) {
      final number = created['queueNumber'];
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            number != null
                ? 'Tiket walk-in nomor $number berhasil diterbitkan.'
                : 'Tiket walk-in berhasil diterbitkan.',
          ),
        ),
      );
      await ref.read(adminQueueProvider.notifier).refreshQueues();
    }
  }

  Color _wsBadgeColor(WsConnectionState wsState) {
    switch (wsState) {
      case WsConnectionState.connected:
        return Colors.green;
      case WsConnectionState.connecting:
      case WsConnectionState.reconnecting:
        return Colors.orange;
      case WsConnectionState.disconnected:
        return Colors.red.shade600;
    }
  }

  String _wsBadgeLabel(WsConnectionState wsState) {
    switch (wsState) {
      case WsConnectionState.connected:
        return 'WS: Live';
      case WsConnectionState.connecting:
        return 'WS: Menghubungkan';
      case WsConnectionState.reconnecting:
        return 'WS: Reconnect';
      case WsConnectionState.disconnected:
        return 'WS: Terputus';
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
    final theme = Theme.of(context);
    final state = ref.watch(adminQueueProvider);
    final tickets = state.queueModels;
    final progress = state.scheduleProgress;

    final rawCurrent = (progress?['currentNumber'] as num?)?.toInt();
    final currentNumber =
        (rawCurrent != null && rawCurrent > 0) ? '$rawCurrent' : '-';
    final rawWaiting = (progress?['waitingCount'] as num?)?.toInt();
    final waitingCount = rawWaiting != null ? '$rawWaiting' : '-';

    final bannerError = (_initError ?? state.errorMessage ?? '').trim();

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
                    style: theme.textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  Chip(
                    avatar: Icon(
                      Icons.circle,
                      size: 12,
                      color: _wsBadgeColor(state.wsState),
                    ),
                    label: Text(_wsBadgeLabel(state.wsState)),
                  ),
                ],
              ),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    onPressed: _isInitializing ? null : _initBoard,
                    icon: const Icon(Icons.refresh),
                    label: const Text('Sinkronisasi'),
                  ),
                  OutlinedButton.icon(
                    onPressed: _selectedScheduleId.isEmpty
                        ? null
                        : _openWalkInDialog,
                    icon: const Icon(Icons.person_add_alt_1),
                    label: const Text('Daftar Walk-In'),
                  ),
                  FilledButton.icon(
                    onPressed:
                        (_selectedScheduleId.isEmpty || _isCallingNext)
                            ? null
                            : _callNext,
                    icon: _isCallingNext
                        ? SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: theme.colorScheme.onPrimary,
                            ),
                          )
                        : const Icon(Icons.campaign),
                    label: Text(
                      _isCallingNext ? 'Memanggil...' : 'Panggil Berikutnya',
                    ),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 16),
          if (bannerError.isNotEmpty) ...[
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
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
                      bannerError,
                      style: TextStyle(
                        color: theme.colorScheme.onErrorContainer,
                        fontSize: 13,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: _initBoard,
                    child: const Text('Coba Lagi'),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
          ],
          if (_schedules.isNotEmpty) ...[
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: _schedules.map((s) {
                  return Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text(_scheduleLabel(s)),
                      selected: _selectedScheduleId == s.scheduleId,
                      onSelected: (_) => _selectSchedule(s),
                    ),
                  );
                }).toList(),
              ),
            ),
            const SizedBox(height: 16),
          ],
          LayoutBuilder(
            builder: (context, constraints) {
              final stats = [
                _StatCard(label: 'Nomor Sedang Dipanggil', value: currentNumber),
                _StatCard(label: 'Sisa Menunggu', value: waitingCount),
                _StatCard(
                  label: 'Total Tiket Jadwal',
                  value: '${tickets.length}',
                ),
              ];
              if (constraints.maxWidth >= 600) {
                return Row(
                  children: [
                    Expanded(child: stats[0]),
                    const SizedBox(width: 12),
                    Expanded(child: stats[1]),
                    const SizedBox(width: 12),
                    Expanded(child: stats[2]),
                  ],
                );
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  stats[0],
                  const SizedBox(height: 8),
                  stats[1],
                  const SizedBox(height: 8),
                  stats[2],
                ],
              );
            },
          ),
          const SizedBox(height: 12),
          if (state.isLoading && tickets.isNotEmpty)
            const Padding(
              padding: EdgeInsets.only(bottom: 8),
              child: LinearProgressIndicator(minHeight: 3),
            ),
          Expanded(child: _buildQueueList(theme, state, tickets)),
        ],
      ),
    );
  }

  Widget _buildQueueList(
    ThemeData theme,
    AdminQueueState state,
    List<QueueTicket> tickets,
  ) {
    if (_isInitializing || (state.isLoading && tickets.isEmpty)) {
      return const Center(child: CircularProgressIndicator());
    }

    if (tickets.isEmpty) {
      return RefreshIndicator(
        onRefresh: () => ref
            .read(adminQueueProvider.notifier)
            .refreshQueues(silent: true, resetSeq: true),
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.all(24),
          children: [
            const SizedBox(height: 48),
            const Icon(Icons.inbox_outlined, size: 52, color: Colors.grey),
            const SizedBox(height: 12),
            Text(
              _schedules.isEmpty
                  ? 'Belum ada jadwal praktik. Buat jadwal terlebih dahulu pada tab Jadwal.'
                  : 'Belum ada tiket antrean pada jadwal ini. Silakan ambil tiket dari Aplikasi Pasien atau tombol Daftar Walk-In.',
              textAlign: TextAlign.center,
            ),
          ],
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: () => ref
          .read(adminQueueProvider.notifier)
          .refreshQueues(silent: true, resetSeq: true),
      child: ListView.separated(
        physics: const AlwaysScrollableScrollPhysics(),
        itemCount: tickets.length,
        separatorBuilder: (_, __) => const SizedBox(height: 8),
        itemBuilder: (context, index) =>
            _buildTicketCard(theme, tickets[index]),
      ),
    );
  }

  Widget _buildTicketCard(ThemeData theme, QueueTicket ticket) {
    final api = ref.read(apiServiceProvider);
    final status = ticket.status.toUpperCase();
    final isBusy =
        _isCallingNext || _busyQueueIds.contains(ticket.queueId);
    final phone = ticket.patientPhone.isEmpty ? '-' : ticket.patientPhone;
    final subtitleText = ticket.isWalkIn
        ? 'Telp: $phone • Walk-In'
        : 'Telp: $phone';

    final infoSection = Row(
      children: [
        CircleAvatar(
          radius: 24,
          child: Text(
            '${ticket.queueNumber}',
            style: const TextStyle(fontWeight: FontWeight.bold),
          ),
        ),
        const SizedBox(width: 16),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                ticket.patientName.isEmpty ? '-' : ticket.patientName,
                style: const TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 16,
                ),
              ),
              Text(subtitleText),
            ],
          ),
        ),
        const SizedBox(width: 8),
        Chip(
          label: Text(status),
          backgroundColor: _statusBadgeColor(status),
        ),
      ],
    );

    final actions = Wrap(
      spacing: 6,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (isBusy)
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 8),
            child: SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          ),
        if (status == 'BOOKED')
          OutlinedButton(
            onPressed: isBusy
                ? null
                : () => _runQueueAction(
                      ticket.queueId,
                      () => api.checkInQueue(ticket.queueId),
                    ),
            child: const Text('Check-in'),
          ),
        if (status == 'BOOKED' ||
            status == 'CHECKED_IN' ||
            status == 'SKIPPED')
          FilledButton.tonal(
            onPressed: isBusy
                ? null
                : () => _runQueueAction(
                      ticket.queueId,
                      () => api.callQueue(ticket.queueId),
                    ),
            child: const Text('Panggil'),
          ),
        if (status == 'CALLED')
          FilledButton(
            onPressed: isBusy
                ? null
                : () => _runQueueAction(
                      ticket.queueId,
                      () => api.startQueue(ticket.queueId),
                    ),
            child: const Text('Mulai'),
          ),
        if (status == 'CALLED')
          OutlinedButton(
            onPressed: isBusy
                ? null
                : () => _runQueueAction(
                      ticket.queueId,
                      () => api.skipQueue(ticket.queueId),
                    ),
            child: const Text('Lewati'),
          ),
        if (status == 'IN_SERVICE' || status == 'CALLED')
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Colors.green.shade700,
            ),
            onPressed: isBusy
                ? null
                : () => _runQueueAction(
                      ticket.queueId,
                      () => api.completeQueue(ticket.queueId),
                    ),
            child: const Text('Selesai'),
          ),
        if (status == 'BOOKED' || status == 'CHECKED_IN' || status == 'CALLED')
          TextButton(
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            onPressed: isBusy ? null : () => _confirmCancel(ticket),
            child: const Text('Batal'),
          ),
      ],
    );

    return Card(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: LayoutBuilder(
          builder: (context, constraints) {
            if (constraints.maxWidth >= 820) {
              return Row(
                children: [
                  Expanded(child: infoSection),
                  const SizedBox(width: 12),
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: constraints.maxWidth * 0.45,
                    ),
                    child: actions,
                  ),
                ],
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                infoSection,
                const SizedBox(height: 10),
                actions,
              ],
            );
          },
        ),
      ),
    );
  }
}

class _StatCard extends StatelessWidget {
  final String label;
  final String value;

  const _StatCard({
    required this.label,
    required this.value,
  });

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label),
            const SizedBox(height: 4),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(
                value,
                style: Theme.of(context)
                    .textTheme
                    .headlineMedium
                    ?.copyWith(fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _WalkInDialog extends ConsumerStatefulWidget {
  final String scheduleId;
  final String scheduleLabel;

  const _WalkInDialog({
    required this.scheduleId,
    required this.scheduleLabel,
  });

  @override
  ConsumerState<_WalkInDialog> createState() => _WalkInDialogState();
}

class _WalkInDialogState extends ConsumerState<_WalkInDialog> {
  final _formKey = GlobalKey<FormState>();
  final _nameCtrl = TextEditingController();
  final _phoneCtrl = TextEditingController();
  bool _isSaving = false;
  String? _errorMessage;

  @override
  void dispose() {
    _nameCtrl.dispose();
    _phoneCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_isSaving) return;
    if (!(_formKey.currentState?.validate() ?? false)) return;

    setState(() {
      _isSaving = true;
      _errorMessage = null;
    });

    try {
      final res = await ref.read(apiServiceProvider).createWalkInTicket(
            scheduleId: widget.scheduleId,
            patientName: _nameCtrl.text,
            patientPhone: _phoneCtrl.text,
          );
      if (mounted) Navigator.of(context).pop(res);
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
        title: const Text('Daftarkan Pasien Walk-In'),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Form(
              key: _formKey,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    widget.scheduleLabel,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 12),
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
                  TextFormField(
                    controller: _nameCtrl,
                    enabled: !_isSaving,
                    textInputAction: TextInputAction.next,
                    textCapitalization: TextCapitalization.words,
                    decoration: const InputDecoration(
                      labelText: 'Nama Pasien',
                      hintText: 'Contoh: Siti Aminah',
                      border: OutlineInputBorder(),
                    ),
                    validator: (value) {
                      if (value == null || value.trim().length < 2) {
                        return 'Masukkan nama pasien minimal 2 karakter.';
                      }
                      return null;
                    },
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _phoneCtrl,
                    enabled: !_isSaving,
                    keyboardType: TextInputType.phone,
                    textInputAction: TextInputAction.done,
                    onFieldSubmitted: (_) => _submit(),
                    decoration: const InputDecoration(
                      labelText: 'Nomor Telepon',
                      hintText: 'Contoh: 081234567890',
                      border: OutlineInputBorder(),
                    ),
                    validator: (value) {
                      final digits =
                          (value ?? '').replaceAll(RegExp(r'\D'), '');
                      if (digits.length < 9 || digits.length > 15) {
                        return 'Masukkan nomor telepon yang valid (9–15 digit).';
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
            onPressed: _isSaving ? null : () => Navigator.of(context).pop(null),
            child: const Text('Batal'),
          ),
          FilledButton(
            onPressed: _isSaving ? null : _submit,
            child: _isSaving
                ? SizedBox(
                    height: 18,
                    width: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: theme.colorScheme.onPrimary,
                    ),
                  )
                : const Text('Terbitkan Tiket'),
          ),
        ],
      ),
    );
  }
}
