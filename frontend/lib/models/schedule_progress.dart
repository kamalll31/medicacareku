class ScheduleProgress {
  final String scheduleId;
  final int currentNumber;
  final int waitingCount;

  const ScheduleProgress({
    required this.scheduleId,
    required this.currentNumber,
    required this.waitingCount,
  });

  factory ScheduleProgress.fromJson(Map<String, dynamic> json) {
    return ScheduleProgress(
      scheduleId: (json['scheduleId'] ?? '').toString(),
      currentNumber: (json['currentNumber'] as num?)?.toInt() ?? 0,
      waitingCount: (json['waitingCount'] as num?)?.toInt() ?? 0,
    );
  }

  Map<String, dynamic> toJson() => {
        'scheduleId': scheduleId,
        'currentNumber': currentNumber,
        'waitingCount': waitingCount,
      };
}
