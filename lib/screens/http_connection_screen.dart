// lib/screens/http_connection_screen.dart
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../models/config_model.dart';
import '../models/http_config.dart';
import '../services/http_modbus_service.dart';
import '../services/config_service.dart';
import '../services/config_manager.dart';
import '../services/logger_service.dart';
import '../services/modbus_rtu_service.dart';
import '../services/modbus_service.dart';
import '../services/owen_cloud_service.dart';

class HttpConnectionScreen extends StatefulWidget {
  const HttpConnectionScreen({super.key});

  @override
  State<HttpConnectionScreen> createState() => _HttpConnectionScreenState();
}

class _HttpConnectionScreenState extends State<HttpConnectionScreen> {
  final _urlCtrl = TextEditingController(text: 'https://152-228-98-9.sslip.io');
  final _apiKeyCtrl = TextEditingController();
  final _cabinetIdCtrl = TextEditingController();

  bool _isMaster = false;
  bool _loadingCabinets = false;
  bool _connecting = false;
  bool _saving = false;
  String _status = '';
  Color _statusColor = Colors.grey;

  List<String> _availableCabinets = [];
  String? _selectedCabinet;
  Map<String, TagInfo> _previewTags = {};
  bool _showTags = false;

  @override
  void initState() {
    super.initState();
    final config = Provider.of<ConfigModel>(context, listen: false);
    final http = config.httpConfig;
    if (http != null) {
      _urlCtrl.text = http.baseUrl;
      _apiKeyCtrl.text = http.apiKey;
      _isMaster = http.isMaster;
      _cabinetIdCtrl.text = http.cabinetId;
    }
  }

  @override
  void dispose() {
    _urlCtrl.dispose();
    _apiKeyCtrl.dispose();
    _cabinetIdCtrl.dispose();
    super.dispose();
  }

  void _setStatus(String msg, Color color) {
    if (mounted) {
      setState(() {
        _status = msg;
        _statusColor = color;
      });
    }
  }

  // ===== Шаг 1. Получить список шкафов =====
  Future<void> _loadCabinets() async {
    final url = _urlCtrl.text.trim();
    final key = _apiKeyCtrl.text.trim();

    if (url.isEmpty || key.isEmpty) {
      _setStatus('❌ Введите Base URL и API-Key', Colors.red);
      return;
    }

    setState(() {
      _loadingCabinets = true;
      _availableCabinets = [];
      _selectedCabinet = null;
    });

    final service = Provider.of<HttpModbusService>(context, listen: false);

    // Просто запрашиваем список, не вызывая connect()
    final cabinets = await service.fetchCabinetsList(baseUrl: url, apiKey: key);

    if (!mounted) return;

    setState(() {
      _loadingCabinets = false;
      _availableCabinets = cabinets;
      if (cabinets.length == 1) {
        _selectedCabinet = cabinets.first;
        _cabinetIdCtrl.text = cabinets.first;
      }
      if (cabinets.isEmpty) {
        _setStatus('⚠️ Шкафы не найдены (проверьте ключ)', Colors.orange);
      } else {
        _setStatus('✅ Найдено шкафов: ${cabinets.length}', Colors.green);
      }
    });
  }

  // ===== Шаг 2. Подключиться и загрузить карту =====
  Future<void> _connect() async {
    final url = _urlCtrl.text.trim();
    final key = _apiKeyCtrl.text.trim();
    final cabId = _cabinetIdCtrl.text.trim();

    if (url.isEmpty || key.isEmpty) {
      _setStatus('❌ Введите Base URL и API-Key', Colors.red);
      return;
    }
    if (_isMaster && cabId.isEmpty) {
      _setStatus('❌ При мастер-ключе выберите шкаф', Colors.red);
      return;
    }

    // Гасим локальные каналы
    final modbus = Provider.of<ModbusService>(context, listen: false);
    final rtu = Provider.of<ModbusRtuService>(context, listen: false);
    final cloud = Provider.of<OwenCloudService>(context, listen: false);

    if (modbus.connected) modbus.disconnect();
    if (rtu.connected) await rtu.disconnect();
    if (cloud.connected) await cloud.disconnect();

    setState(() {
      _connecting = true;
      _setStatus('⏳ Подключение...', Colors.orange);
    });

    final service = Provider.of<HttpModbusService>(context, listen: false);
    final ok = await service.connect(
      baseUrl: url,
      apiKey: key,
      cabinetId: cabId.isEmpty ? null : cabId,
      isMaster: _isMaster,
    );

    if (!mounted) return;

    if (!ok) {
      setState(() {
        _connecting = false;
        _setStatus('❌ ${service.lastError}', Colors.red);
      });
      return;
    }

    // Обновляем карту тегов
    await service.refreshParamIds();

    setState(() {
      _connecting = false;
      _previewTags = Map<String, TagInfo>.from(service.tagMap);
      _setStatus(
        '✅ Подключено к ${service.baseUrl}, шкаф ${service.cabinetId} '
        '(${service.tagMap.length} тегов, ${service.archiveTags.length} в архиве)',
        Colors.green,
      );
    });
  }

