import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../core/config/app_config.dart';
import '../core/errors/api_exception.dart';

class AdminSession {
  final String username;
  final String accessToken;
  final String? idToken;
  final String? refreshToken;
  final DateTime expiresAt;

  const AdminSession({
    required this.username,
    required this.accessToken,
    this.idToken,
    this.refreshToken,
    required this.expiresAt,
  });

  bool get isExpired =>
      DateTime.now().isAfter(expiresAt.subtract(const Duration(seconds: 30)));

  Map<String, dynamic> toJson() => {
        'username': username,
        'accessToken': accessToken,
        'idToken': idToken,
        'refreshToken': refreshToken,
        'expiresAt': expiresAt.toIso8601String(),
      };

  factory AdminSession.fromJson(Map<String, dynamic> json) {
    return AdminSession(
      username: (json['username'] ?? 'admin').toString(),
      accessToken: (json['accessToken'] ?? '').toString(),
      idToken: json['idToken'] as String?,
      refreshToken: json['refreshToken'] as String?,
      expiresAt: DateTime.tryParse((json['expiresAt'] ?? '').toString()) ??
          DateTime.now().add(const Duration(hours: 1)),
    );
  }
}

/// Menyimpan sesi dan token admin hanya di memori (RAM) untuk mengurangi risiko XSS (v1.2 Lampiran A).
class AuthService extends ChangeNotifier {
  final Dio _cognitoDio;
  AdminSession? _currentSession;
  Future<AdminSession?>? _refreshInFlight;
  int _sessionEpoch = 0;

  AuthService({Dio? dio})
      : _cognitoDio = dio ??
            Dio(
              BaseOptions(
                baseUrl:
                    'https://cognito-idp.${AppConfig.cognitoRegion}.amazonaws.com/',
                connectTimeout: const Duration(seconds: 10),
                receiveTimeout: const Duration(seconds: 15),
                contentType: 'application/x-amz-json-1.1',
              ),
            );

  AdminSession? get currentSession => _currentSession;

  String? get accessToken {
    final session = _currentSession;
    if (session == null || session.accessToken.isEmpty || session.isExpired) {
      return null;
    }
    return session.accessToken;
  }

  String? get adminEmail => _currentSession?.username;

  bool get isAuthenticated =>
      _currentSession != null && !_currentSession!.isExpired;

  /// Tidak membaca local storage karena sesi disimpan murni di memori (RAM).
  Future<void> restoreSession() async {
    if (_currentSession != null && _currentSession!.isExpired) {
      await refreshIfNeeded();
    }
  }

  void _setMemorySession(AdminSession session) {
    _sessionEpoch++;
    _currentSession = session;
    notifyListeners();
  }

  Map<String, dynamic> _decodeJsonMap(dynamic raw) {
    final decoded = raw is String ? jsonDecode(raw) : raw;
    if (decoded is Map) {
      return Map<String, dynamic>.from(decoded);
    }
    return <String, dynamic>{};
  }

  DateTime? _extractJwtExpiry(String token) {
    try {
      final parts = token.split('.');
      if (parts.length != 3) return null;
      final normalized = base64Url.normalize(parts[1]);
      final payloadJson = utf8.decode(base64Url.decode(normalized));
      final payload = _decodeJsonMap(payloadJson);
      final exp = payload['exp'];
      if (exp is num) {
        return DateTime.fromMillisecondsSinceEpoch(exp.toInt() * 1000);
      }
    } catch (_) {
      return null;
    }
    return null;
  }

  String _extractCognitoErrorType(dynamic raw) {
    try {
      final body = _decodeJsonMap(raw);
      return (body['__type'] as String?) ?? '';
    } catch (_) {
      return '';
    }
  }

  /// Login cepat untuk server emulator lokal (scripts/local_server.py).
  Future<void> loginLocal({
    String email = 'admin@medicacareku.local',
  }) async {
    final cleanEmail =
        email.trim().isEmpty ? 'admin@medicacareku.local' : email.trim();
    _setMemorySession(
      AdminSession(
        username: cleanEmail,
        accessToken: 'local-admin',
        expiresAt: DateTime.now().add(const Duration(hours: 8)),
      ),
    );
  }

