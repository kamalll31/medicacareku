import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/errors/api_exception.dart';
import '../../providers/live_queue_provider.dart';
import '../../services/api_service.dart';

class AdminDoctorsView extends ConsumerStatefulWidget {
  const AdminDoctorsView({super.key});

  @override
  ConsumerState<AdminDoctorsView> createState() => _AdminDoctorsViewState();
}

class _AdminDoctorsViewState extends ConsumerState<AdminDoctorsView> {
  static const Map<String, String> _categoryLabels = {
    'UMUM': 'Dokter Umum',
    'GIGI': 'Dokter Gigi',
    'KULIT': 'Layanan Kulit / Skincare',
  };

  bool _isLoading = true;
  String? _errorMessage;
  JsonList _doctors = const [];

  @override
  void initState() {
    super.initState();
    _loadDoctors();
  }

  String _formatCategoryLabel(String raw) {
    final upper = raw.trim().toUpperCase();
    return _categoryLabels[upper] ?? raw;
  }

  String _normalizeCategoryCode(String raw) {
    final upper = raw.trim().toUpperCase();
    if (_categoryLabels.containsKey(upper)) return upper;
    for (final entry in _categoryLabels.entries) {
      if (entry.value.toUpperCase() == upper) return entry.key;
    }
    return 'UMUM';
  }

  Future<void> _loadDoctors() async {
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
  }

  Future<void> _openDoctorDialog({JsonMap? existing}) async {
    final nameCtrl = TextEditingController(
      text: (existing?['name'] ?? '').toString(),
    );
    final descCtrl = TextEditingController(
      text: (existing?['description'] ?? '').toString(),
    );
    final rawCat =
        (existing?['serviceCategory'] ?? existing?['category'] ?? 'UMUM')
            .toString();
    String selectedCode = _normalizeCategoryCode(rawCat);

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(
            existing == null ? 'Tambah Dokter Baru' : 'Ubah Data Dokter',
          ),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: nameCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Nama Lengkap & Gelar Dokter',
                    hintText: 'Contoh: dr. Rina Wijaya',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 16),
                const Text(
                  'Kategori Layanan',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: _categoryLabels.entries.map((entry) {
                    return ChoiceChip(
                      label: Text(entry.value),
                      selected: selectedCode == entry.key,
                      onSelected: (_) {
                        setDialogState(() {
                          selectedCode = entry.key;
                        });
                      },
                    );
                  }).toList(),
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: descCtrl,
                  maxLines: 2,
                  decoration: const InputDecoration(
                    labelText: 'Keterangan / Spesialisasi (Opsional)',
                    hintText: 'Contoh: Poli Umum & Konsultasi Kesehatan',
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
                  final api = ref.read(apiServiceProvider);
                  if (existing == null) {
                    await api.createDoctor(
                      name: nameCtrl.text,
                      serviceCategory: selectedCode,
                      description: descCtrl.text,
                    );
                  } else {
                    final id =
                        (existing['doctorId'] ?? existing['id']).toString();
                    await api.updateDoctor(id, {
                      'name': nameCtrl.text.trim(),
                      'serviceCategory': selectedCode,
                      'description': descCtrl.text.trim(),
                    });
                  }
                  if (ctx.mounted) Navigator.of(ctx).pop(true);
                } catch (e) {
                  if (!ctx.mounted) return;
                  ScaffoldMessenger.of(ctx).showSnackBar(
                    SnackBar(content: Text(e.toString())),
                  );
                }
              },
              child: const Text('Simpan'),
            ),
          ],
        ),
      ),
    );

    nameCtrl.dispose();
    descCtrl.dispose();

    if (saved == true) {
      await _loadDoctors();
    }
  }

  Future<void> _deactivateDoctor(JsonMap doctor) async {
    final doctorId = (doctor['doctorId'] ?? doctor['id'] ?? '').toString();
    if (doctorId.isEmpty) return;

    try {
      await ref.read(apiServiceProvider).deactivateDoctor(doctorId);
      await _loadDoctors();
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
                'Manajemen Dokter Klinik',
                style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
              ),
              Row(
                children: [
                  OutlinedButton.icon(
                    onPressed: _loadDoctors,
                    icon: const Icon(Icons.refresh),
                    label: const Text('Muat Ulang'),
                  ),
                  const SizedBox(width: 12),
                  FilledButton.icon(
                    onPressed: () => _openDoctorDialog(),
                    icon: const Icon(Icons.add),
                    label: const Text('Tambah Dokter'),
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

    if (_doctors.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.medical_services_outlined,
                size: 56, color: Colors.grey),
            const SizedBox(height: 12),
            const Text(
              'Belum ada data dokter.',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: () => _openDoctorDialog(),
              icon: const Icon(Icons.add),
              label: const Text('Tambah Dokter Pertama'),
            ),
          ],
        ),
      );
    }

    return ListView.separated(
      itemCount: _doctors.length,
      separatorBuilder: (_, __) => const SizedBox(height: 10),
      itemBuilder: (context, index) {
        final doc = _doctors[index];
        final name = (doc['name'] ?? '-').toString();
        final rawCat =
            (doc['serviceCategory'] ?? doc['category'] ?? 'UMUM').toString();
        final categoryLabel = _formatCategoryLabel(rawCat);
        final description = (doc['description'] ?? '').toString();
        final isActive = doc['isActive'] != false;

        return Card(
          child: ListTile(
            leading: CircleAvatar(
              child: Text(name.isNotEmpty ? name[0].toUpperCase() : 'D'),
            ),
            title: Row(
              children: [
                Text(name, style: const TextStyle(fontWeight: FontWeight.bold)),
                const SizedBox(width: 8),
                Chip(
                  label: Text(categoryLabel),
                  visualDensity: VisualDensity.compact,
                ),
                const SizedBox(width: 8),
                Chip(
                  label: Text(isActive ? 'AKTIF' : 'NONAKTIF'),
                  backgroundColor: isActive
                      ? Colors.green.shade100
                      : Colors.grey.shade300,
                  visualDensity: VisualDensity.compact,
                ),
              ],
            ),
            subtitle: description.isNotEmpty ? Text(description) : null,
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: 'Ubah Dokter',
                  icon: const Icon(Icons.edit_outlined),
                  onPressed: () => _openDoctorDialog(existing: doc),
                ),
                if (isActive)
                  IconButton(
                    tooltip: 'Nonaktifkan Dokter',
                    icon: const Icon(Icons.block, color: Colors.red),
                    onPressed: () => _deactivateDoctor(doc),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}