  // ===== Шаг 3. Сохранить в конфиг =====
  Future<void> _saveToConfig() async {
    final url = _urlCtrl.text.trim();
    final key = _apiKeyCtrl.text.trim();
    final cabId = _cabinetIdCtrl.text.trim();

    if (url.isEmpty || key.isEmpty) {
      _setStatus('❌ Введите Base URL и API-Key', Colors.red);
      return;
    }

    final config = Provider.of<ConfigModel>(context, listen: false);
    final service = Provider.of<HttpModbusService>(context, listen: false);

    config.httpConfig = HttpConfig(
      baseUrl: url,
      apiKey: key,
      cabinetId: cabId,
      isMaster: _isMaster,
      tagMapCache: service.tagMap,
    );
    config.connectionType = 'http';
    config.rtuConfig = null;
    config.cloudConfig = null;

    setState(() {
      _saving = true;
      _setStatus('⏳ Сохранение...', Colors.orange);
    });

    try {
      final configService = ConfigService();
      await configService.saveConfig(config);

      final activeName = await ConfigManager.getActiveConfig();
      if (activeName != null) {
        await ConfigManager.saveConfig(config, name: activeName);
      } else {
        final fileName =
            '${config.projectName.replaceAll(' ', '_')}_${DateTime.now().millisecondsSinceEpoch}.json';
        await ConfigManager.saveConfig(config, name: fileName);
        await ConfigManager.setActiveConfig(fileName);
      }

      setState(() {
        _saving = false;
        _setStatus('✅ Настройки HTTP сохранены', Colors.green);
      });
    } catch (e) {
      setState(() {
        _saving = false;
        _setStatus('❌ Ошибка сохранения: $e', Colors.red);
      });
      LoggerService().log('❌ Сохранение HTTP: $e', level: LogLevel.error);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Scaffold(
      appBar: AppBar(
        title: const Text('HTTP-сервер (телеметрия)'),
        backgroundColor: Colors.blue[800],
        foregroundColor: Colors.white,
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
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Card(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    children: [
                      TextField(
                        controller: _urlCtrl,
                        decoration: const InputDecoration(
                          labelText: 'Base URL',
                          hintText: 'https://152-228-98-9.sslip.io',
                          prefixIcon: Icon(Icons.link),
                          border: OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: _apiKeyCtrl,
                        obscureText: true,
                        decoration: const InputDecoration(
                          labelText: 'API-Key (X-API-Key)',
                          hintText: 'spBOdy9g7P6bcYmlJrFSWVkN2ODomkFS',
                          prefixIcon: Icon(Icons.vpn_key),
                          border: OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 12),
                      CheckboxListTile(
                        title: const Text('Использовать мастер-ключ'),
                        subtitle: const Text(
                          'Доступ ко всем шкафам, загрузка новых карт',
                        ),
                        value: _isMaster,
                        onChanged: (v) {
                          setState(() => _isMaster = v ?? false);
                        },
                        contentPadding: EdgeInsets.zero,
                      ),
                      if (_isMaster) ...[
                        const SizedBox(height: 8),
                        DropdownButtonFormField<String>(
                          initialValue: _selectedCabinet,
                          decoration: const InputDecoration(
                            labelText: 'Шкаф',
                            border: OutlineInputBorder(),
                          ),
                          items: _availableCabinets.map((id) {
                            return DropdownMenuItem<String>(
                              value: id,
                              child: Text(id),
                            );
                          }).toList(),
                          onChanged: (v) {
                            setState(() {
                              _selectedCabinet = v;
                              _cabinetIdCtrl.text = v ?? '';
                            });
                          },
                        ),
                      ] else ...[
                        const SizedBox(height: 8),
                        TextField(
                          controller: _cabinetIdCtrl,
                          decoration: const InputDecoration(
                            labelText: 'ID шкафа (опционально)',
                            hintText:
                                'если оставить пустым, сервер определит автоматически',
                            prefixIcon: Icon(Icons.storage),
                            border: OutlineInputBorder(),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
              OutlinedButton.icon(
                onPressed: _loadingCabinets ? null : _loadCabinets,
                icon: _loadingCabinets
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.search),
                label: const Text('Получить список шкафов'),
              ),
              const SizedBox(height: 12),
              ElevatedButton.icon(
                onPressed: _connecting ? null : _connect,
                icon: _connecting
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(Icons.cloud_done),
                label: const Text('Подключиться'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.green,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 16),
                ),
              ),
              const SizedBox(height: 12),
              ElevatedButton.icon(
                onPressed: _saving ? null : _saveToConfig,
                icon: _saving
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(Icons.save),
                label: const Text('Сохранить в конфиг'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.orange,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 16),
                ),
              ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: () async {
                  final confirm = await showDialog<bool>(
                    context: context,
                    builder: (ctx) => AlertDialog(
                      title: const Text('Выйти из HTTP?'),
                      content: const Text(
                        'Настройки HTTP будут удалены из конфигурации.',
                      ),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.pop(ctx, false),
                          child: const Text('Отмена'),
                        ),
                        TextButton(
                          onPressed: () => Navigator.pop(ctx, true),
                          style: TextButton.styleFrom(
                            foregroundColor: Colors.red,
                          ),
                          child: const Text('Выйти'),
                        ),
                      ],
                    ),
                  );
                  if (confirm != true || !mounted) return;

                  final service = Provider.of<HttpModbusService>(
                    context,
                    listen: false,
                  );
                  await service.disconnect();

                  final config = Provider.of<ConfigModel>(
                    context,
                    listen: false,
                  );
                  config.httpConfig = null;
                  if (config.connectionType == 'http') {
                    config.connectionType = 'tcp';
                  }

                  final configService = ConfigService();
                  await configService.saveConfig(config);

                  final activeName = await ConfigManager.getActiveConfig();
                  if (activeName != null) {
                    await ConfigManager.saveConfig(config, name: activeName);
                  }

                  if (mounted) {
                    _urlCtrl.clear();
                    _apiKeyCtrl.clear();
                    _cabinetIdCtrl.clear();
                    setState(() {
                      _availableCabinets = [];
                      _selectedCabinet = null;
                      _setStatus('✅ Вы вышли из HTTP', Colors.green);
                    });
                  }
                },
                icon: const Icon(Icons.logout, color: Colors.red),
                label: const Text(
                  'Выйти / сменить сервер',
                  style: TextStyle(color: Colors.red),
                ),
                style: OutlinedButton.styleFrom(
                  side: const BorderSide(color: Colors.red),
                  padding: const EdgeInsets.symmetric(vertical: 16),
                ),
              ),
              const SizedBox(height: 16),
              if (_status.isNotEmpty)
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: _statusColor.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: _statusColor.withValues(alpha: 0.4),
                    ),
                  ),
                  child: Text(
                    _status,
                    style: TextStyle(
                      color: _statusColor,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              if (_previewTags.isNotEmpty) ...[
                const SizedBox(height: 16),
                Row(
                  children: [
                    const Text(
                      'Загруженные теги:',
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),
                    const Spacer(),
                    TextButton(
                      onPressed: () {
                        setState(() => _showTags = !_showTags);
                      },
                      child: Text(_showTags ? 'Скрыть' : 'Показать'),
                    ),
                  ],
                ),
                if (_showTags)
                  Container(
                    constraints: const BoxConstraints(maxHeight: 300),
                    child: ListView(
                      shrinkWrap: true,
                      children: _previewTags.entries.map((e) {
                        final info = e.value;
                        return ListTile(
                          dense: true,
                          title: Text(e.key),
                          subtitle: Text(
                            'reg: ${info.reg} | type: ${info.type} | '
                            'log: ${info.log} | ${info.comment}',
                          ),
                          trailing: info.log
                              ? const Icon(
                                  Icons.archive,
                                  color: Colors.green,
                                  size: 16,
                                )
                              : null,
                        );
                      }).toList(),
                    ),
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
