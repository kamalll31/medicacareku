import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/errors/api_exception.dart';
import '../../providers/live_queue_provider.dart';

class BookTicketScreen extends ConsumerStatefulWidget {
  final String scheduleId;
  final String doctorName;
  final String serviceCategory;
  final String serviceDate;
  final String timeRange;

  const BookTicketScreen({
    super.key,
    required this.scheduleId,
    required this.doctorName,
    required this.serviceCategory,
    required this.serviceDate,
    required this.timeRange,
  });

  @override
  ConsumerState<BookTicketScreen> createState() => _BookTicketScreenState();
}

class _BookTicketScreenState extends ConsumerState<BookTicketScreen> {
  final _formKey = GlobalKey<FormState>();
  final _nameController = TextEditingController();
  final _phoneController = TextEditingController();
  final _random = Random.secure();

  String? _pendingIdempotencyKey;
  String? _lastPayloadSignature;

  @override
  void dispose() {
    _nameController.dispose();
    _phoneController.dispose();
    super.dispose();
  }

  String _generateUuidV4() {
    final bytes = List<int>.generate(16, (_) => _random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;

    String hex(int b) => b.toRadixString(16).padLeft(2, '0');
    final h = bytes.map(hex).join();
    return '${h.substring(0, 8)}-${h.substring(8, 12)}-'
        '${h.substring(12, 16)}-${h.substring(16, 20)}-${h.substring(20, 32)}';
  }

  Future<void> _submit() async {
    if (ref.read(patientQueueProvider).isLoading) return;
    if (!(_formKey.currentState?.validate() ?? false)) return;

    final trimmedName = _nameController.text.trim();
    final trimmedPhone = _phoneController.text.trim();
    final payloadSignature = '${widget.scheduleId}|$trimmedName|$trimmedPhone';

    if (_pendingIdempotencyKey == null ||
        _lastPayloadSignature != payloadSignature) {
      _pendingIdempotencyKey = _generateUuidV4();
      _lastPayloadSignature = payloadSignature;
    }

    try {
      await ref.read(patientQueueProvider.notifier).bookTicket(
            scheduleId: widget.scheduleId,
            patientName: trimmedName,
            patientPhone: trimmedPhone,
            idempotencyKey: _pendingIdempotencyKey,
          );

      _pendingIdempotencyKey = null;
      _lastPayloadSignature = null;

      if (!mounted) return;
      // Kembali ke PatientShell yang otomatis merender ActiveTicketScreen
      Navigator.of(context).popUntil((route) => route.isFirst);
    } catch (e) {
      // Reset kunci hanya untuk penolakan 4xx definitif; pertahankan saat timeout/429/5xx.
      if (e is ApiException &&
          e.statusCode != null &&
          e.statusCode! >= 400 &&
          e.statusCode! < 500 &&
          e.statusCode != 408 &&
          e.statusCode != 429) {
        _pendingIdempotencyKey = null;
        _lastPayloadSignature = null;
      }
      if (!mounted) return;
      final message = e is ApiException ? e.message : e.toString();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(message),
          backgroundColor: Colors.red.shade700,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isSubmitting = ref.watch(
      patientQueueProvider.select((s) => s.isLoading),
    );

    return Scaffold(
      appBar: AppBar(
        title: const Text('Ambil Nomor Antrean'),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Form(
          key: _formKey,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.doctorName,
                        style: const TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 16,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(widget.serviceCategory),
                      const Divider(height: 20),
                      Text('Tanggal: ${widget.serviceDate}'),
                      const SizedBox(height: 4),
                      Text('Waktu: ${widget.timeRange}'),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 20),
              TextFormField(
                controller: _nameController,
                enabled: !isSubmitting,
                textInputAction: TextInputAction.next,
                textCapitalization: TextCapitalization.words,
                autofillHints: const [AutofillHints.name],
                decoration: const InputDecoration(
                  labelText: 'Nama Lengkap Pasien',
                  hintText: 'Contoh: Budi Santoso',
                  prefixIcon: Icon(Icons.person_outline),
                  border: OutlineInputBorder(),
                ),
                validator: (value) {
                  if (value == null || value.trim().length < 2) {
                    return 'Masukkan nama pasien minimal 2 karakter.';
                  }
                  return null;
                },
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _phoneController,
                enabled: !isSubmitting,
                keyboardType: TextInputType.phone,
                textInputAction: TextInputAction.done,
                autofillHints: const [AutofillHints.telephoneNumber],
                onFieldSubmitted: (_) => _submit(),
                decoration: const InputDecoration(
                  labelText: 'Nomor Telepon / WhatsApp',
                  hintText: 'Contoh: 081234567890',
                  prefixIcon: Icon(Icons.phone_outlined),
                  border: OutlineInputBorder(),
                  helperText:
                      'Satu nomor telepon hanya dapat memiliki satu tiket aktif per jadwal.',
                ),
                validator: (value) {
                  final digits = (value ?? '').replaceAll(RegExp(r'\D'), '');
                  if (digits.length < 9 || digits.length > 15) {
                    return 'Masukkan nomor telepon yang valid (9–15 digit).';
                  }
                  return null;
                },
              ),
              const SizedBox(height: 24),
              FilledButton.icon(
                onPressed: isSubmitting ? null : _submit,
                icon: isSubmitting
                    ? SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: theme.colorScheme.onPrimary,
                        ),
                      )
                    : const Icon(Icons.check_circle_outline),
                label: Text(
                  isSubmitting
                      ? 'Memproses Tiket...'
                      : 'Konfirmasi & Ambil Tiket',
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
