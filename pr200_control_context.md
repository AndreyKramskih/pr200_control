# Контекст проекта pr200_control (Flutter) — часть 1

> Выжимка работы по ЧП, редуктору и универсальным формулировкам ПИД-теста.
> Дата: 2026-12-26. Продолжение — в part2.

---

## 1. Проект

Flutter-приложение для управления шкафами ПР200.
Транспорты: Modbus TCP, Modbus RTU, Owen Cloud, свой HTTP-сервер (`https://152-228-98-9.sslip.io`).
Модель: `ConfigModel` → `SystemConfig` → `SubmenuConfig` → `ItemConfig`.
Экраны: `SystemScreen` (плитки подменю) → `SubmenuScreen` (виджеты по `type`: sensors / relays / pumps / valve / settings / alarms / startstop).
Клапан/ЧП → `ValveWidget` → кнопка «ПИД-настройка» → `PidTuningScreen`.

---

## 2. Задача

1. Поддержать **ЧП** через подменю `valve` с `analog: true` + новым флагом `fc: true`.
   ЧП — это не новый тип, а «аналоговый клапан с терминологией ЧП и датчиками давления».
2. Сделать, чтобы будущий **редуктор давления** (аналоговый привод, регулирует давление, не Гц) работал без новых полей конфига.
3. Универсализировать формулировки в ПИД-тесте: температура / давление / параметр.

---

## 3. Конфиг: флаг `fc`

`SubmenuConfig` (`lib/models/config_model.dart`):

```dart
final bool? fc; // true → ЧП (регулирование частоты)

bool get isFrequencyDrive =>
    type == 'valve' && (analog ?? false) && (fc ?? false);
```

- `fc` парсится в `fromJson`, пишется в `toJson`.
- Старые конфиги без `fc` → `null` → `isFrequencyDrive == false` (обратная совместимость).
- В JSON: `"fc": true` внутри `submenus.valve`.

**Логика:**
- `fc=true` + `analog=true` → **ЧП** (плитка «ЧП», шкала 0–50 Гц, датчики ОС только давления, пересчёт K ×50/100).
- `fc` не задан + `analog=true` → **аналоговый клапан / редуктор** (плитка «Клапан», шкала %, датчики ОС все из `sensors`, без пересчёта K).
- `analog=false` → **трёхпозиционный клапан** (время хода, шкала %, датчики ОС все).

**Два клапана в одной системе** — только разные ключи, оба `type: "valve"`:
```json
"submenus": {
  "valve":   { "name": "Клапан ГВС",         "type": "valve", "analog": true, ... },
  "reducer": { "name": "Редуктор давления", "type": "valve", "analog": true, ... }
}
```
Код это поддерживает: `_buildContent` смотрит на `type == 'valve'`, а `submenuId` — любая строка.

---

## 4. Что уже сделано

### Шаг 1 — модель
`SubmenuConfig.fc`, `isFrequencyDrive`, `fromJson`/`toJson` в `config_model.dart`.

### Шаг 2 — плитка подменю
`system_screen.dart`: `_getTypeName(SubmenuConfig submenu)` → `isFrequencyDrive` → `'ЧП'`, иначе `'Клапан'` для `valve`. Вызов `_getTypeName(submenu)` (объект, не строка).

### Шаг 3 — `ValveWidget` (`lib/widgets/valve_widget.dart`)
- `_buildAnalogPosition`: `isFrequencyDrive ? 'Текущий выход на ЧП' : 'Текущее положение'`.
- `_buildSetpointControl`: `isFrequencyDrive ? 'Заданный выход на ЧП' : 'Заданное положение'`.
- Блок `controls`: `isFrequencyDrive ? 'Управление ЧП' : 'Управление клапаном'`.
- Расширен поиск `positionItem`: `name.contains('Текущее положение') || name.contains('Текущий выход') || name.contains('Текущий выход на ЧП')` — в `build` и в пропуске отрисовки.
- Кнопка ПИД-настройки уже передаёт `valveSubmenu: submenu`.
- Исправлен `RenderFlex overflow` в `_buildAnalogPosition`: `Text` заголовка в `Expanded` + `maxLines: 1, overflow: TextOverflow.ellipsis`.

### Шаг 4 — `PidTuningScreen`
Геттеры:
```dart
bool get _isFrequencyDrive => widget.valveSubmenu.isFrequencyDrive;
bool get _isAnalog => widget.valveSubmenu.analog ?? false;
```

Фильтр датчиков ОС:
```dart
bool _isFeedbackSensor(ItemConfig item) {
  if (item.isSetpoint == true) return false;
  if (item.bit != null) return false;
  if (item.type != 'float' && item.type != 'int') return false;
  if (_isFrequencyDrive) return _isPressureSensor(item);
  return true;
}
```
`_isPressureSensor`: `unit` = бар/МПа/кПа/bar или `name` = «давлен»/«pressure».
`_isTemperatureSensor` оставлен.

