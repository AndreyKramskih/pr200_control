// lib/screens/main_menu_screen.dart
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../models/config_model.dart';
import '../providers/theme_provider.dart';
import '../services/modbus_service.dart';
import '../services/modbus_rtu_service.dart';
import '../services/owen_cloud_service.dart';
import '../screens/load_config_screen.dart';
import '../screens/log_screen.dart';
import '../screens/trends_screen.dart';
import '../services/report_service.dart';
import '../services/pin_service.dart';
import '../screens/pin_screen.dart';
import '../screens/config_list_screen.dart';
import '../main.dart';
import '../services/connection_status.dart';
import '../services/modbus_manager.dart';
import '../screens/history_screen.dart';
import '../services/logger_service.dart';
import 'materials_screen.dart';
import '../services/alarm_monitor.dart';
import '../services/http_modbus_service.dart';

class MainMenuScreen extends StatefulWidget {
  const MainMenuScreen({super.key});

  @override
  State<MainMenuScreen> createState() => _MainMenuScreenState();
}

class _MainMenuScreenState extends State<MainMenuScreen> {
  @override
  void initState() {
    super.initState();
    // Слушатели и первый вызов _checkConnection — в didChangeDependencies
  }

  @override
  void dispose() {
    super.dispose();
  }

  Future<void> _createReport(BuildContext context) async {
    try {
      final config = Provider.of<ConfigModel>(context, listen: false);
      final modbusManager = ModbusManager(context);

      if (!modbusManager.connected) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          const SnackBar(
            content: Text('❌ Нет подключения к устройству'),
            backgroundColor: Colors.red,
          ),
        );
        return;
      }

