import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/errors/api_exception.dart';
import '../../providers/live_queue_provider.dart';
import '../../services/api_service.dart';

class AdminDashboardView extends ConsumerStatefulWidget {
  final int refreshSignal;

  const AdminDashboardView({
    super.key,
    this.refreshSignal = 0,
  });

  @override
  ConsumerState<AdminDashboardView> createState() => _AdminDashboardViewState();
}

class _AdminDashboardViewState extends ConsumerState<AdminDashboardView> {
  late String _selectedDate;
  bool _isLoading = true;
  String? _errorMessage;
  JsonMap _summary = const {};
  JsonList _dailyQueues = const [];
  JsonList _doctors = const [];

  @override
  void initState() {
    super.initState();
    _selectedDate = _todayIso();
    _loadDashboard();
  }

  @override
  void didUpdateWidget(covariant AdminDashboardView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.refreshSignal != widget.refreshSignal) {
      _loadDashboard();
    }
  }

  String _todayIso() {
    final now = DateTime.now();
    final y = now.year.toString().padLeft(4, '0');
    final m = now.month.toString().padLeft(2, '0');
    final d = now.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }

  Future<void> _pickDate() async {
    final initial = DateTime.tryParse(_selectedDate) ?? DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(2024),
      lastDate: DateTime(2030),
    );
    if (picked == null) return;

    final y = picked.year.toString().padLeft(4, '0');
    final m = picked.month.toString().padLeft(2, '0');
    final d = picked.day.toString().padLeft(2, '0');
    setState(() {
      _selectedDate = '$y-$m-$d';
    });
    await _loadDashboard();
  }

  Future<void> _loadDashboard() async {
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      final api = ref.read(apiServiceProvider);
      final dash = await api.getAdminDashboard(date: _selectedDate);
      final queues = await api.getAdminQueues(date: _selectedDate);
      final docs = await api.getDoctors();
      if (!mounted) return;
      setState(() {
        _summary = dash;
        _dailyQueues = queues;
        _doctors = docs;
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

  int _countByStatuses(List<String> statuses) {
    return _dailyQueues.where((q) {
      final st = (q['status'] ?? '').toString().toUpperCase();
      return statuses.contains(st);
    }).length;
  }

  @override
  Widget build(BuildContext context) {
    final totalTickets =
        (_summary['totalTickets'] as num?)?.toInt() ?? _dailyQueues.length;
    final waitingCount = (_summary['waitingCount'] as num?)?.toInt() ??
        _countByStatuses(['BOOKED', 'CHECKED_IN']);
    final activeCount = (_summary['inProgressCount'] as num?)?.toInt() ??
        _countByStatuses(['CALLED', 'IN_SERVICE']);
    final completedCount = (_summary['completedCount'] as num?)?.toInt() ??
        _countByStatuses(['COMPLETED']);
    final cancelledCount = (_summary['cancelledCount'] as num?)?.toInt() ??
        _countByStatuses(['CANCELLED', 'SKIPPED']);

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
                'Statistik Operasional Klinik ($_selectedDate)',
                style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
              ),
              Wrap(
                spacing: 10,
                children: [
                  OutlinedButton.icon(
                    onPressed: _pickDate,
                    icon: const Icon(Icons.date_range),
                    label: Text(_selectedDate),
                  ),
                  FilledButton.icon(
                    onPressed: _loadDashboard,
                    icon: const Icon(Icons.refresh),
                    label: const Text('Muat Ulang'),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 16),
          Expanded(
            child: _isLoading
                ? const Center(child: CircularProgressIndicator())
                : _errorMessage != null
                    ? Center(child: Text(_errorMessage!))
                    : ListView(
                        children: [
                          // Kartu KPI Harian
                          Wrap(
                            spacing: 12,
                            runSpacing: 12,
                            children: [
                              _KpiCard(
                                title: 'Total Tiket Hari Ini',
                                value: '$totalTickets',
                                color: Colors.teal,
                              ),
                              _KpiCard(
                                title: 'Menunggu / Check-in',
                                value: '$waitingCount',
                                color: Colors.blueGrey,
                              ),
                              _KpiCard(
                                title: 'Dipanggil / Dilayani',
                                value: '$activeCount',
                                color: Colors.orange.shade800,
                              ),
                              _KpiCard(
                                title: 'Selesai Dilayani',
                                value: '$completedCount',
                                color: Colors.green.shade700,
                              ),
                              _KpiCard(
                                title: 'Batal / Terlewat',
                                value: '$cancelledCount',
                                color: Colors.red.shade700,
                              ),
                            ],
                          ),
                          const SizedBox(height: 24),

                          // Grafik Distribusi Status & Jumlah Pasien per Dokter
                          LayoutBuilder(
                            builder: (context, constraints) {
                              final isWide = constraints.maxWidth >= 820;
                              final statusCard = _buildStatusPieCard(
                                waiting: waitingCount,
                                active: activeCount,
                                completed: completedCount,
                                cancelled: cancelledCount,
                              );
                              final doctorCard = _buildDoctorBarCard();

                              if (isWide) {
                                return Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Expanded(child: statusCard),
                                    const SizedBox(width: 16),
                                    Expanded(child: doctorCard),
                                  ],
                                );
                              }
                              return Column(
                                children: [
                                  statusCard,
                                  const SizedBox(height: 16),
                                  doctorCard,
                                ],
                              );
                            },
                          ),
                        ],
                      ),
          ),
        ],
      ),
    );
  }

  Widget _buildStatusPieCard({
    required int waiting,
    required int active,
    required int completed,
    required int cancelled,
  }) {
    final total = waiting + active + completed + cancelled;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Distribusi Status Antrean',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 16),
            if (total == 0)
              const SizedBox(
                height: 220,
                child: Center(
                  child: Text('Belum ada data tiket pada tanggal ini.'),
                ),
              )
            else
              SizedBox(
                height: 220,
                child: PieChart(
                  PieChartData(
                    sectionsSpace: 2,
                    centerSpaceRadius: 36,
                    sections: [
                      if (waiting > 0)
                        PieChartSectionData(
                          value: waiting.toDouble(),
                          title: 'Menunggu ($waiting)',
                          color: Colors.blueGrey,
                          radius: 56,
                          titleStyle: const TextStyle(
                            color: Colors.white,
                            fontSize: 11,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      if (active > 0)
                        PieChartSectionData(
                          value: active.toDouble(),
                          title: 'Aktif ($active)',
                          color: Colors.orange.shade700,
                          radius: 56,
                          titleStyle: const TextStyle(
                            color: Colors.white,
                            fontSize: 11,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      if (completed > 0)
                        PieChartSectionData(
                          value: completed.toDouble(),
                          title: 'Selesai ($completed)',
                          color: Colors.green.shade600,
                          radius: 56,
                          titleStyle: const TextStyle(
                            color: Colors.white,
                            fontSize: 11,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      if (cancelled > 0)
                        PieChartSectionData(
                          value: cancelled.toDouble(),
                          title: 'Batal ($cancelled)',
                          color: Colors.red.shade600,
                          radius: 56,
                          titleStyle: const TextStyle(
                            color: Colors.white,
                            fontSize: 11,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildDoctorBarCard() {
    final Map<String, int> countByDoctor = {};
    final Map<String, String> nameByDoctor = {};

    for (final d in _doctors) {
      final id = (d['doctorId'] ?? d['id'] ?? '').toString();
      if (id.isNotEmpty) {
        nameByDoctor[id] = (d['name'] ?? id).toString();
        countByDoctor[id] = 0;
      }
    }

    for (final q in _dailyQueues) {
      final docId = (q['doctorId'] ?? 'unknown').toString();
      countByDoctor[docId] = (countByDoctor[docId] ?? 0) + 1;
      nameByDoctor.putIfAbsent(
        docId,
        () => (q['doctorName'] ?? docId).toString(),
      );
    }

    final entries = countByDoctor.entries.toList();
    double maxVal = 4;
    for (final e in entries) {
      if (e.value + 1 > maxVal) {
        maxVal = (e.value + 1).toDouble();
      }
    }

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Jumlah Pasien per Dokter',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 16),
            if (entries.isEmpty)
              const SizedBox(
                height: 220,
                child: Center(child: Text('Belum ada data dokter.')),
              )
            else
              SizedBox(
                height: 220,
                child: BarChart(
                  BarChartData(
                    alignment: BarChartAlignment.spaceAround,
                    maxY: maxVal,
                    borderData: FlBorderData(show: false),
                    gridData: const FlGridData(show: true),
                    titlesData: FlTitlesData(
                      topTitles: const AxisTitles(
                        sideTitles: SideTitles(showTitles: false),
                      ),
                      rightTitles: const AxisTitles(
                        sideTitles: SideTitles(showTitles: false),
                      ),
                      leftTitles: const AxisTitles(
                        sideTitles: SideTitles(
                          showTitles: true,
                          reservedSize: 32,
                        ),
                      ),
                      bottomTitles: AxisTitles(
                        sideTitles: SideTitles(
                          showTitles: true,
                          reservedSize: 28,
                          getTitlesWidget: (value, meta) {
                            final idx = value.toInt();
                            if (idx < 0 || idx >= entries.length) {
                              return const SizedBox.shrink();
                            }
                            final rawName =
                                nameByDoctor[entries[idx].key] ?? '-';
                            final shortName = rawName.length > 14
                                ? '${rawName.substring(0, 14)}...'
                                : rawName;
                            return Padding(
                              padding: const EdgeInsets.only(top: 6),
                              child: Text(
                                shortName,
                                style: const TextStyle(fontSize: 11),
                              ),
                            );
                          },
                        ),
                      ),
                    ),
                    barGroups: List.generate(entries.length, (i) {
                      return BarChartGroupData(
                        x: i,
                        barRods: [
                          BarChartRodData(
                            toY: entries[i].value.toDouble(),
                            color: const Color(0xFF0F766E),
                            width: 24,
                            borderRadius: const BorderRadius.vertical(
                              top: Radius.circular(6),
                            ),
                          ),
                        ],
                      );
                    }),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _KpiCard extends StatelessWidget {
  final String title;
  final String value;
  final Color color;

  const _KpiCard({
    required this.title,
    required this.value,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 190,
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: const TextStyle(fontSize: 12, color: Colors.black54),
              ),
              const SizedBox(height: 6),
              Text(
                value,
                style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                      fontWeight: FontWeight.bold,
                      color: color,
                    ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