Лог `_loadSensors`:
```dart
final sensorKind = _isFrequencyDrive ? 'давления' : 'всех типов';
LoggerService().log('🔍 Найдено ${sensors.length} датчиков $sensorKind для ПИД-настройки');
```

Заголовок типа привода:
```dart
Text(_isFrequencyDrive
    ? 'Частотный преобразователь'
    : (_isAnalog ? 'Аналоговый клапан' : 'Трёхпозиционный клапан'))
```

### Шаг 5 — пересчёт K, единицы, шкала Гц
**5.1** Ползунок «Заданный выход на ЧП»:
```dart
Slider(
  value: _valveOpening.clamp(_isFrequencyDrive ? 0 : 10, _isFrequencyDrive ? 50 : 100),
  min: _isFrequencyDrive ? 0 : 10,
  max: _isFrequencyDrive ? 50 : 100,
  divisions: _isFrequencyDrive ? 50 : 90,
  label: '${_valveOpening.round()}${_isFrequencyDrive ? " Гц" : "%"}',
  ...
)
```
Справа `Text`: `'${_valveOpening.round()}${_isFrequencyDrive ? " Гц" : "%"}'`.
Стартовое `_valveOpening = 50.0` — для клапана 50% (середина), для ЧП 50 Гц (максимум). Не баг.

**5.2** Пересчёт K (`_calculateResults`):
```dart
const double fcMaxHz = 50.0;
double gainRaw = totalChange / _valveOpening; // бар/Гц или °C/%
if (_isFrequencyDrive) {
  gainRaw = gainRaw * (fcMaxHz / 100.0); // бар/Гц → бар/%
}
_gainK = double.parse(gainRaw.toStringAsFixed(3));
```
`fcMaxHz` — константа 50 (все ЧП 0–50 Гц, подтверждено).

**5.3** Единицы/формулировки — см. шаг D.

**5.4** График (`TrendPainterSimple`): передаётся `unit` = `_selectedSensor?.unit ?? ...`.

### Шаг D — универсальные формулировки по выбранному датчику

Геттеры:
```dart
String get _paramWord {
  final unit = _selectedSensor?.unit?.toLowerCase() ?? '';
  if (unit.contains('бар') || unit.contains('мпа') || unit.contains('кпа') || unit.contains('па') || unit.contains('bar')) return 'давление';
  if (unit.contains('°c') || unit.contains('c') || unit.contains('град')) return 'температура';
  return 'параметр';
}
String get _paramWordGen { /* давления / температуры / параметра */ }
String get _paramUnit => _selectedSensor?.unit ?? '';
String get _gainUnit => _paramUnit.isEmpty ? '/%' : '$_paramUnit/%';
```

Замены (везде на `$_paramWord`, `$_paramWordGen`, `$_paramUnit`, `$_gainUnit`):
- «Проверка стабильности температуры...» → `$_paramWordGen`.
- «Процесс не стационарен. Подождите стабилизации температуры.» → `$_paramWordGen`.
- Диалог: «Процесс стационарен (температура не меняется)» → `($_paramWord не меняется)`.
- «Начнёт запись температуры» → `$_paramWordGen`.
- «Начальная температура: X°C» → `Начальное $_paramWord: X $_paramUnit`.
- «Рост температуры начался» → `Рост $_paramWordGen начался`.
- «Тест завершён: температура стабилизировалась (рост X°C)» → `$_paramWord стабилизировалось (рост X $_paramUnit)`.
- «Рост температуры мал (X°C). Увеличьте открытие клапана.» → `Рост $_paramWordGen мал (X $_paramUnit). ${_isFrequencyDrive ? "Увеличьте частоту." : "Увеличьте открытие клапана."}`.
- «Температура упала, а не выросла.» → `$_paramWord упало, а не выросло.`
- `K (усиление) = X °C/%` → `X $_gainUnit` (в логах и `_buildResultsCard`).
- `_loadSensors`: `sensorKind = _isFrequencyDrive ? 'давления' : 'всех типов'`.
- `Тип клапана: Аналоговый` → `Тип привода: ${_isFrequencyDrive ? "Частотный преобразователь" : (_isAnalog ? "Аналоговый" : "Трёхпозиционный")}`.
- `Открытие клапана: X%` → `${_isFrequencyDrive ? "Выход ЧП" : "Открытие клапана"}: X${_isFrequencyDrive ? " Гц" : "%"}`.

