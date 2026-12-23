# Контекст проекта pr200_control (Flutter) — работа по ЧП и клапану

> Этот файл — краткая выжимка того, что уже сделано в проекте
> `pr200_control`, чтобы продолжить работу в новом чате без потери контекста.
> Дата: 2026-12-22.

---

## 1. Проект

Flutter-приложение для управления шкафами ПР200. Транспорты: Modbus TCP, Modbus RTU, Owen Cloud, свой HTTP-сервер (`https://152-228-98-9.sslip.io`).
Модель: `ConfigModel` → `SystemConfig` → `SubmenuConfig` → `ItemConfig`.
Экраны: `SystemScreen` (плитки подменю) → `SubmenuScreen` (виджеты по `type`: sensors / relays / pumps / valve / settings / alarms / startstop).
Клапан/ЧП → `ValveWidget` → кнопка «ПИД-настройка» → `PidTuningScreen`.

---

## 2. Задача

1. Добавить поддержку **ЧП (частотного преобразователя)** через существующее подменю `valve` с `analog: true` + новым флагом `fc: true`. Это не новый тип, а «аналоговый клапан с терминологией ЧП и датчиками давления».
2. Сделать так, чтобы в будущем **редуктор давления** (аналоговый привод, регулирует давление, но не Гц) тоже работал без новых полей конфига.
3. Универсализировать формулировки в ПИД-тесте, чтобы работали и для температуры, и для давления.

---

## 3. Конфиг: флаг `fc`

`SubmenuConfig` (в `lib/models/config_model.dart`) получил поле:

