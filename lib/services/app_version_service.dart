// lib/services/app_version_service.dart
import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'logger_service.dart';

/// Информация о версии приложения на сервере (из `version.json`).
class AppVersionInfo {
  final String version;
  final int build;
  final String url;
  final String notes;
  final bool mandatory;

  const AppVersionInfo({
    required this.version,
    required this.build,
    required this.url,
    this.notes = '',
    this.mandatory = false,
  });

  factory AppVersionInfo.fromJson(Map<String, dynamic> j) {
    return AppVersionInfo(
      version: j['version']?.toString() ?? '',
      build: j['build'] is int
          ? j['build'] as int
          : int.tryParse('${j['build']}') ?? 0,
      url: j['url']?.toString() ?? '',
      notes: j['notes']?.toString() ?? '',
      mandatory: j['mandatory'] as bool? ?? false,
    );
  }

  @override
  String toString() =>
      'AppVersionInfo(version=$version, build=$build, mandatory=$mandatory)';
}

/// Сервис проверки обновлений приложения.
///
/// Читает `version.json` из `/download/` (Caddy раздаёт `/download/*`
/// из `/var/www/apk-download/`). Никаких X-API-Key не требует.
class AppVersionService {
  /// Базовый URL по умолчанию (сервер Caddy + FastAPI).
  /// При переезде на другой сервер — поменять здесь.
  static const String defaultBaseUrl = 'https://152-228-98-9.sslip.io';

  /// Таймаут запроса версии.
  static const Duration _timeout = Duration(seconds: 5);

  /// Проверяет версию на сервере.
  ///
  /// Возвращает [AppVersionInfo], если на сервере версия **новее** текущей,
  /// иначе `null` (актуально / сервер недоступен / ошибка).
  ///
  /// [baseUrl] — если null/пусто, используется [defaultBaseUrl].
  static Future<AppVersionInfo?> checkForUpdate({
    String? baseUrl,
    Duration timeout = _timeout,
  }) async {
    final url = _normalizeBaseUrl(baseUrl ?? defaultBaseUrl);
    final uri = Uri.parse('$url/download/version.json');

    try {
      final resp = await http.get(uri).timeout(timeout);

      if (resp.statusCode != 200) {
        LoggerService().log(
          '⚠️ Проверка версии: HTTP ${resp.statusCode} ($uri)',
          level: LogLevel.warning,
        );
        return null;
      }

      final decoded = jsonDecode(utf8.decode(resp.bodyBytes));
      if (decoded is! Map<String, dynamic>) {
        LoggerService().log(
          '⚠️ Проверка версии: неожиданный формат ответа',
          level: LogLevel.warning,
        );
        return null;
      }

      final info = AppVersionInfo.fromJson(decoded);

      final pkg = await PackageInfo.fromPlatform();
      final currentBuild = int.tryParse(pkg.buildNumber) ?? 0;

      LoggerService().log(
        '🔍 Версия: текущая ${pkg.version}+$currentBuild, '
        'на сервере ${info.version}+${info.build}',
      );

      if (info.build > currentBuild) {
        return info;
      }
      return null;
    } on TimeoutException {
      LoggerService().log(
        '⚠️ Проверка версии: таймаут ($uri)',
        level: LogLevel.warning,
      );
      return null;
    } catch (e) {
      LoggerService().log(
        '⚠️ Проверка версии не удалась: $e',
        level: LogLevel.warning,
      );
      return null;
    }
  }

  static String _normalizeBaseUrl(String url) {
    var u = url.trim();
    if (u.isEmpty) return defaultBaseUrl;
    if (!u.startsWith('http://') && !u.startsWith('https://')) {
      u = 'https://$u';
    }
    while (u.endsWith('/')) {
      u = u.substring(0, u.length - 1);
    }
    return u;
  }
}
