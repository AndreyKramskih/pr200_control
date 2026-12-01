// lib/services/http_modbus_service.dart
import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import '../models/config_model.dart';
import '../models/http_config.dart';
import '../models/modbus_data.dart';
import 'logger_service.dart';

/// Сервис опроса ПР200 через собственный HTTP-сервер телеметрии
/// (Systherm Multi-Cabinet API).
///
/// Контракт методов совпадает с [OwenCloudService], [ModbusService] и
/// [ModbusRtuService], чтобы [ModbusManager] мог переключаться на этот
/// сервис без правок экранов.
class HttpModbusService extends ChangeNotifier {
  // ==================== КОНСТАНТЫ ====================

  /// TTL кэша последнего ответа `/api/cabinets`. Сервер рекомендует
  /// опрашивать раз в 1–2 сек, поэтому 900 мс — безопасный компромисс.
  static const Duration _cabinetsCacheTtl = Duration(milliseconds: 900);

  /// TTL кэша карты шкафа (`/map`). Карта меняется редко, можно кэшировать
  /// на минуту, но обновлять после `connect()` и `refreshParamIds()`.
  static const Duration _mapCacheTtl = Duration(minutes: 1);

  /// Размер страницы истории по умолчанию. SQLite на сервере отдаёт
  /// 10000 точек за ~15 мс, поэтому используем это значение по умолчанию.
  static const int _defaultHistoryLimit = 10000;

  /// Шаг точек в архиве, сек. Используется для расчёта размера окна:
  /// `window = limit * _historyStepSec`.
  static const int _historyStepSec = 10;

  /// Таймаут HTTP-запроса.
  static const Duration _httpTimeout = Duration(seconds: 15);

  // ==================== HTTP ====================

  final http.Client _http = http.Client();

  // ==================== СОСТОЯНИЕ ====================

  bool _connected = false;
  bool _isCabinetOnline = false;
  String _lastError = '';

  String _baseUrl = '';
  String _apiKey = '';
  String _cabinetId = '';
  bool _isMaster = false;

  DateTime? _lastServerTs;

  // Кэш последнего ответа `/api/cabinets`
  Map<String, dynamic>? _cabinetsRaw;
  DateTime _cabinetsFetchedAt = DateTime.fromMillisecondsSinceEpoch(0);

  // Кэш карты шкафа: tagName -> TagInfo
  Map<String, TagInfo> _tagMap = {};
  // Обратный индекс: reg -> tagName (первый по порядку в JSON)
  Map<int, String> _tagByReg = {};
  DateTime _mapFetchedAt = DateTime.fromMillisecondsSinceEpoch(0);

  // Кэш значений регистров (на случай, если UI дёргает чаще, чем TTL)
  final Map<int, int> _registerCache = {};
  final Map<int, double> _floatCache = {};

  // Время последней успешной записи. Нужно, чтобы после записи
  // принудительно запросить свежие данные с сервера, а не брать
  // устаревший кэш (сервер опрашивает ПР200 раз в 1 сек).
  DateTime _lastWriteTime = DateTime.fromMillisecondsSinceEpoch(0);

  // ==================== ГЕТТЕРЫ ====================

  bool get connected => _connected;
  bool get isCabinetOnline => _isCabinetOnline;
  String get lastError => _lastError;
  String get cabinetId => _cabinetId;
  String get baseUrl => _baseUrl;
  bool get isMaster => _isMaster;
  DateTime? get lastServerTs => _lastServerTs;
  Map<int, int> get registerCache => _registerCache;

  /// Текущая карта тегов (tagName -> TagInfo).
  Map<String, TagInfo> get tagMap => Map.unmodifiable(_tagMap);

  /// Индекс reg -> tagName.
  Map<int, String> get tagByReg => Map.unmodifiable(_tagByReg);

  /// Список тегов, которые пишутся в архив (log: true).
  List<String> get archiveTags {
    final result = <String>[];
    _tagMap.forEach((name, info) {
      if (info.log) result.add(name);
    });
    return result;
  }

  // ==================== ПОДКЛЮЧЕНИЕ ====================

