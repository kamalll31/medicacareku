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
import '../services/ticket_history_service.dart';
import '../services/websocket_service.dart';

final authServiceProvider = ChangeNotifierProvider<AuthService>((ref) {
  return AuthService();
});

/// Pakai ref.read agar refresh token Cognito (notifyListeners) tidak membuat ulang Dio & memutus WS.
final apiServiceProvider = Provider<ApiService>((ref) {
  final auth = ref.read(authServiceProvider);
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
  final TicketHistoryService _history;

  StreamSubscription<RealtimeEvent>? _eventSub;
  StreamSubscription<WsConnectionState>? _stateSub;
  bool _hasConnectedOnce = false;
  int _refreshEpoch = 0;

  static const _prefTicketId = 'medicacareku_patient_queue_id';
  static const _prefTicketToken = 'medicacareku_patient_ticket_token';

  PatientQueueNotifier(
    this._api,
    this._ws, {
    TicketHistoryService? history,
  })  : _history = history ?? TicketHistoryService(),
        super(const PatientQueueState()) {
    _stateSub = _ws.states.listen((wsState) {
      if (!mounted) return;
      state = state.copyWith(wsState: wsState);
      if (wsState == WsConnectionState.connected) {
        if (_hasConnectedOnce) {
          // Resync via HTTP API setelah reconnect (Dokumentasi v1.2 Bab 15.2)
          unawaited(refreshTicket(resetSeq: true));
        }
        _hasConnectedOnce = true;
      }
    });

    _eventSub = _ws.events.listen(_onRealtimeEvent);
  }

  Future<void> _recordHistory(JsonMap ticketMap) async {
    try {
      await _history.saveFromMap(ticketMap);
    } catch (_) {
      // Riwayat lokal bersifat pelengkap; jangan gagalkan alur tiket aktif.
    }
  }

  void _onRealtimeEvent(RealtimeEvent event) {
    if (!mounted) return;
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
      unawaited(_recordHistory(updated));
      unawaited(refreshTicket());
    } else if (event.isScheduleProgress && event.scheduleId == myScheduleId) {
      final mergedProgress = <String, dynamic>{
        ...(state.scheduleProgress ?? const <String, dynamic>{}),
        'scheduleId': myScheduleId,
        if (event.currentNumber != null) 'currentNumber': event.currentNumber,
        if (event.waitingCount != null) 'waitingCount': event.waitingCount,
      };
      state = state.copyWith(scheduleProgress: mergedProgress);
      unawaited(refreshTicket());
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

    if (!mounted) return;
    final epoch = ++_refreshEpoch;
    state = state.copyWith(isLoading: true, clearError: true);
    try {
      final ticket = await _api.getQueue(savedId, ticketToken: savedToken);
      if (!mounted || epoch != _refreshEpoch) return;

      final status = (ticket['status'] ?? '').toString().toUpperCase();
      if (status == 'COMPLETED' || status == 'CANCELLED') {
        await _recordHistory(ticket);
        await clearCompletedTicket();
        return;
      }

      final scheduleId = (ticket['scheduleId'] ?? '').toString();
      JsonMap? progress = state.scheduleProgress;
      if (scheduleId.isNotEmpty) {
        try {
          progress = await _api.getScheduleProgress(scheduleId);
        } catch (_) {
          // Progres jadwal bersifat pelengkap; jangan gagalkan restore tiket.
        }
      }
      if (!mounted || epoch != _refreshEpoch) return;

      _hasConnectedOnce = false;
      _ws.resetSequenceTracking();

      state = state.copyWith(
        isLoading: false,
        activeTicket: ticket,
        ticketToken: savedToken,
        scheduleProgress: progress,
      );
      unawaited(_recordHistory(ticket));
      await connectRealtime();
    } on ApiException catch (e) {
      if (!mounted || epoch != _refreshEpoch) return;
      if (e.statusCode == 401 || e.statusCode == 403 || e.statusCode == 404) {
        await clearCompletedTicket();
      } else {
        state = state.copyWith(isLoading: false, errorMessage: e.message);
      }
    } catch (_) {
      if (!mounted || epoch != _refreshEpoch) return;
      state = state.copyWith(isLoading: false);
    }
  }

  Future<void> bookTicket({
    required String scheduleId,
    required String patientName,
    required String patientPhone,
    String? idempotencyKey,
  }) async {
    final epoch = ++_refreshEpoch;
    state = state.copyWith(isLoading: true, clearError: true);
    try {
      final created = await _api.createQueue(
        scheduleId: scheduleId,
        patientName: patientName,
        patientPhone: patientPhone,
        idempotencyKey: idempotencyKey,
      );

      final queueId = (created['queueId'] ?? created['id'] ?? '').toString();
      final token =
          (created['ticketToken'] ?? created['token'] ?? '').toString();

      if (queueId.isEmpty || token.isEmpty) {
        throw const ApiException(
          statusCode: 502,
          message:
              'Respons server tidak lengkap (queueId atau ticketToken kosong).',
        );
      }

      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefTicketId, queueId);
      await prefs.setString(_prefTicketToken, token);

      JsonMap ticketDetail = created;
      try {
        ticketDetail = await _api.getQueue(queueId, ticketToken: token);
      } catch (_) {}

      JsonMap? progress;
      try {
        progress = await _api.getScheduleProgress(scheduleId);
      } catch (_) {}

      if (!mounted || epoch != _refreshEpoch) return;

      _hasConnectedOnce = false;
      _ws.resetSequenceTracking();

      state = state.copyWith(
        isLoading: false,
        activeTicket: ticketDetail,
        ticketToken: token,
        scheduleProgress: progress,
      );
      unawaited(_recordHistory(ticketDetail));

      await connectRealtime();
    } catch (e) {
      if (mounted && epoch == _refreshEpoch) {
        state = state.copyWith(
          isLoading: false,
          errorMessage: e is ApiException ? e.message : e.toString(),
        );
      }
      rethrow;
    }
  }

  Future<void> resyncFromHttp() => refreshTicket(resetSeq: true);

  Future<void> refreshTicket({bool resetSeq = false}) async {
    final current = state.activeTicket;
    final token = state.ticketToken;
    if (current == null || token == null || token.isEmpty) return;

    final queueId = (current['queueId'] ?? current['id'] ?? '').toString();
    if (queueId.isEmpty) return;

    final epoch = ++_refreshEpoch;
    try {
      final fresh = await _api.getQueue(queueId, ticketToken: token);
      if (!mounted || epoch != _refreshEpoch) return;

      final scheduleId = (fresh['scheduleId'] ?? '').toString();
      JsonMap? progress = state.scheduleProgress;
      if (scheduleId.isNotEmpty) {
        try {
          progress = await _api.getScheduleProgress(scheduleId);
        } catch (_) {
          // Pertahankan data progres terakhir jika endpoint progres gagal sesaat.
        }
      }
      if (!mounted || epoch != _refreshEpoch) return;

      if (resetSeq) {
        _ws.resetSequenceTracking();
      }
      state = state.copyWith(
        activeTicket: fresh,
        scheduleProgress: progress,
        clearError: true,
      );
      unawaited(_recordHistory(fresh));
    } catch (e) {
      if (!mounted || epoch != _refreshEpoch) return;
      state = state.copyWith(
        errorMessage: e is ApiException ? e.message : e.toString(),
      );
    }
  }

  Future<void> cancelActiveTicket() async {
    final current = state.activeTicket;
    final token = state.ticketToken;
    if (current == null || token == null || token.isEmpty) return;

    final queueId = (current['queueId'] ?? current['id'] ?? '').toString();
    if (queueId.isEmpty) return;

    final epoch = ++_refreshEpoch;
    state = state.copyWith(isLoading: true, clearError: true);
    try {
      final res = await _api.cancelQueue(queueId, ticketToken: token);
      if (!mounted || epoch != _refreshEpoch) return;
      final merged = <String, dynamic>{
        ...current,
        ...res,
        'status': (res['status'] ?? 'CANCELLED').toString().toUpperCase(),
      };
      await _recordHistory(merged);
      await clearCompletedTicket();
    } catch (e) {
      if (mounted && epoch == _refreshEpoch) {
        state = state.copyWith(
          isLoading: false,
          errorMessage: e is ApiException ? e.message : e.toString(),
        );
      }
      rethrow;
    }
  }

  Future<void> clearTicket() => clearCompletedTicket();

  Future<void> clearCompletedTicket() async {
    _refreshEpoch++;
    await _ws.disconnect();
    _hasConnectedOnce = false;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_prefTicketId);
    await prefs.remove(_prefTicketToken);
    if (mounted) {
      state = const PatientQueueState();
    }
  }

  Future<void> connectRealtime() async {
    final token = state.ticketToken;
    if (token == null || token.isEmpty) return;
    await _ws.connect(ticketToken: token);
  }

  Future<void> disconnectRealtime() => _ws.disconnect();

  @override
  void dispose() {
    _refreshEpoch++;
    _eventSub?.cancel();
    _stateSub?.cancel();
    _ws.dispose();
    super.dispose();
  }
}

