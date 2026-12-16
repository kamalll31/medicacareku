import 'dart:async';
import 'dart:math';

import 'package:dio/dio.dart';

import '../core/config/app_config.dart';
import '../core/errors/api_exception.dart';
import '../models/dashboard_summary.dart';
import '../models/doctor.dart';
import '../models/queue_ticket.dart';
import '../models/schedule.dart';
import '../models/schedule_progress.dart';
import 'auth_service.dart';

typedef JsonMap = Map<String, dynamic>;
typedef JsonList = List<JsonMap>;

class ApiService {
  final Dio _dio;
  final AuthService _authService;
  final Random _random = Random.secure();

  static const int _maxRetryAttempts = 3;
  static const int _baseBackoffMs = 300;

  ApiService({
    required AuthService authService,
    Dio? dio,
  })  : _authService = authService,
        _dio = dio ??
            Dio(
              BaseOptions(
                baseUrl: AppConfig.apiBaseUrl,
                connectTimeout: const Duration(seconds: 10),
                receiveTimeout: const Duration(seconds: 15),
                sendTimeout: const Duration(seconds: 10),
                headers: const {
                  'Content-Type': 'application/json',
                  'Accept': 'application/json',
                },
              ),
            ) {
    _dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          final token = _authService.accessToken;
          if (token != null &&
              token.isNotEmpty &&
              options.path.startsWith('/admin')) {
            options.headers['Authorization'] = 'Bearer $token';
          }
          handler.next(options);
        },
        onError: (err, handler) async {
          if (_shouldRetry(err)) {
            final attempt =
                (err.requestOptions.extra['_retryAttempt'] as int?) ?? 0;
            if (attempt < _maxRetryAttempts) {
              final nextAttempt = attempt + 1;
              err.requestOptions.extra['_retryAttempt'] = nextAttempt;

              // Exponential backoff + jitter; mempertahankan Idempotency-Key yang sama
              final delayMs = (_baseBackoffMs * pow(2, attempt)).toInt() +
                  _random.nextInt(120);
              await Future<void>.delayed(Duration(milliseconds: delayMs));

              try {
                final response = await _dio.fetch<dynamic>(err.requestOptions);
                return handler.resolve(response);
              } on DioException catch (retryErr) {
                return handler.next(retryErr);
              }
            }
          }
          handler.next(err);
        },
      ),
    );
  }

  /// HTTP 503 muncul saat Lambda concurrency throttle pada API Gateway HTTP API (v1.2 Bab 13.5).
  bool _shouldRetry(DioException err) {
    final status = err.response?.statusCode;
    if (status == 503 || status == 429) {
      return true;
    }
    return err.type == DioExceptionType.connectionTimeout ||
        err.type == DioExceptionType.receiveTimeout;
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

  JsonMap _unwrapMap(dynamic data, [List<String> candidateKeys = const []]) {
    if (data is Map<String, dynamic>) {
      for (final key in candidateKeys) {
        final inner = data[key];
        if (inner is Map<String, dynamic>) return inner;
      }
      return data;
    }
    if (data is Map) {
      return Map<String, dynamic>.from(data);
    }
    return <String, dynamic>{};
  }

  JsonList _unwrapList(dynamic data, List<String> candidateKeys) {
    if (data is List) {
      return data
          .whereType()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
    }
    if (data is Map) {
      for (final key in candidateKeys) {
        final inner = data[key];
        if (inner is List) {
          return inner
              .whereType()
              .map((e) => Map<String, dynamic>.from(e))
              .toList();
        }
      }
    }
    return <JsonMap>[];
  }

  Future<T> _guard<T>(Future<T> Function() fn) async {
    try {
      return await fn();
    } on DioException catch (e) {
      throw ApiException.fromDioException(e);
    }
  }

  // ==================== ENDPOINT PUBLIK & PASIEN ====================

  Future<JsonMap> getHealth() => _guard(() async {
        final res = await _dio.get<dynamic>('/health');
        return _unwrapMap(res.data);
      });

  Future<JsonList> getDoctors({String? category}) => _guard(() async {
        final res = await _dio.get<dynamic>(
          '/doctors',
          queryParameters: {
            if (category != null && category.isNotEmpty) 'category': category,
          },
        );
        return _unwrapList(res.data, ['doctors', 'items', 'data']);
      });

  Future<List<Doctor>> fetchDoctors({String? category}) async {
    final list = await getDoctors(category: category);
    return list.map(Doctor.fromJson).toList();
  }

  Future<JsonMap> getDoctor(String doctorId) => _guard(() async {
        final res = await _dio.get<dynamic>('/doctors/$doctorId');
        return _unwrapMap(res.data, ['doctor', 'data']);
      });

  Future<JsonList> getSchedules({String? doctorId, String? date}) =>
      _guard(() async {
        final res = await _dio.get<dynamic>(
          '/schedules',
          queryParameters: {
            if (doctorId != null && doctorId.isNotEmpty) 'doctorId': doctorId,
            if (date != null && date.isNotEmpty) 'date': date,
          },
        );
        return _unwrapList(res.data, ['schedules', 'items', 'data']);
      });

  Future<List<Schedule>> fetchSchedules({
    String? doctorId,
    String? date,
  }) async {
    final list = await getSchedules(doctorId: doctorId, date: date);
    return list.map(Schedule.fromJson).toList();
  }

  Future<JsonMap> getScheduleProgress(String scheduleId) => _guard(() async {
        final res = await _dio.get<dynamic>('/schedules/$scheduleId/progress');
        return _unwrapMap(res.data, ['progress', 'data']);
      });

  Future<ScheduleProgress> fetchScheduleProgress(String scheduleId) async {
    final map = await getScheduleProgress(scheduleId);
    return ScheduleProgress.fromJson(map);
  }

  Future<JsonMap> createQueue({
    required String scheduleId,
    required String patientName,
    required String patientPhone,
    String? idempotencyKey,
  }) =>
      _guard(() async {
        final idemKey = idempotencyKey ?? _generateUuidV4();
        final res = await _dio.post<dynamic>(
          '/queues',
          data: {
            'scheduleId': scheduleId,
            'patientName': patientName.trim(),
            'patientPhone': patientPhone.trim(),
          },
          options: Options(
            headers: {'Idempotency-Key': idemKey},
          ),
        );
        final root = _unwrapMap(res.data);
        final nested = _unwrapMap(root, ['ticket', 'queue', 'data']);
        final merged = <String, dynamic>{...root, ...nested};
        if (root['ticketToken'] != null && merged['ticketToken'] == null) {
          merged['ticketToken'] = root['ticketToken'];
        }
        return merged;
      });

  Future<QueueTicket> bookTicket({
    required String scheduleId,
    required String patientName,
    required String patientPhone,
    String? idempotencyKey,
  }) async {
    final map = await createQueue(
      scheduleId: scheduleId,
      patientName: patientName,
      patientPhone: patientPhone,
      idempotencyKey: idempotencyKey,
    );
    return QueueTicket.fromJson(map);
  }

  Future<JsonMap> getQueue(String queueId, {String? ticketToken}) =>
      _guard(() async {
        final res = await _dio.get<dynamic>(
          '/queues/$queueId',
          options: Options(
            headers: {
              if (ticketToken != null && ticketToken.isNotEmpty)
                'X-Ticket-Token': ticketToken,
            },
          ),
        );
        final root = _unwrapMap(res.data);
        final nested = _unwrapMap(root, ['ticket', 'queue', 'data']);
        return <String, dynamic>{...root, ...nested};
      });

  Future<QueueTicket> fetchTicket(
    String queueId, {
    String? ticketToken,
  }) async {
    final map = await getQueue(queueId, ticketToken: ticketToken);
    return QueueTicket.fromJson(map);
  }

  Future<JsonMap> cancelQueue(String queueId, {String? ticketToken}) =>
      _guard(() async {
        final res = await _dio.post<dynamic>(
          '/queues/$queueId/cancel',
          options: Options(
            headers: {
              if (ticketToken != null && ticketToken.isNotEmpty)
                'X-Ticket-Token': ticketToken,
            },
          ),
        );
        return _unwrapMap(res.data, ['ticket', 'queue', 'data']);
      });

  // ==================== ENDPOINT ADMIN ====================

  Future<JsonMap> getAdminDashboard({required String date}) => _guard(() async {
        final res = await _dio.get<dynamic>(
          '/admin/dashboard',
          queryParameters: {'date': date},
        );
        return _unwrapMap(res.data, ['summary', 'dashboard', 'data']);
      });

  Future<DashboardSummary> fetchDashboardSummary({
    required String date,
  }) async {
    final map = await getAdminDashboard(date: date);
    return DashboardSummary.fromJson(map);
  }

  Future<JsonList> getAdminQueues({
    String? scheduleId,
    String? date,
    String? doctorId,
    String? status,
  }) =>
      _guard(() async {
        final res = await _dio.get<dynamic>(
          '/admin/queues',
          queryParameters: {
            if (scheduleId != null && scheduleId.isNotEmpty)
              'scheduleId': scheduleId,
            if (date != null && date.isNotEmpty) 'date': date,
            if (doctorId != null && doctorId.isNotEmpty) 'doctorId': doctorId,
            if (status != null && status.isNotEmpty) 'status': status,
          },
        );
        return _unwrapList(res.data, ['queues', 'tickets', 'items', 'data']);
      });

  Future<List<QueueTicket>> fetchAdminQueues({
    String? scheduleId,
    String? date,
    String? doctorId,
    String? status,
  }) async {
    final list = await getAdminQueues(
      scheduleId: scheduleId,
      date: date,
      doctorId: doctorId,
      status: status,
    );
    return list.map(QueueTicket.fromJson).toList();
  }

  Future<JsonMap> createDoctor({
    required String name,
    required String serviceCategory,
    String? description,
  }) =>
      _guard(() async {
        final res = await _dio.post<dynamic>(
          '/admin/doctors',
          data: {
            'name': name.trim(),
            'serviceCategory': serviceCategory.trim().toUpperCase(),
            if (description != null && description.trim().isNotEmpty)
              'description': description.trim(),
          },
        );
        return _unwrapMap(res.data, ['doctor', 'data']);
      });

  Future<JsonMap> updateDoctor(String doctorId, JsonMap payload) =>
      _guard(() async {
        final res = await _dio.patch<dynamic>(
          '/admin/doctors/$doctorId',
          data: payload,
        );
        return _unwrapMap(res.data, ['doctor', 'data']);
      });

  Future<JsonMap> deactivateDoctor(String doctorId) => _guard(() async {
        final res = await _dio.delete<dynamic>('/admin/doctors/$doctorId');
        return _unwrapMap(res.data, ['doctor', 'data']);
      });

  Future<JsonMap> createSchedule({
    required String doctorId,
    required String serviceDate,
    required String startTime,
    required String endTime,
    required int quota,
    String status = 'OPEN',
  }) =>
      _guard(() async {
        final res = await _dio.post<dynamic>(
          '/admin/schedules',
          data: {
            'doctorId': doctorId,
            'serviceDate': serviceDate,
            'startTime': startTime,
            'endTime': endTime,
            'quota': quota,
            'status': status,
          },
        );
        return _unwrapMap(res.data, ['schedule', 'data']);
      });

  Future<JsonMap> updateSchedule(String scheduleId, JsonMap payload) =>
      _guard(() async {
        final res = await _dio.patch<dynamic>(
          '/admin/schedules/$scheduleId',
          data: payload,
        );
        return _unwrapMap(res.data, ['schedule', 'data']);
      });

  Future<JsonMap> createWalkInTicket({
    required String scheduleId,
    required String patientName,
    required String patientPhone,
  }) =>
      _guard(() async {
        final res = await _dio.post<dynamic>(
          '/admin/queues/walk-in',
          data: {
            'scheduleId': scheduleId,
            'patientName': patientName.trim(),
            'patientPhone': patientPhone.trim(),
          },
        );
        return _unwrapMap(res.data, ['ticket', 'queue', 'data']);
      });

  Future<JsonMap> checkInQueue(String queueId) => _guard(() async {
        final res = await _dio.post<dynamic>('/admin/queues/$queueId/check-in');
        return _unwrapMap(res.data, ['ticket', 'queue', 'data']);
      });

  Future<JsonMap> callNextQueue(String scheduleId) => _guard(() async {
        final res =
            await _dio.post<dynamic>('/admin/schedules/$scheduleId/call-next');
        return _unwrapMap(res.data, ['ticket', 'queue', 'data']);
      });

  Future<JsonMap> callQueue(String queueId) => _guard(() async {
        final res = await _dio.post<dynamic>('/admin/queues/$queueId/call');
        return _unwrapMap(res.data, ['ticket', 'queue', 'data']);
      });

  Future<JsonMap> startQueue(String queueId) => _guard(() async {
        final res = await _dio.post<dynamic>('/admin/queues/$queueId/start');
        return _unwrapMap(res.data, ['ticket', 'queue', 'data']);
      });

  Future<JsonMap> skipQueue(String queueId) => _guard(() async {
        final res = await _dio.post<dynamic>('/admin/queues/$queueId/skip');
        return _unwrapMap(res.data, ['ticket', 'queue', 'data']);
      });

  Future<JsonMap> completeQueue(String queueId) => _guard(() async {
        final res = await _dio.post<dynamic>('/admin/queues/$queueId/complete');
        return _unwrapMap(res.data, ['ticket', 'queue', 'data']);
      });

  Future<JsonMap> cancelQueueByAdmin(String queueId) => _guard(() async {
        final res = await _dio.post<dynamic>('/admin/queues/$queueId/cancel');
        return _unwrapMap(res.data, ['ticket', 'queue', 'data']);
      });
}