  /// Подключение к серверу.
  ///
  /// [baseUrl]       — https://sslip.io
  /// [apiKey]        — X-API-Key (клиентский или мастер)
  /// [cabinetId]     — обязателен при мастер-ключе. При клиентском ключе
  ///                   определяется автоматически из `/api/cabinets`.
  /// [isMaster]      — true, если используется мастер-ключ
  /// [cachedTagMap]  — кэш карты (из `HttpConfig.tagMapCache`), чтобы не
  ///                   дёргать `/map` при каждом старте
  Future<bool> connect({
    required String baseUrl,
    required String apiKey,
    String? cabinetId,
    bool isMaster = false,
    Map<String, TagInfo>? cachedTagMap,
  }) async {
    LoggerService().log('🔵 HTTP: подключение к $baseUrl (master=$isMaster)');

    _baseUrl = _normalizeBaseUrl(baseUrl);
    _apiKey = apiKey.trim();
    _isMaster = isMaster;
    _cabinetId = cabinetId?.trim() ?? '';
    _lastError = '';

    if (_baseUrl.isEmpty || _apiKey.isEmpty) {
      _lastError = 'Не заданы Base URL или API-Key';
      _connected = false;
      notifyListeners();
      return false;
    }

    // Если передан кэш карты — используем его до первого /map
    if (cachedTagMap != null && cachedTagMap.isNotEmpty) {
      _tagMap = Map<String, TagInfo>.from(cachedTagMap);
      _rebuildTagByReg();
    }

    // 1) Проверяем доступ к /api/cabinets
    final cabinets = await _fetchCabinets(force: true);
    if (cabinets == null) {
      _connected = false;
      notifyListeners();
      return false;
    }

    if (cabinets.isEmpty) {
      _lastError = 'Шкаф не найден на сервере';
      _connected = false;
      notifyListeners();
      LoggerService().log('❌ HTTP: $_lastError', level: LogLevel.error);
      return false;
    }

    // 2) Определяем cabinetId
    if (!_isMaster && _cabinetId.isEmpty) {
      // Клиентский ключ: сервер вернул ровно один шкаф
      _cabinetId = cabinets.keys.first;
      LoggerService().log('✅ HTTP: cabinetId автоопределён: $_cabinetId');
    }

    if (_cabinetId.isEmpty || !cabinets.containsKey(_cabinetId)) {
      _lastError = _isMaster
          ? 'Шкаф "$_cabinetId" не найден на сервере'
          : 'Ключ не соответствует ни одному шкафу';
      _connected = false;
      notifyListeners();
      LoggerService().log('❌ HTTP: $_lastError', level: LogLevel.error);
      return false;
    }

    // 3) Загружаем карту (если кэш пуст или устарел)
    await _ensureTagMap();

    // 4) Обновляем online-статус
    _updateCabinetState(cabinets);

    _connected = true;
    notifyListeners();
    LoggerService().log(
      '✅ HTTP: подключено к $_baseUrl, шкаф $_cabinetId '
      '(${_tagMap.length} тегов, ${archiveTags.length} в архиве)',
    );
    return true;
  }

  Future<void> disconnect() async {
    _connected = false;
    _isCabinetOnline = false;
    _cabinetsRaw = null;
    _cabinetsFetchedAt = DateTime.fromMillisecondsSinceEpoch(0);
    _registerCache.clear();
    _floatCache.clear();
    LoggerService().log('🔌 HTTP: отключено');
    notifyListeners();
  }

  /// Запрашивает список шкафов без полного подключения.
  /// Используется в экране настройки для мастер-ключа.
  Future<List<String>> fetchCabinetsList({
    required String baseUrl,
    required String apiKey,
  }) async {
    final normalized = _normalizeBaseUrl(baseUrl);
    final uri = Uri.parse('$normalized/api/cabinets');

    try {
      final resp = await _http
          .get(
            uri,
            headers: {
              'Content-Type': 'application/json; charset=utf-8',
              'X-API-Key': apiKey.trim(),
            },
          )
          .timeout(const Duration(seconds: 10));

      if (resp.statusCode != 200) {
        LoggerService().log(
          '❌ fetchCabinetsList: HTTP ${resp.statusCode}',
          level: LogLevel.error,
        );
        return [];
      }

      final decoded = jsonDecode(utf8.decode(resp.bodyBytes));
      if (decoded is Map<String, dynamic>) {
        return decoded.keys.toList();
      }
      return [];
    } catch (e) {
      LoggerService().log('❌ fetchCabinetsList: $e', level: LogLevel.error);
      return [];
    }
  }

