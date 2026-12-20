import 'package:dio/dio.dart';

class ApiException implements Exception {
  final int? statusCode;
  final String message;
  final String? code;
  final dynamic details;

  const ApiException({
    this.statusCode,
    required this.message,
    this.code,
    this.details,
  });

  factory ApiException.fromDioException(DioException e) {
    final status = e.response?.statusCode;
    final data = e.response?.data;

    String? serverMessage;
    String? serverCode;
    dynamic serverDetails;

    if (data is Map) {
      final errObj = data['error'] is Map ? data['error'] as Map : data;
      serverCode = (errObj['code'] ?? errObj['errorCode'])?.toString();
      serverDetails = errObj['details'] ?? errObj['errors'];

      final rawMsg = errObj['message'] ?? data['message'] ?? data['detail'];
      if (rawMsg != null && rawMsg.toString().trim().isNotEmpty) {
        serverMessage = rawMsg.toString().trim();
      } else if (data['error'] is String &&
          data['error'].toString().trim().isNotEmpty) {
        serverMessage = data['error'].toString().trim();
      }

      if (serverDetails != null) {
        serverMessage = serverMessage != null
            ? '$serverMessage ($serverDetails)'
            : serverDetails.toString();
      }
    } else if (data is String && data.trim().isNotEmpty) {
      serverMessage = data.trim();
    }

    if (serverMessage != null) {
      return ApiException(
        statusCode: status,
        message: serverMessage,
        code: serverCode,
        details: serverDetails,
      );
    }

    switch (e.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
        return ApiException(
          statusCode: status,
          message: 'Koneksi ke server melebihi batas waktu (timeout).',
        );
      case DioExceptionType.connectionError:
        return ApiException(
          statusCode: status,
          message: 'Gagal terhubung ke server backend. Pastikan server aktif.',
        );
      case DioExceptionType.cancel:
        return ApiException(
          statusCode: status,
          message: 'Permintaan ke server dibatalkan.',
        );
      default:
        switch (status) {
          case 401:
            return const ApiException(
              statusCode: 401,
              message: 'Sesi atau token akses tidak valid/kedaluwarsa (HTTP 401).',
            );
          case 403:
            return const ApiException(
              statusCode: 403,
              message: 'Akses ditolak. Anda tidak memiliki izin untuk aksi ini (HTTP 403).',
            );
          case 429:
            return const ApiException(
              statusCode: 429,
              message: 'Permintaan terlalu sering (HTTP 429). Coba beberapa saat lagi.',
            );
          case 503:
            return const ApiException(
              statusCode: 503,
              message: 'Layanan sedang padat (HTTP 503). Sistem sedang mencoba ulang.',
            );
          default:
            return ApiException(
              statusCode: status,
              message:
                  'Terjadi kesalahan komunikasi dengan server (HTTP ${status ?? '-'}).',
            );
        }
    }
  }

  @override
  String toString() =>
      statusCode != null ? 'ApiException($statusCode): $message' : message;
}
