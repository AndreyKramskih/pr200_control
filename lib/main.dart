// lib/main.dart
import 'package:flutter/material.dart';
import 'dart:async';
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:provider/provider.dart';
import 'models/config_model.dart';
import 'models/http_config.dart';
import 'providers/theme_provider.dart';
import 'services/modbus_service.dart';
import 'services/modbus_rtu_service.dart';
import 'services/config_service.dart';
import 'services/config_manager.dart';
import 'services/pin_service.dart';
import 'screens/main_menu_screen.dart';
import 'screens/system_screen.dart';
import 'screens/connection_screen.dart';
import 'screens/submenu_screens.dart';
import 'screens/load_config_screen.dart';
import 'screens/pin_screen.dart';
import 'services/logger_service.dart';
import 'services/owen_cloud_service.dart';
import 'services/http_modbus_service.dart';
import 'services/alarm_monitor.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import 'services/app_version_service.dart';
import 'package:package_info_plus/package_info_plus.dart';

void main() {
  runZonedGuarded(
    () {
      WidgetsFlutterBinding.ensureInitialized();

      FlutterError.onError = (FlutterErrorDetails details) {
        FlutterError.dumpErrorToConsole(details);
        LoggerService().log(
          '🔥 Flutter ошибка: ${details.exception}',
          level: LogLevel.error,
        );
        if (kDebugMode) {
          // В debug режиме ошибка уже показана
        }
      };

      ui.PlatformDispatcher.instance.onError = (error, stack) {
        LoggerService().log(
          '🔥 Platform ошибка: $error\nСтек: $stack',
          level: LogLevel.error,
        );
        return true;
      };

      runApp(const MyApp());
    },
    (error, stack) {
      LoggerService().log(
        '🔥 Необработанная ошибка: $error\nСтек: $stack',
        level: LogLevel.error,
      );
    },
  );
}

// ✅ Глобальный метод перезапуска
void restartApp() {
  runApp(const MyApp());
}

class MyApp extends StatefulWidget {
  const MyApp({super.key});

  @override
  State<MyApp> createState() => MyAppState();
}

class MyAppState extends State<MyApp> {
  final GlobalKey<NavigatorState> _navigatorKey = GlobalKey<NavigatorState>();
  ConfigModel? _config;
  late ModbusService _modbusService;
  late ModbusRtuService _modbusRtuService;
  final ThemeProvider _themeProvider = ThemeProvider();
  bool _isLoading = true;
  bool _isPinVerified = false;
  bool _isPinRequired = false;
  late OwenCloudService _cloudService;
  late HttpModbusService _httpService;

  // ✅ Метод для обновления конфигурации
  void updateConfig(ConfigModel newConfig) {
    setState(() {
      _config = newConfig;
    });
    // Сохраняем как config.json
    _saveActiveConfig();
  }

