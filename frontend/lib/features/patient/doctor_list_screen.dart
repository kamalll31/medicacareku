import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/errors/api_exception.dart';
import '../../providers/live_queue_provider.dart';
import '../../services/api_service.dart';
import 'doctor_schedules_screen.dart';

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

  static const Map<String, String> _labelByCode = {
    'UMUM': 'Dokter Umum',
    'GIGI': 'Dokter Gigi',
    'KULIT': 'Layanan Kulit / Skincare',
  };

  String _selectedLabel = 'Semua';
  bool _isLoading = true;
  String? _errorMessage;
  JsonList _doctors = const [];

  @override
  void initState() {
    super.initState();
    _fetchDoctors();
  }

  Future<void> _fetchDoctors() async {
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      final list = await ref.read(apiServiceProvider).getDoctors();
      if (!mounted) return;
      setState(() {
        _doctors = list;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _errorMessage = e is ApiException ? e.message : e.toString();
      });
    }

    // Retry restore tiket tersimpan — penting setelah jaringan pulih.
    // Jika SharedPreferences masih menyimpan tiket aktif, restore akan
    // memulihkan state sehingga PatientShell berpindah ke ActiveTicketScreen.
    if (!mounted) return;
    final queueState = ref.read(patientQueueProvider);
    if (!queueState.hasActiveTicket && !queueState.isLoading) {
      // fire-and-forget; state provider akan berubah -> PatientShell rebuild
      ref.read(patientQueueProvider.notifier).restoreSavedTicket();
    }
  }

  String _formatCategory(String raw) {
    final upper = raw.trim().toUpperCase();
    return _labelByCode[upper] ?? raw;
  }

  JsonList get _filteredDoctors {
    final activeOnly = _doctors.where((doc) {
      final isActive = doc['isActive'];
      return isActive == null || isActive == true;
    }).toList();

    final targetCode = _filterCodeByLabel[_selectedLabel] ?? 'ALL';
    if (targetCode == 'ALL') {
      return activeOnly;
    }

    return activeOnly.where((doc) {
      final rawCat = (doc['serviceCategory'] ?? doc['category'] ?? '')
          .toString()
          .trim()
          .toUpperCase();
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
            onPressed: _fetchDoctors,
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

  Widget _buildBody(BuildContext context, JsonList doctors) {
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
                onPressed: _fetchDoctors,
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
        onRefresh: _fetchDoctors,
        child: ListView(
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
      onRefresh: _fetchDoctors,
      child: ListView.separated(
        padding: const EdgeInsets.all(16),
        itemCount: doctors.length,
        separatorBuilder: (_, __) => const SizedBox(height: 12),
        itemBuilder: (context, index) {
          final doctor = doctors[index];
          final doctorId =
              (doctor['doctorId'] ?? doctor['id'] ?? '').toString();
          final name = (doctor['name'] ?? 'Dokter Klinik').toString();
          final rawCat =
              (doctor['serviceCategory'] ?? doctor['category'] ?? 'UMUM')
                  .toString();
          final categoryLabel = _formatCategory(rawCat);
          final description = (doctor['description'] ?? '').toString();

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
                    padding: EdgeInsets.zero,
                  ),
                  if (description.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(description),
                  ],
                ],
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: doctorId.isEmpty
                  ? null
                  : () {
                      Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => DoctorSchedulesScreen(
                            doctorId: doctorId,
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