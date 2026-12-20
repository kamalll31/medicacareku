import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/errors/api_exception.dart';
import '../../models/doctor.dart';
import '../../providers/live_queue_provider.dart';
import 'doctor_schedules_screen.dart';
import 'ticket_history_screen.dart';

class DoctorListScreen extends ConsumerStatefulWidget {
  const DoctorListScreen({super.key});

  @override
  ConsumerState<DoctorListScreen> createState() => _DoctorListScreenState();
}

class _DoctorListScreenState extends ConsumerState<DoctorListScreen> {
  static const Map<String, String> _filterCodeByLabel = {
    'Semua': 'ALL',
    'Dokter Umum': 'UMUM',
    'Dokter Gigi': 'GIGI',
    'Layanan Kulit / Skincare': 'KULIT',
  };

  String _selectedLabel = 'Semua';
  bool _isLoading = true;
  String? _errorMessage;
  List<Doctor> _doctors = const [];
  int _requestId = 0;

  @override
  void initState() {
    super.initState();
    _fetchDoctors();
  }

  Future<void> _fetchDoctors({bool showLoader = true}) async {
    final reqId = ++_requestId;
    if (showLoader || _doctors.isEmpty) {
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
      final list = await ref.read(apiServiceProvider).fetchDoctors();
      if (!mounted || reqId != _requestId) return;
      setState(() {
        _doctors = list;
        _isLoading = false;
      });

      // Retry restore tiket hanya setelah fetchDoctors sukses (jaringan pulih).
      final queueState = ref.read(patientQueueProvider);
      if (!queueState.hasActiveTicket && !queueState.isLoading) {
        unawaited(ref.read(patientQueueProvider.notifier).restoreSavedTicket());
      }
    } catch (e) {
      if (!mounted || reqId != _requestId) return;
      final message = e is ApiException ? e.message : e.toString();
      if (_doctors.isNotEmpty && !showLoader) {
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

  List<Doctor> get _filteredDoctors {
    final activeOnly = _doctors.where((doc) => doc.isActive).toList();
    final targetCode = _filterCodeByLabel[_selectedLabel] ?? 'ALL';
    if (targetCode == 'ALL') {
      return activeOnly;
    }

    return activeOnly.where((doc) {
      final rawCat = doc.serviceCategory.trim().toUpperCase();
      return rawCat == targetCode || rawCat == _selectedLabel.toUpperCase();
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    final doctors = _filteredDoctors;
    final filterLabels = _filterCodeByLabel.keys.toList();

    return Scaffold(
      appBar: AppBar(
        title: const Text('MedicaCareku — Pilih Dokter'),
        actions: [
          IconButton(
            onPressed: () {
              Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => const TicketHistoryScreen(),
                ),
              );
            },
            icon: const Icon(Icons.history),
            tooltip: 'Riwayat Tiket',
          ),
          IconButton(
            onPressed: _isLoading ? null : () => _fetchDoctors(),
            icon: const Icon(Icons.refresh),
            tooltip: 'Muat Ulang Daftar Dokter',
          ),
        ],
      ),
      body: Column(
        children: [
          SizedBox(
            height: 56,
            child: ListView.separated(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              scrollDirection: Axis.horizontal,
              itemCount: filterLabels.length,
              separatorBuilder: (_, __) => const SizedBox(width: 8),
              itemBuilder: (context, index) {
                final label = filterLabels[index];
                final isSelected = _selectedLabel == label;
                return ChoiceChip(
                  label: Text(label),
                  selected: isSelected,
                  onSelected: (_) {
                    setState(() {
                      _selectedLabel = label;
                    });
                  },
                );
              },
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: _buildBody(context, doctors),
          ),
        ],
      ),
    );
  }

  Widget _buildBody(BuildContext context, List<Doctor> doctors) {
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
              Text(
                _errorMessage!,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: () => _fetchDoctors(),
                icon: const Icon(Icons.refresh),
                label: const Text('Coba Lagi'),
              ),
            ],
          ),
        ),
      );
    }

    if (doctors.isEmpty) {
      return RefreshIndicator(
        onRefresh: () => _fetchDoctors(showLoader: false),
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.all(24),
          children: const [
            SizedBox(height: 60),
            Icon(Icons.medical_services_outlined, size: 56, color: Colors.grey),
            SizedBox(height: 12),
            Text(
              'Belum ada dokter tersedia pada kategori ini.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
            ),
            SizedBox(height: 8),
            Text(
              'Tarik layar ke bawah untuk memuat ulang, atau tambahkan data dokter melalui Aplikasi Admin Web.',
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.black54),
            ),
          ],
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: () => _fetchDoctors(showLoader: false),
      child: ListView.separated(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        itemCount: doctors.length,
        separatorBuilder: (_, __) => const SizedBox(height: 12),
        itemBuilder: (context, index) {
          final doctor = doctors[index];
          final name = doctor.name.isEmpty ? 'Dokter Klinik' : doctor.name;
          final categoryLabel = doctor.categoryLabel;

          return Card(
            child: ListTile(
              contentPadding: const EdgeInsets.all(16),
              leading: CircleAvatar(
                backgroundColor: Theme.of(context).colorScheme.primaryContainer,
                child: const Icon(Icons.person),
              ),
              title: Text(
                name,
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
              subtitle: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const SizedBox(height: 4),
                  Chip(
                    label: Text(categoryLabel),
                    visualDensity: VisualDensity.compact,
                    labelPadding: const EdgeInsets.symmetric(horizontal: 6),
                  ),
                  if (doctor.description.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(doctor.description),
                  ],
                ],
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: doctor.doctorId.isEmpty
                  ? null
                  : () {
                      Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => DoctorSchedulesScreen(
                            doctorId: doctor.doctorId,
                            doctorName: name,
                            serviceCategory: categoryLabel,
                          ),
                        ),
                      );
                    },
            ),
          );
        },
      ),
    );
  }
}