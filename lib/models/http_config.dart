// lib/models/http_config.dart

/// Информация о теге из карты шкафа (`GET /api/cabinets/{id}/map`).
class TagInfo {
  /// Адрес первого регистра в ПР200 (для float — младший из пары).
  final int reg;

  /// 'word' или 'float'.
  final String type;

  /// Пишется ли параметр в историю (SQLite, 90 дней).
  final bool log;

  /// Комментарий из карты (например, "Темп подачи отопления,С").
  final String comment;

  const TagInfo({
    required this.reg,
    required this.type,
    required this.log,
    required this.comment,
  });

  factory TagInfo.fromJson(Map<String, dynamic> json) {
    return TagInfo(
      reg: (json['reg'] is int)
          ? json['reg'] as int
          : int.tryParse(json['reg']?.toString() ?? '') ?? 0,
      type: json['type']?.toString() ?? 'word',
      log: json['log'] as bool? ?? false,
      comment: json['comment']?.toString() ?? '',
    );
  }

  Map<String, dynamic> toJson() => {
    'reg': reg,
    'type': type,
    'log': log,
    'comment': comment,
  };
}

/// Конфигурация подключения к серверу телеметрии ПР200 (Systherm Multi-Cabinet API).
class HttpConfig {
  /// Базовый URL, например `https://sslip.io`.
  String baseUrl;

  /// Ключ из заголовка `X-API-Key` (клиентский `api_key` из карты шкафа,
  /// либо мастер-ключ `systherm-master-2026`).
  String apiKey;

  /// Идентификатор шкафа в URL (`shkaf_01`).
  String cabinetId;

  /// true — используется мастер-ключ, доступны все шкафы.
  bool isMaster;

  /// Кэш карты шкафа (`tagName -> TagInfo`), полученный из `/map`.
  /// Нужен, чтобы при холодном старте не дёргать `/map` лишний раз.
  Map<String, TagInfo> tagMapCache;

  HttpConfig({
    this.baseUrl = 'https://sslip.io',
    this.apiKey = '',
    this.cabinetId = '',
    this.isMaster = false,
    Map<String, TagInfo>? tagMapCache,
  }) : tagMapCache = tagMapCache ?? {};

  factory HttpConfig.fromJson(Map<String, dynamic> json) {
    final rawMap = json['tag_map_cache'] as Map<String, dynamic>?;
    final cache = <String, TagInfo>{};
    if (rawMap != null) {
      rawMap.forEach((k, v) {
        if (v is Map<String, dynamic>) {
          cache[k] = TagInfo.fromJson(v);
        }
      });
    }

    return HttpConfig(
      baseUrl: json['base_url']?.toString() ?? 'https://sslip.io',
      apiKey: json['api_key']?.toString() ?? '',
      cabinetId: json['cabinet_id']?.toString() ?? '',
      isMaster: json['is_master'] as bool? ?? false,
      tagMapCache: cache,
    );
  }

  Map<String, dynamic> toJson() => {
    'base_url': baseUrl,
    'api_key': apiKey,
    'cabinet_id': cabinetId,
    'is_master': isMaster,
    if (tagMapCache.isNotEmpty)
      'tag_map_cache': tagMapCache.map((k, v) => MapEntry(k, v.toJson())),
  };

  HttpConfig copyWith({
    String? baseUrl,
    String? apiKey,
    String? cabinetId,
    bool? isMaster,
    Map<String, TagInfo>? tagMapCache,
  }) {
    return HttpConfig(
      baseUrl: baseUrl ?? this.baseUrl,
      apiKey: apiKey ?? this.apiKey,
      cabinetId: cabinetId ?? this.cabinetId,
      isMaster: isMaster ?? this.isMaster,
      tagMapCache: tagMapCache ?? this.tagMapCache,
    );
  }

  bool get hasCredentials => baseUrl.isNotEmpty && apiKey.isNotEmpty;
  bool get hasCabinet => cabinetId.isNotEmpty;
}
