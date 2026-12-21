import 'dart:io';
import 'dart:ui' show AppExitType;

import 'package:crypto/crypto.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/services.dart' show ServicesBinding;
import 'package:open_filex/open_filex.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import 'update_checker.dart';
import 'ios_update_signing.dart';
import 'package:flutter/services.dart' show PlatformException;

// #***! чем кончилась установка
enum UpdateInstallStatus {
  done,
  noAsset,
  downloadFailed,
  corrupted,
  installFailed,
}

class UpdateInstallResult {
  final UpdateInstallStatus status;
  final String? error;

  const UpdateInstallResult(this.status, {this.error});

  bool get ok => status == UpdateInstallStatus.done;
}

// #***! приёмник для потокового sha256, хэшируем прямо при скачивании
class _DigestSink implements Sink<Digest> {
  Digest? value;

  @override
  void add(Digest data) => value = data;

  @override
  void close() {}
}

// #***! загрузка обновления для текущей платформы
abstract class UpdateInstaller {
  static const String windowsSetupPrefix = 'ProMax-Setup-';
  static const String windowsUninstaller = 'unins000.exe';

  static const List<String> windowsSetupArguments = [
    '/SILENT',
    '/SUPPRESSMSGBOXES',
    '/NORESTART',
    '/LOG',
    '/relaunch=1',
  ];

  static bool canInstall(AppUpdateInfo info) => canInstallOn(
    Platform.operatingSystem,
    info,
    installedBySetup: Platform.isWindows && _installedBySetup(),
  );

  static bool canInstallOn(
    String operatingSystem,
    AppUpdateInfo info, {
    bool installedBySetup = false,
  }) => switch (operatingSystem) {
    'android' => info.assets.any(
      (asset) => asset.name.endsWith('-promax-universal.apk') ||
          asset.name.endsWith('-oneme-universal.apk'),
    ),
    'ios' => info.assetWithSuffix('.ipa') != null,
    'windows' => installedBySetup && resolveWindowsSetup(info) != null,
    _ => false,
  };

  static bool _installedBySetup() => File(
    p.join(p.dirname(Platform.resolvedExecutable), windowsUninstaller),
  ).existsSync();

  // #***! весь путь, выбрать скачать проверить отдать установщику
  static Future<UpdateInstallResult> downloadAndInstall(
    AppUpdateInfo info, {
    void Function(double progress)? onProgress,
    void Function()? onSigning,
  }) async {
    final asset = await _resolve(info);
    if (asset == null) {
      return const UpdateInstallResult(UpdateInstallStatus.noAsset);
    }

    File file;
    try {
      file = await _download(asset, info.tag, onProgress);
    } on _ChecksumMismatch catch (e) {
      return UpdateInstallResult(
        UpdateInstallStatus.corrupted,
        error: e.toString(),
      );
    } catch (e) {
      return UpdateInstallResult(
        UpdateInstallStatus.downloadFailed,
        error: e.toString(),
      );
    }

    if (Platform.isWindows) return _runWindowsSetup(file);
    if (Platform.isIOS) {
      String? signed;
      try {
        if (await IosUpdateSigning.status() != null) {
          onSigning?.call();
          signed = await IosUpdateSigning.sign(file.path, info, asset);
          if (signed == null) {
            return const UpdateInstallResult(UpdateInstallStatus.installFailed);
          }
        }
        await Share.shareXFiles([
          XFile(signed ?? file.path, mimeType: 'application/octet-stream'),
        ], subject: 'ProMax ${info.version}');
      } on PlatformException catch (error) {
        return UpdateInstallResult(
          UpdateInstallStatus.installFailed,
          error: error.message,
        );
      } catch (_) {
        return const UpdateInstallResult(UpdateInstallStatus.installFailed);
      }
    } else {
      final opened = await OpenFilex.open(
        file.path,
        type: 'application/vnd.android.package-archive',
      );
      if (opened.type != ResultType.done) {
        return UpdateInstallResult(
          UpdateInstallStatus.installFailed,
          error: opened.message,
        );
      }
    }
    return const UpdateInstallResult(UpdateInstallStatus.done);
  }

  static Future<UpdateAsset?> _resolve(AppUpdateInfo info) async {
    if (Platform.isIOS) return resolveIpa(info);
    if (Platform.isWindows) return resolveWindowsSetup(info);
    return resolveApk(info);
  }

