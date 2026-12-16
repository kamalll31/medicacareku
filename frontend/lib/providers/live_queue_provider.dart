import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/errors/api_exception.dart';
import '../models/queue_ticket.dart';
import '../models/realtime_event.dart';
import '../models/schedule_progress.dart';
import '../services/api_service.dart';
import '../services/auth_service.dart';
import '../services/websocket_service.dart';

final authServiceProvider = ChangeNotifierProvider<AuthService>((ref) {
  return AuthService();
});

final apiServiceProvider = Provider<ApiService>((ref) {
  final auth = ref.watch(authServiceProvider);
  return ApiService(authService: auth);
});

// ==================== STATE PASIEN ====================

class PatientQueueState {
  final bool isLoading;
  final String? errorMessage;
  final JsonMap? activeTicket;
  final String? ticketToken;
  final JsonMap? scheduleProgress;
  final WsConnectionState wsState;

  const PatientQueueState({
    this.isLoading = false,
    this.errorMessage,
    this.activeTicket,
    this.ticketToken,
    this.scheduleProgress,
    this.wsState = WsConnectionState.disconnected,
  });

  bool get hasActiveTicket =>
      activeTicket != null &&
      ticketToken != null &&
      ticketToken!.isNotEmpty;

  JsonMap? get ticketData => activeTicket;

  String? get queueId =>
      (activeTicket?['queueId'] ?? activeTicket?['id'])?.toString();

  QueueTicket? get ticketModel =>
      activeTicket == null ? null : QueueTicket.fromJson(activeTicket!);

  ScheduleProgress? get progressModel => scheduleProgress == null
      ? null
      : ScheduleProgress.fromJson(scheduleProgress!);

  PatientQueueState copyWith({
    bool? isLoading,
    String? errorMessage,
    bool clearError = false,
    JsonMap? activeTicket,
    bool clearTicket = false,
    String? ticketToken,
    JsonMap? scheduleProgress,
    WsConnectionState? wsState,
  }) {
    return PatientQueueState(
      isLoading: isLoading ?? this.isLoading,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      activeTicket: clearTicket ? null : (activeTicket ?? this.activeTicket),
      ticketToken: clearTicket ? null : (ticketToken ?? this.ticketToken),
      scheduleProgress:
          clearTicket ? null : (scheduleProgress ?? this.scheduleProgress),
      wsState: wsState ?? this.wsState,
    );
  }
}

class PatientQueueNotifier extends StateNotifier<PatientQueueState> {
  final ApiService _api;
  final WebSocketService _ws;

  StreamSubscription<RealtimeEvent>? _eventSub;
  StreamSubscription<WsConnectionState>? _stateSub;
  bool _hasConnectedOnce = false;

  static const _prefTicketId = 'medicacareku_patient_queue_id';
  static const _prefTicketToken = 'medicacareku_patient_ticket_token';

  PatientQueueNotifier(this._api, this._ws) : super(const PatientQueueState()) {
    _stateSub = _ws.states.listen((wsState) {
      state = state.copyWith(wsState: wsState);
      if (wsState == WsConnectionState.connected) {
        if (_hasConnectedOnce) {
          // Resync via HTTP API setelah reconnect (Dokumentasi v1.2 Bab 15.2)
          refreshTicket();
        }
        _hasConnectedOnce = true;
      }
    });

    _eventSub = _ws.events.listen(_onRealtimeEvent);
  }

  void _onRealtimeEvent(RealtimeEvent event) {
    final currentTicket = state.activeTicket;
    if (currentTicket == null) return;

    final myQueueId =
        (currentTicket['queueId'] ?? currentTicket['id'] ?? '').toString();
    final myScheduleId = (currentTicket['scheduleId'] ?? '').toString();

    if (event.isQueueEvent && event.queueId == myQueueId) {
      final updated = <String, dynamic>{
        ...currentTicket,
        if (event.status != null) 'status': event.status!.toUpperCase(),
        if (event.queueNumber != null) 'queueNumber': event.queueNumber,
        if (event.updatedAt != null) 'updatedAt': event.updatedAt,
      };
      state = state.copyWith(activeTicket: updated);
      refreshTicket();
    } else if (event.isScheduleProgress && event.scheduleId == myScheduleId) {
      state = state.copyWith(
        scheduleProgress: {
          'scheduleId': myScheduleId,
          if (event.currentNumber != null)
            'currentNumber': event.currentNumber,
          if (event.waitingCount != null) 'waitingCount': event.waitingCount,
        },
      );
      refreshTicket();
    }
  }

