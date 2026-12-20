import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/errors/api_exception.dart';
import '../../models/doctor.dart';
import '../../providers/live_queue_provider.dart';

const Map<String, String> _kDoctorCategoryLabels = {
  'UMUM': 'Dokter Umum',
  'GIGI': 'Dokter Gigi',
  'KULIT': 'Layanan Kulit / Skincare',
};

class AdminDoctorsView extends ConsumerStatefulWidget {
  const AdminDoctorsView({super.key});

  @override
  ConsumerState<AdminDoctorsView> createState() => _AdminDoctorsViewState();
}

class _AdminDoctorsViewState extends ConsumerState<AdminDoctorsView> {
  bool _isLoading = true;
  String? _errorMessage;
  List<Doctor> _doctors = const [];
  final Set<String> _busyDoctorIds = {};
  int _requestId = 0;

  @override
  void initState() {
    super.initState();
    _loadDoctors();
  }

  String _formatCategoryLabel(String raw) {
    final upper = raw.trim().toUpperCase();
    return _kDoctorCategoryLabels[upper] ?? raw;
  }

  String _normalizeCategoryCode(String raw) {
    final upper = raw.trim().toUpperCase();
    if (_kDoctorCategoryLabels.containsKey(upper)) return upper;
    for (final entry in _kDoctorCategoryLabels.entries) {
      if (entry.value.toUpperCase() == upper) return entry.key;
    }
    return 'UMUM';
  }

