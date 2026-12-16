import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:web_socket_channel/web_socket_channel.dart';

import '../core/config/app_config.dart';
import '../models/realtime_event.dart';

enum WsConnectionState {
  disconnected,
  connecting,
  connected,
  reconnecting,
}

class WebSocketService {
  WebSocketChannel? _channel;
  StreamSubscription<dynamic>? _subscription;
  Timer? _reconnectTimer;

  final _eventController = StreamController<RealtimeEvent>.broadcast();
  final _stateController = StreamController<WsConnectionState>.broadcast();

  /// Melacak nomor urutan (seq) terakhir per queueId untuk membuang pesan basi (Bab 13.4 & 15.5)
  final Map<String, int> _lastSeqByQueueId = {};

  WsConnectionState _currentState = WsConnectionState.disconnected;
  int _reconnectAttempt = 0;
  bool _manualDisconnect = false;

  String? _ticketToken;
  String? _adminJwt;
  String? _scheduleId;

  static const int _maxReconnectAttempts = 8;

  Stream<RealtimeEvent> get events => _eventController.stream;
  Stream<WsConnectionState> get states => _stateController.stream;
  WsConnectionState get currentState => _currentState;

  void _setState(WsConnectionState state) {
    if (_currentState == state) return;
    _currentState = state;
    if (!_stateController.isClosed) {
      _stateController.add(state);
    }
  }

  /// Reset pelacakan seq setelah HTTP resync agar state terbaru dari REST selalu diterima.
  void resetSequenceTracking() {
    _lastSeqByQueueId.clear();
  }

  Future<void> connect({
    String? ticketToken,
    String? adminJwt,
    String? scheduleId,
  }) async {
    _manualDisconnect = false;
    _ticketToken = ticketToken;
    _adminJwt = adminJwt;
    _scheduleId = scheduleId;
    _reconnectAttempt = 0;
    _reconnectTimer?.cancel();

    await _openSocket(isReconnect: false);
  }

  Uri _buildUri() {
    final base = Uri.parse(AppConfig.wsUrl);
    final params = <String, String>{...base.queryParameters};

    if (_ticketToken != null && _ticketToken!.isNotEmpty) {
      params['ticket'] = _ticketToken!;
    }
    if (_adminJwt != null && _adminJwt!.isNotEmpty) {
      params['jwt'] = _adminJwt!;
    }
    if (_scheduleId != null && _scheduleId!.isNotEmpty) {
      params['scheduleId'] = _scheduleId!;
    }

    return base.replace(queryParameters: params.isEmpty ? null : params);
  }

  Future<void> _openSocket({required bool isReconnect}) async {
    await _subscription?.cancel();
    _subscription = null;
    await _channel?.sink.close();
    _channel = null;

    _setState(
      isReconnect
          ? WsConnectionState.reconnecting
          : WsConnectionState.connecting,
    );

    try {
      final uri = _buildUri();
      final channel = WebSocketChannel.connect(uri);
      await channel.ready;

      _channel = channel;
      _reconnectAttempt = 0;
      _setState(WsConnectionState.connected);

      _subscription = channel.stream.listen(
        _handleMessage,
        onError: (_) => _scheduleReconnect(),
        onDone: () {
          if (!_manualDisconnect) {
            _scheduleReconnect();
          } else {
            _setState(WsConnectionState.disconnected);
          }
        },
        cancelOnError: true,
      );
    } catch (_) {
      _scheduleReconnect();
    }
  }

  void _handleMessage(dynamic rawMessage) {
    if (rawMessage is! String || rawMessage.trim().isEmpty) return;

    try {
      final decoded = jsonDecode(rawMessage);
      if (decoded is! Map) return;

      final event = RealtimeEvent.fromJson(Map<String, dynamic>.from(decoded));
      if (event.event.isEmpty) return;

      // Filter pesan basi/terbalik menggunakan seq monoton per queueId
      if (event.isQueueEvent &&
          event.queueId != null &&
          event.queueId!.isNotEmpty &&
          event.seq != null) {
        final qId = event.queueId!;
        final lastSeq = _lastSeqByQueueId[qId];
        if (lastSeq != null && event.seq! <= lastSeq) {
          return;
        }
        _lastSeqByQueueId[qId] = event.seq!;
      }

      if (!_eventController.isClosed) {
        _eventController.add(event);
      }
    } catch (_) {
      // Abaikan payload non-JSON
    }
  }

  void _scheduleReconnect() {
    if (_manualDisconnect) {
      _setState(WsConnectionState.disconnected);
      return;
    }

    if (_reconnectAttempt >= _maxReconnectAttempts) {
      _setState(WsConnectionState.disconnected);
      return;
    }

    _setState(WsConnectionState.reconnecting);
    final backoffSeconds = min(15, pow(2, _reconnectAttempt).toInt());
    _reconnectAttempt++;

    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(Duration(seconds: backoffSeconds), () {
      if (!_manualDisconnect) {
        _openSocket(isReconnect: true);
      }
    });
  }

  Future<void> disconnect() async {
    _manualDisconnect = true;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    await _subscription?.cancel();
    _subscription = null;
    await _channel?.sink.close();
    _channel = null;
    _lastSeqByQueueId.clear();
    _setState(WsConnectionState.disconnected);
  }

  void dispose() {
    disconnect();
    _eventController.close();
    _stateController.close();
  }
}