  Future<void> restoreSavedTicket() async {
    final prefs = await SharedPreferences.getInstance();
    final savedId = prefs.getString(_prefTicketId);
    final savedToken = prefs.getString(_prefTicketToken);

    if (savedId == null ||
        savedId.isEmpty ||
        savedToken == null ||
        savedToken.isEmpty) {
      return;
    }

    state = state.copyWith(isLoading: true, clearError: true);
    try {
      final ticket = await _api.getQueue(savedId, ticketToken: savedToken);
      final status = (ticket['status'] ?? '').toString().toUpperCase();
      if (status == 'COMPLETED' || status == 'CANCELLED') {
        await clearCompletedTicket();
        return;
      }

      final scheduleId = (ticket['scheduleId'] ?? '').toString();
      JsonMap? progress;
      if (scheduleId.isNotEmpty) {
        progress = await _api.getScheduleProgress(scheduleId);
      }

      state = state.copyWith(
        isLoading: false,
        activeTicket: ticket,
        ticketToken: savedToken,
        scheduleProgress: progress,
      );
      await connectRealtime();
    } on ApiException catch (e) {
      if (e.statusCode == 401 || e.statusCode == 403 || e.statusCode == 404) {
        await clearCompletedTicket();
      } else {
        state = state.copyWith(isLoading: false, errorMessage: e.message);
      }
    } catch (_) {
      state = state.copyWith(isLoading: false);
    }
  }

  Future<void> bookTicket({
    required String scheduleId,
    required String patientName,
    required String patientPhone,
  }) async {
    state = state.copyWith(isLoading: true, clearError: true);
    try {
      final created = await _api.createQueue(
        scheduleId: scheduleId,
        patientName: patientName,
        patientPhone: patientPhone,
      );

      final queueId = (created['queueId'] ?? created['id'] ?? '').toString();
      final token =
          (created['ticketToken'] ?? created['token'] ?? '').toString();

      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefTicketId, queueId);
      await prefs.setString(_prefTicketToken, token);

      JsonMap ticketDetail = created;
      if (queueId.isNotEmpty && token.isNotEmpty) {
        try {
          ticketDetail = await _api.getQueue(queueId, ticketToken: token);
        } catch (_) {}
      }

      JsonMap? progress;
      try {
        progress = await _api.getScheduleProgress(scheduleId);
      } catch (_) {}

      _hasConnectedOnce = false;
      _ws.resetSequenceTracking();

      state = state.copyWith(
        isLoading: false,
        activeTicket: ticketDetail,
        ticketToken: token,
        scheduleProgress: progress,
      );

      await connectRealtime();
    } catch (e) {
      state = state.copyWith(
        isLoading: false,
        errorMessage: e is ApiException ? e.message : e.toString(),
      );
      rethrow;
    }
  }

  Future<void> resyncFromHttp() => refreshTicket();

  Future<void> refreshTicket() async {
    final current = state.activeTicket;
    final token = state.ticketToken;
    if (current == null || token == null || token.isEmpty) return;

    final queueId = (current['queueId'] ?? current['id'] ?? '').toString();
    if (queueId.isEmpty) return;

    try {
      final fresh = await _api.getQueue(queueId, ticketToken: token);
      final scheduleId = (fresh['scheduleId'] ?? '').toString();
      JsonMap? progress = state.scheduleProgress;
      if (scheduleId.isNotEmpty) {
        progress = await _api.getScheduleProgress(scheduleId);
      }
      _ws.resetSequenceTracking();
      state = state.copyWith(
        activeTicket: fresh,
        scheduleProgress: progress,
        clearError: true,
      );
    } catch (e) {
      state = state.copyWith(
        errorMessage: e is ApiException ? e.message : e.toString(),
      );
    }
  }

  Future<void> cancelActiveTicket() async {
    final current = state.activeTicket;
    final token = state.ticketToken;
    if (current == null || token == null) return;

    final queueId = (current['queueId'] ?? current['id'] ?? '').toString();
    state = state.copyWith(isLoading: true, clearError: true);
    try {
      await _api.cancelQueue(queueId, ticketToken: token);
      await clearCompletedTicket();
    } catch (e) {
      state = state.copyWith(
        isLoading: false,
        errorMessage: e is ApiException ? e.message : e.toString(),
      );
      rethrow;
    }
  }

  Future<void> clearTicket() => clearCompletedTicket();

  Future<void> clearCompletedTicket() async {
    await _ws.disconnect();
    _hasConnectedOnce = false;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_prefTicketId);
    await prefs.remove(_prefTicketToken);
    state = const PatientQueueState();
  }

  Future<void> connectRealtime() async {
    final token = state.ticketToken;
    if (token == null || token.isEmpty) return;
    await _ws.connect(ticketToken: token);
  }

  Future<void> disconnectRealtime() => _ws.disconnect();

  @override
  void dispose() {
    _eventSub?.cancel();
    _stateSub?.cancel();
    _ws.dispose();
    super.dispose();
  }
}

