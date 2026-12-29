// lib/screens/pid_test_settings_screen.dart
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../models/config_model.dart';
import '../models/pid_test_settings.dart';
import '../services/config_manager.dart';
import '../services/logger_service.dart';

/// Экран настройки порогов ПИД-теста.
/// Два раздела: давление (ЧП / редуктор) и температура (клапан).
/// Пороги сохраняются в конфиг (pid_test_settings) и применяются
/// при следующем запуске теста на экране ПИД-настройки.
class PidTestSettingsScreen extends StatefulWidget {
  const PidTestSettingsScreen({super.key});

  @override
  State<PidTestSettingsScreen> createState() => _PidTestSettingsScreenState();
}

class _PidTestSettingsScreenState extends State<PidTestSettingsScreen> {
  // Контроллеры для полей давления
  late TextEditingController _pStability;
  late TextEditingController _pRiseStart;
  late TextEditingController _pRiseTarget;
  late TextEditingController _pPrecision;
  late TextEditingController _pStableNeeded;
  late TextEditingController _pTimeout;

  // Контроллеры для полей температуры
  late TextEditingController _tStability;
  late TextEditingController _tRiseStart;
  late TextEditingController _tRiseTarget;
  late TextEditingController _tPrecision;
  late TextEditingController _tStableNeeded;
  late TextEditingController _tTimeout;

