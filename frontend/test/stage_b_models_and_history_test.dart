import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:medicacareku/features/patient/ticket_history_screen.dart';
import 'package:medicacareku/models/dashboard_summary.dart';
import 'package:medicacareku/models/queue_ticket.dart';
import 'package:medicacareku/services/ticket_history_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('QueueTicket Contract', () {
    test('isWalkIn mengenali WALKIN (backend) dan WALK_IN', () {
      final walkin = QueueTicket.fromJson({
        'queueId': 'Q-1',
        'scheduleId': 'S-1',
        'doctorId': 'D-1',
        'queueDate': '2026-12-19',
        'queueNumber': 1,
        'patientName': 'Budi',
        'source': 'WALKIN',
        'status': 'CHECKED_IN',
      });
      final legacy = QueueTicket.fromJson({
        'queueId': 'Q-2',
        'scheduleId': 'S-1',
        'doctorId': 'D-1',
        'queueDate': '2026-12-19',
        'queueNumber': 2,
        'patientName': 'Siti',
        'source': 'WALK_IN',
        'status': 'SKIPPED',
      });
      final online = QueueTicket.fromJson({
        'queueId': 'Q-3',
        'scheduleId': 'S-1',
        'doctorId': 'D-1',
        'queueDate': '2026-12-19',
        'queueNumber': 3,
        'patientName': 'Ani',
        'source': 'ONLINE',
        'status': 'COMPLETED',
      });

      expect(walkin.isWalkIn, isTrue);
      expect(legacy.isWalkIn, isTrue);
      expect(online.isWalkIn, isFalse);
      expect(legacy.isSkipped, isTrue);
      expect(legacy.isTerminal, isFalse);
      expect(online.isTerminal, isTrue);
    });

    test('toHistoryJson menghapus ticketToken dan patientPhone', () {
      final ticket = QueueTicket.fromJson({
        'queueId': 'Q-SECRET',
        'scheduleId': 'S-1',
        'doctorId': 'D-1',
        'doctorName': 'dr. Rina Wijaya',
        'queueDate': '2026-12-19',
        'queueNumber': 5,
        'patientName': 'Ilham',
        'patientPhone': '081234567890',
        'ticketToken': 'Q-SECRET.signature',
        'status': 'BOOKED',
      });

      final safe = ticket.toHistoryJson();
      expect(safe.containsKey('ticketToken'), isFalse);
      expect(safe.containsKey('patientPhone'), isFalse);
      expect(safe['doctorName'], 'dr. Rina Wijaya');
      expect(safe['queueNumber'], 5);
    });
  });

  group('DashboardSummary Contract & FR-A07 Aggregation', () {
    test('fromJson membaca skema asli dashboard_service.py', () {
      final summary = DashboardSummary.fromJson({
        'date': '2026-12-19',
        'totalIssued': 5,
        'totalCheckedIn': 4,
        'byStatus': {
          'BOOKED': 1,
          'CHECKED_IN': 1,
          'CALLED': 1,
          'IN_SERVICE': 0,
          'COMPLETED': 1,
          'SKIPPED': 0,
          'CANCELLED': 1,
        },
        'byDoctor': [
          {'doctorId': 'D-1', 'doctorName': 'dr. Rina Wijaya', 'count': 3},
          {'doctorId': 'D-2', 'doctorName': 'dr. Budi Santoso', 'count': 2},
        ],
      });

      expect(summary.totalTickets, 5);
      expect(summary.checkedInCount, 4);
      expect(summary.waitingCount, 2);
      expect(summary.inProgressCount, 1);
      expect(summary.completedCount, 1);
      expect(summary.cancelledCount, 1);
      expect(summary.byDoctor['D-1'], 3);
      expect(summary.byDoctorNames['D-2'], 'dr. Budi Santoso');
    });

    test('aggregate menggabungkan beberapa ringkasan harian dengan akurat', () {
      final day1 = DashboardSummary.fromJson({
        'date': '2026-12-18',
        'totalIssued': 3,
        'totalCheckedIn': 2,
        'byStatus': {'COMPLETED': 2, 'CANCELLED': 1},
        'byDoctor': [
          {'doctorId': 'D-1', 'doctorName': 'dr. Rina Wijaya', 'count': 3},
        ],
      });
      final day2 = DashboardSummary.fromJson({
        'date': '2026-12-19',
        'totalIssued': 2,
        'totalCheckedIn': 2,
        'byStatus': {'BOOKED': 1, 'SKIPPED': 1},
        'byDoctor': [
          {'doctorId': 'D-1', 'doctorName': 'dr. Rina Wijaya', 'count': 1},
          {'doctorId': 'D-2', 'doctorName': 'dr. Budi Santoso', 'count': 1},
        ],
      });

      final combined = DashboardSummary.aggregate(
        [day1, day2],
        label: '2026-12-18 s.d. 2026-12-19',
      );
      expect(combined.totalTickets, 5);
      expect(combined.checkedInCount, 4);
      expect(combined.waitingCount, 1);
      expect(combined.completedCount, 2);
      expect(combined.cancelledCount, 2);
      expect(combined.skippedCount, 1);
      expect(combined.byDoctor['D-1'], 4);
      expect(combined.byDoctor['D-2'], 1);
    });

    test('fromTickets menghitung ulang KPI terfilter', () {
      final tickets = [
        QueueTicket.fromJson({
          'queueId': 'Q-1',
          'scheduleId': 'S-1',
          'doctorId': 'D-1',
          'doctorName': 'dr. Rina Wijaya',
          'queueDate': '2026-12-19',
          'queueNumber': 1,
          'patientName': 'A',
          'status': 'COMPLETED',
          'checkedInAt': '2026-12-19T08:10:00+07:00',
        }),
        QueueTicket.fromJson({
          'queueId': 'Q-2',
          'scheduleId': 'S-1',
          'doctorId': 'D-1',
          'doctorName': 'dr. Rina Wijaya',
          'queueDate': '2026-12-19',
          'queueNumber': 2,
          'patientName': 'B',
          'source': 'WALKIN',
          'status': 'SKIPPED',
          'checkedInAt': '2026-12-19T08:15:00+07:00',
        }),
      ];

      final summary = DashboardSummary.fromTickets(
        tickets,
        label: '2026-12-19',
      );
      expect(summary.totalTickets, 2);
      expect(summary.checkedInCount, 2);
      expect(summary.completedCount, 1);
      expect(summary.skippedCount, 1);
      expect(summary.cancelledCount, 1);
    });
  });

  group('TicketHistoryService (FR-P07)', () {
    test('upsert mempertahankan doctorName dan membuang field sensitif',
        () async {
      final service = TicketHistoryService();
      await service.saveFromMap({
        'queueId': 'Q-100',
        'scheduleId': 'S-1',
        'doctorId': 'D-1',
        'doctorName': 'dr. Rina Wijaya',
        'queueDate': '2026-12-19',
        'queueNumber': 1,
        'patientName': 'Beben',
        'patientPhone': '081200001111',
        'ticketToken': 'Q-100.secret',
        'status': 'BOOKED',
        'bookedAt': '2026-12-19T08:00:00+07:00',
      });

      // Pembaruan parsial (mis. dari event WS tanpa doctorName)
      await service.saveFromMap({
        'queueId': 'Q-100',
        'status': 'COMPLETED',
        'completedAt': '2026-12-19T08:30:00+07:00',
      });

      final list = await service.loadHistory();
      expect(list.length, 1);
      expect(list.first.status, 'COMPLETED');
      expect(list.first.doctorName, 'dr. Rina Wijaya');
      expect(list.first.ticketToken, isNull);
      expect(list.first.patientPhone, isEmpty);
    });

    test('tahan data korup dan membatasi maksimum 50 entri', () async {
      SharedPreferences.setMockInitialValues({
        TicketHistoryService.storageKey: '{not-valid-json',
      });
      final service = TicketHistoryService();
      expect(await service.loadHistory(), isEmpty);

      for (var i = 1; i <= 55; i++) {
        await service.saveFromMap({
          'queueId': 'Q-$i',
          'scheduleId': 'S-1',
          'doctorId': 'D-1',
          'queueDate': '2026-12-19',
          'queueNumber': i,
          'patientName': 'Pasien $i',
          'status': 'COMPLETED',
        });
      }

      final capped = await service.loadHistory();
      expect(capped.length, TicketHistoryService.maxEntries);
      expect(capped.first.queueNumber, 55);

      await service.removeTicket('Q-55');
      expect((await service.loadHistory()).length, 49);

      await service.clearHistory();
      expect(await service.loadHistory(), isEmpty);
    });
  });

  group('TicketHistoryScreen Widget', () {
    testWidgets('menampilkan empty state lalu daftar tiket tersimpan',
        (tester) async {
      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(home: TicketHistoryScreen()),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.text('Belum ada riwayat tiket di perangkat ini.'),
        findsOneWidget,
      );

      final service = TicketHistoryService();
      await service.saveFromMap({
        'queueId': 'Q-UI-1',
        'scheduleId': 'S-1',
        'doctorId': 'D-1',
        'doctorName': 'dr. Rina Wijaya',
        'queueDate': '2026-12-19',
        'queueNumber': 7,
        'patientName': 'Memet',
        'ticketToken': 'SECRET.TOKEN',
        'status': 'COMPLETED',
      });

      await tester.tap(find.byTooltip('Muat Ulang'));
      await tester.pumpAndSettle();

      expect(find.text('dr. Rina Wijaya'), findsOneWidget);
      expect(find.text('Selesai'), findsOneWidget);
      expect(find.text('7'), findsOneWidget);
      expect(find.textContaining('SECRET.TOKEN'), findsNothing);
    });
  });
}
