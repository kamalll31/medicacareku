class RealtimeEvent {
  final String event;
  final String? queueId;
  final String? scheduleId;
  final int? queueNumber;
  final String? status;
  final int? seq;
  final String? message;
  final int? currentNumber;
  final int? waitingCount;
  final String? updatedAt;
  final int? emittedAt;
  final Map<String, dynamic> raw;

  const RealtimeEvent({
    required this.event,
    this.queueId,
    this.scheduleId,
    this.queueNumber,
    this.status,
    this.seq,
    this.message,
    this.currentNumber,
    this.waitingCount,
    this.updatedAt,
    this.emittedAt,
    this.raw = const {},
  });

  bool get isQueueEvent =>
      event == 'queue.created' || event == 'queue.updated';

  bool get isScheduleProgress => event == 'schedule.progress';

  factory RealtimeEvent.fromJson(Map<String, dynamic> json) {
    return RealtimeEvent(
      event: (json['event'] ?? json['type'] ?? '').toString(),
      queueId: json['queueId']?.toString(),
      scheduleId: json['scheduleId']?.toString(),
      queueNumber: (json['queueNumber'] as num?)?.toInt(),
      status: json['status']?.toString(),
      seq: (json['seq'] as num?)?.toInt(),
      message: json['message']?.toString(),
      currentNumber: (json['currentNumber'] as num?)?.toInt(),
      waitingCount: (json['waitingCount'] as num?)?.toInt(),
      updatedAt: json['updatedAt']?.toString(),
      emittedAt: (json['emittedAt'] as num?)?.toInt(),
      raw: Map<String, dynamic>.from(json),
    );
  }

  Map<String, dynamic> toJson() => Map<String, dynamic>.from(raw);
}
