import 'package:flutter_test/flutter_test.dart';
import 'package:medicacareku/providers/live_queue_provider.dart';
import 'package:medicacareku/services/auth_service.dart';
import 'package:medicacareku/services/websocket_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('AuthService (In-Memory Session)', () {
    test('loginLocal menyimpan token local-admin di memori dan logout menghapusnya', () async {
      final auth = AuthService();
      expect(auth.isAuthenticated, isFalse);
      expect(auth.accessToken, isNull);

      await auth.loginLocal(email: 'admin@medicacareku.local');
      expect(auth.isAuthenticated, isTrue);
      expect(auth.adminEmail, 'admin@medicacareku.local');
      expect(auth.accessToken, 'local-admin');

      await auth.logout();
      expect(auth.isAuthenticated, isFalse);
      expect(auth.accessToken, isNull);
    });

    test('saveToken menolak string kosong dan menerima JWT valid', () async {
      final auth = AuthService();
      expect(() => auth.saveToken(token: '   '), throwsException);

      await auth.saveToken(token: 'eyJ.mock.jwt', email: 'admin@klinik.id');
      expect(auth.isAuthenticated, isTrue);
      expect(auth.accessToken, 'eyJ.mock.jwt');
      expect(auth.adminEmail, 'admin@klinik.id');
    });
  });

  group('Queue Providers State', () {
    test('PatientQueueState getter alias (ticketData, queueId, hasActiveTicket) sinkron', () {
      const initial = PatientQueueState();
      expect(initial.hasActiveTicket, isFalse);
      expect(initial.ticketData, isNull);
      expect(initial.queueId, isNull);

      final active = initial.copyWith(
        activeTicket: {
          'queueId': 'Q-001',
          'scheduleId': 'SCH-001',
          'queueNumber': 1,
          'status': 'BOOKED',
        },
        ticketToken: 'Q-001.sig',
        wsState: WsConnectionState.connected,
      );

      expect(active.hasActiveTicket, isTrue);
      expect(active.queueId, 'Q-001');
      expect(active.ticketData?['status'], 'BOOKED');
      expect(active.wsState, WsConnectionState.connected);

      final cleared = active.copyWith(clearTicket: true);
      expect(cleared.hasActiveTicket, isFalse);
      expect(cleared.ticketData, isNull);
    });

    test('AdminQueueState menyimpan filter jadwal dan tanggal', () {
      const state = AdminQueueState();
      final updated = state.copyWith(
        selectedScheduleId: 'SCH-20261216',
        selectedDate: '2026-12-16',
        wsState: WsConnectionState.connected,
      );

      expect(updated.selectedScheduleId, 'SCH-20261216');
      expect(updated.selectedDate, '2026-12-16');
      expect(updated.wsState, WsConnectionState.connected);
    });
  });
}
