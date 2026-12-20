import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/errors/api_exception.dart';
import '../../models/schedule.dart';
import '../../providers/live_queue_provider.dart';
import 'book_ticket_screen.dart';

class DoctorSchedulesScreen extends ConsumerStatefulWidget {
  final String doctorId;
  final String doctorName;
  final String serviceCategory;

  const DoctorSchedulesScreen({
    super.key,
    required this.doctorId,
    required this.doctorName,
    required this.serviceCategory,
  });

  @override
  ConsumerState<DoctorSchedulesScreen> createState() =>
      _DoctorSchedulesScreenState();
}

class _DoctorSchedulesScreenState extends ConsumerState<DoctorSchedulesScreen> {
  bool _isLoading = true;
  String? _errorMessage;
  List<Schedule> _schedules = const [];
  int _requestId = 0;

  @override
  void initState() {
    super.initState();
    _fetchSchedules();
  }

  Future<void> _fetchSchedules({bool showLoader = true}) async {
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
      final list = await ref
          .read(apiServiceProvider)
          .fetchSchedules(doctorId: widget.doctorId);
      if (!mounted || reqId != _requestId) return;
      setState(() {
        _schedules = list;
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

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Jadwal Praktik'),
        actions: [
          IconButton(
            onPressed: _isLoading ? null : () => _fetchSchedules(),
            icon: const Icon(Icons.refresh),
            tooltip: 'Muat Ulang Jadwal',
          ),
        ],
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.all(16),
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  widget.doctorName,
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                ),
                const SizedBox(height: 4),
                Text(widget.serviceCategory),
              ],
            ),
          ),
          Expanded(child: _buildContent(context)),
        ],
      ),
    );
  }

  Widget _buildContent(BuildContext context) {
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
              Text(_errorMessage!, textAlign: TextAlign.center),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: () => _fetchSchedules(),
                child: const Text('Coba Lagi'),
              ),
            ],
          ),
        ),
      );
    }

    if (_schedules.isEmpty) {
      return RefreshIndicator(
        onRefresh: () => _fetchSchedules(showLoader: false),
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.all(24),
          children: const [
            SizedBox(height: 60),
            Icon(Icons.event_busy, size: 56, color: Colors.grey),
            SizedBox(height: 12),
            Text(
              'Belum ada jadwal praktik untuk dokter ini.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
            ),
          ],
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: () => _fetchSchedules(showLoader: false),
      child: ListView.separated(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        itemCount: _schedules.length,
        separatorBuilder: (_, __) => const SizedBox(height: 12),
        itemBuilder: (context, index) {
          final schedule = _schedules[index];
          final serviceDate =
              schedule.serviceDate.isEmpty ? '-' : schedule.serviceDate;
          final startTime =
              schedule.startTime.isEmpty ? '--:--' : schedule.startTime;
          final endTime =
              schedule.endTime.isEmpty ? '--:--' : schedule.endTime;
          final isAvailable =
              schedule.scheduleId.isNotEmpty && schedule.isOpen;

          return Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Row(
                          children: [
                            const Icon(Icons.calendar_today, size: 18),
                            const SizedBox(width: 8),
                            Flexible(
                              child: Text(
                                serviceDate,
                                style: const TextStyle(
                                  fontWeight: FontWeight.bold,
                                  fontSize: 16,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Chip(
                        label: Text(isAvailable ? 'TERSEDIA' : schedule.status),
                        backgroundColor: isAvailable
                            ? Colors.green.shade100
                            : Colors.grey.shade300,
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text('Jam Praktik: $startTime - $endTime WIB'),
                  const SizedBox(height: 4),
                  Text(
                    'Sisa Kuota: ${schedule.remainingQuota} dari ${schedule.quota} tiket',
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      color: schedule.remainingQuota > 0
                          ? Colors.teal.shade800
                          : Colors.red,
                    ),
                  ),
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: isAvailable
                          ? () {
                              Navigator.of(context).push(
                                MaterialPageRoute(
                                  builder: (_) => BookTicketScreen(
                                    scheduleId: schedule.scheduleId,
                                    doctorName: widget.doctorName,
                                    serviceCategory: widget.serviceCategory,
                                    serviceDate: serviceDate,
                                    timeRange: '$startTime - $endTime WIB',
                                  ),
                                ),
                              );
                            }
                          : null,
                      icon: const Icon(Icons.confirmation_number_outlined),
                      label: Text(
                        isAvailable
                            ? 'Ambil Nomor Antrean'
                            : 'Kuota Penuh / Ditutup',
                      ),
                    ),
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
