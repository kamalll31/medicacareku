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
  final _formKey = GlobalKey<FormState>();
  final _emailController = TextEditingController(
    text: AppConfig.useLocalEmulator
        ? 'admin@medicacareku.local'
        : 'admin@medicacareku.id',
  );
  final _passwordController = TextEditingController();
  final _jwtController = TextEditingController();

  bool _showJwtInput = false;
  bool _obscurePassword = true;
  bool _isLoading = false;
  String? _errorMessage;

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    _jwtController.dispose();
    super.dispose();
  }

  String get _submitButtonLabel {
    if (_showJwtInput) return 'Masuk dengan Token JWT';
    if (AppConfig.useLocalEmulator) return 'Masuk sebagai Admin Lokal';
    return 'Masuk dengan Cognito';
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
      if (_showJwtInput) {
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
      widget.onLoginSuccess?.call();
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

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Scaffold(
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: Card(
            margin: const EdgeInsets.all(24),
            child: Padding(
              padding: const EdgeInsets.all(28),
              child: Form(
                key: _formKey,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      'MedicaCareku — Admin Klinik',
                      style: theme.textTheme.headlineSmall?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      AppConfig.useLocalEmulator
                          ? 'Mode Emulator Lokal Aktif'
                          : 'Autentikasi Amazon Cognito (${AppConfig.cognitoRegion})',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 20),
                    if (_errorMessage != null) ...[
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: theme.colorScheme.errorContainer,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          _errorMessage!,
                          style: TextStyle(
                            color: theme.colorScheme.onErrorContainer,
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),
                    ],
                    TextFormField(
                      controller: _emailController,
                      keyboardType: TextInputType.emailAddress,
                      decoration: const InputDecoration(
                        labelText: 'Email Petugas / Admin',
                        prefixIcon: Icon(Icons.admin_panel_settings_outlined),
                        border: OutlineInputBorder(),
                      ),
                      validator: (v) {
                        if (v == null || v.trim().isEmpty) {
                          return 'Email admin wajib diisi';
                        }
                        return null;
                      },
                    ),
                    if (!_showJwtInput && !AppConfig.useLocalEmulator) ...[
                      const SizedBox(height: 16),
                      TextFormField(
                        controller: _passwordController,
                        obscureText: _obscurePassword,
                        onFieldSubmitted: (_) => _submit(),
                        decoration: InputDecoration(
                          labelText: 'Password Cognito',
                          prefixIcon: const Icon(Icons.lock_outline),
                          border: const OutlineInputBorder(),
                          suffixIcon: IconButton(
                            onPressed: () {
                              setState(() {
                                _obscurePassword = !_obscurePassword;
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
                          if (!_showJwtInput &&
                              !AppConfig.useLocalEmulator &&
                              (v == null || v.isEmpty)) {
                            return 'Password wajib diisi untuk login Cognito';
                          }
                          return null;
                        },
                      ),
                    ],
                    if (_showJwtInput) ...[
                      const SizedBox(height: 16),
                      TextFormField(
                        controller: _jwtController,
                        maxLines: 3,
                        decoration: const InputDecoration(
                          labelText: 'Bearer Access Token (JWT)',
                          hintText: 'eyJraWQiOi...',
                          border: OutlineInputBorder(),
                        ),
                        validator: (v) {
                          if (_showJwtInput &&
                              (v == null || v.trim().isEmpty)) {
                            return 'Token JWT wajib diisi';
                          }
                          return null;
                        },
                      ),
                    ],
                    const SizedBox(height: 12),
                    SwitchListTile.adaptive(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Gunakan Bearer JWT Manual (Cognito)'),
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
                    const SizedBox(height: 16),
                    FilledButton(
                      onPressed: _isLoading ? null : _submit,
                      style: FilledButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 14),
                      ),
                      child: _isLoading
                          ? const SizedBox(
                              height: 20,
                              width: 20,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : Text(_submitButtonLabel),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
