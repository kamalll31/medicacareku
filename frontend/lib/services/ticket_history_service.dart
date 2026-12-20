import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/queue_ticket.dart';

final ticketHistoryServiceProvider = Provider<TicketHistoryService>(
  (ref) => TicketHistoryService(),
);

class TicketHistoryService {
  static const String storageKey = 'medicacareku_ticket_history_v1';
  static const int maxEntries = 50;

  Future<List<QueueTicket>> loadHistory() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(storageKey);
    if (raw == null || raw.trim().isEmpty) {
      return const [];
    }

    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];

      final items = <QueueTicket>[];
      for (final entry in decoded) {
        if (entry is Map) {
          final map = Map<String, dynamic>.from(entry);
          final ticket = QueueTicket.fromJson(map);
          if (ticket.queueId.isNotEmpty) {
            items.add(ticket);
          }
        }
      }
      items.sort(_compareNewestFirst);
      return items;
    } on FormatException {
      return const [];
    }
  }

  Future<void> saveFromMap(Map<String, dynamic> ticketMap) {
    return saveTicket(QueueTicket.fromJson(ticketMap));
  }

  Future<void> saveTicket(QueueTicket ticket) async {
    if (ticket.queueId.trim().isEmpty) return;

    final existing = await loadHistory();
    final index = existing.indexWhere((t) => t.queueId == ticket.queueId);
    final updated = List<QueueTicket>.from(existing);

    if (index >= 0) {
      updated[index] = _merge(existing[index], ticket);
    } else {
      updated.add(QueueTicket.fromJson(ticket.toHistoryJson()));
    }

    updated.sort(_compareNewestFirst);
    final capped = updated.length > maxEntries
        ? updated.sublist(0, maxEntries)
        : updated;
    await _persist(capped);
  }

  Future<void> removeTicket(String queueId) async {
    if (queueId.trim().isEmpty) return;
    final existing = await loadHistory();
    final filtered = existing.where((t) => t.queueId != queueId).toList();
    if (filtered.length == existing.length) return;
    await _persist(filtered);
  }

  Future<void> clearHistory() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(storageKey);
  }

  QueueTicket _merge(QueueTicket prev, QueueTicket next) {
    return QueueTicket.fromJson({
      'queueId': next.queueId,
      'scheduleId':
          next.scheduleId.isNotEmpty ? next.scheduleId : prev.scheduleId,
      'doctorId': next.doctorId.isNotEmpty ? next.doctorId : prev.doctorId,
      'doctorName':
          next.doctorName.trim().isNotEmpty ? next.doctorName : prev.doctorName,
      'queueDate': next.queueDate.isNotEmpty ? next.queueDate : prev.queueDate,
      'queueNumber':
          next.queueNumber > 0 ? next.queueNumber : prev.queueNumber,
      'patientName': next.patientName.trim().isNotEmpty
          ? next.patientName
          : prev.patientName,
      'source': next.isWalkIn ? next.source : prev.source,
      'status': next.status.isNotEmpty ? next.status : prev.status,
      if ((next.bookedAt ?? prev.bookedAt) != null)
        'bookedAt': next.bookedAt ?? prev.bookedAt,
      if ((next.checkedInAt ?? prev.checkedInAt) != null)
        'checkedInAt': next.checkedInAt ?? prev.checkedInAt,
      if ((next.calledAt ?? prev.calledAt) != null)
        'calledAt': next.calledAt ?? prev.calledAt,
      if ((next.startedAt ?? prev.startedAt) != null)
        'startedAt': next.startedAt ?? prev.startedAt,
      if ((next.completedAt ?? prev.completedAt) != null)
        'completedAt': next.completedAt ?? prev.completedAt,
      if ((next.cancelledAt ?? prev.cancelledAt) != null)
        'cancelledAt': next.cancelledAt ?? prev.cancelledAt,
    });
  }

  int _compareNewestFirst(QueueTicket a, QueueTicket b) {
    final dateCmp = b.queueDate.compareTo(a.queueDate);
    if (dateCmp != 0) return dateCmp;

    final aTime = a.bookedAt ?? '';
    final bTime = b.bookedAt ?? '';
    final timeCmp = bTime.compareTo(aTime);
    if (timeCmp != 0) return timeCmp;

    return b.queueNumber.compareTo(a.queueNumber);
  }

  Future<void> _persist(List<QueueTicket> items) async {
    final prefs = await SharedPreferences.getInstance();
    final encoded = jsonEncode(items.map((t) => t.toHistoryJson()).toList());
    await prefs.setString(storageKey, encoded);
  }
}
