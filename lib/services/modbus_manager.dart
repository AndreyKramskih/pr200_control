// lib/services/modbus_manager.dart
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../models/config_model.dart';
import '../models/modbus_data.dart';
import 'modbus_service.dart';
import 'modbus_rtu_service.dart';
import 'logger_service.dart';
import 'owen_cloud_service.dart';
import 'connection_status.dart';
import 'http_modbus_service.dart';

/// Менеджер для работы с Modbus (автоматически выбирает TCP или RTU)
class ModbusManager {
  final BuildContext context;

  // ✅ Добавляем поле для хранения ошибок самого менеджера
  String _lastError = '';

  // ✅ Кеш
  final Map<int, CachedValue<int>> _intCache = {};
  final Map<int, CachedValue<double>> _floatCache = {};
  static const Duration cacheLifetime = Duration(seconds: 2);

  ModbusManager(this.context);

  // Определяем активный сервис для операций
  dynamic get _activeService {
    final config = Provider.of<ConfigModel>(context, listen: false);
    final modbus = Provider.of<ModbusService>(context, listen: false);
    final rtu = Provider.of<ModbusRtuService>(context, listen: false);
    final cloud = Provider.of<OwenCloudService>(context, listen: false);
    final http = Provider.of<HttpModbusService>(context, listen: false);

    switch (config.connectionType) {
      case 'cloud':
        return cloud;
      case 'rtu':
        return rtu;
      case 'http':
        return http;
      case 'tcp':
      default:
        return modbus;
    }
  }

  bool get connected {
    switch (activeChannel) {
      case ActiveChannel.cloud:
      case ActiveChannel.rtu:
      case ActiveChannel.tcp:
      case ActiveChannel.http:
        return true;
      case ActiveChannel.none:
        return false;
    }
  }

  // ✅ Обновляем геттер lastError
  String get lastError {
    if (_lastError.isNotEmpty) return _lastError;

    final config = Provider.of<ConfigModel>(context, listen: false);
    final modbus = Provider.of<ModbusService>(context, listen: false);
    final rtu = Provider.of<ModbusRtuService>(context, listen: false);
    final cloud = Provider.of<OwenCloudService>(context, listen: false);
    final http = Provider.of<HttpModbusService>(context, listen: false);

    if (config.connectionType == 'cloud') return cloud.lastError;
    if (config.connectionType == 'http') return http.lastError;
    if (rtu.connected && rtu.lastError.isNotEmpty) return rtu.lastError;
    if (modbus.connected && modbus.lastError.isNotEmpty) {
      return modbus.lastError;
    }
    return rtu.lastError.isNotEmpty ? rtu.lastError : modbus.lastError;
  }

  Map<int, int> get registerCache {
    final config = Provider.of<ConfigModel>(context, listen: false);
    final modbus = Provider.of<ModbusService>(context, listen: false);
    final rtu = Provider.of<ModbusRtuService>(context, listen: false);
    final cloud = Provider.of<OwenCloudService>(context, listen: false);
    final http = Provider.of<HttpModbusService>(context, listen: false);

    if (config.connectionType == 'cloud') return cloud.registerCache;
    if (config.connectionType == 'http') return http.registerCache;
    if (rtu.connected && rtu.registerCache.isNotEmpty) return rtu.registerCache;
    return modbus.registerCache;
  }

  /// Единый активный канал. Согласован с config.connectionType и фактическим состоянием сервисов.
  /// Активный канал определяется ТОЛЬКО по факту подключения сервисов.
  /// Приоритет: Cloud → RTU → TCP (одновременно активен может быть только один).
  ActiveChannel get activeChannel {
    final modbus = Provider.of<ModbusService>(context, listen: false);
    final rtu = Provider.of<ModbusRtuService>(context, listen: false);
    final cloud = Provider.of<OwenCloudService>(context, listen: false);
    final http = Provider.of<HttpModbusService>(context, listen: false);

    if (cloud.connected) return ActiveChannel.cloud;
    if (http.connected) return ActiveChannel.http;
    if (rtu.connected) return ActiveChannel.rtu;
    if (modbus.connected) return ActiveChannel.tcp;

    return ActiveChannel.none;
  }

  // ==================== КЕШИРОВАНИЕ ====================

  bool _isCacheValid<T>(CachedValue<T>? cached) {
    if (cached == null) return false;
    return DateTime.now().difference(cached.timestamp) < cacheLifetime;
  }

  int? _getCachedInt(int address) {
    final cached = _intCache[address];
    if (_isCacheValid(cached)) {
      return cached!.value;
    }
    return null;
  }

  double? _getCachedFloat(int address) {
    final cached = _floatCache[address];
    if (_isCacheValid(cached)) {
      return cached!.value;
    }
    return null;
  }

  void _setCachedInt(int address, int value) {
    _intCache[address] = CachedValue(value, DateTime.now());
  }