  // ==================== КАРТА ТЕГОВ ====================

  /// Принудительно перечитать карту шкафа.
  Future<bool> refreshParamIds() async {
    _mapFetchedAt = DateTime.fromMillisecondsSinceEpoch(0);
    return await _ensureTagMap(force: true);
  }

  /// Гарантирует, что `_tagMap` и `_tagByReg` заполнены и не устарели.
  Future<bool> _ensureTagMap({bool force = false}) async {
    if (_cabinetId.isEmpty) return false;

    final age = DateTime.now().difference(_mapFetchedAt);
    if (!force && _tagMap.isNotEmpty && age < _mapCacheTtl) {
      return true;
    }

    final raw = await _getJson(
      '/api/cabinets/$_cabinetId/map',
      errorContext: 'map',
    );
    if (raw == null) return false;

    final tagsRaw = raw['tags'];
    if (tagsRaw is! Map<String, dynamic>) {
      _lastError = 'Некорректный формат карты шкафа (нет tags)';
      LoggerService().log('❌ HTTP: $_lastError', level: LogLevel.error);
      return false;
    }

    final newMap = <String, TagInfo>{};
    tagsRaw.forEach((name, info) {
      if (info is Map<String, dynamic>) {
        newMap[name] = TagInfo.fromJson(info);
      }
    });

    _tagMap = newMap;
    _rebuildTagByReg();
    _mapFetchedAt = DateTime.now();

    LoggerService().log(
      '✅ HTTP: карта загружена (${_tagMap.length} тегов, '
      '${archiveTags.length} с log:true)',
    );
    return true;
  }

  void _rebuildTagByReg() {
    _tagByReg = {};
    // putIfAbsent: первый тег по порядку JSON «побеждает»
    _tagMap.forEach((name, info) {
      _tagByReg.putIfAbsent(info.reg, () => name);
    });
  }

  // ==================== /api/cabinets ====================

  /// Возвращает `{cab_id: {online, ts, tags}}` или null при ошибке.
  /// Использует кэш TTL, если [force] == false.
  Future<Map<String, dynamic>?> _fetchCabinets({bool force = false}) async {
    final age = DateTime.now().difference(_cabinetsFetchedAt);

    // Если недавно была запись, принудительно обновляем данные
    // с сервера, так как ПР200 может ещё не успеть применить изменения
    // (сервер опрашивает его раз в 1 секунду).
    final timeSinceWrite = DateTime.now().difference(_lastWriteTime);
    final forceAfterWrite = timeSinceWrite < const Duration(milliseconds: 1500);

    if (!force &&
        !forceAfterWrite &&
        _cabinetsRaw != null &&
        age < _cabinetsCacheTtl) {
      return _cabinetsRaw;
    }

    // Небольшая задержка, чтобы сервер успел опросить ПР200
    if (forceAfterWrite && timeSinceWrite < const Duration(milliseconds: 500)) {
      await Future.delayed(const Duration(milliseconds: 500));
    }

    final raw = await _getJson(
      '/api/cabinets',
      errorContext: 'cabinets',
      forceRefresh: true,
    );
    if (raw == null) return null;

    _cabinetsRaw = raw;
    _cabinetsFetchedAt = DateTime.now();
    _updateCabinetState(raw);

    _lastError = ''; // <--- ВСТАВИТЬ ВОТ СЮДА (перед return raw)
    return raw;
  }

  void _updateCabinetState(Map<String, dynamic> cabinets) {
    if (_cabinetId.isEmpty) return;
    final cab = cabinets[_cabinetId];
    if (cab is! Map<String, dynamic>) {
      _isCabinetOnline = false;
      return;
    }
    _isCabinetOnline = cab['online'] as bool? ?? false;
    final ts = cab['ts'];
    if (ts is num && ts > 0) {
      _lastServerTs = DateTime.fromMillisecondsSinceEpoch((ts * 1000).round());
    }
  }

