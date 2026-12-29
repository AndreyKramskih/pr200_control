import 'dart:async';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../models/config_model.dart';
import '../models/trend_data.dart';
import '../services/modbus_manager.dart';
import '../services/modbus_service.dart';
import '../services/modbus_rtu_service.dart';
import '../services/logger_service.dart';
import '../services/owen_cloud_service.dart';
import 'pid_test_settings_screen.dart';
import '../models/pid_test_settings.dart';

/// Экран автоматической настройки ПИД-регулятора по кривой разгона
class PidTuningScreen extends StatefulWidget {
  final String systemId;
  final String submenuId;
  final SubmenuConfig valveSubmenu;

  const PidTuningScreen({
    super.key,
    required this.systemId,
    required this.submenuId,
    required this.valveSubmenu,
  });

  @override
  State<PidTuningScreen> createState() => _PidTuningScreenState();
}

class _PidTuningScreenState extends State<PidTuningScreen> {
  // ─── Настройки теста ───
  double _valveOpening = 50.0;
  final TextEditingController _travelTimeController = TextEditingController(
    text: '30',
  );

  // ─── ВЫБОР ТИПА РЕГУЛЯТОРА ───
  String _controllerType = 'pid'; // 'pid' или 'pi'

  // ─── Выбор датчика ───
  List<ItemConfig> _availableSensors = [];
  ItemConfig? _selectedSensor;

  // ─── Состояние теста ───
  bool _isRunning = false;
  bool _isFinished = false;
  String _statusMessage = 'Ожидание запуска...';

  // ─── Данные кривой ───
  final List<TrendPoint> _curvePoints = [];

  // ─── Для логики теста ───
  Timer? _timer;
  DateTime? _startTime;
  DateTime? _riseStartTime;
  double _initialTemperature = 0;
  double _temperatureHistory = 0;
  int _stableCounter = 0;
  bool _hasStartedRising = false;

  // ─── Результаты расчёта ───
  double? _gainK;
  double? _delayTime;
  double? _timeConstant;

  // ─── Коэффициенты регулятора ───
  double? _kp;
  double? _ti;
  double? _td;

  // ─── Найденные элементы настроек ПИД ───
  ItemConfig? _kpItem;
  ItemConfig? _tiItem;
  ItemConfig? _tdItem;

  // ─── Определение типа клапана ───
  bool get _isAnalog => widget.valveSubmenu.analog ?? false;

  /// Регулирование частоты (ЧП): аналоговый клапан с флагом fc.
  /// Включает терминологию ЧП и датчики давления вместо температур.
  bool get _isFrequencyDrive => widget.valveSubmenu.isFrequencyDrive;

  /// Настройки порогов теста из конфига (или дефолты, если не заданы).
  PidTestThresholds get _thresholds {
    final config = Provider.of<ConfigModel>(context, listen: false);
    final s = config.pidTestSettings;

    // Какой набор применить: давление или температура.
    // Определяем по выбранному датчику ОС; если ещё не выбран — по ЧП.
    bool isPressure;
    if (_selectedSensor != null) {
      isPressure = _isPressureSensor(_selectedSensor!);
    } else {
      isPressure = _isFrequencyDrive;
    }

    if (isPressure) {
      return s?.pressure ?? PidTestThresholds.forPressure();
    } else {
      return s?.temperature ?? PidTestThresholds.forTemperature();
    }
  }

  double get _stabilityThreshold => _thresholds.stabilityThreshold;
  double get _riseStartThreshold => _thresholds.riseStartThreshold;
  double get _riseTargetThreshold => _thresholds.riseTargetThreshold;
  double get _precision => _thresholds.precision;
  int get _stableNeeded => _thresholds.stableNeeded;
  int get _timeoutSec => _thresholds.timeoutSec;
  // ─── Слова и единицы по выбранному датчику ОС ───

  /// Какой параметр регулируем: «давление», «температура» или «параметр».
  /// Определяется по единице измерения выбранного датчика.
  String get _paramWord {
    final unit = _selectedSensor?.unit?.toLowerCase() ?? '';
    if (unit.contains('бар') ||
        unit.contains('мпа') ||
        unit.contains('кпа') ||
        unit.contains('па') ||
        unit.contains('bar')) {
      return 'давление';
    }
    if (unit.contains('°c') || unit.contains('c') || unit.contains('град')) {
      return 'температура';
    }
    return 'параметр';
  }

  /// Родительный падеж: «давления», «температуры», «параметра».
  String get _paramWordGen {
    final unit = _selectedSensor?.unit?.toLowerCase() ?? '';
    if (unit.contains('бар') ||
        unit.contains('мпа') ||
        unit.contains('кпа') ||
        unit.contains('па') ||
        unit.contains('bar')) {
      return 'давления';
    }
    if (unit.contains('°c') || unit.contains('c') || unit.contains('град')) {
      return 'температуры';
    }
    return 'параметра';
  }

  /// Единица измерения выбранного датчика (для логов и результатов).
  /// Пустая строка, если датчик не выбран.
  String get _paramUnit => _selectedSensor?.unit ?? '';

  /// Единица «усиления» K: «бар/%», «°C/%», «МПа/%» и т.д.
  /// Если датчик не выбран — просто «/%».
  String get _gainUnit => _paramUnit.isEmpty ? '/%' : '$_paramUnit/%';

  @override
  void initState() {
    super.initState();
    _loadSensors();
    _findPidItems();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _travelTimeController.dispose();
    super.dispose();
  }

  // ─── ПОИСК ЭЛЕМЕНТОВ ПИД В КОНФИГЕ ───

  void _findPidItems() {
    final config = Provider.of<ConfigModel>(context, listen: false);
    final system = config.getSystem(widget.systemId);
    if (system == null) return;

    for (final submenu in system.submenus.values) {
      if (submenu.type != 'settings') continue;

      if (submenu.groups != null) {
        for (final group in submenu.groups!) {
          for (final item in group.items) {
            final name = item.name.toLowerCase();
            if (name.contains('коэф пропорц') ||
                name.contains('пропорц') ||
                name.contains('kp')) {
              _kpItem = item;
              LoggerService().log(
                '🔍 Найден Kp: ${item.name} (адрес ${item.address})',
              );
            }
            if (name.contains('время интегр') ||
                name.contains('интегр') ||
                name.contains('ti')) {
              _tiItem = item;
              LoggerService().log(
                '🔍 Найден Ti: ${item.name} (адрес ${item.address})',
              );
            }
            if (name.contains('время дифференц') ||
                name.contains('диффер') ||
                name.contains('td')) {
              _tdItem = item;
              LoggerService().log(
                '🔍 Найден Td: ${item.name} (адрес ${item.address})',
              );
            }
          }
        }
      }
    }
  }

  // ─── ЗАГРУЗКА ДАТЧИКОВ ───

