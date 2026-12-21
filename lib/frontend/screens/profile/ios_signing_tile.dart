import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/utils/ios_update_signing.dart';
import '../../widgets/custom_notification.dart';
import '../../widgets/settings_card.dart';

class IosSigningTile extends StatefulWidget {
  const IosSigningTile({super.key});

  @override
  State<IosSigningTile> createState() => _IosSigningTileState();
}

class _IosSigningTileState extends State<IosSigningTile> {
  String? _summary;
  bool _busy = false;
  bool _invalid = false;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    try {
      final status = await IosUpdateSigning.status();
      if (mounted) {
        setState(() {
          _summary = status;
          _invalid = false;
        });
      }
    } on PlatformException catch (error) {
      if (mounted) {
        setState(() {
          _summary = error.message;
          _invalid = true;
        });
      }
    }
  }

  Future<void> _manage() async {
    if (_busy) return;
    final action = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Автоподпись IPA'),
        content: SingleChildScrollView(
          child: Text([
            ?_summary,
            'Выберите одновременно .p12 и .mobileprovision для этой команды и точного Bundle ID. Затем введите пароль P12.',
            'Данные сохранятся в Связке ключей только на этом iPhone. По кнопке «Обновить» ProMax проверит и подпишет IPA. Выберите установщик в меню «Поделиться».',
            'Подписанный файл содержит ваш профиль. Передавайте его только доверенному установщику.',
          ].join('\n\n')),
        ),
        actions: [
          if (_summary != null || _invalid)
            TextButton(
              onPressed: () => Navigator.pop(context, 'remove'),
              style: TextButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
              child: const Text('Удалить из ProMax'),
            ),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Закрыть'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, 'import'),
            child: const Text('Выбрать файлы'),
          ),
        ],
      ),
    );
    if (!mounted || action == null) return;
    setState(() => _busy = true);
    try {
      if (action == 'remove') {
        await IosUpdateSigning.remove();
      } else {
        final imported = await IosUpdateSigning.importFiles();
        if (imported == null) return;
      }
      await _refresh();
      if (mounted) {
        showCustomNotification(
          context,
          action == 'remove' ? 'Сертификат удалён из ProMax' : 'Автоподпись включена',
        );
      }
    } on PlatformException catch (error) {
      if (mounted) {
        showCustomNotification(context, error.message ?? 'Проверьте файлы подписи.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => SettingsNavTile(
    icon: Icons.verified_user_outlined,
    label: 'Автоподпись IPA',
    value: _invalid ? 'Проверить' : _summary == null ? 'Настроить' : 'Вкл.',
    onTap: _busy ? null : _manage,
  );
}
