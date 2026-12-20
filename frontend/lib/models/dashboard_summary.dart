import 'queue_ticket.dart';

class DashboardSummary {
  final String date;
  final int totalTickets;
  final int checkedInCount;
  final int waitingCount;
  final int inProgressCount;
  final int completedCount;
  final int cancelledCount;
  final int skippedCount;
  final Map<String, int> byStatus;
  final Map<String, int> byDoctor;
  final Map<String, String> byDoctorNames;

  const DashboardSummary({
    required this.date,
    required this.totalTickets,
    required this.checkedInCount,
    required this.waitingCount,
    required this.inProgressCount,
    required this.completedCount,
    required this.cancelledCount,
    this.skippedCount = 0,
    this.byStatus = const {},
    this.byDoctor = const {},
    this.byDoctorNames = const {},
  });

  int get totalIssued => totalTickets;
  int get totalCheckedIn => checkedInCount;

  factory DashboardSummary.fromJson(Map<String, dynamic> json) {
    final Map<String, int> parsedByStatus = {};
    final rawByStatus = json['byStatus'];
    if (rawByStatus is Map) {
      rawByStatus.forEach((key, value) {
        if (value is num) {
          parsedByStatus[key.toString().toUpperCase()] = value.toInt();
        }
      });
    }

    final Map<String, int> parsedByDoctor = {};
    final Map<String, String> parsedDoctorNames = {};
    final rawByDoctor = json['byDoctor'];
    if (rawByDoctor is List) {
      for (final item in rawByDoctor) {
        if (item is Map) {
          final id = (item['doctorId'] ?? item['id'] ?? '').toString();
          if (id.isEmpty) continue;
          final count = (item['count'] as num?)?.toInt() ?? 0;
          parsedByDoctor[id] = (parsedByDoctor[id] ?? 0) + count;
          final name = (item['doctorName'] ?? '').toString().trim();
          if (name.isNotEmpty) {
            parsedDoctorNames[id] = name;
          }
        }
      }
    } else if (rawByDoctor is Map) {
      rawByDoctor.forEach((key, value) {
        final id = key.toString();
        if (value is num) {
          parsedByDoctor[id] = value.toInt();
        } else if (value is Map && value['count'] is num) {
          parsedByDoctor[id] = (value['count'] as num).toInt();
          final name = (value['doctorName'] ?? '').toString().trim();
          if (name.isNotEmpty) {
            parsedDoctorNames[id] = name;
          }
        }
      });
    }

    final statusSum = parsedByStatus.values.fold<int>(0, (a, b) => a + b);
    final total = (json['totalIssued'] as num?)?.toInt() ??
        (json['totalTickets'] as num?)?.toInt() ??
        statusSum;
    final checkedIn = (json['totalCheckedIn'] as num?)?.toInt() ??
        (json['checkedInCount'] as num?)?.toInt() ??
        0;
    final skipped = parsedByStatus['SKIPPED'] ??
        (json['skippedCount'] as num?)?.toInt() ??
        0;
    final waiting = (json['waitingCount'] as num?)?.toInt() ??
        ((parsedByStatus['BOOKED'] ?? 0) +
            (parsedByStatus['CHECKED_IN'] ?? 0));
    final inProgress = (json['inProgressCount'] as num?)?.toInt() ??
        ((parsedByStatus['CALLED'] ?? 0) +
            (parsedByStatus['IN_SERVICE'] ?? 0));
    final completed = (json['completedCount'] as num?)?.toInt() ??
        (parsedByStatus['COMPLETED'] ?? 0);
    final cancelled = (json['cancelledCount'] as num?)?.toInt() ??
        ((parsedByStatus['CANCELLED'] ?? 0) + skipped);

    return DashboardSummary(
      date: (json['date'] ?? '').toString(),
      totalTickets: total,
      checkedInCount: checkedIn,
      waitingCount: waiting,
      inProgressCount: inProgress,
      completedCount: completed,
      cancelledCount: cancelled,
      skippedCount: skipped,
      byStatus: parsedByStatus,
      byDoctor: parsedByDoctor,
      byDoctorNames: parsedDoctorNames,
    );
  }