final patientQueueProvider =
    StateNotifierProvider<PatientQueueNotifier, PatientQueueState>((ref) {
  final api = ref.watch(apiServiceProvider);
  final history = ref.read(ticketHistoryServiceProvider);
  return PatientQueueNotifier(api, WebSocketService(), history: history);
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
    bool clearProgress = false,
    WsConnectionState? wsState,
  }) {
    return AdminQueueState(
      isLoading: isLoading ?? this.isLoading,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      selectedScheduleId: selectedScheduleId ?? this.selectedScheduleId,
      selectedDate: selectedDate ?? this.selectedDate,
      queues: queues ?? this.queues,
      scheduleProgress:
          clearProgress ? null : (scheduleProgress ?? this.scheduleProgress),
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
  int _refreshEpoch = 0;

  AdminQueueNotifier(this._api, this._auth, this._ws)
      : super(const AdminQueueState()) {
    _auth.addListener(_onAuthChanged);

    _stateSub = _ws.states.listen((wsState) {
      if (!mounted) return;
      state = state.copyWith(wsState: wsState);
      if (wsState == WsConnectionState.connected) {
        if (_hasConnectedOnce) {
          unawaited(refreshQueues(resetSeq: true));
        }
        _hasConnectedOnce = true;
      }
    });

    _eventSub = _ws.events.listen(_onRealtimeEvent);
  }

  void _onAuthChanged() {
    if (_auth.currentSession == null) {
      _refreshEpoch++;
      _hasConnectedOnce = false;
      unawaited(_ws.disconnect());
      if (mounted) {
        state = const AdminQueueState();
      }
    }
  }

  void _onRealtimeEvent(RealtimeEvent event) {
    if (!mounted) return;
    if (!event.isQueueEvent && !event.isScheduleProgress) return;

    final evtSchedule = event.scheduleId;
    if (evtSchedule != null &&
        evtSchedule.isNotEmpty &&
        state.selectedScheduleId.isNotEmpty &&
        evtSchedule != state.selectedScheduleId) {
      return;
    }

    unawaited(refreshQueues());
  }

  Future<String?> _provideFreshJwt() async {
    await _auth.refreshIfNeeded();
    return _auth.accessToken;
  }

  Future<void> connectRealtime({String? scheduleId}) async {
    final jwt = await _provideFreshJwt();
    if (!mounted || jwt == null || jwt.isEmpty) return;

    _hasConnectedOnce = false;
    await _ws.connect(
      adminJwt: jwt,
      scheduleId: scheduleId,
      jwtProvider: _provideFreshJwt,
    );
  }

  Future<void> disconnectRealtime() => _ws.disconnect();

  Future<void> loadQueues({
    required String scheduleId,
    required String date,
  }) async {
    final scheduleChanged = scheduleId != state.selectedScheduleId;
    state = state.copyWith(
      isLoading: true,
      clearError: true,
      clearProgress: scheduleChanged || scheduleId.isEmpty,
      selectedScheduleId: scheduleId,
      selectedDate: date,
    );

    if (scheduleChanged) {
      _ws.resetSequenceTracking();
    }

    if (_ws.currentState != WsConnectionState.disconnected &&
        scheduleChanged &&
        scheduleId.isNotEmpty) {
      await connectRealtime(scheduleId: scheduleId);
    }

    await refreshQueues(silent: false, resetSeq: scheduleChanged);
  }

  Future<void> refreshQueues({
    bool silent = true,
    bool resetSeq = false,
  }) async {
    final scheduleId = state.selectedScheduleId;
    final date = state.selectedDate;
    if (scheduleId.isEmpty && date.isEmpty) {
      if (mounted) {
        state = state.copyWith(isLoading: false);
      }
      return;
    }

    final epoch = ++_refreshEpoch;
    if (!silent && mounted) {
      state = state.copyWith(isLoading: true, clearError: true);
    }

    try {
      final list = await _api.getAdminQueues(
        scheduleId: scheduleId.isNotEmpty ? scheduleId : null,
        date: date.isNotEmpty ? date : null,
      );
      if (!mounted || epoch != _refreshEpoch) return;

      JsonMap? progress = scheduleId.isEmpty ? null : state.scheduleProgress;
      if (scheduleId.isNotEmpty) {
        try {
          progress = await _api.getScheduleProgress(scheduleId);
        } catch (_) {
          // Jangan gagalkan pembaruan antrean bila endpoint progres sedang sibuk.
        }
      }
      if (!mounted || epoch != _refreshEpoch) return;

      if (resetSeq) {
        _ws.resetSequenceTracking();
      }
      state = state.copyWith(
        isLoading: false,
        queues: list,
        scheduleProgress: progress,
        clearProgress: scheduleId.isEmpty,
        clearError: true,
      );
    } catch (e) {
      if (!mounted || epoch != _refreshEpoch) return;
      state = state.copyWith(
        isLoading: false,
        errorMessage: e is ApiException ? e.message : e.toString(),
      );
    }
  }

  @override
  void dispose() {
    _refreshEpoch++;
    _auth.removeListener(_onAuthChanged);
    _eventSub?.cancel();
    _stateSub?.cancel();
    _ws.dispose();
    super.dispose();
  }
}

final adminQueueProvider =
    StateNotifierProvider<AdminQueueNotifier, AdminQueueState>((ref) {
  final api = ref.watch(apiServiceProvider);
  final auth = ref.read(authServiceProvider);
  return AdminQueueNotifier(api, auth, WebSocketService());
});