  Future<void> _loadDoctors({bool showLoader = true}) async {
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

  Future<void> _openDoctorDialog({Doctor? existing}) async {
    final initialCode = _normalizeCategoryCode(
      existing?.serviceCategory ?? 'UMUM',
    );

    final saved = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _DoctorFormDialog(
        existing: existing,
        initialCategoryCode: initialCode,
      ),
    );

    if (saved == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            existing == null
                ? 'Dokter berhasil ditambahkan.'
                : 'Data dokter berhasil diperbarui.',
          ),
        ),
      );
      await _loadDoctors(showLoader: false);
    }
  }

  Future<void> _deactivateDoctor(Doctor doctor) async {
    final doctorId = doctor.doctorId;
    if (doctorId.isEmpty || _busyDoctorIds.contains(doctorId)) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Nonaktifkan Dokter?'),
        content: Text(
          'Dokter "${doctor.name}" tidak akan tampil di pilihan pasien dan tidak dapat dibuatkan jadwal baru hingga diaktifkan kembali.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Batal'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Ya, Nonaktifkan'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    setState(() => _busyDoctorIds.add(doctorId));
    try {
      await ref.read(apiServiceProvider).deactivateDoctor(doctorId);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Dokter "${doctor.name}" dinonaktifkan.')),
      );
      await _loadDoctors(showLoader: false);
    } catch (e) {
      if (!mounted) return;
      final message = e is ApiException ? e.message : e.toString();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(message), backgroundColor: Colors.red.shade700),
      );
    } finally {
      if (mounted) {
        setState(() => _busyDoctorIds.remove(doctorId));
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
                'Manajemen Dokter Klinik',
                style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
              ),
              Wrap(
                spacing: 12,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    onPressed: _isLoading ? null : () => _loadDoctors(),
                    icon: const Icon(Icons.refresh),
                    label: const Text('Muat Ulang'),
                  ),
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
                onPressed: () => _loadDoctors(),
                icon: const Icon(Icons.refresh),
                label: const Text('Coba Lagi'),
              ),
            ],
          ),
        ),
      );
    }

    if (_doctors.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.medical_services_outlined,
              size: 56,
              color: Colors.grey,
            ),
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

    return RefreshIndicator(
      onRefresh: () => _loadDoctors(showLoader: false),
      child: ListView.separated(
        physics: const AlwaysScrollableScrollPhysics(),
        itemCount: _doctors.length,
        separatorBuilder: (_, __) => const SizedBox(height: 10),
        itemBuilder: (context, index) {
          final doc = _doctors[index];
          final name = doc.name.trim().isEmpty ? '-' : doc.name.trim();
          final categoryLabel = _formatCategoryLabel(doc.serviceCategory);
          final isBusy = _busyDoctorIds.contains(doc.doctorId);

          return Card(
            child: ListTile(
              leading: CircleAvatar(
                child: Text(name[0].toUpperCase()),
              ),
              title: Wrap(
                spacing: 8,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    name,
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                  Chip(
                    label: Text(categoryLabel),
                    visualDensity: VisualDensity.compact,
                  ),
                  Chip(
                    label: Text(doc.isActive ? 'AKTIF' : 'NONAKTIF'),
                    backgroundColor: doc.isActive
                        ? Colors.green.shade100
                        : Colors.grey.shade300,
                    visualDensity: VisualDensity.compact,
                  ),
                ],
              ),
              subtitle: doc.description.isNotEmpty
                  ? Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(doc.description),
                    )
                  : null,
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: 'Ubah Dokter',
                    icon: const Icon(Icons.edit_outlined),
                    onPressed: (isBusy || doc.doctorId.isEmpty)
                        ? null
                        : () => _openDoctorDialog(existing: doc),
                  ),
                  if (doc.isActive)
                    IconButton(
                      tooltip: 'Nonaktifkan Dokter',
                      icon: isBusy
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.block, color: Colors.red),
                      onPressed: (isBusy || doc.doctorId.isEmpty)
                          ? null
                          : () => _deactivateDoctor(doc),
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

class _DoctorFormDialog extends ConsumerStatefulWidget {
  final Doctor? existing;
  final String initialCategoryCode;

  const _DoctorFormDialog({
    required this.existing,
    required this.initialCategoryCode,
  });

  @override
  ConsumerState<_DoctorFormDialog> createState() => _DoctorFormDialogState();
}

class _DoctorFormDialogState extends ConsumerState<_DoctorFormDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _nameCtrl;
  late final TextEditingController _descCtrl;
  late String _selectedCode;
  bool _isSaving = false;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _nameCtrl = TextEditingController(text: widget.existing?.name ?? '');
    _descCtrl = TextEditingController(text: widget.existing?.description ?? '');
    _selectedCode = widget.initialCategoryCode;
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _descCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_isSaving) return;
    if (!(_formKey.currentState?.validate() ?? false)) return;

    setState(() {
      _isSaving = true;
      _errorMessage = null;
    });

    try {
      final api = ref.read(apiServiceProvider);
      if (widget.existing == null) {
        await api.createDoctor(
          name: _nameCtrl.text,
          serviceCategory: _selectedCode,
          description: _descCtrl.text,
        );
      } else {
        await api.updateDoctor(widget.existing!.doctorId, {
          'name': _nameCtrl.text.trim(),
          'serviceCategory': _selectedCode,
          'description': _descCtrl.text.trim(),
        });
      }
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
    final isEdit = widget.existing != null;

    return PopScope(
      canPop: !_isSaving,
      child: AlertDialog(
        title: Text(isEdit ? 'Ubah Data Dokter' : 'Tambah Dokter Baru'),
        content: SizedBox(
          width: 420,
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
                  TextFormField(
                    controller: _nameCtrl,
                    enabled: !_isSaving,
                    textInputAction: TextInputAction.next,
                    decoration: const InputDecoration(
                      labelText: 'Nama Lengkap & Gelar Dokter',
                      hintText: 'Contoh: dr. Rina Wijaya',
                      border: OutlineInputBorder(),
                    ),
                    validator: (value) {
                      if (value == null || value.trim().length < 2) {
                        return 'Nama dokter minimal 2 karakter.';
                      }
                      return null;
                    },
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
                    children: _kDoctorCategoryLabels.entries.map((entry) {
                      return ChoiceChip(
                        label: Text(entry.value),
                        selected: _selectedCode == entry.key,
                        onSelected: _isSaving
                            ? null
                            : (_) {
                                setState(() => _selectedCode = entry.key);
                              },
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 16),
                  TextFormField(
                    controller: _descCtrl,
                    enabled: !_isSaving,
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
                : const Text('Simpan'),
          ),
        ],
      ),
    );
  }
}