  @override
  void initState() {
    super.initState();
    _modbusService = ModbusService();
    _modbusRtuService = ModbusRtuService();
    _cloudService = OwenCloudService();
    _httpService = HttpModbusService();

    // Один вызов последовательной инициализации
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _initLoggerThenLoad();
    });
  }

  @override
  void dispose() {
    _httpService.dispose();
    LoggerService().dispose();
    super.dispose();
  }

  Future<void> _initLoggerThenLoad() async {
    // ✅ Сначала инициализируем логгер
    await _initLogger();

    // ✅ Потом загружаем конфиг и подключаемся
    await _checkPinAndLoad();
  }

  Future<void> _saveActiveConfig() async {
    try {
      final configService = ConfigService();
      await configService.saveConfig(_config!);
      LoggerService().log('✅ Конфигурация сохранена');
    } catch (e) {
      LoggerService().log(
        '❌ Ошибка сохранения конфигурации: $e',
        level: LogLevel.error,
      );
    }
  }

  Future<void> _initLogger() async {
    try {
      await LoggerService().init();
      LoggerService().log('🚀 Приложение запущено');
    } catch (e) {
      LoggerService().log('⚠️ Ошибка логгера: $e', level: LogLevel.warning);
    }
  }

  Future<void> _checkPinAndLoad() async {
    final pinService = PinService();
    final isSet = await pinService.isPinSet();

    setState(() {
      _isPinRequired = isSet;
      if (!isSet) {
        _isPinVerified = true;
      }
    });

    await _loadConfig();
  }

  Future<void> _loadConfig() async {
    final configService = ConfigService();

    try {
      LoggerService().log('📂 Загрузка конфигурации...');

      final activeConfigName = await ConfigManager.getActiveConfig();

      ConfigModel config;
      if (activeConfigName != null) {
        final loaded = await ConfigManager.loadConfig(activeConfigName);
        if (loaded != null) {
          config = loaded;
          LoggerService().log('✅ Загружен активный конфиг: $activeConfigName');
          await configService.saveConfig(config);
        } else {
          config = await configService.loadConfig();
          LoggerService().log(
            '⚠️ Активный конфиг не найден, загружен стандартный',
          );
          await ConfigManager.setActiveConfig('');
        }
      } else {
        config = await configService.loadConfig();
        LoggerService().log('✅ Загружен стандартный конфиг');
      }

      if (mounted) {
        setState(() {
          _config = config;
          _isLoading = false;
        });
      }

      // ✅ Проверка обновлений приложения — в фоне, не блокирует автоподключение
      // ignore: unawaited_futures
      _checkAppUpdate();

      // ✅ Автоподключение запускаем в фоне, чтобы не блокировать UI
      //    (иначе Owen Cloud с таймаутом 15с вешает главный поток → ANR)
      //Future.microtask(() => _autoConnect());
      await _autoConnect();
    } catch (e) {
      LoggerService().log(
        '❌ Ошибка загрузки конфига: $e',
        level: LogLevel.error,
      );
      if (mounted) {
        setState(() {
          _isLoading = false;
        });
      }
    }
  }

  Future<void> _autoConnect() async {
    if (_config == null) return;

    // ✅ Защита от повторного подключения
    if (_modbusService.connected ||
        _modbusRtuService.connected ||
        _cloudService.connected ||
        _httpService.connected) {
      LoggerService().log('ℹ️ Уже подключено, пропускаем автоподключение');
      return;
    }

    final config = _config!;

    if (config.connectionType == 'rtu') {
      await _autoConnectRtu(config);
    } else if (config.connectionType == 'cloud') {
      await _autoConnectCloud(config);
    } else if (config.connectionType == 'http') {
      await _autoConnectHttp(config);
    } else {
      await _autoConnectTcp(config);
    }
  }

  Future<void> _autoConnectRtu(ConfigModel config) async {
    try {
      final devices = await _modbusRtuService.getAvailableDevices();

      if (devices.isEmpty) {
        LoggerService().log('⚠️ USB устройство не найдено для RTU');
        return;
      }

      final savedPort = config.rtuConfig?.port;
      final device = savedPort == null || savedPort.isEmpty
          ? devices.first
          : devices.firstWhere(
              (device) => device.deviceName == savedPort,
              orElse: () => devices.first,
            );

      await _modbusRtuService.connect(
        port: device.deviceName,
        slaveId: config.modbusServer.slaveId,
        timeout: config.modbusServer.timeout,
        baudRate: config.rtuConfig?.baudRate ?? 115200,
      );
      LoggerService().log('✅ RTU автоподключение успешно');
    } catch (e) {
      LoggerService().log(
        '❌ Ошибка RTU автоподключения: $e',
        level: LogLevel.error,
      );
    }
  }

  Future<void> _autoConnectCloud(ConfigModel config) async {
    final cloud = config.cloudConfig;
    if (cloud == null || !cloud.hasCredentials) {
      LoggerService().log('⚠️ Owen Cloud: нет логина/пароля в конфиге');
      return;
    }

    try {
      final ok = await _cloudService.connect(
        login: cloud.login,
        password: cloud.password,
        deviceId: cloud.deviceId,
        writeGroupId: cloud.writeGroupId,
        cachedParamIds: cloud.paramIdCache,
      );
      if (ok) {
        LoggerService().log('✅ Owen Cloud автоподключение успешно');
        await _cloudService.refreshParamIds();
      } else {
        LoggerService().log(
          '❌ Owen Cloud автоподключение: ${_cloudService.lastError}',
          level: LogLevel.error,
        );
      }
    } catch (e) {
      LoggerService().log(
        '❌ Ошибка автоподключения Owen Cloud: $e',
        level: LogLevel.error,
      );
    }
  }

  Future<void> _autoConnectHttp(ConfigModel config) async {
    final http = config.httpConfig;
    if (http == null || !http.hasCredentials) {
      LoggerService().log('⚠️ HTTP: нет baseUrl/API-Key в конфиге');
      return;
    }

    try {
      final ok = await _httpService.connect(
        baseUrl: http.baseUrl,
        apiKey: http.apiKey,
        cabinetId: http.cabinetId.isEmpty ? null : http.cabinetId,
        isMaster: http.isMaster,
        cachedTagMap: http.tagMapCache,
      );
      if (ok) {
        // Обновляем кэш карты в конфиге — пригодится при следующем старте
        http.tagMapCache = Map<String, TagInfo>.from(_httpService.tagMap);
        http.cabinetId = _httpService.cabinetId;
        LoggerService().log('✅ HTTP автоподключение успешно');
      } else {
        LoggerService().log(
          '❌ HTTP автоподключение: ${_httpService.lastError}',
          level: LogLevel.error,
        );
      }
    } catch (e) {
      LoggerService().log(
        '❌ Ошибка автоподключения HTTP: $e',
        level: LogLevel.error,
      );
    }
  }

  Future<void> _autoConnectTcp(ConfigModel config) async {
    final ip = config.modbusServer.ip.trim();
    if (ip.isEmpty) {
      LoggerService().log(
        '⚠️ TCP: IP не задан, пропускаем автоподключение',
        level: LogLevel.warning,
      );
      return;
    }
    try {
      await _modbusService.connect(
        ip,
        port: config.modbusServer.port,
        slaveId: config.modbusServer.slaveId,
        timeout: config.modbusServer.timeout,
      );
      LoggerService().log('✅ TCP автоподключение успешно');
    } catch (e) {
      LoggerService().log(
        '❌ Ошибка TCP автоподключения: $e',
        level: LogLevel.error,
      );
    }
  }

  Future<void> _checkAppUpdate() async {
    final baseUrl =
        _config?.httpConfig?.baseUrl ?? AppVersionService.defaultBaseUrl;

    final info = await AppVersionService.checkForUpdate(baseUrl: baseUrl);
    if (info == null) return;

    // «Не спрашивать эту версию»
    final prefs = await SharedPreferences.getInstance();
    final skippedBuild = prefs.getInt('skipped_build') ?? -1;
    if (!info.mandatory && info.build == skippedBuild) {
      LoggerService().log(
        'ℹ️ Версия ${info.version}+${info.build} пропущена пользователем',
      );
      return;
    }

    if (!mounted) return;
    final ctx = _navigatorKey.currentContext;
    if (ctx == null) {
      LoggerService().log(
        '⚠️ Не удалось показать диалог обновления: нет контекста',
        level: LogLevel.warning,
      );
      return;
    }

    final pkg = await PackageInfo.fromPlatform();
    final currentBuild = int.tryParse(pkg.buildNumber) ?? 0;

    final result = await showDialog<String>(
      context: ctx,
      barrierDismissible: !info.mandatory,
      builder: (dialogCtx) => PopScope(
        canPop: !info.mandatory,
        child: AlertDialog(
          title: Text('Доступно обновление ${info.version}'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (info.notes.isNotEmpty) ...[
                Text(info.notes),
                const SizedBox(height: 8),
              ],
              Text(
                'Текущая версия: ${pkg.version}+$currentBuild → '
                'новая: ${info.version}+${info.build}',
                style: const TextStyle(fontSize: 12, color: Colors.grey),
              ),
              if (info.mandatory) ...[
                const SizedBox(height: 8),
                const Text(
                  'Это обновление обязательно для продолжения работы.',
                  style: TextStyle(color: Colors.red, fontSize: 12),
                ),
              ],
            ],
          ),
          actions: [
            if (!info.mandatory)
              TextButton(
                onPressed: () => Navigator.pop(dialogCtx, 'later'),
                child: const Text('Позже'),
              ),
            if (!info.mandatory)
              TextButton(
                onPressed: () => Navigator.pop(dialogCtx, 'skip'),
                child: const Text('Не спрашивать'),
              ),
            ElevatedButton(
              onPressed: () => Navigator.pop(dialogCtx, 'update'),
              child: const Text('Обновить'),
            ),
          ],
        ),
      ),
    );

    if (result == 'update') {
      final uri = Uri.tryParse(info.url);
      if (uri != null) {
        try {
          final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
          if (!ok) {
            LoggerService().log(
              '⚠️ Не удалось открыть URL обновления: ${info.url}',
              level: LogLevel.warning,
            );
          }
        } catch (e) {
          LoggerService().log(
            '⚠️ Ошибка launchUrl: $e',
            level: LogLevel.warning,
          );
        }
      }
    } else if (result == 'skip') {
      await prefs.setInt('skipped_build', info.build);
      LoggerService().log(
        'ℹ️ Версия ${info.version}+${info.build} помечена «не спрашивать»',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return const MaterialApp(
        home: Scaffold(body: Center(child: CircularProgressIndicator())),
      );
    }

    if (_isPinRequired && !_isPinVerified) {
      return MaterialApp(
        title: 'PR200 Управление',
        theme: _buildLightTheme(),
        darkTheme: _buildDarkTheme(),
        themeMode: _themeProvider.themeMode,
        debugShowCheckedModeBanner: false,
        home: PinScreen(
          onSuccess: () {
            setState(() {
              _isPinVerified = true;
            });
          },
        ),
      );
    }

    if (_config == null) {
      return MaterialApp(
        home: Scaffold(
          body: Center(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Icon(Icons.error, size: 64, color: Colors.red),
                const SizedBox(height: 16),
                const Text(
                  'Ошибка загрузки конфигурации',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w500),
                ),
                const SizedBox(height: 16),
                ElevatedButton(
                  onPressed: () {
                    _loadConfig();
                  },
                  child: const Text('Повторить'),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return MultiProvider(
      providers: [
        Provider<ConfigModel>.value(value: _config!),
        ChangeNotifierProvider<ModbusService>.value(value: _modbusService),
        ChangeNotifierProvider<ModbusRtuService>.value(
          value: _modbusRtuService,
        ),
        ChangeNotifierProvider<ThemeProvider>.value(value: _themeProvider),
        ChangeNotifierProvider<OwenCloudService>.value(value: _cloudService),
        ChangeNotifierProvider<HttpModbusService>.value(value: _httpService),
        ChangeNotifierProvider<AlarmMonitor>(
          create: (ctx) {
            final monitor = AlarmMonitor(ctx);
            // Запускаем опрос раз в 30 секунд.
            // (30 — компромисс: Cloud опрашивает ПЛК раз в 60 сек,
            // но и локальные RTU/TCP быстрее реагируют.)
            monitor.start(pollInterval: const Duration(seconds: 30));
            return monitor;
          },
        ),
      ],
      child: Consumer<ThemeProvider>(
        builder: (context, themeProvider, child) {
          return MaterialApp(
            title: 'PR200 Управление',
            theme: _buildLightTheme(),
            darkTheme: _buildDarkTheme(),
            themeMode: themeProvider.themeMode,
            debugShowCheckedModeBanner: false,
            navigatorKey: _navigatorKey,
            initialRoute: '/',
            routes: {
              '/': (context) => const MainMenuScreen(),
              '/connection': (context) => const ConnectionScreen(),
              '/load_config': (context) => const LoadConfigScreen(),
              '/system': (context) {
                final args =
                    ModalRoute.of(context)?.settings.arguments as String?;
                if (args == null) {
                  return const Scaffold(
                    body: Center(child: Text('Ошибка: ID системы не указан')),
                  );
                }
                return SystemScreen(systemId: args);
              },
              '/submenu': (context) {
                final args =
                    ModalRoute.of(context)?.settings.arguments
                        as Map<String, String>?;
                if (args == null ||
                    !args.containsKey('systemId') ||
                    !args.containsKey('submenuId')) {
                  return const Scaffold(
                    body: Center(child: Text('Ошибка: параметры не указаны')),
                  );
                }
                return SubmenuScreen(
                  systemId: args['systemId']!,
                  submenuId: args['submenuId']!,
                );
              },
            },
          );
        },
      ),
    );
  }

  ThemeData _buildLightTheme() {
    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.light,
      colorScheme: ColorScheme.fromSeed(
        seedColor: Colors.blue,
        brightness: Brightness.light,
      ),
      appBarTheme: const AppBarTheme(
        elevation: 4,
        centerTitle: false,
        backgroundColor: Colors.blue,
        foregroundColor: Colors.white,
      ),
      cardTheme: CardThemeData(
        elevation: 2,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        color: Colors.white,
      ),
      inputDecorationTheme: InputDecorationTheme(
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: Colors.grey[400]!),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: Colors.grey[400]!),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: Colors.blue, width: 2),
        ),
        filled: true,
        fillColor: Colors.white,
        labelStyle: const TextStyle(color: Colors.black87),
        hintStyle: TextStyle(color: Colors.grey[600]),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      ),
      textTheme: const TextTheme(
        bodyLarge: TextStyle(color: Colors.black87),
        bodyMedium: TextStyle(color: Colors.black87),
        titleLarge: TextStyle(color: Colors.black87),
      ),
    );
  }

  ThemeData _buildDarkTheme() {
    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      colorScheme: ColorScheme.fromSeed(
        seedColor: Colors.blue,
        brightness: Brightness.dark,
      ),
      appBarTheme: const AppBarTheme(
        elevation: 4,
        centerTitle: false,
        backgroundColor: Colors.blueGrey,
        foregroundColor: Colors.white,
      ),
      cardTheme: CardThemeData(
        elevation: 2,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        color: Colors.grey[850],
      ),
      inputDecorationTheme: InputDecorationTheme(
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: Colors.grey[600]!),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: Colors.grey[600]!),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: Colors.blue, width: 2),
        ),
        filled: true,
        fillColor: Colors.grey[800],
        labelStyle: const TextStyle(color: Colors.white70),
        hintStyle: TextStyle(color: Colors.grey[500]),
        prefixIconColor: Colors.white70,
        suffixIconColor: Colors.white70,
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      ),
      textTheme: const TextTheme(
        bodyLarge: TextStyle(color: Colors.white),
        bodyMedium: TextStyle(color: Colors.white),
        titleLarge: TextStyle(color: Colors.white),
      ),
    );
  }
}