final patientQueueProvider =
    StateNotifierProvider<PatientQueueNotifier, PatientQueueState>((ref) {
  final api = ref.watch(apiServiceProvider);
  return PatientQueueNotifier(api, WebSocketService());
});

// ==================== STATE ADMIN ====================

class AdminQueueState {
  final bool isLoading;
  final String? errorMessage;
  final String selectedScheduleId;
  final String selectedDate;
  final JsonList queues;
  final JsonMap? scheduleProgress;
  final WsConnectionState wsState;

  const AdminQueueState({
    this.isLoading = false,
    this.errorMessage,
    this.selectedScheduleId = '',
    this.selectedDate = '',
    this.queues = const [],
    this.scheduleProgress,
    this.wsState = WsConnectionState.disconnected,
  });

  List<QueueTicket> get queueModels =>
      queues.map(QueueTicket.fromJson).toList();

  ScheduleProgress? get progressModel => scheduleProgress == null
      ? null
      : ScheduleProgress.fromJson(scheduleProgress!);

  AdminQueueState copyWith({
    bool? isLoading,
    String? errorMessage,
    bool clearError = false,
    String? selectedScheduleId,
    String? selectedDate,
    JsonList? queues,
    JsonMap? scheduleProgress,
    WsConnectionState? wsState,
  }) {
    return AdminQueueState(
      isLoading: isLoading ?? this.isLoading,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      selectedScheduleId: selectedScheduleId ?? this.selectedScheduleId,
      selectedDate: selectedDate ?? this.selectedDate,
      queues: queues ?? this.queues,
      scheduleProgress: scheduleProgress ?? this.scheduleProgress,
      wsState: wsState ?? this.wsState,
    );
  }
}

class AdminQueueNotifier extends StateNotifier<AdminQueueState> {
  final ApiService _api;
  final AuthService _auth;
  final WebSocketService _ws;

  StreamSubscription<RealtimeEvent>? _eventSub;
  StreamSubscription<WsConnectionState>? _stateSub;
  bool _hasConnectedOnce = false;

  AdminQueueNotifier(this._api, this._auth, this._ws)
      : super(const AdminQueueState()) {
    _stateSub = _ws.states.listen((wsState) {
      state = state.copyWith(wsState: wsState);
      if (wsState == WsConnectionState.connected) {
        if (_hasConnectedOnce) {
          refreshQueues();
        }
        _hasConnectedOnce = true;
      }
    });

    _eventSub = _ws.events.listen((event) {
      if (event.isQueueEvent || event.isScheduleProgress) {
        refreshQueues();
      }
    });
  }

  Future<void> connectRealtime({String? scheduleId}) async {
    final jwt = _auth.accessToken;
    if (jwt == null || jwt.isEmpty) return;
    _hasConnectedOnce = false;
    await _ws.connect(adminJwt: jwt, scheduleId: scheduleId);
  }

  Future<void> disconnectRealtime() => _ws.disconnect();

  Future<void> loadQueues({
    required String scheduleId,
    required String date,
  }) async {
    state = state.copyWith(
      isLoading: true,
      clearError: true,
      selectedScheduleId: scheduleId,
      selectedDate: date,
    );

    if (_ws.currentState == WsConnectionState.connected &&
        scheduleId.isNotEmpty) {
      await _ws.connect(adminJwt: _auth.accessToken, scheduleId: scheduleId);
    }

    await refreshQueues(silent: false);
  }

  Future<void> refreshQueues({bool silent = true}) async {
    final scheduleId = state.selectedScheduleId;
    final date = state.selectedDate;
    if (scheduleId.isEmpty && date.isEmpty) {
      state = state.copyWith(isLoading: false);
      return;
    }

    if (!silent) {
      state = state.copyWith(isLoading: true, clearError: true);
    }

    try {
      final list = await _api.getAdminQueues(
        scheduleId: scheduleId.isNotEmpty ? scheduleId : null,
        date: date.isNotEmpty ? date : null,
      );
      JsonMap? progress;
      if (scheduleId.isNotEmpty) {
        progress = await _api.getScheduleProgress(scheduleId);
      }
      _ws.resetSequenceTracking();
      state = state.copyWith(
        isLoading: false,
        queues: list,
        scheduleProgress: progress,
      );
    } catch (e) {
      state = state.copyWith(
        isLoading: false,
        errorMessage: e is ApiException ? e.message : e.toString(),
      );
    }
  }

  @override
  void dispose() {
    _eventSub?.cancel();
    _stateSub?.cancel();
    _ws.dispose();
    super.dispose();
  }
}

final adminQueueProvider =
    StateNotifierProvider<AdminQueueNotifier, AdminQueueState>((ref) {
  final api = ref.watch(apiServiceProvider);
  final auth = ref.watch(authServiceProvider);
  return AdminQueueNotifier(api, auth, WebSocketService());
});