  void _setCachedFloat(int address, double value) {
    _floatCache[address] = CachedValue(value, DateTime.now());
  }

  // ==================== ПУБЛИЧНЫЕ МЕТОДЫ ====================

  // Чтение регистра с кешем
  Future<int?> readRegister(
    int address, {
    int count = 1,
    String type = 'int',
    bool useCache = true,
  }) async {
    // Проверяем кеш
    if (useCache) {
      final cached = _getCachedInt(address);
      if (cached != null) {
        LoggerService().log(
          '📦 Кеш: адрес $address = $cached',
          level: LogLevel.debug,
        );
        return cached;
      }
    }

    final value = await _activeService.readRegister(
      address,
      count: count,
      type: type,
    );

    // Сохраняем в кеш
    if (value != null && type != 'float') {
      _setCachedInt(address, value);
    }

    return value;
  }

  // Чтение float с кешем
  Future<double?> readFloat(int address, {bool useCache = true}) async {
    // Проверяем кеш
    if (useCache) {
      final cached = _getCachedFloat(address);
      if (cached != null) {
        LoggerService().log(
          '📦 Кеш float: адрес $address = $cached',
          level: LogLevel.debug,
        );
        return cached;
      }
    }

    final value = await _activeService.readFloat(address);

    // Сохраняем в кеш
    if (value != null) {
      _setCachedFloat(address, value);
    }

    return value;
  }

  // Запись регистра (инвалидируем кеш)
  Future<bool> writeRegister(
    int address,
    num value, {
    String type = 'int',
  }) async {
    final success = await _activeService.writeRegister(
      address,
      value,
      type: type,
    );

    // Инвалидируем кеш при успешной записи
    if (success) {
      _intCache.remove(address);
      _floatCache.remove(address);
    }

    return success;
  }

  /// Установить бит в 1 (включить)
  Future<bool> setBit(int address, int bit) async {
    _lastError = '';
    final current = await readRegister(address, useCache: false);
    if (current == null) {
      _lastError = 'Не удалось прочитать регистр $address';
      return false;
    }
    final newValue = current | (1 << bit);
    final success = await writeRegister(address, newValue);
    if (!success) {
      _lastError = 'Ошибка записи в регистр $address';
    }
    return success;
  }

  /// Установить бит в 0 (выключить)
  Future<bool> clearBit(int address, int bit) async {
    _lastError = '';
    final current = await readRegister(address, useCache: false);
    if (current == null) {
      _lastError = 'Не удалось прочитать регистр $address';
      return false;
    }
    final newValue = current & ~(1 << bit);
    final success = await writeRegister(address, newValue);
    if (!success) {
      _lastError = 'Ошибка записи в регистр $address';
    }
    return success;
  }

  /// Переключить бит (0↔1)
  Future<bool> toggleBit(int address, int bit) async {
    _lastError = '';
    final current = await readRegister(address, useCache: false);
    if (current == null) {
      _lastError = 'Не удалось прочитать регистр $address';
      return false;
    }
    final newValue = current ^ (1 << bit); // XOR — переключает бит
    final success = await writeRegister(address, newValue);
    if (!success) {
      _lastError = 'Ошибка записи в регистр $address';
    }
    return success;
  }

  // Чтение нескольких регистров
  Future<Map<int, int>> readMultipleRegisters(
    List<int> addresses, {
    bool useCache = true,
  }) async {
    final result = <int, int>{};
    final List<int> addressesToRead = [];

    for (final address in addresses) {
      // Проверяем кеш
      if (useCache) {
        final cached = _getCachedInt(address);
        if (cached != null) {
          result[address] = cached;
          continue;
        }
      }
      addressesToRead.add(address);
    }

    // Читаем только то, чего нет в кеше
    if (addressesToRead.isNotEmpty) {
      final freshData = await _activeService.readMultipleRegisters(
        addressesToRead,
      );
      for (final entry in freshData.entries) {
        result[entry.key] = entry.value;
        _setCachedInt(entry.key, entry.value);
      }
    }

    return result;
  }

  // Чтение нескольких float
  Future<Map<int, double>> readMultipleFloats(
    List<int> addresses, {
    bool useCache = true,
  }) async {
    final result = <int, double>{};
    final List<int> addressesToRead = [];

    for (final address in addresses) {
      // Проверяем кеш
      if (useCache) {
        final cached = _getCachedFloat(address);
        if (cached != null) {
          result[address] = cached;
          continue;
        }
      }
      addressesToRead.add(address);
    }

    // Читаем только то, чего нет в кеше
    if (addressesToRead.isNotEmpty) {
      final freshData = await _activeService.readMultipleFloats(
        addressesToRead,
      );
      for (final entry in freshData.entries) {
        result[entry.key] = entry.value;
        _setCachedFloat(entry.key, entry.value);
      }
    }

    return result;
  }