```dart
final bool? fc; // true → это ЧП (регулирование частоты)

bool get isFrequencyDrive =>
    type == 'valve' && (analog ?? false) && (fc ?? false);


fc парсится в fromJson и пишется в toJson.

Старые конфиги без fc грузятся как null → isFrequencyDrive == false (обратная совместимость).

В JSON: "fc": true внутри submenus.valve (или другого ключа valve).

Логика определения:

fc=true + analog=true → ЧП (плитка «ЧП», шкала Гц 0–50, датчики ОС только давления, пересчёт K ×50/100).

fc не задан + analog=true → аналоговый клапан / редуктор (плитка «Клапан», шкала %, датчики ОС все из sensors, без пересчёта K).

analog=false → трёхпозиционный клапан (время хода, шкала %, датчики ОС все).

Два клапана в одной системе — нельзя использовать одинаковый ключ (valve). Нужны разные ключи, оба type: "valve":

json
"submenus": {
  "valve":  { "name": "Клапан ГВС",         "type": "valve", "analog": true, ... },
  "reducer": { "name": "Редуктор давления", "type": "valve", "analog": true, ... }
}
Код это уже поддерживает: _buildContent смотрит на type == 'valve', а submenuId — любая строка.

4. Что уже сделано (шаги)
Шаг 1 — модель
SubmenuConfig.fc, isFrequencyDrive, fromJson/toJson — в config_model.dart.

Шаг 2 — плитка подменю
system_screen.dart: _getTypeName(SubmenuConfig submenu) → если submenu.isFrequencyDrive, возвращает 'ЧП', иначе 'Клапан' для valve.

Вызов: _getTypeName(submenu) (передаётся объект, не строка).

Шаг 3 — экран ValveWidget (lib/widgets/valve_widget.dart)
Подписи карточек:

_buildAnalogPosition: submenu.isFrequencyDrive ? 'Текущий выход на ЧП' : 'Текущее положение'

_buildSetpointControl: submenu.isFrequencyDrive ? 'Заданный выход на ЧП' : 'Заданное положение'

Для блока controls: submenu.isFrequencyDrive ? 'Управление ЧП' : 'Управление клапаном'

Расширен поиск positionItem (шаг 5.2): условие name.contains('Текущее положение') || name.contains('Текущий выход') || name.contains('Текущий выход на ЧП') в build и в пропуске отрисовки.

Кнопка ПИД-настройки уже передаёт valveSubmenu: submenu — не трогали.

Исправлен RenderFlex overflow в _buildAnalogPosition: Text заголовка обёрнут в Expanded + maxLines: 1, overflow: TextOverflow.ellipsis (шаг 5, после скриншота).

Шаг 4 — экран ПИД (lib/screens/pid_tuning_screen.dart)
Добавлены геттеры:

dart
bool get _isFrequencyDrive => widget.valveSubmenu.isFrequencyDrive;
bool get _isAnalog => widget.valveSubmenu.analog ?? false;
Фильтр датчиков ОС:

dart
bool _isFeedbackSensor(ItemConfig item) {
  // Общие отсечки для любого регулятора:
  if (item.isSetpoint == true) return false;
  if (item.bit != null) return false;
  if (item.type != 'float' && item.type != 'int') return false;
  // ЧП — только давление:
  if (_isFrequencyDrive) return _isPressureSensor(item);
  // Клапан — любой датчик из sensors:
  return true;
}
_isPressureSensor смотрит на unit (бар/МПа/кПа/bar) и name («давлен»/«pressure»).
_isTemperatureSensor оставлен (используется в _paramWord косвенно).

Лог в _loadSensors:

dart
final sensorKind = _isFrequencyDrive ? 'давления' : 'всех типов';
LoggerService().log('🔍 Найдено ${sensors.length} датчиков $sensorKind для ПИД-настройки');
Заголовок блока типа:

dart
Text(_isFrequencyDrive
    ? 'Частотный преобразователь'
    : (_isAnalog ? 'Аналоговый клапан' : 'Трёхпозиционный клапан'))
Подпись ползунка и подписи теста — см. шаг 5.

Шаг 5 — пересчёт K, единицы, шкала Гц
5.1 Ползунок «Заданный выход на ЧП» в ПИД-настройке:

dart
Slider(
  value: _valveOpening.clamp(_isFrequencyDrive ? 0 : 10, _isFrequencyDrive ? 50 : 100),
  min: _isFrequencyDrive ? 0 : 10,
  max: _isFrequencyDrive ? 50 : 100,
  divisions: _isFrequencyDrive ? 50 : 90,
  label: '${_valveOpening.round()}${_isFrequencyDrive ? " Гц" : "%"}',
  ...
)
Справа Text: '${_valveOpening.round()}${_isFrequencyDrive ? " Гц" : "%"}'.
Стартовое значение _valveOpening = 50.0 — для клапана это 50% (середина), для ЧП — 50 Гц (максимум). Это не баг, просто стартовое.

5.2 Пересчёт K в _calculateResults:

dart
const double fcMaxHz = 50.0; // шкала ЧП, Гц
double gainRaw = totalChange / _valveOpening; // бар/Гц или °C/%
if (_isFrequencyDrive) {
  gainRaw = gainRaw * (fcMaxHz / 100.0); // бар/Гц → бар/%
}
_gainK = double.parse(gainRaw.toStringAsFixed(3));
fcMaxHz — константа 50, потому что все ЧП 0–50 Гц (подтверждено). В конфиг не выносим.

5.3 Единицы и формулировки — см. шаг D ниже.

5.4 Единица на графике (TrendPainterSimple): передаётся unit:

_selectedSensor?.unit ?? 'бар' для ЧП,

_selectedSensor?.unit ?? '°C' для клапана (фактически всегда _selectedSensor?.unit — он уже правильный для любого датчика).

Шаг D — универсальные формулировки (по выбранному датчику)
Геттеры в _PidTuningScreenState:

dart
String get _paramWord {
  final unit = _selectedSensor?.unit?.toLowerCase() ?? '';
  if (unit.contains('бар') || unit.contains('мпа') || unit.contains('кпа') || unit.contains('па') || unit.contains('bar')) return 'давление';
  if (unit.contains('°c') || unit.contains('c') || unit.contains('град')) return 'температура';
  return 'параметр';
}
String get _paramWordGen { /* давления / температуры / параметра */ }
String get _paramUnit => _selectedSensor?.unit ?? '';
String get _gainUnit => _paramUnit.isEmpty ? '/%' : '$_paramUnit/%';
Замены (все на $_paramWord, $_paramWordGen, $_paramUnit, $_gainUnit):

'⏳ Проверка стабильности температуры...' → '⏳ Проверка стабильности $_paramWordGen...'

'❌ Процесс не стационарен. Подождите стабилизации температуры.' → '... $_paramWordGen.'

Диалог подтверждения: '2. Процесс стационарен (температура не меняется)' → '... ($_paramWord не меняется)'

'• Начнёт запись температуры' → '• Начнёт запись $_paramWordGen'

'Начальная температура: X°C' → 'Начальное $_paramWord: X $_paramUnit'

'📈 Рост температуры начался' → '📈 Рост $_paramWordGen начался'

'✅ Тест завершён: температура стабилизировалась (рост X°C)' → '... $_paramWord стабилизировалось (рост X $_paramUnit)'

'⚠️ Тест завершён: температура стабилизировалась, но рост всего X°C' → аналогично

'⚠️ Рост температуры мал (X°C). Увеличьте открытие клапана.' → '⚠️ Рост $_paramWordGen мал (X $_paramUnit). ${_isFrequencyDrive ? "Увеличьте частоту." : "Увеличьте открытие клапана."}'

'⚠️ Температура упала, а не выросла.' → '⚠️ $_paramWord упало, а не выросло.'

Логи '📊 K (усиление) = X °C/%' → '... X $_gainUnit'

Логи ' K (усиление) = X °C/%' → '... X $_gainUnit'

_buildResultsCard для K (усиление): _buildResultItem('K (усиление)', _gainK, _gainUnit, Colors.blue)

Лог _loadSensors: final sensorKind = _isFrequencyDrive ? 'давления' : 'всех типов';

' Тип клапана: Аналоговый' → ' Тип привода: ${_isFrequencyDrive ? "Частотный преобразователь" : (_isAnalog ? "Аналоговый" : "Трёхпозиционный")}'

' Открытие клапана: X%' → ' ${_isFrequencyDrive ? "Выход ЧП" : "Открытие клапана"}: X${_isFrequencyDrive ? " Гц" : "%"}'

Шаг 5.5 — пороги стабилизации для ЧП
Геттеры:

dart
double get _riseStartThreshold => _isFrequencyDrive ? 0.05 : 0.5;
double get _riseTargetThreshold => _isFrequencyDrive ? 0.5 : 2.0;   // было 0.2, подняли до 0.5 (шаг 6)
double get _stabilityThreshold => _isFrequencyDrive ? 0.02 : 0.5;
В _processDataPoint:

точность сравнения precision = _isFrequencyDrive ? 0.01 : 0.1 (не round());

stableNeeded = _isFrequencyDrive ? 15 : 5 для «полка»;

ветка «рост мал» — stableNeeded * 2.

Шаг 6 — лог _loadSensors
dart
final sensorKind = _isFrequencyDrive ? 'давления' : 'всех типов';
5. Модель объекта для теста (Owen Logic ST)
Файл DP_Model_With_Load (переделка GVS_Model_With_Load):

Параметры (по умолчанию):

Вход	Значение	Ед.
Valve_Perc_In	— (подключается)	% (выход ПИД)
DP_min	0.10	бар
K_base	0.030	бар/%
T_base	15.0	сек
Tau_base	5.0	сек
Water_Flow	100.0	%
Noise_Amp	0.01	бар
Ключевые формулы:

st
K_dyn := K_base * (Water_Flow / 100.0);     // ΔP растёт с расходом
T_dyn := T_base * (100.0 / Water_Flow);     // больше расход → меньше T
IF T_dyn < 1.0 THEN T_dyn := 1.0; END_IF;
Tau_dyn := Tau_base * (100.0 / Water_Flow);
IF Tau_dyn < 0.2 THEN Tau_dyn := 0.2; END_IF;

// Апериодическое звено 1-го порядка:
DP_Out := Prev_DP + (Delta_t / T_dyn) * ((DP_min + K_dyn * Delayed_Perc) - Prev_DP);
Шум датчика (совместимый с ПР200, без TON_Step.ET):

st
IF Noise_Amp > 0.0 THEN
  Tick_Counter := Tick_Counter + 1;
  IF Tick_Counter > 100000 THEN Tick_Counter := 0; END_IF;
  Noise := Noise_Amp * (UDINT_TO_REAL((Tick_Counter * 37) MOD 2001) - 1000.0) / 1000.0;
  DP_Out := DP_Out + Noise;
END_IF;
Буфер задержки — кольцевой массив ARRAY[0..100] OF REAL, Steps_Delay = REAL_TO_UDINT(Tau_dyn / 0.1), шаг таймера 100 мс.

Ожидаемые коэффициенты ПИД при тесте на этой модели (подача 50 Гц → 100% ПИД):

K = 0.03 бар/% (точно совпадает с K_base, потому что пересчёт ×50/100 работает)

τ ≈ 5–9 сек (метод касательной даёт эффективную задержку; 8.71 — норма)

T ≈ 15 сек

Kp ≈ 19–26, Ti ≈ 14–16 сек, Td ≈ 2.5–2.9 сек

Проверено: результаты теста на модели — K=0.03, T=17.7, τ=7.29, Kp=18.79, Ti=14.6, Td=2.49. Всё стабильно, ПИД в замкнутом контуре работает.

Важно про ПР200: обычный ПИД выдаёт 0–100%, дальше 4–20 мА → ПЧ. Перевод Гц → % только для ручного режима (приложение пишет Гц в рег. 519, ПР200 переводит ×2 в %). Модель стоит на месте объекта: получает % от ПИД, возвращает бар.

6. Известные нюансы
_reconnect() в PidTuningScreen — switch (config.connectionType) знает только cloud / rtu / tcp. Ветка 'http' не добавлена (по состоянию на конец работы). Если решите — надо добавить HttpModbusService в MultiProvider и в switch:

dart
case 'http':
  if (config.httpConfig != null) { ... }
  break;
Транспорт для редуктора (последний прогон): в логе RTU чтение 2 регистров / 1 float, но ✅ загружено 0 значений. При этом в начале лога HTTP автоподключение успешно. Скорее всего, в конфиге редуктора connection_type: "rtu" (тогда RTU-чтение — нормально, просто контроллер не отвечает), либо ModbusManager._activeService не переключается на HTTP. Не разобрано — при необходимости прислать modbus_manager.dart и JSON конфига.

_findSupplySensor в _loadSensors — для клапана пытается найти «подач»/«T1»; для универсального списка может вернуть давление вместо температуры. Не критично — пользователь переключает в списке вручную. Оставлено как есть.

Старые конфиги — без fc → isFrequencyDrive == false; без log → null. Обратная совместимость сохранена.

Шкала ЧП — 0–50 Гц везде (константа fcMaxHz = 50.0), вынос в конфиг не делали (подтверждено, что все ЧП 0–50 Гц).

7. Что сделано в HTTP-транспорте (для справки, из начала работы)
lib/models/http_config.dart — HttpConfig, TagInfo.

lib/models/archive_data.dart — ArchivePoint, ArchiveSeries.

lib/services/http_modbus_service.dart — сервис (ChangeNotifier), API как у OwenCloudService + getCabinets/getCabinetMap/getHistory/writeRegister.

lib/services/data_service.dart — фасад не понадобился (используем существующий ModbusManager с ветками 'http').

lib/screens/http_connection_screen.dart — экран подключения (Base URL, API Key, cab_id, master).

lib/screens/archive_screen.dart — экран архива (по log: true тегам, 90 дней, график).

Патчи: main.dart, config_model.dart, connection_status.dart (ActiveChannel.http), modbus_manager.dart (ветки 'http'), connection_screen.dart, main_menu_screen.dart, submenu_screens.dart.

API-сервер:

GET /api/cabinets — {cab_id: {online, ts, tags}}

GET /api/cabinets/{id}/map — карта тегов {tag: {reg, type, log, comment}}

GET /api/cabinets/{id}/history?tags=...&from_ts=...&to_ts=...&limit=... — {series: {tag: [[ts, val], ...]}}

POST /api/cabinets/{id}/write — {reg_addr, dtype, value}

Заголовок X-API-Key, клиентский ключ = api_key из карты, мастер-ключ = systherm-master-2026.

cabinetId автоопределяется при клиентском ключе из data.keys.first.

online: false → connected = true, isCabinetOnline = false, последние tags сохраняются.

Float: reg_addr — первый из пары (младший), сервер сам раскладывает struct.pack(">HH", hi, lo).

Шум/пагинация истории: limit по умолчанию 1000, клиент разбивает период на куски.

8. Файлы (актуальные)
lib/models/config_model.dart — fc, isFrequencyDrive; ItemConfig.log.

lib/models/http_config.dart — HttpConfig, TagInfo.

lib/models/archive_data.dart — ArchivePoint, ArchiveSeries.

lib/screens/system_screen.dart — _getTypeName(submenu).

lib/screens/submenu_screens.dart — передаёт submenu в ValveWidget, _buildContent по type.

lib/widgets/valve_widget.dart — подписи ЧП/клапана, поиск positionItem, overflow fix.

lib/screens/pid_tuning_screen.dart — _isFrequencyDrive, _isFeedbackSensor, _paramWord, _paramWordGen, _paramUnit, _gainUnit, пересчёт K, пороги для ЧП, все замены текстов.

lib/services/modbus_manager.dart — ветки 'http'.

lib/services/http_modbus_service.dart — HTTP-сервис.

lib/screens/http_connection_screen.dart, lib/screens/archive_screen.dart — экраны.

9. Следующие возможные шаги
Добавить 'http' в _reconnect() в PidTuningScreen (см. п. 6.1).

Разобраться с транспортом редуктора (см. п. 6.2) — прислать modbus_manager.dart и JSON конфига.

Если появятся ЧП, регулирующие температуру (не давление) — fc=true сейчас жёстко означает «давление». Тогда придётся либо добавить regulates: pressure|temperature (второй флаг), либо считать по датчику. Сейчас не актуально.

Косметика: _paramWord/_paramWordGen для нестандартных датчиков (расход м³/ч) — сейчас «параметр», _gainUnit = м³/ч/%.

Архив HTTP — если нужно, чтобы в списке log:true показывались только нужные теги, проверить соответствие address → tag в HttpModbusService._tagByReg (строится из /map).

10. Важные решения (чтобы не пересматривать)
fc в SubmenuConfig — единственный флаг ЧП. Не плодим type: frequency.

Два клапана в одной системе — разные ключи (valve, reducer), оба type: valve.

Шкала ЧП — 0–50 Гц, константа fcMaxHz = 50.0 (не в конфиг).

Пересчёт K ×50/100 — только для ЧП (единица задания Гц vs %). Не привязан к «что регулируем».

Формулировки — по выбранному датчику (_paramWord), а не по _isFrequencyDrive.

Датчики ОС: ЧП → только давления; клапан → все из sensors (кроме уставок и битовых).

dp/fc — обратная совместимость со старыми JSON через bool?.

Модель объекта для теста — DP_Model_With_Load (ST, Owen Logic), параметры см. п. 5.

Шум в модели — ±0.01 бар, порог стационарности для ЧП 0.02 бар (шум меньше порога, тест не дёргается).

Тест ПИД на ЧП: порог _riseTargetThreshold = 0.5 бар, stableNeeded = 15, точность сравнения 0.01 (для температуры — 2.0 / 5 / 0.1).