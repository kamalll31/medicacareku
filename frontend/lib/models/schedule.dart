class Schedule {
  final String scheduleId;
  final String doctorId;
  final String doctorName;
  final String serviceDate;
  final String startTime;
  final String endTime;
  final int quota;
  final int issuedCount;
  final int remainingQuota;
  final String status;

  const Schedule({
    required this.scheduleId,
    required this.doctorId,
    this.doctorName = '',
    required this.serviceDate,
    required this.startTime,
    required this.endTime,
    required this.quota,
    this.issuedCount = 0,
    required this.remainingQuota,
    this.status = 'OPEN',
  });

  bool get isOpen => status.toUpperCase() == 'OPEN' && remainingQuota > 0;

  factory Schedule.fromJson(Map<String, dynamic> json) {
    final quota = (json['quota'] as num?)?.toInt() ?? 0;
    final issued = (json['issuedCount'] as num?)?.toInt() ??
        (json['bookedCount'] as num?)?.toInt() ??
        0;
    final remaining = (json['remainingQuota'] as num?)?.toInt() ??
        (quota - issued).clamp(0, quota);

    return Schedule(
      scheduleId: (json['scheduleId'] ?? json['id'] ?? '').toString(),
      doctorId: (json['doctorId'] ?? '').toString(),
      doctorName: (json['doctorName'] ?? '').toString(),
      serviceDate: (json['serviceDate'] ?? '').toString(),
      startTime: (json['startTime'] ?? '').toString(),
      endTime: (json['endTime'] ?? '').toString(),
      quota: quota,
      issuedCount: issued,
      remainingQuota: remaining,
      status: (json['status'] ?? 'OPEN').toString().toUpperCase(),
    );
  }

  Map<String, dynamic> toJson() => {
        'scheduleId': scheduleId,
        'doctorId': doctorId,
        'doctorName': doctorName,
        'serviceDate': serviceDate,
        'startTime': startTime,
        'endTime': endTime,
        'quota': quota,
        'issuedCount': issuedCount,
        'remainingQuota': remainingQuota,
        'status': status,
      };
}