  // Групповая запись (инвалидируем кеш)
  Future<bool> writeMultipleRegisters(
    Map<int, num> values, {
    String type = 'int',
  }) async {
    final service = _activeService;

    final result = await service.writeMultipleRegisters(values, type: type);

    // Инвалидируем кеш для записанных адресов
    if (result is bool) {
      if (result) {
        for (final address in values.keys) {
          _intCache.remove(address);
          _floatCache.remove(address);
        }
      }
    } else if (result is Map<int, bool>) {
      for (final entry in result.entries) {
        if (entry.value) {
          _intCache.remove(entry.key);
          _floatCache.remove(entry.key);
        }
      }
    }

    if (result is Map<int, bool>) {
      return result.values.every((v) => v == true);
    }
    return result as bool;
  }

  // ==================== ОСТАЛЬНЫЕ МЕТОДЫ ====================

  // Аварии
  Future<List<AlarmItem>> readAlarms(
    int address,
    List<AlarmConfig> alarms,
  ) async {
    return await _activeService.readAlarms(address, alarms);
  }

  /// Универсальный сброс аварий с сохранением состояния управляющих битов.
  ///
  /// [controlAddress] — адрес регистра, где находятся биты управления (обычно совпадает с resetAddress).
  /// [resetBit] — номер бита сброса аварий (из конфига).
  /// [startStopBit] — бит включения/выключения насоса.
  /// [modeBit] — бит режима работы (авто/ручной).
  Future<bool> resetAlarms({
    required int resetAddress,
    required int resetBit,
    required int controlAddress, // в большинстве случаев = resetAddress
    required int startStopBit,
    required int modeBit,
  }) async {
    // Используем существующий метод readRegister (с кешем или без - лучше без кеша)
    final current = await readRegister(controlAddress, useCache: false);
    if (current == null) {
      _lastError = 'Не удалось прочитать регистр $controlAddress';
      return false;
    }

    // Сохраняем состояния
    final wasStartStop = (current & (1 << startStopBit)) != 0;
    final wasMode = (current & (1 << modeBit)) != 0;

    // Устанавливаем бит сброса
    final withReset = current | (1 << resetBit);
    bool success = await writeRegister(controlAddress, withReset);
    if (!success) {
      _lastError = 'Ошибка установки бита сброса';
      return false;
    }

    // Ждем, пока оборудование обработает сброс
    await Future.delayed(const Duration(milliseconds: 800));

    // Читаем состояние после сброса
    final afterReset = await readRegister(controlAddress, useCache: false);
    if (afterReset == null) {
      _lastError = 'Не удалось прочитать регистр после сброса';
      return false;
    }

    // Восстанавливаем управляющие биты и снимаем бит сброса
    int restored = afterReset;
    if (wasStartStop) {
      restored |= (1 << startStopBit);
    } else {
      restored &= ~(1 << startStopBit);
    }
    if (wasMode) {
      restored |= (1 << modeBit);
    } else {
      restored &= ~(1 << modeBit);
    }
    restored &= ~(1 << resetBit); // Снимаем бит сброса

    // Записываем восстановленное значение
    success = await writeRegister(controlAddress, restored);
    if (!success) {
      _lastError = 'Ошибка восстановления управляющих битов';
      return false;
    }

    // Инвалидируем кеш для этого адреса
    invalidateCache(controlAddress);
    return true;
  }

  // Чтение параметра
  Future<dynamic> readParameterValue(ItemConfig param) async {
    return await _activeService.readParameterValue(param);
  }

  // Пинг
  Future<bool> ping() async {
    return await _activeService.ping();
  }

  // Отключение
  Future<void> disconnect() async {
    final rtu = Provider.of<ModbusRtuService>(context, listen: false);
    final modbus = Provider.of<ModbusService>(context, listen: false);
    final cloud = Provider.of<OwenCloudService>(context, listen: false);
    final http = Provider.of<HttpModbusService>(context, listen: false);

    if (cloud.connected) await cloud.disconnect();
    if (http.connected) await http.disconnect();
    if (rtu.connected) await rtu.disconnect();
    if (modbus.connected) modbus.disconnect();
  }

  // Очистка кеша
  void clearCache() {
    _intCache.clear();
    _floatCache.clear();
    LoggerService().log('🧹 Кеш очищен', level: LogLevel.debug);
  }

  // Инвалидация кеша для конкретного адреса
  void invalidateCache(int address) {
    _intCache.remove(address);
    _floatCache.remove(address);
  }
}

/// Кешированное значение
class CachedValue<T> {
  final T value;
  final DateTime timestamp;

  CachedValue(this.value, this.timestamp);

  @override
  String toString() => 'CachedValue($value, ${timestamp.toIso8601String()})';
}
