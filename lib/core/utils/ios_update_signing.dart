import 'package:flutter/services.dart';

import '../config/update_config.dart';
import 'update_checker.dart';

abstract final class IosUpdateSigning {
  static const _channel = MethodChannel(
    'io.github.stillemptynow.promax/update_signing',
  );

  static Future<String?> status() => _channel.invokeMethod<String>('status');
  static Future<String?> importFiles() => _channel.invokeMethod<String>('import');
  static Future<void> remove() => _channel.invokeMethod<void>('remove');

  static bool trusted(UpdateAsset asset, String tag) {
    final url = Uri.tryParse(asset.url);
    return asset.name == 'ProMax-ios-unsigned.ipa' &&
        RegExp(r'^[a-f0-9]{64}$').hasMatch(asset.sha256) &&
        asset.size > 0 &&
        url != null &&
        url.scheme == 'https' &&
        url.host == 'github.com' &&
        url.port == 443 &&
        url.userInfo.isEmpty &&
        !url.hasFragment &&
        !url.hasQuery &&
        url.pathSegments.join('/') ==
            '${UpdateConfig.repository}/releases/download/$tag/${asset.name}';
  }

  static Future<String?> sign(String path, AppUpdateInfo info, UpdateAsset asset) {
    if (!trusted(asset, info.tag) || info.build == null) {
      throw PlatformException(
        code: 'untrusted',
        message: 'Не удалось проверить источник IPA и контрольную сумму.',
      );
    }
    return _channel.invokeMethod<String>('sign', {
      'path': path,
      'sha256': asset.sha256,
      'version': info.version,
      'build': info.build,
    });
  }
}
