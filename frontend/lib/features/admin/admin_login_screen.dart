import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/config/app_config.dart';
import '../../core/errors/api_exception.dart';
import '../../providers/live_queue_provider.dart';

class AdminLoginScreen extends ConsumerStatefulWidget {
  final VoidCallback? onLoginSuccess;

  const AdminLoginScreen({
    super.key,
    this.onLoginSuccess,
  });

  @override
  ConsumerState<AdminLoginScreen> createState() => _AdminLoginScreenState();
}

class _AdminLoginScreenState extends ConsumerState<AdminLoginScreen> {
  static const bool _allowManualJwt = bool.fromEnvironment(
    'ENABLE_MANUAL_JWT',
    defaultValue: false,
  );

  final _formKey = GlobalKey<FormState>();
  final _emailController = TextEditingController(
    text: AppConfig.useLocalEmulator ? 'admin@medicacareku.local' : '',
  );
  final _passwordController = TextEditingController();
  final _jwtController = TextEditingController();

  bool _showJwtInput = false;
  bool _obscurePassword = true;
  bool _isLoading = false;
  String? _errorMessage;

  bool get _canUseManualJwt => kDebugMode || _allowManualJwt;
  bool get _jwtModeActive => _canUseManualJwt && _showJwtInput;

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    _jwtController.dispose();
    super.dispose();
  }

  String get _submitButtonLabel {
    if (_jwtModeActive) return 'Masuk dengan Token JWT';
    if (AppConfig.useLocalEmulator) return 'Masuk Lokal';
    return 'Masuk';
  }

  Future<void> _submit() async {
    if (_isLoading) return;
    if (!(_formKey.currentState?.validate() ?? false)) return;

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    final auth = ref.read(authServiceProvider);
    final email = _emailController.text.trim();

    try {
      if (_jwtModeActive) {
        await auth.saveToken(
          token: _jwtController.text,
          email: email,
        );
      } else if (AppConfig.useLocalEmulator) {
        await auth.loginLocal(email: email);
      } else {
        await auth.signIn(
          username: email,
          password: _passwordController.text,
        );
      }
      if (mounted) {
        widget.onLoginSuccess?.call();
      }
    } on ApiException catch (e) {
      if (mounted) {
        setState(() => _errorMessage = e.message);
      }
    } catch (e) {
      if (mounted) {
        setState(() => _errorMessage = e.toString());
      }
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  InputDecoration _fieldDecoration({
    required String label,
    required String hint,
    Widget? prefixIcon,
    Widget? suffixIcon,
  }) {
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(10),
    );
    return InputDecoration(
      labelText: label,
      hintText: hint,
      prefixIcon: prefixIcon,
      suffixIcon: suffixIcon,
      border: border,
      enabledBorder: border,
      contentPadding: const EdgeInsets.symmetric(
        horizontal: 14,
        vertical: 14,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Scaffold(
      backgroundColor: colorScheme.surfaceContainerLow,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Card(
                elevation: 0,
                color: colorScheme.surfaceContainerLowest,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                  side: BorderSide(
                    color: colorScheme.outlineVariant.withValues(alpha: 0.6),
                  ),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 28,
                    vertical: 32,
                  ),
                  child: AutofillGroup(
                    child: Form(
                      key: _formKey,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Center(
                            child: Container(
                              width: 52,
                              height: 52,
                              decoration: BoxDecoration(
                                color: colorScheme.primaryContainer,
                                borderRadius: BorderRadius.circular(14),
                              ),
                              child: Icon(
                                Icons.local_hospital_rounded,
                                size: 28,
                                color: colorScheme.onPrimaryContainer,
                              ),
                            ),
                          ),
                          const SizedBox(height: 16),
                          Text(
                            'MedicaCareku',
                            textAlign: TextAlign.center,
                            style: theme.textTheme.headlineSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                              letterSpacing: -0.3,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            AppConfig.useLocalEmulator
                                ? 'Mode Emulator Lokal Aktif'
                                : 'Portal Manajemen Antrean Klinik',
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(height: 24),
                          if (_errorMessage != null) ...[
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 10,
                              ),
                              decoration: BoxDecoration(
                                color: colorScheme.errorContainer,
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Icon(
                                    Icons.error_outline,
                                    size: 18,
                                    color: colorScheme.onErrorContainer,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      _errorMessage!,
                                      style:
                                          theme.textTheme.bodySmall?.copyWith(
                                        color: colorScheme.onErrorContainer,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 16),
                          ],
                          TextFormField(
                            controller: _emailController,
                            enabled: !_isLoading,
                            keyboardType: TextInputType.emailAddress,
                            textInputAction: TextInputAction.next,
                            autofillHints: const [AutofillHints.email],
                            decoration: _fieldDecoration(
                              label: 'Email',
                              hint: AppConfig.useLocalEmulator
                                  ? 'admin@medicacareku.local'
                                  : 'petugas@klinik.id',
                              prefixIcon: const Icon(Icons.mail_outline),
                            ),
                            validator: (v) {
                              if (v == null || v.trim().isEmpty) {
                                return 'Email wajib diisi';
                              }
                              return null;
                            },
                          ),
                          if (!_jwtModeActive &&
                              !AppConfig.useLocalEmulator) ...[
                            const SizedBox(height: 16),
                            TextFormField(
                              controller: _passwordController,
                              enabled: !_isLoading,
                              obscureText: _obscurePassword,
                              textInputAction: TextInputAction.done,
                              autofillHints: const [AutofillHints.password],
                              onFieldSubmitted: (_) => _submit(),
                              decoration: _fieldDecoration(
                                label: 'Password',
                                hint: 'Masukkan password',
                                prefixIcon: const Icon(Icons.lock_outline),
                                suffixIcon: IconButton(
                                  tooltip: _obscurePassword
                                      ? 'Tampilkan password'
                                      : 'Sembunyikan password',
                                  onPressed: _isLoading
                                      ? null
                                      : () {
                                          setState(() {
                                            _obscurePassword =
                                                !_obscurePassword;
                                          });
                                        },
                                  icon: Icon(
                                    _obscurePassword
                                        ? Icons.visibility_outlined
                                        : Icons.visibility_off_outlined,
                                  ),
                                ),
                              ),
                              validator: (v) {
                                if (!_jwtModeActive &&
                                    !AppConfig.useLocalEmulator &&
                                    (v == null || v.isEmpty)) {
                                  return 'Password wajib diisi';
                                }
                                return null;
                              },
                            ),
                          ],
                          if (_jwtModeActive) ...[
                            const SizedBox(height: 16),
                            TextFormField(
                              controller: _jwtController,
                              enabled: !_isLoading,
                              maxLines: 3,
                              decoration: _fieldDecoration(
                                label: 'Bearer Access Token (JWT)',
                                hint: 'eyJraWQiOi...',
                              ),
                              validator: (v) {
                                if (_jwtModeActive &&
                                    (v == null || v.trim().isEmpty)) {
                                  return 'Token JWT wajib diisi';
                                }
                                return null;
                              },
                            ),
                          ],
                          if (_canUseManualJwt) ...[
                            const SizedBox(height: 12),
                            SwitchListTile.adaptive(
                              contentPadding: EdgeInsets.zero,
                              title: const Text(
                                'Gunakan Bearer JWT Manual (Debug)',
                              ),
                              value: _showJwtInput,
                              onChanged: _isLoading
                                  ? null
                                  : (val) {
                                      setState(() {
                                        _showJwtInput = val;
                                        _errorMessage = null;
                                      });
                                    },
                            ),
                          ],
                          const SizedBox(height: 24),
                          FilledButton(
                            onPressed: _isLoading ? null : _submit,
                            style: FilledButton.styleFrom(
                              minimumSize: const Size.fromHeight(48),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                            ),
                            child: _isLoading
                                ? SizedBox(
                                    height: 20,
                                    width: 20,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: colorScheme.onPrimary,
                                    ),
                                  )
                                : Text(
                                    _submitButtonLabel,
                                    style: const TextStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                          ),
                          if (!AppConfig.useLocalEmulator) ...[
                            const SizedBox(height: 20),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(
                                  Icons.verified_user_outlined,
                                  size: 14,
                                  color: colorScheme.onSurfaceVariant,
                                ),
                                const SizedBox(width: 6),
                                Flexible(
                                  child: Text(
                                    'Akses khusus petugas klinik',
                                    textAlign: TextAlign.center,
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      color: colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
