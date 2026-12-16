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
    _currentSession = session;
    notifyListeners();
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

    _setMemorySession(
      AdminSession(
        username:
            email.trim().isEmpty ? 'admin@medicacareku.id' : email.trim(),
        accessToken: cleanToken,
        expiresAt: DateTime.now().add(const Duration(hours: 8)),
      ),
    );
  }

  /// Login admin via mode lokal emulator atau AWS Cognito USER_PASSWORD_AUTH.
  Future<AdminSession> signIn({
    required String username,
    required String password,
  }) async {
    final cleanUser =
        username.trim().isEmpty ? 'admin@medicacareku.local' : username.trim();

    if (AppConfig.useLocalEmulator) {
      final localSession = AdminSession(
        username: cleanUser,
        accessToken: 'local-admin',
        expiresAt: DateTime.now().add(const Duration(hours: 8)),
      );
      _setMemorySession(localSession);
      return localSession;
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
            'USERNAME': cleanUser,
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

      final rawData = response.data is String
          ? jsonDecode(response.data as String)
          : response.data;
      final data = rawData is Map
          ? Map<String, dynamic>.from(rawData)
          : <String, dynamic>{};
      final result = data['AuthenticationResult'] is Map
          ? Map<String, dynamic>.from(data['AuthenticationResult'] as Map)
          : <String, dynamic>{};

      final token = result['AccessToken'] as String?;
      if (token == null || token.isEmpty) {
        throw const ApiException(
          statusCode: 401,
          message:
              'Cognito tidak mengembalikan AccessToken (periksa status challenge akun).',
        );
      }

      final expiresIn = (result['ExpiresIn'] as num?)?.toInt() ?? 3600;
      final session = AdminSession(
        username: cleanUser,
        accessToken: token,
        idToken: result['IdToken'] as String?,
        refreshToken: result['RefreshToken'] as String?,
        expiresAt: DateTime.now().add(Duration(seconds: expiresIn)),
      );

      _setMemorySession(session);
      return session;
    } on DioException catch (e) {
      final errBody = e.response?.data is String
          ? (() {
              try {
                return jsonDecode(e.response!.data as String);
              } catch (_) {
                return null;
              }
            })()
          : e.response?.data;
      final errType =
          errBody is Map ? (errBody['__type'] as String? ?? '') : '';
      if (errType.contains('NotAuthorizedException') ||
          errType.contains('UserNotFoundException')) {
        throw const ApiException(
          statusCode: 401,
          message: 'Username atau password admin salah.',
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

      final rawData = response.data is String
          ? jsonDecode(response.data as String)
          : response.data;
      final data = rawData is Map
          ? Map<String, dynamic>.from(rawData)
          : <String, dynamic>{};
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
        refreshToken: session.refreshToken,
        expiresAt: DateTime.now().add(Duration(seconds: expiresIn)),
      );
      _setMemorySession(refreshed);
      return refreshed;
    } catch (_) {
      await logout();
      return null;
    }
  }

  Future<void> logout() async {
    _currentSession = null;
    notifyListeners();
  }

  Future<void> signOut() => logout();
}