  /// Возвращает `tags` текущего шкафа из последнего `/api/cabinets`.
  Future<Map<String, dynamic>?> _fetchTags() async {
    final cabinets = await _fetchCabinets();
    if (cabinets == null) return null;
    final cab = cabinets[_cabinetId];
    if (cab is! Map<String, dynamic>) return null;
    final tags = cab['tags'];
    if (tags is Map<String, dynamic>) return tags;
    return <String, dynamic>{};
  }

  // ==================== ЧТЕНИЕ ====================

  Future<int?> readRegister(
    int address, {
    int count = 1,
    String type = 'int',
  }) async {
    final tag = _tagByReg[address];
    if (tag == null) {
      LoggerService().log(
        '⚠️ HTTP: адрес $address отсутствует в карте шкафа',
        level: LogLevel.warning,
      );
      return null;
    }

    final tags = await _fetchTags();
    if (tags == null) return null;
    final raw = tags[tag];
    if (raw is! num) return null;

    if (type == 'float') {
      // Контракт как в ModbusService/OwenCloudService: readRegister с
      // type:'float' возвращает float, приведённый к int.
      final rounded = raw.toInt();
      _floatCache[address] = raw.toDouble();
      return rounded;
    }

    final i = raw.toInt();
    _registerCache[address] = i;
    return i;
  }

  Future<double?> readFloat(int address) async {
    final tag = _tagByReg[address];
    if (tag == null) {
      LoggerService().log(
        '⚠️ HTTP: адрес $address отсутствует в карте шкафа',
        level: LogLevel.warning,
      );
      return null;
    }

    final info = _tagMap[tag];
    if (info != null && info.type != 'float') {
      LoggerService().log(
        '⚠️ HTTP: тег "$tag" (reg $address) имеет тип ${info.type}, '
        'а запрошен как float',
        level: LogLevel.warning,
      );
      // Не падаем — сервер всё равно отдаст значение; просто приводим.
    }

    final tags = await _fetchTags();
    if (tags == null) return null;
    final raw = tags[tag];
    if (raw is! num) return null;

    final d = raw.toDouble();
    _floatCache[address] = d;
    return d;
  }

  Future<Map<int, int>> readMultipleRegisters(List<int> addresses) async {
    final tags = await _fetchTags();
    if (tags == null || addresses.isEmpty) return {};

    final result = <int, int>{};
    for (final addr in addresses) {
      final tag = _tagByReg[addr];
      if (tag == null) continue;
      final raw = tags[tag];
      if (raw is! num) continue;
      final i = raw.toInt();
      result[addr] = i;
      _registerCache[addr] = i;
    }
    return result;
  }

  Future<Map<int, double>> readMultipleFloats(List<int> addresses) async {
    final tags = await _fetchTags();
    if (tags == null || addresses.isEmpty) return {};

    final result = <int, double>{};
    for (final addr in addresses) {
      final tag = _tagByReg[addr];
      if (tag == null) continue;
      final raw = tags[tag];
      if (raw is! num) continue;
      final d = raw.toDouble();
      result[addr] = d;
      _floatCache[addr] = d;
    }
    return result;
  }

  Future<dynamic> readParameterValue(ItemConfig param) async {
    if (param.type == 'float') {
      return await readFloat(param.address);
    }
    return await readRegister(param.address, type: param.type);
  }

  // ==================== ЗАПИСЬ ====================

