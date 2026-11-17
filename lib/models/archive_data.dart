// lib/models/archive_data.dart

/// Одна точка архива.
class ArchivePoint {
  final DateTime timestamp;
  final double value;

  const ArchivePoint({required this.timestamp, required this.value});

  factory ArchivePoint.fromJson(List<dynamic> pair) {
    // pair = [unix_ts_seconds (double), value (num)]
    final ts = (pair[0] as num).toDouble();
    final v = (pair[1] as num).toDouble();
    return ArchivePoint(
      timestamp: DateTime.fromMillisecondsSinceEpoch((ts * 1000).round()),
      value: v,
    );
  }

  @override
  String toString() => 'ArchivePoint(${timestamp.toIso8601String()}, $value)';
}

/// Серия точек по одному тегу.
class ArchiveSeries {
  final String tagName;
  final int reg;
  final String unit;
  final List<ArchivePoint> points;

  const ArchiveSeries({
    required this.tagName,
    required this.reg,
    this.unit = '',
    this.points = const [],
  });

  ArchiveSeries copyWith({List<ArchivePoint>? points}) {
    return ArchiveSeries(
      tagName: tagName,
      reg: reg,
      unit: unit,
      points: points ?? this.points,
    );
  }
}
