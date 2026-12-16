class Doctor {
  final String doctorId;
  final String name;
  final String serviceCategory;
  final String description;
  final bool isActive;

  const Doctor({
    required this.doctorId,
    required this.name,
    required this.serviceCategory,
    this.description = '',
    this.isActive = true,
  });

  String get categoryLabel {
    switch (serviceCategory.toUpperCase()) {
      case 'UMUM':
        return 'Dokter Umum';
      case 'GIGI':
        return 'Dokter Gigi';
      case 'KULIT':
        return 'Layanan Kulit / Skincare';
      default:
        return serviceCategory;
    }
  }

  factory Doctor.fromJson(Map<String, dynamic> json) {
    return Doctor(
      doctorId: (json['doctorId'] ?? json['id'] ?? '').toString(),
      name: (json['name'] ?? '').toString(),
      serviceCategory:
          (json['serviceCategory'] ?? json['category'] ?? 'UMUM').toString(),
      description: (json['description'] ?? '').toString(),
      isActive: json['isActive'] != false,
    );
  }

  Map<String, dynamic> toJson() => {
        'doctorId': doctorId,
        'name': name,
        'serviceCategory': serviceCategory,
        'description': description,
        'isActive': isActive,
      };
}