  Future<bool> writeRegister(
    int address,
    num value, {
    String type = 'int',
  }) async {
    if (!_connected) {
      _lastError = 'Нет подключения';
      return false;
    }

    final info = _tagMap[_tagByReg[address] ?? ''];
    // dtype определяется по типу из карты, а не по переданному type:
    //   - если в карте тег 'float' → сервер ждёт dtype:"float" и reg_addr
    //     первого регистра пары;
    //   - иначе → dtype:"word" и целое.
    final isFloatTarget = info?.type == 'float';

    final Map<String, dynamic> body;
    if (isFloatTarget) {
      body = {'reg_addr': address, 'dtype': 'float', 'value': value.toDouble()};
    } else {
      body = {
        'reg_addr': address,
        'dtype': 'word',
        'value': value.toInt() & 0xFFFF,
      };
    }

    final ok = await _postJson(
      '/api/cabinets/$_cabinetId/write',
      body,
      errorContext: 'write',
    );

    if (ok) {
      // Инвалидируем кэш значения — следующий readRegister пойдёт за свежим
      _registerCache.remove(address);
      _floatCache.remove(address);
      // Сбрасываем кэш /api/cabinets, чтобы следующее чтение увидело изменение
      _cabinetsFetchedAt = DateTime.fromMillisecondsSinceEpoch(0);
      _lastWriteTime = DateTime.now(); // <--- ДОБАВИТЬ ЭТУ СТРОКУ
      LoggerService().log(
        '✅ HTTP: запись $address = $value '
        '(dtype=${isFloatTarget ? "float" : "word"})',
      );
    }
    return ok;
  }

  Future<bool> writeFloat(int address, double value) async {
    return await writeRegister(address, value, type: 'float');
  }

  Future<bool> writeMultipleRegisters(
    Map<int, num> values, {
    String type = 'int',
  }) async {
    if (!_connected || values.isEmpty) return false;

    // Сервер принимает только один регистр за запрос — шлём последовательно.
    // Так как запись редкая (настройки, уставки), это приемлемо.
    bool allOk = true;
    for (final entry in values.entries) {
      final ok = await writeRegister(entry.key, entry.value, type: type);
      if (!ok) allOk = false;
    }
    return allOk;
  }

  // ==================== АВАРИИ ====================

  Future<List<AlarmItem>> readAlarms(
    int address,
    List<AlarmConfig> alarms,
  ) async {
    final value = await readRegister(address);
    if (value == null) return [];

    final active = <AlarmItem>[];
    for (final alarm in alarms) {
      if ((value & (1 << alarm.bit)) != 0) {
        active.add(
          AlarmItem(
            name: alarm.name,
            description: alarm.description,
            address: alarm.address,
            bit: alarm.bit,
          ),
        );
      }
    }
    return active;
  }

  /// Возвращает список доступных шкафов (ключи из `/api/cabinets`).
  Future<List<String>> getCabinets() async {
    final raw = await _fetchCabinets(force: true);
    if (raw == null) return [];
    return raw.keys.toList();
  }

  // ==================== ИСТОРИЯ (АРХИВ) ====================

