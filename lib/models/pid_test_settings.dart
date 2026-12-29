// lib/models/pid_test_settings.dart

/// Пороги для проведения ПИД-теста по одному типу величины
/// (давление или температура).
///
/// Все значения — «разумные дефолты» для типичного объекта.
/// На реальном объекте подстраиваются через экран настроек ПИД-теста
/// (иконка ⚙️ в AppBar экрана ПИД-настройки).
class PidTestThresholds {
  /// Размах шума при проверке стационарности ДО старта теста.
  /// Если значение гуляет больше этого — тест не стартует.
  double stabilityThreshold;

  /// «Рост начался» — превышение над начальным значением,
  /// после которого запускается счётчик стабилизации.
  double riseStartThreshold;

  /// «Рост значимый» — минимальный отклик для расчёта K и
  /// нормального завершения теста (полка + рост >= этого).
  double riseTargetThreshold;

  /// Точность сравнения «значение не меняется» (полка).
  /// Если |current - previous| < precision — считаем, что стоит.
  double precision;

  /// Сколько секунд подряд «полки» до завершения теста.
  int stableNeeded;

  /// Таймаут теста, сек. Если за это время ни полка, ни рост
  /// не наступили — тест принудительно останавливается.
  int timeoutSec;

  PidTestThresholds({
    required this.stabilityThreshold,
    required this.riseStartThreshold,
    required this.riseTargetThreshold,
    required this.precision,
    required this.stableNeeded,
    this.timeoutSec = 300,
  });

  /// Дефолты для давления (ЧП / редуктор).
  /// Давление — float, шум ±0.005–0.02 бар после фильтра 1 сек.
  factory PidTestThresholds.forPressure() => PidTestThresholds(
    stabilityThreshold: 0.02,
    riseStartThreshold: 0.05,
    riseTargetThreshold: 0.5,
    precision: 0.01,
    stableNeeded: 15,
    timeoutSec: 300,
  );

  /// Дефолты для температуры (клапан).
  /// Температура — int (ПР200 округляет на аналоговом входе), шаг 1 °C,
  /// шум ±0.5 на границе. Поэтому stabilityThreshold = 1.5 (полтора шага),
  /// иначе проверка стационарности не пройдёт из-за шума.
  factory PidTestThresholds.forTemperature() => PidTestThresholds(
    stabilityThreshold: 0.5,
    riseStartThreshold: 0.5,
    riseTargetThreshold: 2.0,
    precision: 0.1,
    stableNeeded: 5,
    timeoutSec: 300,
  );

  factory PidTestThresholds.fromJson(Map<String, dynamic> json) {
    return PidTestThresholds(
      stabilityThreshold: _toDouble(json['stability_threshold'], 0.02),
      riseStartThreshold: _toDouble(json['rise_start_threshold'], 0.05),
      riseTargetThreshold: _toDouble(json['rise_target_threshold'], 0.5),
      precision: _toDouble(json['precision'], 0.01),
      stableNeeded: _toInt(json['stable_needed'], 15),
      timeoutSec: _toInt(json['timeout_sec'], 300),
    );
  }

  Map<String, dynamic> toJson() => {
    'stability_threshold': stabilityThreshold,
    'rise_start_threshold': riseStartThreshold,
    'rise_target_threshold': riseTargetThreshold,
    'precision': precision,
    'stable_needed': stableNeeded,
    'timeout_sec': timeoutSec,
  };

  PidTestThresholds copyWith({
    double? stabilityThreshold,
    double? riseStartThreshold,
    double? riseTargetThreshold,
    double? precision,
    int? stableNeeded,
    int? timeoutSec,
  }) {
    return PidTestThresholds(
      stabilityThreshold: stabilityThreshold ?? this.stabilityThreshold,
      riseStartThreshold: riseStartThreshold ?? this.riseStartThreshold,
      riseTargetThreshold: riseTargetThreshold ?? this.riseTargetThreshold,
      precision: precision ?? this.precision,
      stableNeeded: stableNeeded ?? this.stableNeeded,
      timeoutSec: timeoutSec ?? this.timeoutSec,
    );
  }

  static double _toDouble(dynamic v, double def) {
    if (v == null) return def;
    if (v is num) return v.toDouble();
    return double.tryParse(v.toString()) ?? def;
  }

  static int _toInt(dynamic v, int def) {
    if (v == null) return def;
    if (v is int) return v;
    if (v is num) return v.toInt();
    return int.tryParse(v.toString()) ?? def;
  }
}

/// Настройки ПИД-теста для конфига: два набора порогов —
/// для давления и для температуры.
class PidTestSettings {
  PidTestThresholds pressure;
  PidTestThresholds temperature;

  PidTestSettings({PidTestThresholds? pressure, PidTestThresholds? temperature})
    : pressure = pressure ?? PidTestThresholds.forPressure(),
      temperature = temperature ?? PidTestThresholds.forTemperature();

  factory PidTestSettings.fromJson(Map<String, dynamic> json) {
    return PidTestSettings(
      pressure: json['pressure'] is Map<String, dynamic>
          ? PidTestThresholds.fromJson(json['pressure'] as Map<String, dynamic>)
          : PidTestThresholds.forPressure(),
      temperature: json['temperature'] is Map<String, dynamic>
          ? PidTestThresholds.fromJson(
              json['temperature'] as Map<String, dynamic>,
            )
          : PidTestThresholds.forTemperature(),
    );
  }

  Map<String, dynamic> toJson() => {
    'pressure': pressure.toJson(),
    'temperature': temperature.toJson(),
  };

  PidTestSettings copyWith({
    PidTestThresholds? pressure,
    PidTestThresholds? temperature,
  }) {
    return PidTestSettings(
      pressure: pressure ?? this.pressure,
      temperature: temperature ?? this.temperature,
    );
  }
}