  /// Menghitung ringkasan langsung dari daftar tiket (berguna saat memfilter
  /// rentang tanggal `FR-A07` berdasarkan dokter atau status).
  factory DashboardSummary.fromTickets(
    Iterable<QueueTicket> tickets, {
    required String label,
  }) {
    final Map<String, int> statusMap = {};
    final Map<String, int> doctorMap = {};
    final Map<String, String> doctorNames = {};
    int total = 0;
    int checkedIn = 0;

    for (final t in tickets) {
      total++;
      if (t.checkedInAt != null && t.checkedInAt!.isNotEmpty) {
        checkedIn++;
      }
      final st = t.status.toUpperCase();
      statusMap[st] = (statusMap[st] ?? 0) + 1;
      final did = t.doctorId.isNotEmpty ? t.doctorId : 'unknown';
      doctorMap[did] = (doctorMap[did] ?? 0) + 1;
      if (t.doctorName.trim().isNotEmpty) {
        doctorNames[did] = t.doctorName.trim();
      }
    }

    final skipped = statusMap['SKIPPED'] ?? 0;
    return DashboardSummary(
      date: label,
      totalTickets: total,
      checkedInCount: checkedIn,
      waitingCount: (statusMap['BOOKED'] ?? 0) + (statusMap['CHECKED_IN'] ?? 0),
      inProgressCount:
          (statusMap['CALLED'] ?? 0) + (statusMap['IN_SERVICE'] ?? 0),
      completedCount: statusMap['COMPLETED'] ?? 0,
      cancelledCount: (statusMap['CANCELLED'] ?? 0) + skipped,
      skippedCount: skipped,
      byStatus: statusMap,
      byDoctor: doctorMap,
      byDoctorNames: doctorNames,
    );
  }

  /// Menggabungkan beberapa ringkasan harian (untuk statistik rentang tanggal `FR-A07`).
  factory DashboardSummary.aggregate(
    Iterable<DashboardSummary> summaries, {
    required String label,
  }) {
    int total = 0;
    int checkedIn = 0;
    int waiting = 0;
    int inProgress = 0;
    int completed = 0;
    int cancelled = 0;
    int skipped = 0;
    final Map<String, int> statusMap = {};
    final Map<String, int> doctorMap = {};
    final Map<String, String> doctorNames = {};

    for (final s in summaries) {
      total += s.totalTickets;
      checkedIn += s.checkedInCount;
      waiting += s.waitingCount;
      inProgress += s.inProgressCount;
      completed += s.completedCount;
      cancelled += s.cancelledCount;
      skipped += s.skippedCount;
      s.byStatus.forEach((k, v) {
        statusMap[k] = (statusMap[k] ?? 0) + v;
      });
      s.byDoctor.forEach((k, v) {
        doctorMap[k] = (doctorMap[k] ?? 0) + v;
      });
      doctorNames.addAll(s.byDoctorNames);
    }

    return DashboardSummary(
      date: label,
      totalTickets: total,
      checkedInCount: checkedIn,
      waitingCount: waiting,
      inProgressCount: inProgress,
      completedCount: completed,
      cancelledCount: cancelled,
      skippedCount: skipped,
      byStatus: statusMap,
      byDoctor: doctorMap,
      byDoctorNames: doctorNames,
    );
  }

  Map<String, dynamic> toJson() => {
        'date': date,
        'totalIssued': totalTickets,
        'totalCheckedIn': checkedInCount,
        'totalTickets': totalTickets,
        'checkedInCount': checkedInCount,
        'waitingCount': waitingCount,
        'inProgressCount': inProgressCount,
        'completedCount': completedCount,
        'cancelledCount': cancelledCount,
        'skippedCount': skippedCount,
        'byStatus': byStatus,
        'byDoctor': byDoctor,
      };
}