  void _loadSensors() {
    final config = Provider.of<ConfigModel>(context, listen: false);
    final system = config.getSystem(widget.systemId);
    if (system == null) return;

    final sensors = <ItemConfig>[];

    for (final submenu in system.submenus.values) {
      if (submenu.type != 'sensors') continue;

      if (submenu.items != null) {
        for (final item in submenu.items!) {
          if (_isFeedbackSensor(item)) {
            sensors.add(item);
          }
        }
      }

      if (submenu.groups != null) {
        for (final group in submenu.groups!) {
          for (final item in group.items) {
            if (_isFeedbackSensor(item)) {
              sensors.add(item);
            }
          }
        }
      }
    }

    setState(() {
      _availableSensors = sensors;
      // Для ЧП _findSupplySensor не имеет смысла (ищет "подач"),
      // поэтому берём первый датчик давления.
      _selectedSensor = _isFrequencyDrive
          ? (sensors.isNotEmpty ? sensors.first : null)
          : _findSupplySensor(sensors);
      if (_selectedSensor == null && sensors.isNotEmpty) {
        _selectedSensor = sensors.first;
      }
    });

    final sensorKind = _isFrequencyDrive ? 'давления' : 'всех типов';
    LoggerService().log(
      '🔍 Найдено ${sensors.length} датчиков $sensorKind для ПИД-настройки',
    );
  }

  /// Какой тип датчика ОС подходит для текущего регулятора.
  ///
  /// ЧП (fc=true) — только датчики давления (наш текущий контракт:
  /// ЧП регулирует перепад/давление).
  ///
  /// Клапан (fc=false/null) — ЛЮБОЙ датчик из sensors:
  /// температура, давление, перепад, расход и т.д.
  /// Пользователь сам выбирает нужный в выпадающем списке.
  /// Отсекаем только то, что не является датчиком:
  ///   - уставки (isSetpoint == true);
  ///   - битовые/дискретные (bit != null);
  ///   - строковые/нечисловые (type != int && type != float).
  bool _isFeedbackSensor(ItemConfig item) {
    // Общие отсечки для любого регулятора (ЧП и клапана):
    // уставки и битовые — это не датчики ОС.
    if (item.isSetpoint == true) return false;
    if (item.bit != null) return false;
    if (item.type != 'float' && item.type != 'int') return false;

    // ЧП (fc=true) — только датчики давления.
    if (_isFrequencyDrive) return _isPressureSensor(item);

    // Клапан — любой датчик из sensors.
    return true;
  }

  bool _isPressureSensor(ItemConfig item) {
    if (item.type != 'float' && item.type != 'int') return false;
    if (item.bit != null) return false;

    // Основной признак — единица измерения (как договорились).
    final unit = item.unit?.toLowerCase() ?? '';
    if (unit.contains('бар') ||
        unit.contains('мпа') ||
        unit.contains('кпа') ||
        unit.contains('bar') ||
        unit.contains('па')) {
      return true;
    }

    // Резервный признак — слово «давление» в имени.
    final name = item.name.toLowerCase();
    if (name.contains('давлен') || name.contains('pressure')) {
      return true;
    }

    return false;
  }

  ItemConfig? _findSupplySensor(List<ItemConfig> sensors) {
    final supplyKeywords = ['подач', 'подача', 'прям', 't1', 'tп'];
    for (final keyword in supplyKeywords) {
      for (final sensor in sensors) {
        if (sensor.name.toLowerCase().contains(keyword)) {
          return sensor;
        }
      }
    }
    return null;
  }

  // ─── ПОИСК ЭЛЕМЕНТОВ УПРАВЛЕНИЯ КЛАПАНОМ ───

  ItemConfig? _findModeItem() {
    if (widget.valveSubmenu.items == null) return null;
    for (final item in widget.valveSubmenu.items!) {
      if (item.name.contains('Режим работы')) {
        return item;
      }
    }
    return null;
  }

  ItemConfig? _findSetpointItem() {
    if (widget.valveSubmenu.items == null) return null;
    for (final item in widget.valveSubmenu.items!) {
      if (item.isSetpoint == true) {
        return item;
      }
    }
    return null;
  }

  ControlConfig? _findOpenControl() {
    if (widget.valveSubmenu.controls == null) return null;
    for (final control in widget.valveSubmenu.controls!) {
      if (control.name.contains('Открыть')) {
        return control;
      }
    }
    return null;
  }

  ControlConfig? _findCloseControl() {
    if (widget.valveSubmenu.controls == null) return null;
    for (final control in widget.valveSubmenu.controls!) {
      if (control.name.contains('Закрыть')) {
        return control;
      }
    }
    return null;
  }

  ControlConfig? _findStopControl() {
    if (widget.valveSubmenu.controls == null) return null;
    for (final control in widget.valveSubmenu.controls!) {
      if (control.name.contains('Стоп')) {
        return control;
      }
    }
    return null;
  }

  // ─── ЛОГИКА ТЕСТА ───

