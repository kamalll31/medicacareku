import 'dart:math' as math;

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/errors/api_exception.dart';
import '../../models/dashboard_summary.dart';
import '../../models/doctor.dart';
import '../../models/queue_ticket.dart';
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
  static const int _maxRangeDays = 31;
  static const int _fetchChunkSize = 5;
  static const int _initialHistoryLimit = 50;
  static const List<String> _statusOptions = [
    'ALL',
    'BOOKED',
    'CHECKED_IN',
    'CALLED',
    'IN_SERVICE',
    'COMPLETED',
    'SKIPPED',
    'CANCELLED',
  ];

  late DateTime _startDate;
  late DateTime _endDate;
  String _selectedDoctorId = 'ALL';
  String _selectedStatus = 'ALL';
  String _searchQuery = '';
  int _visibleHistoryLimit = _initialHistoryLimit;

  final TextEditingController _searchCtrl = TextEditingController();

  bool _isLoading = true;
  String? _errorMessage;
  DashboardSummary? _aggregatedSummary;
  List<QueueTicket> _rangeQueues = const [];
  List<Doctor> _doctors = const [];
  int _requestId = 0;

  @override
  void initState() {
    super.initState();
    final today = _dateOnly(DateTime.now());
    _startDate = today;
    _endDate = today;
    _loadDashboard();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant AdminDashboardView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.refreshSignal != widget.refreshSignal) {
      _loadDashboard(showLoader: _aggregatedSummary == null);
    }
  }

  DateTime _dateOnly(DateTime dt) => DateTime(dt.year, dt.month, dt.day);

  String _formatIsoDate(DateTime dt) {
    final y = dt.year.toString().padLeft(4, '0');
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }

  String get _rangeLabel {
    final startIso = _formatIsoDate(_startDate);
    final endIso = _formatIsoDate(_endDate);
    return startIso == endIso ? startIso : '$startIso s.d. $endIso';
  }

  bool get _hasActiveFilter =>
      _selectedDoctorId != 'ALL' ||
      _selectedStatus != 'ALL' ||
      _searchQuery.trim().isNotEmpty;

  List<String> _buildDateList(DateTime start, DateTime end) {
    final dates = <String>[];
    var cursor = _dateOnly(start);
    final last = _dateOnly(end);
    while (!cursor.isAfter(last)) {
      dates.add(_formatIsoDate(cursor));
      cursor = cursor.add(const Duration(days: 1));
    }
    return dates;
  }

  Future<void> _applyQuickRange(int daysBack) async {
    final today = _dateOnly(DateTime.now());
    final start = today.subtract(Duration(days: daysBack));
    setState(() {
      _startDate = start;
      _endDate = today;
      _visibleHistoryLimit = _initialHistoryLimit;
    });
    await _loadDashboard(showLoader: true);
  }

  Future<void> _pickDateRange() async {
    final first = DateTime(2024);
    final last = DateTime(2035, 12, 31);
    final picked = await showDateRangePicker(
      context: context,
      firstDate: first,
      lastDate: last,
      initialDateRange: DateTimeRange(start: _startDate, end: _endDate),
      helpText: 'Pilih Rentang Tanggal (maks. $_maxRangeDays hari)',
      saveText: 'Terapkan',
    );
    if (picked == null || !mounted) return;

    final start = _dateOnly(picked.start);
    final end = _dateOnly(picked.end);
    final totalDays = end.difference(start).inDays + 1;
    if (totalDays > _maxRangeDays) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Rentang maksimal 31 hari agar permintaan data tetap ringan.',
          ),
        ),
      );
      return;
    }

    setState(() {
      _startDate = start;
      _endDate = end;
      _visibleHistoryLimit = _initialHistoryLimit;
    });
    await _loadDashboard(showLoader: true);
  }

  void _resetFilters() {
    _searchCtrl.clear();
    setState(() {
      _selectedDoctorId = 'ALL';
      _selectedStatus = 'ALL';
      _searchQuery = '';
      _visibleHistoryLimit = _initialHistoryLimit;
    });
  }

  Future<void> _loadDashboard({bool showLoader = true}) async {
    final reqId = ++_requestId;
    final hasCached = _aggregatedSummary != null;

    if (showLoader || !hasCached) {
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
      final doctorsFuture = api.fetchDoctors();
      final dates = _buildDateList(_startDate, _endDate);
      final dailySummaries = <DashboardSummary>[];
      final allTickets = <QueueTicket>[];

      for (var i = 0; i < dates.length; i += _fetchChunkSize) {
        final chunk =
            dates.sublist(i, math.min(i + _fetchChunkSize, dates.length));
        final chunkResults = await Future.wait<_DayBundle>(
          chunk.map((dateStr) async {
            final pair = await Future.wait<Object>([
              api.getAdminDashboard(date: dateStr),
              api.getAdminQueues(date: dateStr),
            ]);
            return _DayBundle(
              summary: DashboardSummary.fromJson(pair[0] as JsonMap),
              tickets:
                  (pair[1] as JsonList).map(QueueTicket.fromJson).toList(),
            );
          }),
        );
        if (!mounted || reqId != _requestId) return;
        for (final bundle in chunkResults) {
          dailySummaries.add(bundle.summary);
          allTickets.addAll(bundle.tickets);
        }
      }

      final docs = await doctorsFuture;
      if (!mounted || reqId != _requestId) return;

      allTickets.sort((a, b) {
        final dateCmp = b.queueDate.compareTo(a.queueDate);
        if (dateCmp != 0) return dateCmp;
        return a.queueNumber.compareTo(b.queueNumber);
      });

      final aggregated = DashboardSummary.aggregate(
        dailySummaries,
        label: _rangeLabel,
      );

      setState(() {
        _doctors = docs;
        _rangeQueues = allTickets;
        _aggregatedSummary = aggregated;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted || reqId != _requestId) return;
      final message = e is ApiException ? e.message : e.toString();
      if (hasCached && !showLoader) {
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

  Map<String, String> _doctorNameMap() {
    final map = <String, String>{};
    for (final d in _doctors) {
      if (d.doctorId.isNotEmpty) {
        map[d.doctorId] = d.name.trim().isNotEmpty ? d.name.trim() : d.doctorId;
      }
    }
    _aggregatedSummary?.byDoctorNames.forEach((id, name) {
      if (name.trim().isNotEmpty) {
        map.putIfAbsent(id, () => name.trim());
      }
    });
    for (final q in _rangeQueues) {
      if (q.doctorId.isNotEmpty && q.doctorName.trim().isNotEmpty) {
        map.putIfAbsent(q.doctorId, () => q.doctorName.trim());
      }
    }
    return map;
  }

  List<QueueTicket> _filteredTickets() {
    final needle = _searchQuery.trim().toLowerCase();
    return _rangeQueues.where((q) {
      if (_selectedDoctorId != 'ALL' && q.doctorId != _selectedDoctorId) {
        return false;
      }
      if (_selectedStatus != 'ALL' &&
          q.status.toUpperCase() != _selectedStatus) {
        return false;
      }
      if (needle.isNotEmpty) {
        final nameMatch = q.patientName.toLowerCase().contains(needle);
        final idMatch = q.queueId.toLowerCase().contains(needle);
        final numMatch = q.queueNumber.toString() == needle;
        if (!nameMatch && !idMatch && !numMatch) {
          return false;
        }
      }
      return true;
    }).toList();
  }

  String _statusLabel(String status) {
    switch (status.toUpperCase()) {
      case 'ALL':
        return 'Semua Status';
      case 'BOOKED':
        return 'Terdaftar (BOOKED)';
      case 'CHECKED_IN':
        return 'Check-in (CHECKED_IN)';
      case 'CALLED':
        return 'Dipanggil (CALLED)';
      case 'IN_SERVICE':
        return 'Dilayani (IN_SERVICE)';
      case 'COMPLETED':
        return 'Selesai (COMPLETED)';
      case 'SKIPPED':
        return 'Terlewat (SKIPPED)';
      case 'CANCELLED':
        return 'Batal (CANCELLED)';
      default:
        return status;
    }
  }

  Color _statusBadgeColor(String status) {
    switch (status.toUpperCase()) {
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

  String _formatStamp(String? raw) {
    if (raw == null || raw.trim().isEmpty) return '';
    return raw.replaceFirst('T', ' ').split('.').first;
  }

  @override
  Widget build(BuildContext context) {
    final doctorNames = _doctorNameMap();
    final filtered = _filteredTickets();
    final activeSummary = _hasActiveFilter
        ? DashboardSummary.fromTickets(filtered, label: _rangeLabel)
        : (_aggregatedSummary ??
            DashboardSummary.fromTickets(filtered, label: _rangeLabel));

    final today = _dateOnly(DateTime.now());
    final isToday = _startDate == today && _endDate == today;
    final isLast7 =
        _endDate == today && _endDate.difference(_startDate).inDays == 6;
    final isLast30 =
        _endDate == today && _endDate.difference(_startDate).inDays == 29;

    final doctorDropdownItems = <DropdownMenuItem<String>>[
      const DropdownMenuItem(value: 'ALL', child: Text('Semua Dokter')),
      ...doctorNames.entries.map(
        (entry) => DropdownMenuItem(
          value: entry.key,
          child: Text(entry.value, overflow: TextOverflow.ellipsis),
        ),
      ),
    ];
    final effectiveDoctor = doctorNames.containsKey(_selectedDoctorId)
        ? _selectedDoctorId
        : 'ALL';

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
                'Statistik & Riwayat Klinik ($_rangeLabel)',
                style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
              ),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  ChoiceChip(
                    label: const Text('Hari Ini'),
                    selected: isToday,
                    onSelected: _isLoading ? null : (_) => _applyQuickRange(0),
                  ),
                  ChoiceChip(
                    label: const Text('7 Hari'),
                    selected: isLast7,
                    onSelected: _isLoading ? null : (_) => _applyQuickRange(6),
                  ),
                  ChoiceChip(
                    label: const Text('30 Hari'),
                    selected: isLast30,
                    onSelected: _isLoading ? null : (_) => _applyQuickRange(29),
                  ),
                  OutlinedButton.icon(
                    onPressed: _isLoading ? null : _pickDateRange,
                    icon: const Icon(Icons.date_range),
                    label: Text(_rangeLabel),
                  ),
                  FilledButton.icon(
                    onPressed: _isLoading ? null : () => _loadDashboard(),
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
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                Icons.error_outline,
                                size: 48,
                                color: Colors.red,
                              ),
                              const SizedBox(height: 12),
                              Text(_errorMessage!, textAlign: TextAlign.center),
                              const SizedBox(height: 16),
                              FilledButton.icon(
                                onPressed: () => _loadDashboard(),
                                icon: const Icon(Icons.refresh),
                                label: const Text('Coba Lagi'),
                              ),
                            ],
                          ),
                        ),
                      )
                    : RefreshIndicator(
                        onRefresh: () => _loadDashboard(showLoader: false),
                        child: ListView(
                          physics: const AlwaysScrollableScrollPhysics(),
                          children: [
                            // Panel Filter Riwayat & Statistik (FR-A07)
                            Card(
                              child: Padding(
                                padding: const EdgeInsets.all(14),
                                child: Wrap(
                                  spacing: 12,
                                  runSpacing: 12,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    SizedBox(
                                      width: 220,
                                      child: InputDecorator(
                                        decoration: const InputDecoration(
                                          labelText: 'Filter Dokter',
                                          border: OutlineInputBorder(),
                                          contentPadding: EdgeInsets.symmetric(
                                            horizontal: 12,
                                            vertical: 6,
                                          ),
                                        ),
                                        child: DropdownButtonHideUnderline(
                                          child: DropdownButton<String>(
                                            isExpanded: true,
                                            isDense: true,
                                            value: effectiveDoctor,
                                            items: doctorDropdownItems,
                                            onChanged: (value) {
                                              if (value == null) return;
                                              setState(() {
                                                _selectedDoctorId = value;
                                                _visibleHistoryLimit =
                                                    _initialHistoryLimit;
                                              });
                                            },
                                          ),
                                        ),
                                      ),
                                    ),
                                    SizedBox(
                                      width: 220,
                                      child: InputDecorator(
                                        decoration: const InputDecoration(
                                          labelText: 'Filter Status',
                                          border: OutlineInputBorder(),
                                          contentPadding: EdgeInsets.symmetric(
                                            horizontal: 12,
                                            vertical: 6,
                                          ),
                                        ),
                                        child: DropdownButtonHideUnderline(
                                          child: DropdownButton<String>(
                                            isExpanded: true,
                                            isDense: true,
                                            value: _selectedStatus,
                                            items: _statusOptions
                                                .map(
                                                  (st) => DropdownMenuItem(
                                                    value: st,
                                                    child: Text(
                                                      _statusLabel(st),
                                                      overflow:
                                                          TextOverflow.ellipsis,
                                                    ),
                                                  ),
                                                )
                                                .toList(),
                                            onChanged: (value) {
                                              if (value == null) return;
                                              setState(() {
                                                _selectedStatus = value;
                                                _visibleHistoryLimit =
                                                    _initialHistoryLimit;
                                              });
                                            },
                                          ),
                                        ),
                                      ),
                                    ),
                                    SizedBox(
                                      width: 250,
                                      child: TextField(
                                        controller: _searchCtrl,
                                        decoration: InputDecoration(
                                          labelText: 'Cari Pasien / ID / Nomor',
                                          border: const OutlineInputBorder(),
                                          prefixIcon:
                                              const Icon(Icons.search),
                                          contentPadding:
                                              const EdgeInsets.symmetric(
                                            horizontal: 12,
                                            vertical: 10,
                                          ),
                                          suffixIcon: _searchQuery.isEmpty
                                              ? null
                                              : IconButton(
                                                  onPressed: () {
                                                    _searchCtrl.clear();
                                                    setState(() {
                                                      _searchQuery = '';
                                                      _visibleHistoryLimit =
                                                          _initialHistoryLimit;
                                                    });
                                                  },
                                                  icon: const Icon(Icons.clear),
                                                ),
                                        ),
                                        onChanged: (value) {
                                          setState(() {
                                            _searchQuery = value;
                                            _visibleHistoryLimit =
                                                _initialHistoryLimit;
                                          });
                                        },
                                      ),
                                    ),
                                    if (_hasActiveFilter)
                                      TextButton.icon(
                                        onPressed: _resetFilters,
                                        icon: const Icon(Icons.filter_alt_off),
                                        label: const Text('Reset Filter'),
                                      ),
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(height: 16),

                            // Kartu KPI
                            Wrap(
                              spacing: 12,
                              runSpacing: 12,
                              children: [
                                _KpiCard(
                                  title: 'Total Tiket',
                                  value: '${activeSummary.totalTickets}',
                                  color: Colors.teal,
                                ),
                                _KpiCard(
                                  title: 'Sudah Check-in',
                                  value: '${activeSummary.checkedInCount}',
                                  color: Colors.indigo,
                                ),
                                _KpiCard(
                                  title: 'Menunggu / Check-in',
                                  value: '${activeSummary.waitingCount}',
                                  color: Colors.blueGrey,
                                ),
                                _KpiCard(
                                  title: 'Dipanggil / Dilayani',
                                  value: '${activeSummary.inProgressCount}',
                                  color: Colors.orange.shade800,
                                ),
                                _KpiCard(
                                  title: 'Selesai Dilayani',
                                  value: '${activeSummary.completedCount}',
                                  color: Colors.green.shade700,
                                ),
                                _KpiCard(
                                  title: 'Batal / Terlewat',
                                  value: '${activeSummary.cancelledCount}',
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
                                  waiting: activeSummary.waitingCount,
                                  active: activeSummary.inProgressCount,
                                  completed: activeSummary.completedCount,
                                  cancelled: activeSummary.cancelledCount,
                                );
                                final doctorCard = _buildDoctorBarCard(
                                  summary: activeSummary,
                                  doctorNames: doctorNames,
                                  selectedDoctor: effectiveDoctor,
                                );

                                if (isWide) {
                                  return Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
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
                            const SizedBox(height: 24),

                            // Daftar Riwayat Antrean Terfilter (FR-A07)
                            _buildHistoryCard(filtered, doctorNames),
                          ],
                        ),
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
    final items = <_StatusSlice>[
      if (waiting > 0)
        _StatusSlice('Menunggu / Check-in', waiting, Colors.blueGrey),
      if (active > 0)
        _StatusSlice('Dipanggil / Dilayani', active, Colors.orange.shade700),
      if (completed > 0)
        _StatusSlice('Selesai', completed, Colors.green.shade600),
      if (cancelled > 0)
        _StatusSlice('Batal / Terlewat', cancelled, Colors.red.shade600),
    ];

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
                  child: Text('Belum ada data tiket pada filter ini.'),
                ),
              )
            else ...[
              SizedBox(
                height: 220,
                child: PieChart(
                  PieChartData(
                    sectionsSpace: 2,
                    centerSpaceRadius: 36,
                    sections: items.map((item) {
                      return PieChartSectionData(
                        value: item.count.toDouble(),
                        title: '${item.count}',
                        color: item.color,
                        radius: 56,
                        titleStyle: const TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                        ),
                      );
                    }).toList(),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 12,
                runSpacing: 8,
                children: items.map((item) {
                  final pct = ((item.count / total) * 100).round();
                  return Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 10,
                        height: 10,
                        decoration: BoxDecoration(
                          color: item.color,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        '${item.label}: ${item.count} ($pct%)',
                        style: const TextStyle(fontSize: 12),
                      ),
                    ],
                  );
                }).toList(),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildDoctorBarCard({
    required DashboardSummary summary,
    required Map<String, String> doctorNames,
    required String selectedDoctor,
  }) {
    final Map<String, int> countByDoctor = {};

    if (selectedDoctor != 'ALL') {
      countByDoctor[selectedDoctor] = summary.byDoctor[selectedDoctor] ?? 0;
    } else {
      for (final d in _doctors) {
        if (d.doctorId.isNotEmpty) {
          countByDoctor[d.doctorId] = 0;
        }
      }
      summary.byDoctor.forEach((docId, count) {
        countByDoctor[docId] = count;
      });
    }

    final entries = countByDoctor.entries.toList();
    int peak = 0;
    for (final e in entries) {
      if (e.value > peak) peak = e.value;
    }
    final int rawMax = math.max(4, peak + 1);
    final double yInterval = rawMax <= 6 ? 1 : (rawMax / 5).ceilToDouble();
    final double maxVal = (rawMax / yInterval).ceilToDouble() * yInterval;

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
                height: 236,
                child: Center(child: Text('Belum ada data dokter.')),
              )
            else
              LayoutBuilder(
                builder: (context, constraints) {
                  final chartWidth = math.max(
                    constraints.maxWidth,
                    entries.length * 116.0,
                  );
                  return SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: SizedBox(
                      width: chartWidth,
                      height: 236,
                      child: BarChart(
                        BarChartData(
                          alignment: BarChartAlignment.spaceAround,
                          maxY: maxVal,
                          borderData: FlBorderData(show: false),
                          gridData: FlGridData(
                            show: true,
                            drawVerticalLine: false,
                            horizontalInterval: yInterval,
                          ),
                          titlesData: FlTitlesData(
                            topTitles: const AxisTitles(
                              sideTitles: SideTitles(showTitles: false),
                            ),
                            rightTitles: const AxisTitles(
                              sideTitles: SideTitles(showTitles: false),
                            ),
                            leftTitles: AxisTitles(
                              sideTitles: SideTitles(
                                showTitles: true,
                                reservedSize: 32,
                                interval: yInterval,
                              ),
                            ),
                            bottomTitles: AxisTitles(
                              sideTitles: SideTitles(
                                showTitles: true,
                                reservedSize: 44,
                                getTitlesWidget: (value, meta) {
                                  final idx = value.toInt();
                                  if (idx < 0 || idx >= entries.length) {
                                    return const SizedBox.shrink();
                                  }
                                  final docId = entries[idx].key;
                                  final rawName = doctorNames[docId] ?? docId;
                                  return Padding(
                                    padding: const EdgeInsets.only(top: 6),
                                    child: SizedBox(
                                      width: 96,
                                      child: Text(
                                        rawName,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        textAlign: TextAlign.center,
                                        style: const TextStyle(fontSize: 11),
                                      ),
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
                  );
                },
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildHistoryCard(
    List<QueueTicket> filtered,
    Map<String, String> doctorNames,
  ) {
    final visibleCount = math.min(filtered.length, _visibleHistoryLimit);
    final hasMore = filtered.length > visibleCount;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              runSpacing: 8,
              children: [
                Text(
                  'Riwayat Antrean (${filtered.length} tiket)',
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                Text(
                  _rangeLabel,
                  style: const TextStyle(fontSize: 12, color: Colors.black54),
                ),
              ],
            ),
            const SizedBox(height: 12),
            if (filtered.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 28),
                child: Center(
                  child: Text('Tidak ada tiket yang cocok dengan filter.'),
                ),
              )
            else ...[
              ListView.separated(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                itemCount: visibleCount,
                separatorBuilder: (_, __) => const Divider(height: 1),
                itemBuilder: (context, index) {
                  final t = filtered[index];
                  final docLabel = doctorNames[t.doctorId] ??
                      (t.doctorName.isNotEmpty ? t.doctorName : t.doctorId);
                  final status = t.status.toUpperCase();
                  final latestStamp = _formatStamp(
                    t.completedAt ??
                        t.cancelledAt ??
                        t.startedAt ??
                        t.calledAt ??
                        t.checkedInAt ??
                        t.bookedAt,
                  );

                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    child: Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 12,
                      runSpacing: 8,
                      children: [
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            CircleAvatar(
                              radius: 18,
                              child: Text(
                                '${t.queueNumber}',
                                style: const TextStyle(
                                  fontWeight: FontWeight.bold,
                                  fontSize: 13,
                                ),
                              ),
                            ),
                            const SizedBox(width: 12),
                            ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 420),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    t.patientName.isEmpty ? '-' : t.patientName,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                  Text(
                                    '$docLabel • ${t.queueDate}${t.isWalkIn ? ' • Walk-In' : ''}',
                                    style: const TextStyle(
                                      fontSize: 12,
                                      color: Colors.black54,
                                    ),
                                  ),
                                  Text(
                                    'Telp: ${t.patientPhone.isEmpty ? '-' : t.patientPhone}${latestStamp.isNotEmpty ? ' • $latestStamp' : ''}',
                                    style: const TextStyle(
                                      fontSize: 12,
                                      color: Colors.black54,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                        Chip(
                          label: Text(status),
                          backgroundColor: _statusBadgeColor(status),
                          visualDensity: VisualDensity.compact,
                        ),
                      ],
                    ),
                  );
                },
              ),
              if (hasMore) ...[
                const SizedBox(height: 12),
                Center(
                  child: OutlinedButton(
                    onPressed: () {
                      setState(() {
                        _visibleHistoryLimit += _initialHistoryLimit;
                      });
                    },
                    child: Text(
                      'Tampilkan Lebih Banyak (${filtered.length - visibleCount} tersisa)',
                    ),
                  ),
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }
}

class _DayBundle {
  final DashboardSummary summary;
  final List<QueueTicket> tickets;

  const _DayBundle({
    required this.summary,
    required this.tickets,
  });
}

class _StatusSlice {
  final String label;
  final int count;
  final Color color;

  const _StatusSlice(this.label, this.count, this.color);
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
      width: 180,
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
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(
                  value,
                  style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                        fontWeight: FontWeight.bold,
                        color: color,
                      ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