  static Future<UpdateInstallResult> _runWindowsSetup(File setup) async {
    try {
      await Process.start(
        setup.path,
        windowsSetupArguments,
        workingDirectory: setup.parent.path,
        mode: ProcessStartMode.detached,
      );
    } catch (e) {
      return UpdateInstallResult(
        UpdateInstallStatus.installFailed,
        error: e.toString(),
      );
    }
    await ServicesBinding.instance.exitApplication(AppExitType.required);
    return const UpdateInstallResult(UpdateInstallStatus.done);
  }

  static UpdateAsset? resolveWindowsSetup(AppUpdateInfo info) {
    final setup = info.assetMatching(
      prefix: windowsSetupPrefix,
      suffix: '.exe',
    );
    if (setup == null || setup.sha256.isEmpty) return null;
    return setup;
  }

  static UpdateAsset? resolveIpa(AppUpdateInfo info) {
    if (!Platform.isIOS) return null;
    return info.assetWithSuffix('.ipa');
  }

  // #***! APK под ABI устройства и флейвор, иначе универсальный
  static Future<UpdateAsset?> resolveApk(AppUpdateInfo info) async {
    if (!Platform.isAndroid || info.assets.isEmpty) return null;

    final packageInfo = await PackageInfo.fromPlatform();
    final flavor = packageInfo.packageName == 'ru.oneme.app'
        ? 'oneme'
        : 'promax';

    final universal = info.assetWithSuffix('-$flavor-universal.apk');
    if (universal != null) return universal;
    final androidInfo = await DeviceInfoPlugin().androidInfo;
    final abis = androidInfo.supportedAbis;

    for (final abi in abis) {
      final asset = info.assetWithSuffix('-$flavor-$abi.apk');
      if (asset != null) return asset;
    }
    return null;
  }

  static String packageExtension(String assetName) {
    final name = assetName.toLowerCase();
    for (final extension in const ['ipa', 'exe']) {
      if (name.endsWith('.$extension')) return extension;
    }
    return 'apk';
  }

  // #***! качаем в .part и переименовываем после проверки
  static Future<File> _download(
    UpdateAsset asset,
    String tag,
    void Function(double progress)? onProgress,
    void Function()? onSigning,
  ) async {
    final dir = await getTemporaryDirectory();
    final safeTag = tag.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    final file = File(
      p.join(
        dir.path,
        'promax-update-$safeTag.${packageExtension(asset.name)}',
      ),
    );
    final part = File('${file.path}.part');

    final client = HttpClient();
    try {
      final request = await client.getUrl(Uri.parse(asset.url));
      request.headers.set(HttpHeaders.userAgentHeader, 'ProMaxUpdateInstaller');
      final response = await request.close();
      if (response.statusCode != HttpStatus.ok) {
        await response.drain<void>();
        throw HttpException(
          'HTTP ${response.statusCode}',
          uri: Uri.parse(asset.url),
        );
      }

      // #***! хэш на лету чтоб не читать файл второй раз
      final total = response.contentLength > 0
          ? response.contentLength
          : asset.size;
      var received = 0;
      final digestSink = _DigestSink();
      final hasher = sha256.startChunkedConversion(digestSink);
      final sink = part.openWrite();
      await for (final chunk in response) {
        received += chunk.length;
        hasher.add(chunk);
        sink.add(chunk);
        if (onProgress != null && total > 0) {
          onProgress(received / total);
        }
      }
      await sink.close();
      hasher.close();

      // #***! размер или sha не сошлись, файл битый установщику не отдаём
      if (asset.size > 0 && received != asset.size) {
        throw _ChecksumMismatch('size ${asset.size}', 'size $received');
      }
      final actual = digestSink.value?.toString() ?? '';
      if (asset.sha256.isNotEmpty && actual != asset.sha256) {
        throw _ChecksumMismatch(asset.sha256, actual);
      }

      if (await file.exists()) await file.delete();
      await part.rename(file.path);
      return file;
      // #***! при любой ошибке недокачанное удаляем
    } catch (e) {
      if (await part.exists()) {
        try {
          await part.delete();
        } catch (_) {}
      }
      rethrow;
    } finally {
      client.close();
    }
  }
}

class _ChecksumMismatch implements Exception {
  final String expected;
  final String actual;

  const _ChecksumMismatch(this.expected, this.actual);

  @override
  String toString() =>
      'Update payload mismatch: expected $expected, got $actual';
}