  Future<void> _startTest() async {
    if (!mounted) return;

    // ✅ Захватываем всё, что зависит от context, СРАЗУ
    final modbusManager = ModbusManager(context);

    if (_selectedSensor == null) {
      _showError('Выберите датчик обратной связи');
      return;
    }

    if (!_isAnalog) {
      final travelTime = double.tryParse(_travelTimeController.text);
      if (travelTime == null || travelTime <= 0) {
        _showError('Введите корректное время полного хода клапана');
        return;
      }
    }

    if (!modbusManager.connected) {
      _showError('Нет подключения к контроллеру');
      return;
    }

    final modeItem = _findModeItem();
    if (modeItem == null) {
      _showError('Не найден элемент "Режим работы" в конфигурации');
      return;
    }

    if (_isAnalog) {
      final setpointItem = _findSetpointItem();
      if (setpointItem == null) {
        _showError('Не найден элемент "Заданное положение" в конфигурации');
        return;
      }
    } else {
      final openControl = _findOpenControl();
      final closeControl = _findCloseControl();
      final stopControl = _findStopControl();
      if (openControl == null || closeControl == null || stopControl == null) {
        _showError(
          'Не найдены команды "Открыть", "Закрыть" и "Стоп" в конфигурации',
        );
        return;
      }
    }

    final initialTemp = await modbusManager.readParameterValue(
      _selectedSensor!,
    );
    if (!mounted) return;
    if (initialTemp == null) {
      _showError('Не удалось прочитать датчик обратной связи');
      return;
    }

    bool isStable = true;
    double lastValue = initialTemp is double
        ? initialTemp
        : (initialTemp as num).toDouble();

    _statusMessage = '⏳ Проверка стабильности $_paramWordGen...';
    setState(() {});

    for (int i = 0; i < 5; i++) {
      await Future.delayed(const Duration(seconds: 1));
      if (!mounted) return;
      final currentValue = await modbusManager.readParameterValue(
        _selectedSensor!,
      );
      if (!mounted) return;
      if (currentValue == null) {
        _showError('Потеря связи с датчиком');
        return;
      }
      final current = currentValue is double
          ? currentValue
          : (currentValue as num).toDouble();
      if ((current - lastValue).abs() > _stabilityThreshold) {
        isStable = false;
        break;
      }
      lastValue = current;
    }

    if (!isStable) {
      _showError(
        '❌ Процесс не стационарен. Подождите стабилизации $_paramWordGen.',
      );
      return;
    }

    final travelTime = double.tryParse(_travelTimeController.text) ?? 30;

    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('⚠️ Подтверждение запуска теста'),
        content: Text(
          'Перед запуском теста убедитесь:\n'
          '1. Регулятор переведён в ручной режим (Start/Stop = 0)\n'
          '2. Процесс стационарен ($_paramWord не меняется)\n\n'
          'Программа автоматически:\n'
          '• Переключит ${_isFrequencyDrive ? "ЧП" : "клапан"} в ручной режим\n'
          '${_isAnalog ? '• Установит выход ${_isFrequencyDrive ? "ЧП" : "клапана"} на ${_valveOpening.round()}${_isFrequencyDrive ? " Гц" : "%"}' : '• Откроет клапан на ${_valveOpening.round()}% (время хода: $travelTime сек)'}\n'
          '• Начнёт запись $_paramWordGen\n\n'
          'Продолжить?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Отмена'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.green,
              foregroundColor: Colors.white,
            ),
            child: const Text('▶️ Запустить'),
          ),
        ],
      ),
    );

    if (confirm != true || !mounted) return;

    setState(() {
      _isRunning = true;
      _isFinished = false;
      _statusMessage = _isFrequencyDrive
          ? '⏳ Установка выхода ЧП...'
          : '⏳ Открытие клапана...';
      _curvePoints.clear();
    });

    // ✅ ВОТ ЭТОТ БЛОК — заменяем целиком
    try {
      // 1. Снимаем НАЧАЛЬНУЮ температуру ДО подачи команды
      final initialTemp = await modbusManager.readParameterValue(
        _selectedSensor!,
      );
      if (!mounted) return;
      if (initialTemp == null) {
        _showError('Не удалось прочитать начальную температуру');
        setState(() => _isRunning = false);
        return;
      }
      _initialTemperature = initialTemp is double
          ? initialTemp
          : (initialTemp as num).toDouble();
      _temperatureHistory = _initialTemperature;
      _stableCounter = 0;
      _hasStartedRising = false;
      _startTime = DateTime.now();
      _riseStartTime = null;
      _curvePoints.clear();
      _curvePoints.add(
        TrendPoint(timestamp: _startTime!, value: _initialTemperature),
      );

      // 2. Переводим клапан в ручной режим
      final successMode = await modbusManager.setBit(
        modeItem.address,
        modeItem.bit ?? 0,
      );
      if (!mounted) return;
      if (!successMode) {
        _showError('Не удалось переключить клапан в ручной режим');
        setState(() => _isRunning = false);
        return;
      }

      // 3. Запускаем таймер СРАЗУ — до подачи команды «открыть»
      setState(() {
        _statusMessage = _isFrequencyDrive
            ? '📊 Подача частоты и сбор данных...'
            : '📊 Открытие и сбор данных...';
      });
      _timer?.cancel();
      _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
        if (!mounted) {
          timer.cancel();
          return;
        }
        _collectData();
      });

      // 4. Подаём команду «открыть»
      if (_isAnalog) {
        final setpointItem = _findSetpointItem()!;
        final openingValue = _valveOpening.round();
        final successSetpoint = await modbusManager.writeRegister(
          setpointItem.address,
          openingValue,
          type: setpointItem.type,
        );
        if (!mounted) return;
        if (!successSetpoint) {
          _timer?.cancel();
          _timer = null;
          _showError('Не удалось установить положение клапана');
          await modbusManager.clearBit(modeItem.address, modeItem.bit ?? 0);
          setState(() => _isRunning = false);
          return;
        }
        LoggerService().log(
          '   ${_isFrequencyDrive ? "Выход ЧП" : "Открытие клапана"}: ${_valveOpening.round()}${_isFrequencyDrive ? " Гц" : "%"}',
        );
      } else {
        final openControl = _findOpenControl()!;
        final stopControl = _findStopControl()!;
        final travelTime = double.tryParse(_travelTimeController.text) ?? 30;
        final openTime = (travelTime * (_valveOpening / 100)).round();

        final successOpen = await modbusManager.writeRegister(
          openControl.address,
          openControl.value,
          type: openControl.type,
        );
        if (!mounted) return;
        if (!successOpen) {
          _timer?.cancel();
          _timer = null;
          _showError('Не удалось подать сигнал "Открыть"');
          await modbusManager.clearBit(modeItem.address, modeItem.bit ?? 0);
          setState(() => _isRunning = false);
          return;
        }

        LoggerService().log(
          '📤 Сигнал "Открыть" подан, таймер запущен. Через $openTime сек — "Стоп"',
        );

        await Future.delayed(Duration(seconds: openTime));

        if (!mounted) return;
        await modbusManager.writeRegister(
          stopControl.address,
          stopControl.value,
          type: stopControl.type,
        );
        LoggerService().log(
          '✅ Клапан в позиции ${_valveOpening.round()}% (через $openTime сек)',
        );
      }

      LoggerService().log('▶️ Тест ПИД-настройки запущен');
      LoggerService().log(
        '   Начальное $_paramWord: $_initialTemperature $_paramUnit',
      );
      LoggerService().log(
        '   ${_isFrequencyDrive ? "Выход ЧП" : "Открытие клапана"}: '
        '${_valveOpening.round()}${_isFrequencyDrive ? " Гц" : "%"}',
      );
      LoggerService().log(
        '   Тип привода: ${_isFrequencyDrive ? "Частотный преобразователь" : (_isAnalog ? "Аналоговый" : "Трёхпозиционный")}',
      );
    } catch (e) {
      _timer?.cancel();
      _timer = null;
      _showError('❌ Ошибка запуска теста: $e');
      LoggerService().log('❌ Ошибка запуска теста: $e', level: LogLevel.error);
      setState(() => _isRunning = false);
    }
    // ✅ КОНЕЦ блока замены
  }

  Future<void> _closeValve(ModbusManager modbusManager) async {
    try {
      if (_isAnalog) {
        final setpointItem = _findSetpointItem();
        if (setpointItem != null) {
          await modbusManager.writeRegister(
            setpointItem.address,
            0,
            type: setpointItem.type,
          );
        }
      } else {
        final closeControl = _findCloseControl();
        final stopControl = _findStopControl();
        if (closeControl != null && stopControl != null) {
          final travelTime = double.tryParse(_travelTimeController.text) ?? 30;
          final closeTime = (travelTime * 2).round();

          await modbusManager.writeRegister(
            closeControl.address,
            closeControl.value,
            type: closeControl.type,
          );
          await Future.delayed(Duration(seconds: closeTime));

          await modbusManager.writeRegister(
            stopControl.address,
            stopControl.value,
            type: stopControl.type,
          );
        }
      }
    } catch (e) {
      LoggerService().log(
        '⚠️ Ошибка закрытия клапана: $e',
        level: LogLevel.warning,
      );
    }
  }

  // ═══════════════════════════════════════════════════════════════
  // СБОР ДАННЫХ С АВТОВОССТАНОВЛЕНИЕМ ПОДКЛЮЧЕНИЯ
  // ═══════════════════════════════════════════════════════════════

  Future<void> _collectData() async {
    if (!mounted) return;
    if (_isFinished) return;

    final modbusManager = ModbusManager(context);

    if (!modbusManager.connected) {
      LoggerService().log(
        '⚠️ Потеря связи, попытка восстановления...',
        level: LogLevel.warning,
      );
      final restored = await _reconnect();
      if (!restored) {
        _stopTest();
        _showError('❌ Потеря подключения к контроллеру');
        return;
      }
    }

    try {
      final value = await modbusManager.readParameterValue(_selectedSensor!);
      if (value == null) {
        LoggerService().log(
          '⚠️ Не удалось прочитать датчик, попытка восстановления...',
          level: LogLevel.warning,
        );
        final restored = await _reconnect();
        if (restored) {
          final retryValue = await modbusManager.readParameterValue(
            _selectedSensor!,
          );
          if (retryValue == null) {
            _stopTest();
            _showError('❌ Не удалось прочитать датчик после восстановления');
            return;
          }
          _processDataPoint(retryValue);
          return;
        } else {
          _stopTest();
          _showError('❌ Потеря подключения к контроллеру');
          return;
        }
      }

      _processDataPoint(value);
    } catch (e) {
      LoggerService().log('❌ Ошибка сбора данных: $e', level: LogLevel.error);
      final restored = await _reconnect();
      if (restored) {
        try {
          final retryValue = await modbusManager.readParameterValue(
            _selectedSensor!,
          );
          if (retryValue != null) {
            _processDataPoint(retryValue);
            return;
          }
        } catch (_) {}
      }
      _stopTest();
      _showError('❌ Потеря подключения к контроллеру');
    }
  }

  // ═══════════════════════════════════════════════════════════════
  // ВОССТАНОВЛЕНИЕ ПОДКЛЮЧЕНИЯ
  // ═══════════════════════════════════════════════════════════════

  Future<bool> _reconnect() async {
    if (!mounted) return false;

    try {
      final config = Provider.of<ConfigModel>(context, listen: false);
      final modbus = Provider.of<ModbusService>(context, listen: false);
      final rtu = Provider.of<ModbusRtuService>(context, listen: false);
      final cloud = Provider.of<OwenCloudService>(context, listen: false);

      // ✅ Гасим ВСЕ каналы, чтобы не было рассинхронизации
      if (modbus.connected) modbus.disconnect();
      if (rtu.connected) await rtu.disconnect();
      if (cloud.connected) await cloud.disconnect();

      await Future.delayed(const Duration(milliseconds: 500));
      if (!mounted) return false;

      // ✅ Восстанавливаем ИМЕННО тот канал, который выбран в конфиге
      switch (config.connectionType) {
        case 'cloud':
          if (config.cloudConfig != null) {
            final ok = await cloud.connect(
              login: config.cloudConfig!.login,
              password: config.cloudConfig!.password,
              deviceId: config.cloudConfig!.deviceId,
              cachedParamIds: config.cloudConfig!.paramIdCache,
            );
            if (ok) {
              await cloud.refreshParamIds();
              LoggerService().log('✅ Owen Cloud переподключён');
              return true;
            }
          }
          break;

        case 'rtu':
          if (config.rtuConfig != null) {
            final ok = await rtu.connect(
              port: config.rtuConfig!.port,
              slaveId: config.modbusServer.slaveId,
              timeout: config.modbusServer.timeout,
              baudRate: config.rtuConfig!.baudRate,
            );
            if (ok) {
              LoggerService().log('✅ RTU переподключён');
              return true;
            }
          }
          break;

        case 'tcp':
        default:
          final ok = await modbus.connect(
            config.modbusServer.ip,
            port: config.modbusServer.port,
            slaveId: config.modbusServer.slaveId,
            timeout: config.modbusServer.timeout,
          );
          if (ok) {
            LoggerService().log('✅ TCP переподключён');
            return true;
          }
          break;
      }

      LoggerService().log(
        '❌ Не удалось переподключиться',
        level: LogLevel.error,
      );
      return false;
    } catch (e) {
      LoggerService().log(
        '❌ Ошибка переподключения: $e',
        level: LogLevel.error,
      );
      return false;
    }
  }
  // ═══════════════════════════════════════════════════════════════
  // ОБРАБОТКА ТОЧКИ ДАННЫХ
  // ═══════════════════════════════════════════════════════════════

  void _processDataPoint(dynamic value) {
    if (!mounted) return;

    final currentTemp = value is double ? value : (value as num).toDouble();

    setState(() {
      _curvePoints.add(
        TrendPoint(timestamp: DateTime.now(), value: currentTemp),
      );
    });

    final totalRise = currentTemp - _initialTemperature;

    if (!_hasStartedRising && totalRise > _riseStartThreshold) {
      _hasStartedRising = true;
      _riseStartTime = DateTime.now();
      LoggerService().log(
        '📈 Рост $_paramWordGen начался в ${_riseStartTime!.toLocal().toString().substring(0, 19)}',
      );
    }

    // Точность сравнения: для ЧП 0.01 бар (иначе округление до целого
    // "схлопывает" медленный рост и тест преждевременно считает
    // стабилизацию). Для температуры — 0.1 °C.
    final double precision = _precision;
    final same = (currentTemp - _temperatureHistory).abs() < precision;

    if (same) {
      if (_hasStartedRising) {
        _stableCounter++;
      }
    } else {
      _stableCounter = 0;
    }

    _temperatureHistory = currentTemp;

    final int stableNeeded = _stableNeeded;

    if (_stableCounter >= stableNeeded &&
        _hasStartedRising &&
        totalRise >= _riseTargetThreshold) {
      LoggerService().log(
        '✅ Тест завершён: $_paramWord стабилизировалось (рост ${totalRise.toStringAsFixed(1)} $_paramUnit)',
      );
      _stopTest();
      return;
    }

    if (_stableCounter >= stableNeeded * 2 &&
        _hasStartedRising &&
        totalRise < _riseTargetThreshold) {
      LoggerService().log(
        '⚠️ Тест завершён: $_paramWord стабилизировалось, но рост всего ${totalRise.toStringAsFixed(1)} $_paramUnit',
      );
      _stopTest();
      if (mounted) {
        setState(() {
          _statusMessage =
              '⚠️ Рост $_paramWordGen мал (${totalRise.toStringAsFixed(1)} $_paramUnit). '
              '${_isFrequencyDrive ? "Увеличьте частоту." : "Увеличьте открытие клапана."}';
        });
      }
      return;
    }

    if (_startTime != null) {
      final elapsed = DateTime.now().difference(_startTime!);
      if (elapsed.inSeconds > _timeoutSec) {
        LoggerService().log('⏰ Таймаут теста ($_timeoutSec сек)');
        _stopTest();
        _showError(
          '⏰ Тест превысил $_timeoutSec сек. Проверьте, открылся ли клапан.',
        );
        return;
      }
    }

    if (mounted) {
      setState(() {});
    }
  }

  Future<void> _stopTest() async {
    _timer?.cancel();
    _timer = null;

    if (!mounted) return;

    final modbusManager = ModbusManager(context);
    final modeItem = _findModeItem();

    if (_isAnalog) {
      // ─── Аналоговый: сначала закрываем, потом результаты ───
      setState(() {
        _statusMessage = _isFrequencyDrive
            ? '⏳ Сброс частоты на 0 Гц...'
            : '⏳ Закрытие клапана...';
        _isRunning = false;
      });

      try {
        await _closeValve(modbusManager);
        LoggerService().log('✅ Клапан закрыт');

        await Future.delayed(const Duration(seconds: 2));
        if (!mounted) return;

        if (modeItem != null) {
          await modbusManager.clearBit(modeItem.address, modeItem.bit ?? 0);
          LoggerService().log('✅ Клапан переключен в АВТО-режим');
        }

        _calculateResults();
      } catch (e) {
        LoggerService().log(
          '❌ Ошибка остановки теста: $e',
          level: LogLevel.error,
        );
        if (mounted) {
          setState(() {
            _statusMessage = '⚠️ Тест завершён с ошибкой';
            _isRunning = false;
            _isFinished = true;
          });
        }
      }
    } else {
      // ─── Трёхпозиционный: сразу АВТО → расчёт → результаты ───
      // Клапан закроется сам, потому что в АВТО при выключенном контуре
      // ПЛК всегда держит сигнал «Закрыть».
      setState(() {
        _statusMessage = '⏳ Перевод в АВТО...';
        _isRunning = false;
      });

      try {
        if (modeItem != null) {
          await modbusManager.clearBit(modeItem.address, modeItem.bit ?? 0);
          if (!mounted) return;
          LoggerService().log('✅ Клапан переключен в АВТО-режим');
        }

        await Future.delayed(const Duration(seconds: 1));
        if (!mounted) return;

        _calculateResults();
      } catch (e) {
        LoggerService().log(
          '❌ Ошибка перевода в АВТО: $e',
          level: LogLevel.error,
        );
        if (mounted) {
          // Даже если АВТО не удалось — покажем результаты,
          // чтобы пользователь не потерял данные теста
          _calculateResults();
          _showError(
            '⚠️ Не удалось перевести клапан в АВТО. '
            'Проверьте вручную.',
          );
        }
      }
    }
  }

  // ═══════════════════════════════════════════════════════════════
  // ГЛАВНЫЙ МЕТОД РАСЧЕТА КОЭФФИЦИЕНТОВ
  // ═══════════════════════════════════════════════════════════════

  void _calculateResults() {
    if (_curvePoints.length < 5) {
      setState(() {
        _statusMessage = '⚠️ Недостаточно данных для расчёта';
        _isRunning = false;
        _isFinished = true;
      });
      return;
    }

    final firstTemp = _curvePoints.first.value;
    final lastTemp = _curvePoints.last.value;
    final totalChange = lastTemp - firstTemp;

    if (totalChange.abs() < _riseTargetThreshold) {
      setState(() {
        _statusMessage =
            '⚠️ Рост $_paramWordGen мал (${totalChange.toStringAsFixed(1)} $_paramUnit). '
            '${_isFrequencyDrive ? "Увеличьте частоту." : "Увеличьте открытие клапана."}';
        _isRunning = false;
        _isFinished = true;
      });
      LoggerService().log(
        '⚠️ Тест не удался: изменение $_paramWordGen слишком мало (${totalChange.toStringAsFixed(1)} $_paramUnit)',
      );
      return;
    }

    if (totalChange < 0) {
      setState(() {
        _statusMessage =
            '⚠️ $_paramWord упало, а не выросло. Проверьте направление регулирования.';
        _isRunning = false;
        _isFinished = true;
      });
      LoggerService().log(
        '⚠️ Тест не удался: $_paramWord упало (${totalChange.toStringAsFixed(1)} $_paramUnit)',
      );
      return;
    }

    // Для ЧП задание _valveOpening — в Гц (0..50), а ПИД в ПР200
    // работает с выходом в % (0..100). Пересчитываем K в бар/%,
    // чтобы формулы CHR дали корректные коэффициенты.
    // Для обычного клапана задание уже в % — пересчёт не нужен.
    const double fcMaxHz = 50.0; // шкала ЧП, Гц
    double gainRaw = totalChange / _valveOpening; // бар/Гц или °C/%
    if (_isFrequencyDrive) {
      gainRaw = gainRaw * (fcMaxHz / 100.0); // бар/Гц → бар/%
    }
    _gainK = double.parse(gainRaw.toStringAsFixed(3));

    LoggerService().log('📊 K (усиление) = $_gainK $_gainUnit');

    // if (_riseStartTime != null) {
    //   _delayTime = _riseStartTime!
    //       .difference(_curvePoints.first.timestamp)
    //       .inSeconds
    //       .toDouble();
    // } else {
    //   for (int i = 1; i < _curvePoints.length; i++) {
    //     if (_curvePoints[i].value > _curvePoints[0].value + 0.5) {
    //       _delayTime = i.toDouble();
    //       break;
    //     }
    //   }
    //   _delayTime ??= 0;
    // }

    // Новый расчёт τ через касательную
    _delayTime = _calculateTauByTangent(_curvePoints);
    if (_delayTime == null || _delayTime! < 0) {
      _delayTime = 0;
    }

    LoggerService().log('📊 τ (задержка) = $_delayTime сек');

    final targetChange = firstTemp + totalChange * 0.632;
    bool found = false;
    for (int i = 0; i < _curvePoints.length; i++) {
      if (_curvePoints[i].value >= targetChange) {
        final rawTime = i.toDouble();
        final delay = _delayTime ?? 0;
        _timeConstant = rawTime - delay;
        found = true;
        break;
      }
    }
    if (!found || _timeConstant == null || _timeConstant! < 1) {
      _timeConstant = 1;
    }

    LoggerService().log('📊 T (постоянная времени) = $_timeConstant сек');

    final K = _gainK!;
    final tau = _delayTime!;
    final T = _timeConstant!;

    if (K <= 0 || tau <= 0 || T <= 0) {
      _showError('Ошибка: получены отрицательные параметры объекта');
      setState(() {
        _isRunning = false;
        _isFinished = true;
        _statusMessage = '❌ Ошибка расчета параметров';
      });
      return;
    }

    // if (_controllerType == 'pi') {
    //   _kp = double.parse((0.9 * T / (K * tau)).toStringAsFixed(2));
    //   _ti = double.parse((3.33 * tau).toStringAsFixed(1));
    //   _td = 0.0;
    // } else {
    //   _kp = double.parse((1.2 * T / (K * tau)).toStringAsFixed(2));
    //   _ti = double.parse((2 * tau).toStringAsFixed(1));
    //   _td = double.parse((0.5 * tau).toStringAsFixed(2));
    // }

    // Расчёт по методу CHR (Cohen-Coon)
    if (_controllerType == 'pi') {
      // ПИ-регулятор
      _kp = double.parse((1.35 / K * (tau / T) + 0.27).toStringAsFixed(2));
      _ti = double.parse(
        (2.5 * tau / (1 + 0.6 * (tau / T))).toStringAsFixed(1),
      );
      _td = 0.0;
    } else {
      // ПИД-регулятор (формулы CHR для ПИД)
      _kp = double.parse((1.35 / K * (tau / T) + 0.27).toStringAsFixed(2));
      _ti = double.parse(
        (2.5 * tau / (1 + 0.6 * (tau / T))).toStringAsFixed(1),
      );
      _td = double.parse(
        (0.37 * tau / (1 + 0.2 * (tau / T))).toStringAsFixed(2),
      );
    }

    setState(() {
      _isRunning = false;
      _isFinished = true;
      // Не трогаем _statusMessage — его установит
      // _closeValveInBackground, когда клапан закроется
      if (_isAnalog) {
        _statusMessage = '✅ Тест завершён!';
      }
    });

    final typeText = _controllerType == 'pi' ? 'ПИ' : 'ПИД';
    LoggerService().log('📊 ===== РЕЗУЛЬТАТЫ НАСТРОЙКИ =====');
    LoggerService().log('📊 Параметры объекта:');
    LoggerService().log('   K (усиление) = $K $_gainUnit');
    LoggerService().log('   τ (задержка) = $tau сек');
    LoggerService().log('   T (постоянная) = $T сек');
    LoggerService().log('📊 Коэффициенты регулятора ($typeText):');
    LoggerService().log('   Kp (пропорциональный) = $_kp');
    LoggerService().log('   Ti (интегрирование) = $_ti сек');
    LoggerService().log('   Td (дифференцирование) = $_td сек');
    LoggerService().log('📊 ===================================');
  }

  /// Расчёт времени запаздывания (τ) методом касательной к кривой разгона.
  /// Возвращает время в секундах от начала теста до пересечения касательной
  /// с начальным уровнем температуры.
  double? _calculateTauByTangent(List<TrendPoint> points) {
    if (points.length < 3) return null;

    // 1. Находим точку с максимальной производной (скоростью роста)
    double maxDerivative = 0;
    int maxIndex = 0;
    for (int i = 1; i < points.length - 1; i++) {
      final dy =
          points[i + 1].value - points[i - 1].value; // центральная разность
      final dt = points[i + 1].timestamp
          .difference(points[i - 1].timestamp)
          .inSeconds;
      if (dt <= 0) continue;
      final derivative = dy / dt;
      if (derivative > maxDerivative) {
        maxDerivative = derivative;
        maxIndex = i;
      }
    }

    if (maxDerivative <= 0) return null;

    // 2. Точка касания
    final tangentPoint = points[maxIndex];
    final t0 = tangentPoint.timestamp
        .difference(points.first.timestamp)
        .inSeconds
        .toDouble();
    final y0 = tangentPoint.value;
    final initialTemp = points.first.value;

    // 3. Пересечение касательной с начальной температурой
    //    y = y0 + k*(t - t0)  =>  t = t0 + (initialTemp - y0)/k
    final tau = (initialTemp - y0) / maxDerivative + t0;
    return tau > 0 ? tau : 0;
  }

  // ═══════════════════════════════════════════════════════════════
  // СОХРАНЕНИЕ КОЭФФИЦИЕНТОВ В ПЛК
  // ═══════════════════════════════════════════════════════════════

  Future<void> _savePidParams() async {
    if (_kp == null || _ti == null || _td == null) {
      _showError('Нет рассчитанных коэффициентов для сохранения');
      return;
    }

    if (_kpItem == null) {
      _showError('Не найден элемент "Коэф пропорц" в конфигурации');
      return;
    }
    if (_tiItem == null) {
      _showError('Не найден элемент "Время интегр" в конфигурации');
      return;
    }

    final bool isPi = _controllerType == 'pi';

    if (!isPi && _td! > 0 && _tdItem == null) {
      _showError('Не найден элемент "Время дифференц" в конфигурации');
      return;
    }

    final typeText = isPi ? 'ПИ' : 'ПИД';
    final navigator = Navigator.of(context);
    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('💾 Сохранить коэффициенты ($typeText)?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Будут записаны следующие значения:'),
            const SizedBox(height: 8),
            Text(
              '• ${_kpItem!.name}: ${_kp!.toStringAsFixed(2)} → адрес ${_kpItem!.address}',
            ),
            Text(
              '• ${_tiItem!.name}: ${_ti!.toStringAsFixed(1)} → адрес ${_tiItem!.address}',
            ),
            if (isPi)
              const Text(
                '• Td (дифференцирование): 0 (отключено)',
                style: TextStyle(color: Colors.grey),
              )
            else if (_td! > 0 && _tdItem != null)
              Text(
                '• ${_tdItem!.name}: ${_td!.toStringAsFixed(2)} → адрес ${_tdItem!.address}',
              )
            else
              const Text(
                '• Td (дифференцирование): 0',
                style: TextStyle(color: Colors.grey),
              ),
            const SizedBox(height: 12),
            Text(
              _isFrequencyDrive
                  ? '⚠️ Убедитесь, что ЧП переведён в ручной режим!'
                  : '⚠️ Убедитесь, что регулятор переведён в ручной режим!',
              style: const TextStyle(color: Colors.orange),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Отмена'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.green,
              foregroundColor: Colors.white,
            ),
            child: const Text('Сохранить'),
          ),
        ],
      ),
    );

    if (confirm != true || !mounted) return;
    navigator.pop();

    final modbusManager = ModbusManager(context);
    if (!modbusManager.connected) {
      _showError('Нет подключения к ПЛК');
      return;
    }

    setState(() {
      _statusMessage = '⏳ Сохранение коэффициентов...';
    });

    try {
      bool allSuccess = true;

      final kpValue = _kp!.round();
      final successKp = await modbusManager.writeRegister(
        _kpItem!.address,
        kpValue,
        type: _kpItem!.type,
      );
      if (!successKp) {
        allSuccess = false;
        LoggerService().log('❌ Ошибка сохранения Kp', level: LogLevel.error);
      } else {
        LoggerService().log(
          '✅ Kp сохранён: $kpValue → адрес ${_kpItem!.address}',
        );
      }

      final tiValue = _ti!.round();
      final successTi = await modbusManager.writeRegister(
        _tiItem!.address,
        tiValue,
        type: _tiItem!.type,
      );
      if (!successTi) {
        allSuccess = false;
        LoggerService().log('❌ Ошибка сохранения Ti', level: LogLevel.error);
      } else {
        LoggerService().log(
          '✅ Ti сохранён: $tiValue → адрес ${_tiItem!.address}',
        );
      }

      if (_tdItem != null) {
        final tdValue = isPi ? 0 : (_td! > 0 ? _td!.round() : 0);
        final successTd = await modbusManager.writeRegister(
          _tdItem!.address,
          tdValue,
          type: _tdItem!.type,
        );
        if (!successTd) {
          allSuccess = false;
          LoggerService().log('❌ Ошибка сохранения Td', level: LogLevel.error);
        } else {
          LoggerService().log(
            '✅ Td сохранён: $tdValue → адрес ${_tdItem!.address}${isPi ? ' (ПИ-регулятор, Td=0)' : ''}',
          );
        }
      } else {
        LoggerService().log('ℹ️ Td отключён (элемент не найден в конфиге)');
      }

      if (allSuccess && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('✅ Коэффициенты ($typeText) сохранены в ПЛК!'),
            backgroundColor: Colors.green,
            duration: const Duration(seconds: 3),
          ),
        );
        setState(() {
          _statusMessage = '✅ Коэффициенты сохранены!';
        });

        Future.delayed(const Duration(seconds: 1), () {
          if (mounted) {
            Navigator.pop(context, true);
          }
        });
      } else if (mounted) {
        _showError('❌ Ошибка при сохранении некоторых коэффициентов');
      }
    } catch (e) {
      LoggerService().log('❌ Ошибка сохранения: $e', level: LogLevel.error);
      _showError('❌ Ошибка сохранения: $e');
    } finally {
      if (mounted) {
        setState(() {
          _statusMessage = '✅ Тест завершён!';
        });
      }
    }
  }

  // ─── ВСПОМОГАТЕЛЬНЫЕ МЕТОДЫ ───

  void _showError(String message) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(message),
          backgroundColor: Colors.red,
          duration: const Duration(seconds: 3),
        ),
      );
      setState(() {
        _statusMessage = message;
      });
    }
  }

  // ─── BUILD ───

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Scaffold(
      appBar: AppBar(
        title: const Text('⚙️ ПИД-настройка'),
        backgroundColor: Colors.blue[800],
        foregroundColor: Colors.white,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: () {
            _timer?.cancel();
            Navigator.pop(context);
          },
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.settings),
            tooltip: 'Настройки порогов теста',
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const PidTestSettingsScreen()),
            ),
          ),
        ],
      ),
      body: Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: isDark
                ? [Colors.grey[900]!, Colors.grey[800]!]
                : [Colors.grey[50]!, Colors.grey[200]!],
          ),
        ),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _buildSettingsCard(isDark),
              const SizedBox(height: 16),
              _buildStatusCard(isDark),
              const SizedBox(height: 16),
              _buildControlButtons(),
              const SizedBox(height: 16),
              _buildGraphCard(isDark),
              const SizedBox(height: 16),
              if (_isFinished) _buildResultsCard(isDark),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSettingsCard(bool isDark) {
    return Card(
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      color: isDark ? Colors.grey[850] : Colors.white,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '📋 Настройки теста',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 12),

            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: isDark ? Colors.grey[800] : Colors.grey[100],
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                children: [
                  Icon(
                    _isAnalog ? Icons.speed : Icons.swap_vert,
                    color: _isAnalog ? Colors.blue : Colors.orange,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    _isFrequencyDrive
                        ? 'Частотный преобразователь'
                        : (_isAnalog
                              ? 'Аналоговый клапан'
                              : 'Трёхпозиционный клапан'),
                    style: TextStyle(
                      fontWeight: FontWeight.w500,
                      color: isDark ? Colors.white : Colors.black87,
                    ),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 12),

            Text(
              _isFrequencyDrive ? 'Заданный выход на ЧП:' : 'Открытие клапана:',
            ),
            Row(
              children: [
                Expanded(
                  child: Slider(
                    value: _valveOpening.clamp(
                      _isFrequencyDrive ? 0 : 10,
                      _isFrequencyDrive ? 50 : 100,
                    ),
                    min: _isFrequencyDrive ? 0 : 10,
                    max: _isFrequencyDrive ? 50 : 100,
                    divisions: _isFrequencyDrive ? 50 : 90,
                    label:
                        '${_valveOpening.round()}${_isFrequencyDrive ? " Гц" : "%"}',
                    onChanged: _isRunning
                        ? null
                        : (value) {
                            setState(() {
                              _valveOpening = value;
                            });
                          },
                  ),
                ),
                SizedBox(
                  width: 50,
                  child: Text(
                    '${_valveOpening.round()}${_isFrequencyDrive ? " Гц" : "%"}',
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
              ],
            ),

            if (!_isAnalog) ...[
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _travelTimeController,
                      enabled: !_isRunning,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: 'Время полного хода (сек)',
                        border: OutlineInputBorder(),
                        helperText: 'Время от 0% до 100%',
                      ),
                    ),
                  ),
                ],
              ),
            ],

            const Divider(),

            const Text(
              'Тип регулятора:',
              style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: RadioListTile<String>(
                    title: const Text('ПИД'),
                    value: 'pid',
                    groupValue: _controllerType,
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    onChanged: _isRunning
                        ? null
                        : (value) {
                            setState(() => _controllerType = value!);
                          },
                  ),
                ),
                Expanded(
                  child: RadioListTile<String>(
                    title: const Text('ПИ'),
                    value: 'pi',
                    groupValue: _controllerType,
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    onChanged: _isRunning
                        ? null
                        : (value) {
                            setState(() => _controllerType = value!);
                          },
                  ),
                ),
              ],
            ),
            if (_controllerType == 'pi')
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: isDark ? Colors.grey[800] : Colors.blue[50],
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: isDark ? Colors.grey[700]! : Colors.blue[200]!,
                  ),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.info_outline,
                      size: 16,
                      color: isDark ? Colors.blue[300] : Colors.blue[700],
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'ПИ-регулятор: дифференцирование (Td) будет отключено (установлено в 0)',
                        style: TextStyle(
                          fontSize: 12,
                          color: isDark ? Colors.blue[300] : Colors.blue[700],
                        ),
                      ),
                    ),
                  ],
                ),
              ),

            const SizedBox(height: 8),

            const Text('Датчик обратной связи:'),
            const SizedBox(height: 4),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              decoration: BoxDecoration(
                border: Border.all(
                  color: isDark ? Colors.grey[600]! : Colors.grey[300]!,
                ),
                borderRadius: BorderRadius.circular(8),
              ),
              child: DropdownButton<ItemConfig>(
                value: _selectedSensor,
                isExpanded: true,
                hint: const Text('Выберите датчик'),
                dropdownColor: isDark ? Colors.grey[800] : Colors.white,
                underline: const SizedBox(),
                items: _availableSensors.map((sensor) {
                  return DropdownMenuItem<ItemConfig>(
                    value: sensor,
                    child: Text(
                      '${sensor.icon ?? "🌡️"} ${sensor.name} (${sensor.unit ?? "°C"})',
                      overflow: TextOverflow.ellipsis,
                    ),
                  );
                }).toList(),
                onChanged: _isRunning
                    ? null
                    : (value) {
                        setState(() {
                          _selectedSensor = value;
                        });
                      },
              ),
            ),

            if (_kpItem != null || _tiItem != null || _tdItem != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: isDark ? Colors.grey[800] : Colors.grey[100],
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        '📍 Найдены адреса для сохранения:',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      const SizedBox(height: 4),
                      if (_kpItem != null)
                        Text(
                          '  • Kp: ${_kpItem!.name} → адрес ${_kpItem!.address}',
                          style: TextStyle(
                            fontSize: 11,
                            color: isDark ? Colors.grey[400] : Colors.grey[600],
                          ),
                        ),
                      if (_tiItem != null)
                        Text(
                          '  • Ti: ${_tiItem!.name} → адрес ${_tiItem!.address}',
                          style: TextStyle(
                            fontSize: 11,
                            color: isDark ? Colors.grey[400] : Colors.grey[600],
                          ),
                        ),
                      if (_tdItem != null)
                        Text(
                          '  • Td: ${_tdItem!.name} → адрес ${_tdItem!.address}',
                          style: TextStyle(
                            fontSize: 11,
                            color: isDark ? Colors.grey[400] : Colors.grey[600],
                          ),
                        ),
                      if (_controllerType == 'pi')
                        Text(
                          '  • Td будет установлен в 0 (отключён)',
                          style: TextStyle(
                            fontSize: 11,
                            fontStyle: FontStyle.italic,
                            color: isDark ? Colors.grey[400] : Colors.grey[600],
                          ),
                        ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildStatusCard(bool isDark) {
    final isStable = _statusMessage.contains('✅');
    final isError =
        _statusMessage.contains('❌') || _statusMessage.contains('⚠️');

    return Card(
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      color: isDark ? Colors.grey[850] : Colors.white,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          children: [
            Icon(
              _isRunning
                  ? Icons.timer
                  : (_isFinished ? Icons.check_circle : Icons.info_outline),
              color: _isRunning
                  ? Colors.orange
                  : (_isFinished ? Colors.green : Colors.blue),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                _statusMessage,
                style: TextStyle(
                  fontSize: 14,
                  color: isError
                      ? Colors.red
                      : (isStable
                            ? Colors.green
                            : (isDark ? Colors.white : Colors.black87)),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildControlButtons() {
    return Row(
      children: [
        Expanded(
          child: ElevatedButton.icon(
            onPressed: _isRunning ? null : _startTest,
            icon: const Icon(Icons.play_arrow),
            label: const Text('▶️ Старт'),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.green,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(vertical: 16),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: ElevatedButton.icon(
            onPressed: _isRunning ? _stopTest : null,
            icon: const Icon(Icons.stop),
            label: const Text('⏹️ Стоп'),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(vertical: 16),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
              disabledBackgroundColor: Colors.grey,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildGraphCard(bool isDark) {
    return Card(
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      color: isDark ? Colors.grey[850] : Colors.white,
      child: SizedBox(
        height: 250,
        width: double.infinity,
        child: _curvePoints.isEmpty
            ? const Center(
                child: Text(
                  'График будет построен после запуска теста',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.grey),
                ),
              )
            : CustomPaint(
                painter: TrendPainterSimple(
                  points: _curvePoints,
                  isDark: isDark,
                  unit: _isFrequencyDrive
                      ? (_selectedSensor?.unit ?? 'бар')
                      : '°C',
                ),
              ),
      ),
    );
  }

  // ═══════════════════════════════════════════════════════════════
  // КАРТОЧКА РЕЗУЛЬТАТОВ
  // ═══════════════════════════════════════════════════════════════

  Widget _buildResultsCard(bool isDark) {
    final typeText = _controllerType == 'pi' ? 'ПИ' : 'ПИД';

    return Card(
      elevation: 4,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      color: isDark
          ? Colors.blue[900]?.withValues(alpha: 0.2)
          : Colors.blue[50],
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '📊 Результаты расчёта ($typeText)',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),

            const Text(
              'Параметры объекта:',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: Colors.grey,
              ),
            ),
            const SizedBox(height: 4),
            Row(
              children: [
                Expanded(
                  child: _buildResultItem(
                    'K (усиление)',
                    _gainK,
                    _gainUnit,
                    Colors.blue,
                  ),
                ),
                Expanded(
                  child: _buildResultItem(
                    'τ (задержка)',
                    _delayTime,
                    'сек',
                    Colors.orange,
                  ),
                ),
                Expanded(
                  child: _buildResultItem(
                    'T (инерция)',
                    _timeConstant,
                    'сек',
                    Colors.purple,
                  ),
                ),
              ],
            ),

            const Divider(),
            const SizedBox(height: 4),

            const Text(
              'Коэффициенты регулятора:',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: Colors.grey,
              ),
            ),
            const SizedBox(height: 4),

            Row(
              children: [
                Expanded(
                  child: _buildResultItem(
                    'Kp (пропорц.)',
                    _kp,
                    '',
                    Colors.green,
                    fontSize: 22,
                  ),
                ),
                Expanded(
                  child: _buildResultItem(
                    'Ti (интегр.)',
                    _ti,
                    'сек',
                    Colors.orange,
                    fontSize: 22,
                  ),
                ),
                Expanded(
                  child: _buildResultItem(
                    'Td (дифф.)',
                    _td,
                    'сек',
                    _td! > 0 ? Colors.red : Colors.grey,
                    fontSize: 22,
                  ),
                ),
              ],
            ),

            const SizedBox(height: 8),

            if (_kpItem != null || _tiItem != null || _tdItem != null)
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: isDark ? Colors.grey[800] : Colors.grey[100],
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      '📍 Будет сохранено в:',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 2),
                    if (_kpItem != null)
                      Text(
                        '  • ${_kpItem!.name} = ${_kp?.toStringAsFixed(0) ?? "--"} → адрес ${_kpItem!.address}',
                        style: TextStyle(
                          fontSize: 11,
                          color: isDark ? Colors.grey[400] : Colors.grey[600],
                        ),
                      ),
                    if (_tiItem != null)
                      Text(
                        '  • ${_tiItem!.name} = ${_ti?.toStringAsFixed(0) ?? "--"} → адрес ${_tiItem!.address}',
                        style: TextStyle(
                          fontSize: 11,
                          color: isDark ? Colors.grey[400] : Colors.grey[600],
                        ),
                      ),
                    if (_tdItem != null && _td! > 0)
                      Text(
                        '  • ${_tdItem!.name} = ${_td?.toStringAsFixed(0) ?? "--"} → адрес ${_tdItem!.address}',
                        style: TextStyle(
                          fontSize: 11,
                          color: isDark ? Colors.grey[400] : Colors.grey[600],
                        ),
                      ),
                    if (_controllerType == 'pi')
                      const Text(
                        '  • Td (дифференцирование) = 0 (отключено)',
                        style: TextStyle(
                          fontSize: 11,
                          fontStyle: FontStyle.italic,
                          color: Colors.grey,
                        ),
                      ),
                  ],
                ),
              ),

            const SizedBox(height: 12),

            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                onPressed: _kp == null ? null : _savePidParams,
                icon: const Icon(Icons.save),
                label: Text('💾 Сохранить ($typeText) в ПЛК'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.orange,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
              ),
            ),

            const SizedBox(height: 8),

            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: isDark ? Colors.grey[800] : Colors.grey[100],
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.lightbulb_outline,
                    size: 16,
                    color: isDark ? Colors.amber[300] : Colors.amber[700],
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Нажмите "Сохранить" для записи коэффициентов в контроллер.',
                      style: TextStyle(
                        fontSize: 11,
                        color: isDark ? Colors.grey[400] : Colors.grey[600],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildResultItem(
    String label,
    double? value,
    String unit,
    Color color, {
    double fontSize = 16,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: const TextStyle(fontSize: 11, color: Colors.grey)),
        const SizedBox(height: 2),
        Text(
          value != null
              ? '${value.toStringAsFixed(value % 1 == 0 ? 0 : (value > 10 ? 1 : 2))} $unit'
              : '--',
          style: TextStyle(
            fontSize: fontSize,
            fontWeight: FontWeight.bold,
            color: color,
          ),
        ),
      ],
    );
  }
}

// ─── РИСОВАТЕЛЬ ГРАФИКА ───

class TrendPainterSimple extends CustomPainter {
  final List<TrendPoint> points;
  final bool isDark;
  final String unit;

  TrendPainterSimple({
    required this.points,
    required this.isDark,
    this.unit = '°C',
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (points.length < 2) return;

    const padding = 30.0;
    final graphWidth = size.width - padding * 2;
    final graphHeight = size.height - padding * 2;

    double minValue = points.first.value;
    double maxValue = points.first.value;
    for (final p in points) {
      if (p.value < minValue) minValue = p.value;
      if (p.value > maxValue) maxValue = p.value;
    }

    final range = maxValue - minValue;
    final yRange = range < 0.1 ? 10.0 : range;

    final paint = Paint()
      ..color = Colors.blue
      ..strokeWidth = 2.5
      ..style = PaintingStyle.stroke;

    final path = Path();

    for (int i = 0; i < points.length; i++) {
      final x = padding + (i / (points.length - 1)) * graphWidth;
      final y =
          padding +
          graphHeight -
          ((points[i].value - minValue) / yRange) * graphHeight;

      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }

    canvas.drawPath(path, paint);

    final last = points.last;
    final lastX =
        padding + ((points.length - 1) / (points.length - 1)) * graphWidth;
    final lastY =
        padding +
        graphHeight -
        ((last.value - minValue) / yRange) * graphHeight;

    final pointPaint = Paint()
      ..color = Colors.blue
      ..style = PaintingStyle.fill;

    canvas.drawCircle(Offset(lastX, lastY), 4, pointPaint);

    final textPainter = TextPainter(
      text: TextSpan(
        text: '${last.value.toStringAsFixed(1)}$unit',
        style: TextStyle(
          fontSize: 12,
          color: isDark ? Colors.white : Colors.black87,
          fontWeight: FontWeight.bold,
        ),
      ),
      textDirection: TextDirection.ltr,
    );
    textPainter.layout();
    textPainter.paint(
      canvas,
      Offset(
        (lastX - textPainter.width / 2).clamp(
          0,
          size.width - textPainter.width,
        ),
        (lastY - textPainter.height - 6).clamp(
          0,
          size.height - textPainter.height,
        ),
      ),
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => true;
}