  /// Загружает историю по адресам.
  ///
  /// Возвращает `Map<address, List<{'timestamp': DateTime, 'value': String}>>`
  /// в том же формате, что [OwenCloudService.readHistory], чтобы
  /// `HistoryScreen` заработал без правок.
  ///
  /// Склейка: период бьётся на окна по `limit * 10` секунд. Если окно
  /// вернуло ровно `limit` точек, оно сужается вдвое и повторяется —
  /// так не теряются данные на длинных периодах.
  ///
  /// [onProgress] — опциональный callback (получено точек, всего окон).
  /// [isCancelled] — опциональный предикат: если вернёт true, загрузка
  /// прерывается и возвращается то, что успели собрать.
  Future<Map<int, List<Map<String, dynamic>>>> readHistory({
    required List<int> addresses,
    required DateTime from,
    required DateTime to,
    int limit = _defaultHistoryLimit,
    void Function(int received, int totalWindows)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final result = <int, List<Map<String, dynamic>>>{};

    if (!_connected) {
      _lastError = 'Нет подключения';
      return result;
    }
    if (addresses.isEmpty || !to.isAfter(from)) return result;

    // address -> tagName
    final addrToTag = <int, String>{};
    for (final addr in addresses) {
      final tag = _tagByReg[addr];
      if (tag != null) addrToTag[addr] = tag;
    }
    if (addrToTag.isEmpty) {
      _lastError = 'Ни один адрес не найден в карте шкафа';
      return result;
    }

    final tagToAddr = <String, int>{
      for (final e in addrToTag.entries) e.value: e.key,
    };

    // Строим окна
    final windowSec = limit * _historyStepSec;
    final windows = <_Window>[];
    var cursor = from;
    while (cursor.isBefore(to)) {
      final end = cursor.add(Duration(seconds: windowSec));
      windows.add(_Window(start: cursor, end: end.isAfter(to) ? to : end));
      cursor = end;
    }

    final tagsQuery = addrToTag.values.toSet().toList();
    final totalWindows = windows.length;
    var received = 0;

    for (var i = 0; i < windows.length; i++) {
      if (isCancelled?.call() ?? false) break;

      final w = windows[i];
      await _fetchHistoryWindow(
        tags: tagsQuery,
        window: w,
        limit: limit,
        tagToAddr: tagToAddr,
        out: result,
        isCancelled: isCancelled,
      );

      received = result.values.fold(0, (s, l) => s + l.length);
      onProgress?.call(received, totalWindows);
    }

    // Сортируем каждую серию по времени и убираем дубликаты
    for (final entry in result.entries) {
      final list = entry.value;
      list.sort(
        (a, b) =>
            (a['timestamp'] as DateTime).compareTo(b['timestamp'] as DateTime),
      );
      final dedup = <Map<String, dynamic>>[];
      DateTime? prev;
      for (final p in list) {
        final ts = p['timestamp'] as DateTime;
        if (prev == null || ts != prev) {
          dedup.add(p);
          prev = ts;
        }
      }
      entry.value
        ..clear()
        ..addAll(dedup);
    }

    LoggerService().log(
      '✅ HTTP history: ${result.length} серий, '
      '${result.values.fold<int>(0, (s, l) => s + l.length)} точек',
    );
    return result;
  }

  Future<void> _fetchHistoryWindow({
    required List<String> tags,
    required _Window window,
    required int limit,
    required Map<String, int> tagToAddr,
    required Map<int, List<Map<String, dynamic>>> out,
    bool Function()? isCancelled,
  }) async {
    if (isCancelled?.call() ?? false) return;

    final query = {
      'tags': tags.join(','),
      'from_ts': (window.start.millisecondsSinceEpoch ~/ 1000).toString(),
      'to_ts': (window.end.millisecondsSinceEpoch ~/ 1000).toString(),
      'limit': limit.toString(),
    };

    final raw = await _getJson(
      '/api/cabinets/$_cabinetId/history',
      query: query,
      errorContext: 'history',
    );
    if (raw == null) return;

    final series = raw['series'];
    if (series is! Map<String, dynamic>) return;

    // Считаем, сколько точек реально пришло
    var pointsInWindow = 0;
    series.forEach((tag, list) {
      if (list is List) pointsInWindow += list.length;
    });

    // Если окно заполнено ровно под limit и в нём больше 1 секунды —
    // сужаем и повторяем, чтобы не потерять точки.
    if (pointsInWindow >= limit && window.durationSec > 1) {
      final mid = window.start.add(
        Duration(seconds: (window.durationSec / 2).floor()),
      );
      final left = _Window(start: window.start, end: mid);
      final right = _Window(start: mid, end: window.end);

      await _fetchHistoryWindow(
        tags: tags,
        window: left,
        limit: limit,
        tagToAddr: tagToAddr,
        out: out,
        isCancelled: isCancelled,
      );
      await _fetchHistoryWindow(
        tags: tags,
        window: right,
        limit: limit,
        tagToAddr: tagToAddr,
        out: out,
        isCancelled: isCancelled,
      );
      return;
    }

    // Парсим series
    series.forEach((tag, list) {
      if (list is! List) return;
      final addr = tagToAddr[tag];
      if (addr == null) return;
      final bucket = out.putIfAbsent(addr, () => []);
      for (final pair in list) {
        if (pair is! List || pair.length < 2) continue;
        final tsNum = pair[0];
        final valNum = pair[1];
        if (tsNum is! num) continue;
        final ts = DateTime.fromMillisecondsSinceEpoch(
          (tsNum.toDouble() * 1000).round(),
        );
        bucket.add({'timestamp': ts, 'value': valNum?.toString() ?? ''});
      }
    });
  }

  // ==================== PING ====================

  Future<bool> ping() async {
    final raw = await _getJson(
      '/api/cabinets',
      errorContext: 'ping',
      forceRefresh: true,
    );
    return raw != null;
  }

  // ==================== HTTP helpers ====================

  String _normalizeBaseUrl(String url) {
    var u = url.trim();
    if (u.isEmpty) return u;
    if (!u.startsWith('http://') && !u.startsWith('https://')) {
      u = 'https://$u';
    }
    while (u.endsWith('/')) {
      u = u.substring(0, u.length - 1);
    }
    return u;
  }

  Map<String, String> get _headers => {
    'Content-Type': 'application/json; charset=utf-8',
    'X-API-Key': _apiKey,
  };

  Future<Map<String, dynamic>?> _getJson(
    String path, {
    Map<String, String>? query,
    required String errorContext,
    bool forceRefresh = false,
  }) async {
    if (forceRefresh) {
      _cabinetsFetchedAt = DateTime.fromMillisecondsSinceEpoch(0);
    }

    final uri = Uri.parse('$_baseUrl$path').replace(queryParameters: query);

    try {
      final resp = await _http
          .get(uri, headers: _headers)
          .timeout(_httpTimeout);

      if (resp.statusCode == 403) {
        _lastError = 'Доступ запрещён (403). Проверьте X-API-Key.';
        LoggerService().log(
          '❌ HTTP $errorContext: $_lastError',
          level: LogLevel.error,
        );
        return null;
      }

      if (resp.statusCode != 200) {
        _lastError = 'HTTP ${resp.statusCode} ($errorContext)';
        LoggerService().log(
          '❌ HTTP $errorContext: $_lastError',
          level: LogLevel.error,
        );
        return null;
      }

      final decoded = jsonDecode(utf8.decode(resp.bodyBytes));
      if (decoded is! Map<String, dynamic>) {
        _lastError = 'Неожиданный формат ответа ($errorContext)';
        LoggerService().log(
          '❌ HTTP $errorContext: $_lastError',
          level: LogLevel.error,
        );
        return null;
      }
      _lastError = ''; // ← сбрасываем прошлую ошибку при успехе
      return decoded;
    } on TimeoutException {
      _lastError = 'Таймаут запроса ($errorContext)';
      LoggerService().log(
        '❌ HTTP $errorContext: $_lastError',
        level: LogLevel.error,
      );
      return null;
    } catch (e) {
      _lastError = 'Ошибка сети ($errorContext): $e';
      LoggerService().log(
        '❌ HTTP $errorContext: $_lastError',
        level: LogLevel.error,
      );
      return null;
    }
  }

  Future<bool> _postJson(
    String path,
    Map<String, dynamic> body, {
    required String errorContext,
  }) async {
    final uri = Uri.parse('$_baseUrl$path');
    try {
      final resp = await _http
          .post(uri, headers: _headers, body: jsonEncode(body))
          .timeout(_httpTimeout);

      if (resp.statusCode == 200) {
        _lastError = ''; // ← сбрасываем прошлую ошибку при успехе
        return true;
      }

      if (resp.statusCode == 403) {
        _lastError = 'Доступ запрещён (403). Проверьте X-API-Key.';
      } else if (resp.statusCode == 503) {
        _lastError = 'Шкаф offline (503) — запись невозможна';
      } else {
        _lastError = 'HTTP ${resp.statusCode} ($errorContext)';
      }
      LoggerService().log(
        '❌ HTTP $errorContext: $_lastError',
        level: LogLevel.error,
      );
      return false;
    } on TimeoutException {
      _lastError = 'Таймаут записи ($errorContext)';
      LoggerService().log(
        '❌ HTTP $errorContext: $_lastError',
        level: LogLevel.error,
      );
      return false;
    } catch (e) {
      _lastError = 'Ошибка сети ($errorContext): $e';
      LoggerService().log(
        '❌ HTTP $errorContext: $_lastError',
        level: LogLevel.error,
      );
      return false;
    }
  }

  // ==================== DISPOSE ====================

  @override
  void dispose() {
    _http.close();
    super.dispose();
  }
}

class _Window {
  final DateTime start;
  final DateTime end;
  const _Window({required this.start, required this.end});
  int get durationSec => end.difference(start).inSeconds;
}
