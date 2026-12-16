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
      default:
        return ApiException(
          statusCode: status,
          message:
              'Terjadi kesalahan komunikasi dengan server (HTTP ${status ?? '-'}).',
        );
    }
  }

  @override
  String toString() =>
      statusCode != null ? 'ApiException($statusCode): $message' : message;
}