### Шаг 5.5 — пороги стабилизации для ЧП
```dart
double get _riseStartThreshold => _isFrequencyDrive ? 0.05 : 0.5;
double get _riseTargetThreshold => _isFrequencyDrive ? 0.5 : 2.0;
double get _stabilityThreshold => _isFrequencyDrive ? 0.02 : 0.5;
```
`_processDataPoint`:
- точность сравнения `precision = _isFrequencyDrive ? 0.01 : 0.1` (не `round()`);
- `stableNeeded = _isFrequencyDrive ? 15 : 5`;
- ветка «рост мал» — `stableNeeded * 2`.

# Контекст проекта pr200_control (Flutter) — часть 2

> Продолжение part1. Модель объекта, HTTP-транспорт, нюансы, следующие шаги.

---

## 5. Модель объекта для теста (Owen Logic ST)

Файл `DP_Model_With_Load` (переделка `GVS_Model_With_Load`).

**Параметры (по умолчанию):**
| Вход | Значение | Ед. |
|---|---|---|
| `Valve_Perc_In` | — (подключается) | % (выход ПИД) |
| `DP_min` | 0.10 | бар |
| `K_base` | 0.030 | бар/% |
| `T_base` | 15.0 | сек |
| `Tau_base` | 5.0 | сек |
| `Water_Flow` | 100.0 | % |
| `Noise_Amp` | 0.01 | бар |

**Формулы:**
```st
K_dyn := K_base * (Water_Flow / 100.0);
T_dyn := T_base * (100.0 / Water_Flow);
IF T_dyn < 1.0 THEN T_dyn := 1.0; END_IF;
Tau_dyn := Tau_base * (100.0 / Water_Flow);
IF Tau_dyn < 0.2 THEN Tau_dyn := 0.2; END_IF;

DP_Out := Prev_DP + (Delta_t / T_dyn) * ((DP_min + K_dyn * Delayed_Perc) - Prev_DP);
```

**Шум (совместимый с ПР200, без `TON_Step.ET`):**
```st
IF Noise_Amp > 0.0 THEN
  Tick_Counter := Tick_Counter + 1;
  IF Tick_Counter > 100000 THEN Tick_Counter := 0; END_IF;
  Noise := Noise_Amp * (UDINT_TO_REAL((Tick_Counter * 37) MOD 2001) - 1000.0) / 1000.0;
  DP_Out := DP_Out + Noise;
END_IF;
```

**Буфер задержки:** `ARRAY[0..100] OF REAL`, `Steps_Delay = REAL_TO_UDINT(Tau_dyn / 0.1)`, шаг 100 мс.

**Ожидаемые коэффициенты ПИД** (подача 50 Гц → 100% ПИД):
- `K = 0.03 бар/%`
- `τ ≈ 5–9 сек` (метод касательной даёт эффективную задержку; 8.71 — норма)
- `T ≈ 15 сек`
- `Kp ≈ 19–26`, `Ti ≈ 14–16 сек`, `Td ≈ 2.5–2.9 сек`

Проверено: `K=0.03`, `T=17.7`, `τ=7.29`, `Kp=18.79`, `Ti=14.6`, `Td=2.49`. Стабильно, ПИД в замкнутом контуре работает.

**ПР200:** обычный ПИД 0–100% → 4–20 мА → ПЧ. Гц→% только в ручном режиме (приложение пишет Гц в рег. 519, ПР200 ×2 в %). Модель стоит на месте объекта: получает % от ПИД, возвращает бар.

---

## 6. Известные нюансы

1. **`_reconnect()` в `PidTuningScreen`** — `switch` знает только `cloud / rtu / tcp`. Ветка `'http'` не добавлена. Для добавления — `HttpModbusService` в `MultiProvider` и `case 'http':`.

2. **Транспорт редуктора** (последний прогон): в логе `RTU чтение 2 регистров / 1 float`, `загружено 0 значений`, при этом в начале `HTTP автоподключение успешно`. Скорее всего `connection_type: "rtu"` в конфиге редуктора (RTU-чтение нормально, контроллер не отвечает), либо `ModbusManager._activeService` не переключается на HTTP. Не разобрано; при необходимости прислать `modbus_manager.dart` и JSON конфига.

3. **`_findSupplySensor`** — для клапана ищет «подач»/«T1»; в универсальном списке может вернуть давление. Не критично, пользователь переключает вручную.

4. **Старые конфиги** — без `fc` → `isFrequencyDrive == false`; без `log` → `null`. Обратная совместимость сохранена.

5. **Шкала ЧП** — 0–50 Гц везде (константа `fcMaxHz = 50.0`), в конфиг не выносили (подтверждено, все ЧП 0–50 Гц).

---

## 7. HTTP-транспорт (для справки, начало работы)