  bool _initialized = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_initialized) return;
    _initialized = true;

    final config = Provider.of<ConfigModel>(context, listen: false);
    final settings =
        config.pidTestSettings ??
        PidTestSettings(
          pressure: PidTestThresholds.forPressure(),
          temperature: PidTestThresholds.forTemperature(),
        );

    _pStability = TextEditingController(
      text: _fmt(settings.pressure.stabilityThreshold),
    );
    _pRiseStart = TextEditingController(
      text: _fmt(settings.pressure.riseStartThreshold),
    );
    _pRiseTarget = TextEditingController(
      text: _fmt(settings.pressure.riseTargetThreshold),
    );
    _pPrecision = TextEditingController(
      text: _fmt(settings.pressure.precision),
    );
    _pStableNeeded = TextEditingController(
      text: '${settings.pressure.stableNeeded}',
    );
    _pTimeout = TextEditingController(text: '${settings.pressure.timeoutSec}');

    _tStability = TextEditingController(
      text: _fmt(settings.temperature.stabilityThreshold),
    );
    _tRiseStart = TextEditingController(
      text: _fmt(settings.temperature.riseStartThreshold),
    );
    _tRiseTarget = TextEditingController(
      text: _fmt(settings.temperature.riseTargetThreshold),
    );
    _tPrecision = TextEditingController(
      text: _fmt(settings.temperature.precision),
    );
    _tStableNeeded = TextEditingController(
      text: '${settings.temperature.stableNeeded}',
    );
    _tTimeout = TextEditingController(
      text: '${settings.temperature.timeoutSec}',
    );
  }

  String _fmt(double v) {
    // Печатаем без лишних нулей: 0.02, 0.5, 2.0, 0.01
    if (v == v.roundToDouble()) return v.toStringAsFixed(1);
    return v.toString();
  }

  @override
  void dispose() {
    for (final c in [
      _pStability,
      _pRiseStart,
      _pRiseTarget,
      _pPrecision,
      _pStableNeeded,
      _pTimeout,
      _tStability,
      _tRiseStart,
      _tRiseTarget,
      _tPrecision,
      _tStableNeeded,
      _tTimeout,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  double? _parseDouble(TextEditingController c, String name) {
    final v = double.tryParse(c.text.trim().replaceAll(',', '.'));
    if (v == null || v <= 0) {
      _showError('«$name»: введите число > 0');
      return null;
    }
    return v;
  }

  int? _parseInt(TextEditingController c, String name) {
    final v = int.tryParse(c.text.trim());
    if (v == null || v <= 0) {
      _showError('«$name»: введите целое число > 0');
      return null;
    }
    return v;
  }

  Future<void> _save() async {
    final pStab = _parseDouble(_pStability, 'Давление: стационарность');
    if (pStab == null) return;
    final pRiseStart = _parseDouble(_pRiseStart, 'Давление: рост начался');
    if (pRiseStart == null) return;
    final pRiseTarget = _parseDouble(_pRiseTarget, 'Давление: рост значимый');
    if (pRiseTarget == null) return;
    final pPrec = _parseDouble(_pPrecision, 'Давление: точность');
    if (pPrec == null) return;
    final pStable = _parseInt(_pStableNeeded, 'Давление: секунд полки');
    if (pStable == null) return;
    final pTimeout = _parseInt(_pTimeout, 'Давление: таймаут');
    if (pTimeout == null) return;

    final tStab = _parseDouble(_tStability, 'Температура: стационарность');
    if (tStab == null) return;
    final tRiseStart = _parseDouble(_tRiseStart, 'Температура: рост начался');
    if (tRiseStart == null) return;
    final tRiseTarget = _parseDouble(
      _tRiseTarget,
      'Температура: рост значимый',
    );
    if (tRiseTarget == null) return;
    final tPrec = _parseDouble(_tPrecision, 'Температура: точность');
    if (tPrec == null) return;
    final tStable = _parseInt(_tStableNeeded, 'Температура: секунд полки');
    if (tStable == null) return;
    final tTimeout = _parseInt(_tTimeout, 'Температура: таймаут');
    if (tTimeout == null) return;

    // Логические проверки
    if (pRiseTarget <= pRiseStart) {
      _showError('Давление: «рост значимый» должен быть > «рост начался»');
      return;
    }
    if (tRiseTarget <= tRiseStart) {
      _showError('Температура: «рост значимый» должен быть > «рост начался»');
      return;
    }

    final config = Provider.of<ConfigModel>(context, listen: false);
    config.pidTestSettings = PidTestSettings(
      pressure: PidTestThresholds(
        stabilityThreshold: pStab,
        riseStartThreshold: pRiseStart,
        riseTargetThreshold: pRiseTarget,
        precision: pPrec,
        stableNeeded: pStable,
        timeoutSec: pTimeout,
      ),
      temperature: PidTestThresholds(
        stabilityThreshold: tStab,
        riseStartThreshold: tRiseStart,
        riseTargetThreshold: tRiseTarget,
        precision: tPrec,
        stableNeeded: tStable,
        timeoutSec: tTimeout,
      ),
    );

    // Сохраняем конфиг
    try {
      final activeName = await ConfigManager.getActiveConfig();
      if (activeName != null) {
        await ConfigManager.saveConfig(config, name: activeName);
      } else {
        await ConfigManager.saveConfig(config);
      }
      LoggerService().log('✅ Пороги ПИД-теста сохранены в конфиг');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Пороги сохранены. Применятся со следующего теста.'),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      LoggerService().log(
        '❌ Ошибка сохранения порогов: $e',
        level: LogLevel.error,
      );
      if (mounted) _showError('Ошибка сохранения: $e');
    }
  }

  void _resetDefaults() {
    final p = PidTestThresholds.forPressure();
    final t = PidTestThresholds.forTemperature();
    setState(() {
      _pStability.text = _fmt(p.stabilityThreshold);
      _pRiseStart.text = _fmt(p.riseStartThreshold);
      _pRiseTarget.text = _fmt(p.riseTargetThreshold);
      _pPrecision.text = _fmt(p.precision);
      _pStableNeeded.text = '${p.stableNeeded}';
      _pTimeout.text = '${p.timeoutSec}';
      _tStability.text = _fmt(t.stabilityThreshold);
      _tRiseStart.text = _fmt(t.riseStartThreshold);
      _tRiseTarget.text = _fmt(t.riseTargetThreshold);
      _tPrecision.text = _fmt(t.precision);
      _tStableNeeded.text = '${t.stableNeeded}';
      _tTimeout.text = '${t.timeoutSec}';
    });
  }

  void _showError(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), backgroundColor: Colors.red),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Scaffold(
      appBar: AppBar(
        title: const Text('⚙️ Настройки ПИД-теста'),
        backgroundColor: Colors.blue[800],
        foregroundColor: Colors.white,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: () => Navigator.pop(context),
        ),
      ),
      body: SafeArea(
        child: Container(
          color: isDark ? Colors.grey[900] : Colors.grey[100],
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _buildHint(),
                const SizedBox(height: 16),
                _buildSection(
                  title: 'Давление (ЧП / редуктор)',
                  color: Colors.blue,
                  stability: _pStability,
                  riseStart: _pRiseStart,
                  riseTarget: _pRiseTarget,
                  precision: _pPrecision,
                  stableNeeded: _pStableNeeded,
                  timeout: _pTimeout,
                  unit: 'бар',
                ),
                const SizedBox(height: 16),
                _buildSection(
                  title: 'Температура (клапан)',
                  color: Colors.orange,
                  stability: _tStability,
                  riseStart: _tRiseStart,
                  riseTarget: _tRiseTarget,
                  precision: _tPrecision,
                  stableNeeded: _tStableNeeded,
                  timeout: _tTimeout,
                  unit: '°C',
                ),
                const SizedBox(height: 24),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: _resetDefaults,
                        icon: const Icon(Icons.restore),
                        label: const Text('Сбросить к дефолтам'),
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 14),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: ElevatedButton.icon(
                        onPressed: _save,
                        icon: const Icon(Icons.save),
                        label: const Text('Сохранить'),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.green,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 14),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHint() {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.amber.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Colors.amber.withValues(alpha: 0.5)),
      ),
      child: Row(
        children: [
          const Icon(Icons.lightbulb_outline, color: Colors.amber),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Пороги применяются со следующего запуска теста. '
              'Для давления: стационарность ≈ шум в покое × 2–3. '
              'Для температуры (целое, шаг 1 °C): стационарность ≥ 1.5.',
              style: const TextStyle(fontSize: 12),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSection({
    required String title,
    required Color color,
    required TextEditingController stability,
    required TextEditingController riseStart,
    required TextEditingController riseTarget,
    required TextEditingController precision,
    required TextEditingController stableNeeded,
    required TextEditingController timeout,
    required String unit,
  }) {
    return Card(
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.bold,
                color: color,
              ),
            ),
            const SizedBox(height: 12),
            _field(
              stability,
              'Стационарность',
              '$unit — размах шума до старта',
            ),
            _field(riseStart, 'Рост начался', '$unit — порог «рост начался»'),
            _field(riseTarget, 'Рост значимый', '$unit — мин. отклик для K'),
            _field(precision, 'Точность', '$unit — «значение не меняется»'),
            _field(
              stableNeeded,
              'Секунд полки',
              'сек — сколько держится «полка»',
              isInt: true,
            ),
            _field(
              timeout,
              'Таймаут',
              'сек — макс. длительность теста',
              isInt: true,
            ),
          ],
        ),
      ),
    );
  }

  Widget _field(
    TextEditingController c,
    String label,
    String helper, {
    bool isInt = false,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: TextField(
        controller: c,
        keyboardType: TextInputType.numberWithOptions(decimal: !isInt),
        decoration: InputDecoration(
          labelText: label,
          helperText: helper,
          border: const OutlineInputBorder(),
          isDense: true,
        ),
      ),
    );
  }
}