  /// Menyimpan Bearer JWT manual di memori (misalnya token Cognito hasil uji Postman/CLI).
  Future<void> saveToken({
    required String token,
    String email = 'admin@medicacareku.id',
  }) async {
    final cleanToken = token.trim();
    if (cleanToken.isEmpty) {
      throw const ApiException(
        statusCode: 400,
        message: 'Token akses tidak boleh kosong.',
      );
    }

    final jwtExpiry = _extractJwtExpiry(cleanToken);
    if (jwtExpiry != null && DateTime.now().isAfter(jwtExpiry)) {
      throw const ApiException(
        statusCode: 401,
        message: 'Token JWT sudah kedaluwarsa. Ambil token baru dari Cognito.',
      );
    }

    _setMemorySession(
      AdminSession(
        username:
            email.trim().isEmpty ? 'admin@medicacareku.id' : email.trim(),
        accessToken: cleanToken,
        expiresAt: jwtExpiry ?? DateTime.now().add(const Duration(hours: 1)),
      ),
    );
  }

  /// Login admin via mode lokal emulator atau AWS Cognito USER_PASSWORD_AUTH.
  Future<AdminSession> signIn({
    required String username,
    required String password,
  }) async {
    final trimmedUser = username.trim();

    if (AppConfig.useLocalEmulator) {
      final localSession = AdminSession(
        username:
            trimmedUser.isEmpty ? 'admin@medicacareku.local' : trimmedUser,
        accessToken: 'local-admin',
        expiresAt: DateTime.now().add(const Duration(hours: 8)),
      );
      _setMemorySession(localSession);
      return localSession;
    }

    if (trimmedUser.isEmpty) {
      throw const ApiException(
        statusCode: 400,
        message: 'Email admin wajib diisi.',
      );
    }
    if (password.isEmpty) {
      throw const ApiException(
        statusCode: 400,
        message: 'Password admin wajib diisi.',
      );
    }
    if (AppConfig.cognitoClientId.isEmpty ||
        AppConfig.cognitoClientId == 'local-admin-client') {
      throw const ApiException(
        statusCode: 400,
        message: 'COGNITO_CLIENT_ID belum dikonfigurasi pada build ini.',
      );
    }

    try {
      final response = await _cognitoDio.post<dynamic>(
        '',
        data: jsonEncode({
          'AuthFlow': 'USER_PASSWORD_AUTH',
          'ClientId': AppConfig.cognitoClientId,
          'AuthParameters': {
            'USERNAME': trimmedUser,
            'PASSWORD': password,
          },
        }),
        options: Options(
          contentType: 'application/x-amz-json-1.1',
          headers: const {
            'X-Amz-Target': 'AWSCognitoIdentityProviderService.InitiateAuth',
          },
        ),
      );

      final data = _decodeJsonMap(response.data);
      final result = data['AuthenticationResult'] is Map
          ? Map<String, dynamic>.from(data['AuthenticationResult'] as Map)
          : <String, dynamic>{};

      final token = result['AccessToken'] as String?;
      if (token == null || token.isEmpty) {
        final challenge = (data['ChallengeName'] as String?) ?? '';
        final detail = challenge.isNotEmpty
            ? ' Akun meminta challenge: $challenge.'
            : ' Periksa status challenge akun.';
        throw ApiException(
          statusCode: 401,
          message: 'Cognito tidak mengembalikan AccessToken.$detail',
        );
      }

      final expiresIn = (result['ExpiresIn'] as num?)?.toInt() ?? 3600;
      final session = AdminSession(
        username: trimmedUser,
        accessToken: token,
        idToken: result['IdToken'] as String?,
        refreshToken: result['RefreshToken'] as String?,
        expiresAt: DateTime.now().add(Duration(seconds: expiresIn)),
      );

      _setMemorySession(session);
      return session;
    } on DioException catch (e) {
      final errType = _extractCognitoErrorType(e.response?.data);
      if (errType.contains('NotAuthorizedException') ||
          errType.contains('UserNotFoundException')) {
        throw const ApiException(
          statusCode: 401,
          message: 'Username atau password admin salah.',
        );
      }
      if (errType.contains('PasswordResetRequiredException')) {
        throw const ApiException(
          statusCode: 403,
          message: 'Akun memerlukan reset password di AWS Cognito.',
        );
      }
      if (errType.contains('UserNotConfirmedException')) {
        throw const ApiException(
          statusCode: 403,
          message: 'Akun admin belum terkonfirmasi di AWS Cognito.',
        );
      }
      if (errType.contains('TooManyRequestsException')) {
        throw const ApiException(
          statusCode: 429,
          message: 'Terlalu banyak percobaan login. Coba beberapa saat lagi.',
        );
      }
      if (errType.contains('InvalidParameterException')) {
        throw const ApiException(
          statusCode: 400,
          message: 'Parameter login tidak valid. Periksa email dan password.',
        );
      }
      if (errType.contains('ResourceNotFoundException')) {
        throw const ApiException(
          statusCode: 400,
          message:
              'Client Cognito tidak ditemukan. Periksa COGNITO_CLIENT_ID dan region.',
        );
      }
      throw ApiException.fromDioException(e);
    }
  }