Файлы:
- `lib/models/http_config.dart` — `HttpConfig`, `TagInfo`.
- `lib/models/archive_data.dart` — `ArchivePoint`, `ArchiveSeries`.
- `lib/services/http_modbus_service.dart` — ChangeNotifier, API как `OwenCloudService` + `getCabinets`/`getCabinetMap`/`getHistory`/`writeRegister`.
- Фасад `DataService` не понадобился (используется `ModbusManager` с ветками `'http'`).
- `lib/screens/http_connection_screen.dart` — Base URL, API Key, cab_id, master.
- `lib/screens/archive_screen.dart` — архив (теги `log: true`, 90 дней, график).
- Патчи: `main.dart`, `config_model.dart`, `connection_status.dart` (`ActiveChannel.http`), `modbus_manager.dart` (ветки `'http'`), `connection_screen.dart`, `main_menu_screen.dart`, `submenu_screens.dart`.

**API-сервер:**
- `GET /api/cabinets` — `{cab_id: {online, ts, tags}}`.
- `GET /api/cabinets/{id}/map` — `{tag: {reg, type, log, comment}}`.
- `GET /api/cabinets/{id}/history?tags=...&from_ts=...&to_ts=...&limit=...` — `{series: {tag: [[ts, val], ...]}}`.
- `POST /api/cabinets/{id}/write` — `{reg_addr, dtype, value}`.
- Заголовок `X-API-Key`; клиентский ключ = `api_key` из карты, мастер-ключ = `systherm-master-2026`.
- `cabinetId` автоопределяется при клиентском ключе (`data.keys.first`).
- `online: false` → `connected = true, isCabinetOnline = false`, последние `tags` сохраняются.
- Float: `reg_addr` — первый (младший) из пары; сервер сам раскладывает `struct.pack(">HH", hi, lo)`.
- История: `limit` по умолчанию 1000, клиент разбивает период на куски.

---

## 8. Актуальные файлы

- `lib/models/config_model.dart` — `fc`, `isFrequencyDrive`; `ItemConfig.log`.
- `lib/models/http_config.dart` — `HttpConfig`, `TagInfo`.
- `lib/models/archive_data.dart` — `ArchivePoint`, `ArchiveSeries`.
- `lib/screens/system_screen.dart` — `_getTypeName(submenu)`.
- `lib/screens/submenu_screens.dart` — передаёт `submenu` в `ValveWidget`, `_buildContent` по `type`.
- `lib/widgets/valve_widget.dart` — подписи ЧП/клапана, поиск `positionItem`, overflow fix.
- `lib/screens/pid_tuning_screen.dart` — `_isFrequencyDrive`, `_isFeedbackSensor`, `_paramWord`, `_paramWordGen`, `_paramUnit`, `_gainUnit`, пересчёт K, пороги ЧП, замены текстов.
- `lib/services/modbus_manager.dart` — ветки `'http'`.
- `lib/services/http_modbus_service.dart` — HTTP-сервис.
- `lib/screens/http_connection_screen.dart`, `lib/screens/archive_screen.dart`.

---

## 9. Следующие возможные шаги

1. Добавить `'http'` в `_reconnect()` в `PidTuningScreen` (п. 6.1).
2. Разобраться с транспортом редуктора (п. 6.2) — прислать `modbus_manager.dart` + JSON конфига.
3. ЧП по температуре (не давлению) — сейчас `fc=true` жёстко «давление». При необходимости добавить `regulates: pressure|temperature` или считать по датчику.
4. Косметика `_paramWord` для нестандартных датчиков (расход `м³/ч`) — сейчас «параметр», `_gainUnit = м³/ч/%`.
5. Архив HTTP — проверить соответствие `address → tag` в `HttpModbusService._tagByReg` (из `/map`), чтобы `log:true` показывались только нужные теги.

---

## 10. Важные решения (не пересматривать)

- `fc` в `SubmenuConfig` — единственный флаг ЧП. Не плодим `type: frequency`.
- Два клапана в одной системе — **разные ключи** (`valve`, `reducer`), оба `type: valve`.
- Шкала ЧП — 0–50 Гц, константа `fcMaxHz = 50.0` (не в конфиг).
- Пересчёт `K ×50/100` — только для ЧП. Не привязан к «что регулируем».
- Формулировки — по выбранному датчику (`_paramWord`), не по `_isFrequencyDrive`.
- Датчики ОС: ЧП → только давления; клапан → все из `sensors` (кроме уставок и битовых).
- Обратная совместимость JSON через `bool?` (`fc`, `log`).
- Модель объекта для теста — `DP_Model_With_Load` (ST), параметры см. п. 5.
- Шум модели `±0.01 бар`; порог стационарности ЧП `0.02 бар` (шум меньше порога, тест не дёргается).
- Тест ПИД на ЧП: `_riseTargetThreshold = 0.5 бар`, `stableNeeded = 15`, точность `0.01` (для температуры — 2.0 / 5 / 0.1).

---
