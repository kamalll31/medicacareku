class QueueTicket {
  final String queueId;
  final String scheduleId;
  final String doctorId;
  final String doctorName;
  final String queueDate;
  final int queueNumber;
  final String patientName;
  final String patientPhone;
  final String source;
  final String status;
  final int patientsAhead;
  final int estimatedWaitMinutes;
  final String? ticketToken;
  final String? bookedAt;
  final String? checkedInAt;
  final String? calledAt;
  final String? startedAt;
  final String? completedAt;
  final String? cancelledAt;

  const QueueTicket({
    required this.queueId,
    required this.scheduleId,
    required this.doctorId,
    this.doctorName = '',
    required this.queueDate,
    required this.queueNumber,
    required this.patientName,
    this.patientPhone = '',
    this.source = 'ONLINE',
    required this.status,
    this.patientsAhead = 0,
    this.estimatedWaitMinutes = 0,
    this.ticketToken,
    this.bookedAt,
    this.checkedInAt,
    this.calledAt,
    this.startedAt,
    this.completedAt,
    this.cancelledAt,
  });

  bool get isTerminal {
    final s = status.toUpperCase();
    return s == 'COMPLETED' || s == 'CANCELLED';
  }

  bool get isSkipped => status.toUpperCase() == 'SKIPPED';

  bool get isWalkIn {
    final s = source.toUpperCase();
    return s == 'WALKIN' || s == 'WALK_IN';
  }

  factory QueueTicket.fromJson(Map<String, dynamic> json) {
    return QueueTicket(
      queueId: (json['queueId'] ?? json['id'] ?? '').toString(),
      scheduleId: (json['scheduleId'] ?? '').toString(),
      doctorId: (json['doctorId'] ?? '').toString(),
      doctorName: (json['doctorName'] ?? '').toString(),
      queueDate: (json['queueDate'] ?? json['serviceDate'] ?? '').toString(),
      queueNumber: (json['queueNumber'] as num?)?.toInt() ?? 0,
      patientName: (json['patientName'] ?? '').toString(),
      patientPhone: (json['patientPhone'] ?? '').toString(),
      source: (json['source'] ?? 'ONLINE').toString().toUpperCase(),
      status: (json['status'] ?? 'BOOKED').toString().toUpperCase(),
      patientsAhead: (json['patientsAhead'] as num?)?.toInt() ?? 0,
      estimatedWaitMinutes:
          (json['estimatedWaitMinutes'] as num?)?.toInt() ?? 0,
      ticketToken: (json['ticketToken'] ?? json['token'])?.toString(),
      bookedAt: json['bookedAt']?.toString(),
      checkedInAt: json['checkedInAt']?.toString(),
      calledAt: json['calledAt']?.toString(),
      startedAt: json['startedAt']?.toString(),
      completedAt: json['completedAt']?.toString(),
      cancelledAt: json['cancelledAt']?.toString(),
    );
  }

  Map<String, dynamic> toJson() => {
        'queueId': queueId,
        'scheduleId': scheduleId,
        'doctorId': doctorId,
        'doctorName': doctorName,
        'queueDate': queueDate,
        'queueNumber': queueNumber,
        'patientName': patientName,
        'patientPhone': patientPhone,
        'source': source,
        'status': status,
        'patientsAhead': patientsAhead,
        'estimatedWaitMinutes': estimatedWaitMinutes,
        if (ticketToken != null) 'ticketToken': ticketToken,
        if (bookedAt != null) 'bookedAt': bookedAt,
        if (checkedInAt != null) 'checkedInAt': checkedInAt,
        if (calledAt != null) 'calledAt': calledAt,
        if (startedAt != null) 'startedAt': startedAt,
        if (completedAt != null) 'completedAt': completedAt,
        if (cancelledAt != null) 'cancelledAt': cancelledAt,
      };

  /// Representasi aman untuk riwayat lokal perangkat (`FR-P07`):
  /// tidak menyimpan `ticketToken` maupun `patientPhone`.
  Map<String, dynamic> toHistoryJson() => {
        'queueId': queueId,
        'scheduleId': scheduleId,
        'doctorId': doctorId,
        'doctorName': doctorName,
        'queueDate': queueDate,
        'queueNumber': queueNumber,
        'patientName': patientName,
        'source': source,
        'status': status,
        if (bookedAt != null) 'bookedAt': bookedAt,
        if (checkedInAt != null) 'checkedInAt': checkedInAt,
        if (calledAt != null) 'calledAt': calledAt,
        if (startedAt != null) 'startedAt': startedAt,
        if (completedAt != null) 'completedAt': completedAt,
        if (cancelledAt != null) 'cancelledAt': cancelledAt,
      };
}