  Future<AdminSession?> refreshIfNeeded() async {
    final session = _currentSession;
    if (session == null) return null;
    if (!session.isExpired) return session;
    if (session.refreshToken == null || session.refreshToken!.isEmpty) {
      await logout();
      return null;
    }
    if (AppConfig.useLocalEmulator ||
        AppConfig.cognitoClientId.isEmpty ||
        AppConfig.cognitoClientId == 'local-admin-client') {
      await logout();
      return null;
    }

    if (_refreshInFlight != null) {
      return _refreshInFlight!;
    }

    final epoch = _sessionEpoch;
    final future = _performRefresh(session, epoch);
    _refreshInFlight = future;
    try {
      return await future;
    } finally {
      if (identical(_refreshInFlight, future)) {
        _refreshInFlight = null;
      }
    }
  }

  Future<AdminSession?> _performRefresh(AdminSession session, int epoch) async {
    try {
      final response = await _cognitoDio.post<dynamic>(
        '',
        data: jsonEncode({
          'AuthFlow': 'REFRESH_TOKEN_AUTH',
          'ClientId': AppConfig.cognitoClientId,
          'AuthParameters': {
            'REFRESH_TOKEN': session.refreshToken,
          },
        }),
        options: Options(
          contentType: 'application/x-amz-json-1.1',
          headers: const {
            'X-Amz-Target': 'AWSCognitoIdentityProviderService.InitiateAuth',
          },
        ),
      );

      if (epoch != _sessionEpoch) return null;

      final data = _decodeJsonMap(response.data);
      final result = data['AuthenticationResult'] is Map
          ? Map<String, dynamic>.from(data['AuthenticationResult'] as Map)
          : <String, dynamic>{};

      final newAccessToken = result['AccessToken'] as String?;
      if (newAccessToken == null || newAccessToken.isEmpty) {
        await logout();
        return null;
      }

      final expiresIn = (result['ExpiresIn'] as num?)?.toInt() ?? 3600;
      final refreshed = AdminSession(
        username: session.username,
        accessToken: newAccessToken,
        idToken: result['IdToken'] as String? ?? session.idToken,
        refreshToken: result['RefreshToken'] as String? ?? session.refreshToken,
        expiresAt: DateTime.now().add(Duration(seconds: expiresIn)),
      );
      _setMemorySession(refreshed);
      return refreshed;
    } on DioException catch (e) {
      if (epoch != _sessionEpoch) return null;
      final status = e.response?.statusCode;
      // Hanya hapus sesi jika refresh token ditolak Cognito, bukan karena putus jaringan sesaat.
      if (status == 400 || status == 401 || status == 403) {
        await logout();
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  Future<void> logout() async {
    _sessionEpoch++;
    _currentSession = null;
    notifyListeners();
  }

  Future<void> signOut() => logout();
}
