class DashboardSummary {
  final String date;
  final int totalTickets;
  final int checkedInCount;
  final int waitingCount;
  final int inProgressCount;
  final int completedCount;
  final int cancelledCount;
  final Map<String, int> byDoctor;

  const DashboardSummary({
    required this.date,
    required this.totalTickets,
    required this.checkedInCount,
    required this.waitingCount,
    required this.inProgressCount,
    required this.completedCount,
    required this.cancelledCount,
    this.byDoctor = const {},
  });

  factory DashboardSummary.fromJson(Map<String, dynamic> json) {
    final rawByDoctor = json['byDoctor'];
    final Map<String, int> parsedByDoctor = {};
    if (rawByDoctor is Map) {
      rawByDoctor.forEach((key, value) {
        if (value is num) {
          parsedByDoctor[key.toString()] = value.toInt();
        } else if (value is Map && value['count'] is num) {
          parsedByDoctor[key.toString()] = (value['count'] as num).toInt();
        }
      });
    }

    return DashboardSummary(
      date: (json['date'] ?? '').toString(),
      totalTickets: (json['totalTickets'] as num?)?.toInt() ?? 0,
      checkedInCount: (json['checkedInCount'] as num?)?.toInt() ?? 0,
      waitingCount: (json['waitingCount'] as num?)?.toInt() ?? 0,
      inProgressCount: (json['inProgressCount'] as num?)?.toInt() ?? 0,
      completedCount: (json['completedCount'] as num?)?.toInt() ?? 0,
      cancelledCount: (json['cancelledCount'] as num?)?.toInt() ?? 0,
      byDoctor: parsedByDoctor,
    );
  }

  Map<String, dynamic> toJson() => {
        'date': date,
        'totalTickets': totalTickets,
        'checkedInCount': checkedInCount,
        'waitingCount': waitingCount,
        'inProgressCount': inProgressCount,
        'completedCount': completedCount,
        'cancelledCount': cancelledCount,
        'byDoctor': byDoctor,
      };
}
