import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/errors/api_exception.dart';
import '../../providers/live_queue_provider.dart';
import '../../services/api_service.dart';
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
  JsonList _schedules = const [];

  @override
  void initState() {
    super.initState();
    _fetchSchedules();
  }

  Future<void> _fetchSchedules() async {
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      final list = await ref
          .read(apiServiceProvider)
          .getSchedules(doctorId: widget.doctorId);
      if (!mounted) return;
      setState(() {
        _schedules = list;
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

  int _resolveRemainingQuota(JsonMap schedule) {
    final explicitRemaining = schedule['remainingQuota'];
    if (explicitRemaining is num) {
      return explicitRemaining.toInt();
    }
    final quota = (schedule['quota'] as num?)?.toInt() ?? 0;
    final used = (schedule['issuedCount'] as num?)?.toInt() ??
        (schedule['bookedCount'] as num?)?.toInt() ??
        0;
    final remaining = quota - used;
    return remaining < 0 ? 0 : remaining;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Jadwal Praktik'),
        actions: [
          IconButton(
            onPressed: _fetchSchedules,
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
                onPressed: _fetchSchedules,
                child: const Text('Coba Lagi'),
              ),
            ],
          ),
        ),
      );
    }

    if (_schedules.isEmpty) {
      return RefreshIndicator(
        onRefresh: _fetchSchedules,
        child: ListView(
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
      onRefresh: _fetchSchedules,
      child: ListView.separated(
        padding: const EdgeInsets.all(16),
        itemCount: _schedules.length,
        separatorBuilder: (_, __) => const SizedBox(height: 12),
        itemBuilder: (context, index) {
          final schedule = _schedules[index];
          final scheduleId =
              (schedule['scheduleId'] ?? schedule['id'] ?? '').toString();
          final serviceDate = (schedule['serviceDate'] ?? '-').toString();
          final startTime = (schedule['startTime'] ?? '--:--').toString();
          final endTime = (schedule['endTime'] ?? '--:--').toString();
          final status =
              (schedule['status'] ?? 'OPEN').toString().toUpperCase();
          final quota = (schedule['quota'] as num?)?.toInt() ?? 0;
          final remaining = _resolveRemainingQuota(schedule);

          final isAvailable =
              scheduleId.isNotEmpty && status == 'OPEN' && remaining > 0;

          return Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Row(
                        children: [
                          const Icon(Icons.calendar_today, size: 18),
                          const SizedBox(width: 8),
                          Text(
                            serviceDate,
                            style: const TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 16,
                            ),
                          ),
                        ],
                      ),
                      Chip(
                        label: Text(isAvailable ? 'TERSEDIA' : status),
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
                    'Sisa Kuota: $remaining dari $quota tiket',
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      color: remaining > 0 ? Colors.teal.shade800 : Colors.red,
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
                                    scheduleId: scheduleId,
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