      final navigator = Navigator.of(context);
      showDialog(
        context: context,
        barrierDismissible: false,
        builder: (context) => const Center(
          child: Card(
            child: Padding(
              padding: EdgeInsets.all(24.0),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  CircularProgressIndicator(),
                  SizedBox(height: 16),
                  Text('Сбор данных...'),
                ],
              ),
            ),
          ),
        ),
      );

      final systemData = <String, Map<String, dynamic>>{};
      final systemNames = <String, String>{};
      final messenger = ScaffoldMessenger.maybeOf(context);

      LoggerService().log('📊 Начинаем сбор данных...');
      LoggerService().log('📋 Систем в конфиге: ${config.systems.length}');

      for (var entry in config.systems.entries) {
        final systemId = entry.key;
        final system = entry.value;
        final data = <String, dynamic>{};
        systemNames[systemId] = system.name;

        LoggerService().log('📁 Система: $systemId (${system.name})');

        for (var submenuEntry in system.submenus.entries) {
          final submenu = submenuEntry.value;

          if (submenu.items != null) {
            for (var item in submenu.items!) {
              try {
                dynamic value;
                value = await modbusManager.readParameterValue(item);
                data[item.name] = {
                  'value': value ?? '--',
                  'unit': item.unit ?? '',
                  'bit': item.bit,
                  'states': item.states,
                };
                LoggerService().log(
                  '  ✅ ${item.name} = $value',
                  level: LogLevel.debug,
                );
              } catch (e) {
                LoggerService().log(
                  '  ❌ Ошибка чтения ${item.name}: $e',
                  level: LogLevel.warning,
                );
                data[item.name] = {
                  'value': 'Ошибка',
                  'unit': item.unit ?? '',
                  'bit': item.bit,
                  'states': item.states,
                };
              }
            }
          }

          if (submenu.groups != null) {
            for (var group in submenu.groups!) {
              for (var item in group.items) {
                try {
                  dynamic value;
                  value = await modbusManager.readParameterValue(item);
                  data[item.name] = {
                    'value': value ?? '--',
                    'unit': item.unit ?? '',
                    'bit': item.bit,
                    'states': item.states,
                  };
                  LoggerService().log(
                    '  ✅ ${item.name} = $value',
                    level: LogLevel.debug,
                  );
                } catch (e) {
                  LoggerService().log(
                    '  ❌ Ошибка чтения ${item.name}: $e',
                    level: LogLevel.warning,
                  );
                  data[item.name] = {
                    'value': 'Ошибка',
                    'unit': item.unit ?? '',
                    'bit': item.bit,
                    'states': item.states,
                  };
                }
              }
            }
          }
        }

        systemData[systemId] = data;
        LoggerService().log('✅ Система $systemId: ${data.length} параметров');
      }

      if (!mounted) return;
      navigator.pop();
      LoggerService().log('📊 Всего систем с данными: ${systemData.length}');

      if (systemData.isEmpty) {
        messenger?.showSnackBar(
          const SnackBar(
            content: Text('⚠️ Нет данных для отчета'),
            backgroundColor: Colors.orange,
          ),
        );
        return;
      }

      final reportService = ReportService();
      await reportService.generateAndShareReport(
        projectName: config.projectName,
        ip: config.modbusServer.ip,
        port: config.modbusServer.port,
        slaveId: config.modbusServer.slaveId,
        systemData: systemData,
        systemNames: systemNames,
        reportTime: DateTime.now(),
      );
    } catch (e) {
      final messenger = ScaffoldMessenger.maybeOf(context);
      if (mounted) {
        Navigator.of(context).pop();
      }

      messenger?.showSnackBar(
        SnackBar(
          content: Text('❌ Ошибка создания отчета: $e'),
          backgroundColor: Colors.red,
        ),
      );
      LoggerService().log(
        '❌ Ошибка создания отчета: $e',
        level: LogLevel.error,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final config = Provider.of<ConfigModel>(context);
    final alarmMonitor = Provider.of<AlarmMonitor>(context);
    final themeProvider = Provider.of<ThemeProvider>(context);

    // ✅ watch — автоматически перерисовывает экран при любом изменении сервисов
    final modbus = context.watch<ModbusService>();
    final rtuService = context.watch<ModbusRtuService>();
    final cloudService = context.watch<OwenCloudService>();
    final httpService = context.watch<HttpModbusService>();

    // Статус вычисляется напрямую, каждый билд
    final bool isCloud = cloudService.connected;
    final bool isHttp = !isCloud && httpService.connected;
    final bool isRtu = !isCloud && !isHttp && rtuService.connected;
    final bool isTcp = !isCloud && !isHttp && !isRtu && modbus.connected;
    final bool isConnected = isCloud || isHttp || isRtu || isTcp;

    final ActiveChannel channel = isCloud
        ? ActiveChannel.cloud
        : isHttp
        ? ActiveChannel.http
        : isRtu
        ? ActiveChannel.rtu
        : isTcp
        ? ActiveChannel.tcp
        : ActiveChannel.none;

    // Текст и иконка статуса
    final String statusText = isCloud
        ? 'Подключено (Cloud)'
        : isHttp
        ? 'Подключено (HTTP)'
        : isRtu
        ? 'Подключено (USB)'
        : isTcp
        ? 'Подключено (WiFi)'
        : 'Не подключено';
    final Color statusColor = isConnected ? Colors.green : Colors.red;
    final String connectionInfo = isCloud
        ? 'ID ${config.cloudConfig?.deviceId ?? "?"}'
        : isHttp
        ? '${httpService.cabinetId} @ ${httpService.baseUrl}'
        : isRtu
        ? rtuService.portName
        : isTcp
        ? '${modbus.ip}:${modbus.port}'
        : '';
    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: false,
        //title: const Text('PR200'),
        backgroundColor: Colors.blue[800],
        foregroundColor: Colors.white,
        elevation: 4,
        actions: [
          // Кнопка "О приложении"
          IconButton(
            icon: const Icon(Icons.info_outline),
            tooltip: 'О приложении',
            onPressed: () => _showAboutDialog(context),
          ),
          // Колокольчик аварий
          IconButton(
            icon: Stack(
              clipBehavior: Clip.none,
              children: [
                const Icon(Icons.notifications_outlined),
                if (alarmMonitor.hasAnyAlarm)
                  Positioned(
                    right: -4,
                    top: -4,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5,
                        vertical: 1,
                      ),
                      decoration: const BoxDecoration(
                        color: Colors.red,
                        shape: BoxShape.circle,
                      ),
                      constraints: const BoxConstraints(
                        minWidth: 18,
                        minHeight: 18,
                      ),
                      child: Text(
                        '${alarmMonitor.totalCount}',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 10,
                          fontWeight: FontWeight.bold,
                        ),
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ),
              ],
            ),
            onPressed: () => _showAllAlarmsDialog(context),
            tooltip: 'Активные аварии',
          ),
          // Версия (долгое нажатие → Логи)
          GestureDetector(
            onLongPress: () {
              Navigator.push(
                context,
                MaterialPageRoute(builder: (context) => const LogScreen()),
              );
            },
            child: Container(
              margin: const EdgeInsets.only(right: 8),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(12),
              ),
              child: const Text(
                'v1.0.15',
                style: TextStyle(
                  color: Colors.white70,
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ),
          // Тема
          IconButton(
            icon: Icon(
              themeProvider.isDarkMode ? Icons.light_mode : Icons.dark_mode,
            ),
            onPressed: themeProvider.toggleTheme,
            tooltip: themeProvider.isDarkMode ? 'Светлая тема' : 'Темная тема',
          ),
          // Загрузка конфигурации
          IconButton(
            icon: const Icon(Icons.cloud_download),
            onPressed: () async {
              final messenger = ScaffoldMessenger.maybeOf(context);
              final result = await Navigator.push<ConfigModel>(
                context,
                MaterialPageRoute(
                  builder: (context) => const LoadConfigScreen(),
                ),
              );
              if (!mounted || result == null) return;

              final myApp = context.findAncestorStateOfType<MyAppState>();
              myApp?.updateConfig(result);
              messenger?.showSnackBar(
                SnackBar(
                  content: Text(
                    '✅ Конфигурация "${result.projectName}" загружена',
                  ),
                  backgroundColor: Colors.green,
                ),
              );
            },
            tooltip: 'Загрузить конфигурацию',
          ),
          // Список конфигураций
          IconButton(
            icon: const Icon(Icons.folder_open),
            onPressed: () async {
              final messenger = ScaffoldMessenger.maybeOf(context);
              final result = await Navigator.push<ConfigModel>(
                context,
                MaterialPageRoute(
                  builder: (context) => ConfigListScreen(
                    onConfigSelected: (config) {
                      Navigator.pop(context, config);
                    },
                  ),
                ),
              );
              if (!mounted || result == null) return;

              final myApp = context.findAncestorStateOfType<MyAppState>();
              myApp?.updateConfig(result);
              messenger?.showSnackBar(
                SnackBar(
                  content: Text(
                    '✅ Конфигурация "${result.projectName}" загружена',
                  ),
                  backgroundColor: Colors.green,
                ),
              );
            },
            tooltip: 'Список конфигураций',
          ),
          // Подключение
          IconButton(
            icon: const Icon(Icons.settings_ethernet),
            onPressed: () {
              Navigator.pushNamed(context, '/connection');
            },
            tooltip: 'Подключение',
          ),
          // // Обновить статус
          // IconButton(
          //   icon: const Icon(Icons.refresh),
          //   onPressed: () {
          //     _checkConnection();
          //     ScaffoldMessenger.of(context).showSnackBar(
          //       const SnackBar(
          //         content: Text('Статус обновлен'),
          //         duration: Duration(seconds: 1),
          //       ),
          //     );
          //   },
          //   tooltip: 'Обновить статус',
          // ),
        ],
      ),
      body: Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: themeProvider.isDarkMode
                ? [Colors.grey[900]!, Colors.grey[800]!]
                : [Colors.grey[50]!, Colors.grey[200]!],
          ),
        ),
        child: Column(
          children: [
            Container(
              padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 16),
              color: themeProvider.isDarkMode
                  ? Colors.grey[850]
                  : Colors.grey[100],
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Row(
                      children: [
                        // Иконка канала — только ОДНА
                        Icon(channel.icon, color: channel.color, size: 18),
                        const SizedBox(width: 8),
                        Container(
                          width: 10,
                          height: 10,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: statusColor,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            statusText,
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              color: statusColor,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (connectionInfo.isNotEmpty) ...[
                          const SizedBox(width: 4),
                          Flexible(
                            child: Text(
                              '($connectionInfo)',
                              style: TextStyle(
                                fontSize: 12,
                                color: themeProvider.isDarkMode
                                    ? Colors.grey[400]
                                    : Colors.grey,
                              ),
                              overflow: TextOverflow.ellipsis,
                              maxLines: 1,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  Row(
                    children: [
                      if (!isConnected)
                        Tooltip(
                          message: isCloud
                              ? cloudService.lastError
                              : isRtu
                              ? rtuService.lastError
                              : modbus.lastError,
                          child: const Icon(
                            Icons.error_outline,
                            color: Colors.orange,
                            size: 20,
                          ),
                        ),
                      IconButton(
                        icon: const Icon(Icons.bug_report, size: 20),
                        onPressed: () => _showDebugInfo(context),
                        tooltip: 'Отладка',
                      ),
                    ],
                  ),
                ],
              ),
            ),
            // Заголовок
            Container(
              padding: const EdgeInsets.symmetric(vertical: 20),
              child: Text(
                'Выберите систему управления',
                style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.bold,
                  color: themeProvider.isDarkMode
                      ? Colors.white
                      : Colors.black87,
                ),
              ),
            ),
            // Список систем
            Expanded(
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  ...config.systems.entries.map((entry) {
                    final systemId = entry.key;
                    final alarmCount = alarmMonitor.alarmsFor(systemId).length;
                    final hasAlarm = alarmCount > 0;

                    return Card(
                      elevation: 4,
                      margin: const EdgeInsets.only(bottom: 12),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                        side: hasAlarm
                            ? const BorderSide(color: Colors.red, width: 2)
                            : BorderSide.none,
                      ),
                      child: ListTile(
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 12,
                        ),
                        leading: Text(
                          entry.value.icon,
                          style: const TextStyle(fontSize: 32),
                        ),
                        title: Text(
                          entry.value.name,
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w600,
                            color: themeProvider.isDarkMode
                                ? Colors.white
                                : Colors.black87,
                          ),
                        ),
                        subtitle: Row(
                          children: [
                            Flexible(
                              child: Text(
                                '${entry.value.submenus.length} подменю',
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12,
                                  color: themeProvider.isDarkMode
                                      ? Colors.grey[400]
                                      : Colors.grey,
                                ),
                              ),
                            ),
                            if (hasAlarm) ...[
                              const SizedBox(width: 6),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 1,
                                ),
                                decoration: BoxDecoration(
                                  color: Colors.red,
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    const Icon(
                                      Icons.warning_amber_rounded,
                                      color: Colors.white,
                                      size: 10,
                                    ),
                                    const SizedBox(width: 2),
                                    Text(
                                      '$alarmCount',
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 10,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ],
                        ),
                        onTap: () {
                          Navigator.pushNamed(
                            context,
                            '/system',
                            arguments: systemId,
                          );
                        },
                      ),
                    );
                  }),
                  // Кнопка подключения
                  Card(
                    elevation: 4,
                    margin: const EdgeInsets.only(bottom: 12),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: ListTile(
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 20,
                        vertical: 12,
                      ),
                      leading: Text(
                        config.connection.icon,
                        style: const TextStyle(fontSize: 32),
                      ),
                      title: Text(
                        config.connection.name,
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w600,
                          color: themeProvider.isDarkMode
                              ? Colors.white
                              : Colors.black87,
                        ),
                      ),
                      subtitle: Text(
                        isCloud
                            ? 'Подключено через Owen Cloud'
                            : isHttp
                            ? 'Подключено через HTTP-сервер'
                            : isRtu
                            ? 'Подключено по USB'
                            : isTcp
                            ? 'Подключено по TCP'
                            : 'Требуется подключение',
                        style: TextStyle(
                          fontSize: 12,
                          color: isConnected ? Colors.green : Colors.orange,
                        ),
                      ),
                      trailing: Icon(
                        Icons.arrow_forward_ios,
                        color: themeProvider.isDarkMode
                            ? Colors.grey[400]
                            : Colors.grey,
                      ),
                      onTap: () {
                        Navigator.pushNamed(context, '/connection');
                      },
                    ),
                  ),
                  // Кнопка "Настройки PIN-кода"
                  Card(
                    elevation: 4,
                    margin: const EdgeInsets.only(bottom: 12),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: ListTile(
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 20,
                        vertical: 12,
                      ),
                      leading: const Text('🔐', style: TextStyle(fontSize: 32)),
                      title: Text(
                        'Настройки PIN-кода',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w600,
                          color: themeProvider.isDarkMode
                              ? Colors.white
                              : Colors.black87,
                        ),
                      ),
                      subtitle: const Text(
                        'Установить или отключить PIN-код',
                        style: TextStyle(fontSize: 12, color: Colors.grey),
                      ),
                      trailing: Icon(
                        Icons.arrow_forward_ios,
                        color: themeProvider.isDarkMode
                            ? Colors.grey[400]
                            : Colors.grey,
                      ),
                      onTap: () async {
                        final pinService = PinService();
                        final messenger = ScaffoldMessenger.maybeOf(context);
                        final isSet = await pinService.isPinSet();

                        if (!mounted) return;

                        if (isSet) {
                          // Если PIN установлен - предлагаем удалить
                          final confirm = await showDialog<bool>(
                            context: context,
                            builder: (context) => AlertDialog(
                              title: const Text('Удалить PIN-код?'),
                              content: const Text(
                                'Вы уверены, что хотите отключить PIN-код?',
                              ),
                              actions: [
                                TextButton(
                                  onPressed: () =>
                                      Navigator.pop(context, false),
                                  child: const Text('Отмена'),
                                ),
                                TextButton(
                                  onPressed: () => Navigator.pop(context, true),
                                  child: const Text(
                                    'Удалить',
                                    style: TextStyle(color: Colors.red),
                                  ),
                                ),
                              ],
                            ),
                          );

                          if (!mounted) return;

                          if (confirm == true) {
                            await pinService.removePin();
                            if (!mounted) return;
                            messenger?.showSnackBar(
                              const SnackBar(
                                content: Text('🔓 PIN-код удален'),
                                backgroundColor: Colors.green,
                              ),
                            );
                          }
                        } else {
                          // Если PIN не установлен - переходим к установке
                          if (!mounted) return;
                          final navigator = Navigator.of(context);
                          await navigator.push(
                            MaterialPageRoute(
                              builder: (context) => PinScreen(
                                onSuccess: () {
                                  if (!Navigator.of(context).mounted) return;
                                  Navigator.of(context).pop();
                                  ScaffoldMessenger.maybeOf(
                                    context,
                                  )?.showSnackBar(
                                    const SnackBar(
                                      content: Text('🔐 PIN-код установлен'),
                                      backgroundColor: Colors.green,
                                    ),
                                  );
                                },
                                isSettingPin: true,
                              ),
                            ),
                          );
                        }
                      },
                    ),
                  ),
                  // Кнопка "Создать отчет"
                  Card(
                    elevation: 4,
                    margin: const EdgeInsets.only(bottom: 12),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: ListTile(
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 20,
                        vertical: 12,
                      ),
                      leading: const Text('📄', style: TextStyle(fontSize: 32)),
                      title: Text(
                        'Создать отчет',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w600,
                          color: themeProvider.isDarkMode
                              ? Colors.white
                              : Colors.black87,
                        ),
                      ),
                      subtitle: Text(
                        isConnected ? 'Экспорт в PDF' : 'Требуется подключение',
                        style: TextStyle(
                          fontSize: 12,
                          color: isConnected ? Colors.green : Colors.orange,
                        ),
                      ),
                      trailing: Icon(
                        Icons.picture_as_pdf,
                        color: themeProvider.isDarkMode
                            ? Colors.grey[400]
                            : Colors.red,
                      ),
                      onTap: isConnected ? () => _createReport(context) : null,
                    ),
                  ),
                  // Кнопка "Тренды"
                  Card(
                    elevation: 4,
                    margin: const EdgeInsets.only(bottom: 12),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: ListTile(
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 20,
                        vertical: 12,
                      ),
                      leading: const Text('📊', style: TextStyle(fontSize: 32)),
                      title: Text(
                        'Тренды',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w600,
                          color: themeProvider.isDarkMode
                              ? Colors.white
                              : Colors.black87,
                        ),
                      ),
                      subtitle: Text(
                        isConnected
                            ? 'Графики датчиков'
                            : 'Требуется подключение',
                        style: TextStyle(
                          fontSize: 12,
                          color: isConnected ? Colors.green : Colors.orange,
                        ),
                      ),
                      trailing: Icon(
                        Icons.show_chart,
                        color: themeProvider.isDarkMode
                            ? Colors.grey[400]
                            : Colors.purple,
                      ),
                      onTap: isConnected
                          ? () {
                              Navigator.push(
                                context,
                                MaterialPageRoute(
                                  builder: (context) => const TrendsScreen(),
                                ),
                              );
                            }
                          : null,
                    ),
                  ),
                  Card(
                    elevation: 4,
                    margin: const EdgeInsets.only(bottom: 12),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: ListTile(
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 20,
                        vertical: 12,
                      ),
                      leading: const Text('📜', style: TextStyle(fontSize: 32)),
                      title: Text(
                        'История',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w600,
                          color: themeProvider.isDarkMode
                              ? Colors.white
                              : Colors.black87,
                        ),
                      ),
                      subtitle: Text(
                        isCloud
                            ? 'Таблица из Owen Cloud'
                            : isHttp
                            ? 'Таблица из HTTP-сервера'
                            : 'Доступно в Cloud или HTTP',
                        style: TextStyle(
                          fontSize: 12,
                          color: (isCloud || isHttp)
                              ? Colors.green
                              : Colors.orange,
                        ),
                      ),
                      trailing: Icon(
                        Icons.table_chart,
                        color: themeProvider.isDarkMode
                            ? Colors.grey[400]
                            : Colors.teal,
                      ),
                      onTap: (isCloud || isHttp)
                          ? () {
                              Navigator.push(
                                context,
                                MaterialPageRoute(
                                  builder: (_) => const HistoryScreen(),
                                ),
                              );
                            }
                          : null,
                    ),
                  ),
                  // Кнопка "Документы проекта"
                  Card(
                    elevation: 4,
                    margin: const EdgeInsets.only(bottom: 12),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: ListTile(
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 20,
                        vertical: 12,
                      ),
                      leading: const Text('📁', style: TextStyle(fontSize: 32)),
                      title: Text(
                        'Документы проекта',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w600,
                          color: themeProvider.isDarkMode
                              ? Colors.white
                              : Colors.black87,
                        ),
                      ),
                      subtitle: Text(
                        config.materialsPath != null &&
                                config.materialsPath!.isNotEmpty
                            ? 'Схемы, спецификации, инструкции'
                            : 'Папка не выбрана',
                        style: TextStyle(
                          fontSize: 12,
                          color:
                              config.materialsPath != null &&
                                  config.materialsPath!.isNotEmpty
                              ? Colors.green
                              : Colors.orange,
                        ),
                      ),
                      trailing: Icon(
                        Icons.folder_open,
                        color: themeProvider.isDarkMode
                            ? Colors.grey[400]
                            : Colors.amber[700],
                      ),
                      onTap: () async {
                        await Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => const MaterialsScreen(),
                          ),
                        );
                        // ✅ После возврата принудительно обновляем экран
                        if (mounted) setState(() {});
                      },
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

  void _showAboutDialog(BuildContext context) {
    final themeProvider = Provider.of<ThemeProvider>(context, listen: false);
    final config = Provider.of<ConfigModel>(context, listen: false);

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
        backgroundColor: themeProvider.isDarkMode
            ? Colors.grey[850]
            : Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        contentPadding: const EdgeInsets.fromLTRB(20, 24, 20, 8),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Иконка приложения
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: Colors.blue[800]!.withValues(alpha: 0.12),
                shape: BoxShape.circle,
              ),
              child: Icon(
                Icons.developer_board,
                size: 40,
                color: Colors.blue[800],
              ),
            ),
            const SizedBox(height: 16),
            // Название
            Text(
              'PR200 Control',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.bold,
                color: themeProvider.isDarkMode
                    ? Colors.white
                    : Colors.blue[900],
                letterSpacing: 0.3,
              ),
            ),
            const SizedBox(height: 6),
            // Подпись
            Text(
              'Мониторинг и управление ПР200',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13,
                color: themeProvider.isDarkMode
                    ? Colors.grey[400]
                    : Colors.grey[600],
              ),
            ),
            const SizedBox(height: 20),
            const Divider(height: 1),
            const SizedBox(height: 12),
            // Версия
            _buildAboutRow('Версия', 'v1.0.15', themeProvider.isDarkMode),
            // Проект (если имя задано)
            if (config.projectName.isNotEmpty)
              _buildAboutRow(
                'Проект',
                config.projectName,
                themeProvider.isDarkMode,
              ),
            // Канал связи
            _buildAboutRow(
              'Канал связи',
              config.connectionType == 'cloud'
                  ? 'Owen Cloud'
                  : config.connectionType == 'http'
                  ? 'HTTP-сервер (${config.httpConfig?.cabinetId ?? "?"})'
                  : config.connectionType == 'rtu'
                  ? 'USB (RTU)'
                  : 'TCP/IP',
              themeProvider.isDarkMode,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Закрыть'),
          ),
        ],
      ),
    );
  }

  Widget _buildAboutRow(String label, String value, bool isDark) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 100,
            child: Text(
              label,
              style: TextStyle(
                fontWeight: FontWeight.w500,
                color: isDark ? Colors.grey[400] : Colors.grey[600],
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.right,
              style: TextStyle(
                fontWeight: FontWeight.w600,
                color: isDark ? Colors.white : Colors.black87,
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _showAllAlarmsDialog(BuildContext context) {
    final alarmMonitor = Provider.of<AlarmMonitor>(context, listen: false);
    final config = Provider.of<ConfigModel>(context, listen: false);
    final isDark = Theme.of(context).brightness == Brightness.dark;

    showDialog(
      context: context,
      builder: (ctx) {
        final systemsWithAlarms = config.systems.entries
            .where((e) => alarmMonitor.systemHasAlarm(e.key))
            .toList();

        return AlertDialog(
          insetPadding: const EdgeInsets.symmetric(
            horizontal: 16,
            vertical: 24,
          ),
          title: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Icon(
                Icons.warning_amber_rounded,
                color: Colors.red,
                size: 18,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  systemsWithAlarms.isEmpty
                      ? 'Аварий нет'
                      : 'Активные аварии (${alarmMonitor.totalCount})',
                  style: const TextStyle(color: Colors.red, fontSize: 13),
                  softWrap: true,
                  overflow: TextOverflow.visible,
                ),
              ),
            ],
          ),
          content: SizedBox(
            width: double.maxFinite,
            child: systemsWithAlarms.isEmpty
                ? const Padding(
                    padding: EdgeInsets.symmetric(vertical: 16),
                    child: Text(
                      'Все системы работают нормально.',
                      style: TextStyle(color: Colors.grey),
                    ),
                  )
                : ListView(
                    shrinkWrap: true,
                    children: systemsWithAlarms.map((entry) {
                      final systemId = entry.key;
                      final system = entry.value;
                      final alarms = alarmMonitor.alarmsFor(systemId);

                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const SizedBox(height: 8),
                          InkWell(
                            onTap: () {
                              Navigator.pop(ctx);
                              Navigator.pushNamed(
                                context,
                                '/system',
                                arguments: systemId,
                              );
                            },
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 6),
                              child: Row(
                                children: [
                                  Text(
                                    system.icon,
                                    style: const TextStyle(fontSize: 20),
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      '${system.name} (${alarms.length})',
                                      style: const TextStyle(
                                        fontWeight: FontWeight.bold,
                                        fontSize: 14,
                                      ),
                                    ),
                                  ),
                                  Icon(
                                    Icons.arrow_forward_ios,
                                    size: 14,
                                    color: isDark
                                        ? Colors.grey[400]
                                        : Colors.grey,
                                  ),
                                ],
                              ),
                            ),
                          ),
                          ...alarms.map(
                            (alarm) => Padding(
                              padding: const EdgeInsets.only(
                                left: 28,
                                top: 2,
                                bottom: 2,
                                right: 4,
                              ),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Text(
                                    '• ',
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: Colors.red,
                                    ),
                                  ),
                                  Expanded(
                                    child: Text(
                                      alarm.name,
                                      style: const TextStyle(
                                        fontSize: 12,
                                        color: Colors.red,
                                      ),
                                      softWrap: true,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      );
                    }).toList(),
                  ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Закрыть'),
            ),
          ],
        );
      },
    );
  }

  void _showDebugInfo(BuildContext context) {
    final modbus = Provider.of<ModbusService>(context, listen: false);
    final rtuService = Provider.of<ModbusRtuService>(context, listen: false);
    final cloud = Provider.of<OwenCloudService>(context, listen: false);
    final http = Provider.of<HttpModbusService>(context, listen: false);
    final config = Provider.of<ConfigModel>(context, listen: false);
    final themeProvider = Provider.of<ThemeProvider>(context, listen: false);
    final channel = ModbusManager(context).activeChannel;
    final isCloud = channel == ActiveChannel.cloud;
    final isHttp = channel == ActiveChannel.http;
    final isRtu = channel == ActiveChannel.rtu;

    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Отладочная информация'),
        backgroundColor: themeProvider.isDarkMode
            ? Colors.grey[800]
            : Colors.white,
        content: SizedBox(
          width: double.maxFinite,
          child: SingleChildScrollView(
            // <--- ДОБАВЛЕНА ПРОКРУТКА
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _buildDebugRow(
                  'Активный канал',
                  ModbusManager(context).activeChannel.label,
                ),
                _buildDebugRow(
                  'Статус',
                  isRtu
                      ? (rtuService.connected ? 'Подключено' : 'Не подключено')
                      : isHttp
                      ? (http.connected ? 'Подключено' : 'Не подключено')
                      : (modbus.connected ? 'Подключено' : 'Не подключено'),
                ),
                const Divider(),
                if (isCloud) ...[
                  _buildDebugRow(
                    'Owen Cloud',
                    cloud.connected ? 'Подключено' : 'Отключено',
                  ),
                  _buildDebugRow(
                    'Device ID',
                    cloud.deviceId?.toString() ?? '—',
                  ),
                  _buildDebugRow(
                    'Параметров в кэше',
                    cloud.paramIdCache.length.toString(),
                  ),
                  _buildDebugRow(
                    'Токен',
                    cloud.token != null
                        ? '${cloud.token!.substring(0, 8)}...'
                        : '—',
                  ),
                ] else if (isHttp) ...[
                  _buildDebugRow(
                    'HTTP',
                    http.connected ? 'Подключено' : 'Отключено',
                  ),
                  _buildDebugRow('Base URL', http.baseUrl),
                  _buildDebugRow('Шкаф', http.cabinetId),
                  _buildDebugRow(
                    'Online',
                    http.isCabinetOnline ? '✅ да' : '❌ нет',
                  ),
                  _buildDebugRow(
                    'Тегов в карте',
                    http.tagMap.length.toString(),
                  ),
                  _buildDebugRow(
                    'В архиве (log:true)',
                    http.archiveTags.length.toString(),
                  ),
                  _buildDebugRow(
                    'Последний ts',
                    http.lastServerTs?.toIso8601String() ?? '—',
                  ),
                ] else if (isRtu) ...[
                  _buildDebugRow('Порт', rtuService.portName),
                  _buildDebugRow('Скорость', '${rtuService.baudRate} bps'),
                  _buildDebugRow('Slave ID', rtuService.slaveId.toString()),
                ] else ...[
                  _buildDebugRow('IP', config.modbusServer.ip),
                  _buildDebugRow('Порт', config.modbusServer.port.toString()),
                  _buildDebugRow(
                    'Slave ID',
                    config.modbusServer.slaveId.toString(),
                  ),
                ],
                _buildDebugRow('Таймаут', '${config.modbusServer.timeout}с'),
                const Divider(),
                _buildDebugRow('Систем', config.systems.length.toString()),
                _buildDebugRow(
                  'Последняя ошибка',
                  isHttp
                      ? (http.lastError.isNotEmpty ? http.lastError : 'Нет')
                      : isRtu
                      ? (rtuService.lastError.isNotEmpty
                            ? rtuService.lastError
                            : 'Нет')
                      : (modbus.lastError.isNotEmpty
                            ? modbus.lastError
                            : 'Нет'),
                ),
                const Divider(),
                _buildDebugRow(
                  'Размер кеша',
                  isHttp
                      ? http.registerCache.length.toString()
                      : isRtu
                      ? rtuService.registerCache.length.toString()
                      : modbus.registerCache.length.toString(),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Закрыть'),
          ),
        ],
      ),
    );
  }

  Widget _buildDebugRow(String label, String value) {
    final themeProvider = Provider.of<ThemeProvider>(context, listen: false);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 100,
            child: Text(
              label,
              style: TextStyle(
                fontWeight: FontWeight.w500,
                color: themeProvider.isDarkMode
                    ? Colors.grey[400]
                    : Colors.grey,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: TextStyle(
                fontWeight: FontWeight.w500,
                color: themeProvider.isDarkMode ? Colors.white : Colors.black87,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
