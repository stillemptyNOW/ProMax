import 'dart:io' show Platform;
import 'ios_signing_tile.dart';
import '../../../core/config/update_channel.dart';
import '../../../core/hub/diagnostics.dart';
import 'platform_settings_screen.dart';
import 'hub_settings_screen.dart';
import '../../../core/config/platform_settings.dart';
import '../../../core/config/product_links.dart';
import '../../../core/utils/link_opener.dart';

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../../widgets/connection_status.dart';

import '../../../core/config/app_shape.dart';
import '../../../core/config/build_profile.dart';
import '../../../core/config/promax_atmosphere.dart';
import '../../../core/config/promax_settings.dart';
import '../../../core/config/promax_theme_presets.dart';
import '../../../l10n/app_localizations.dart';
import '../../../main.dart';
import '../../widgets/promax_ui.dart';
import '../../widgets/settings_card.dart';
import '../digital_id/digital_id_screen.dart';
import '../../../core/storage/bookmarks_store.dart';
import 'atmosphere_screen.dart';
import 'bookmarks_screen.dart';
import 'reminders_screen.dart';
import 'quick_replies_screen.dart';
import '../../../core/storage/quick_replies_store.dart';
import '../../../core/storage/token_storage.dart';
import '../../../core/reminders/message_reminders.dart';
import 'export_reader_screen.dart';
import 'plugins_screen.dart';
import 'privacy_sandbox_screen.dart';
import 'promax_design_screen.dart';
import 'promax_transfer_card.dart';
import 'quick_reaction_screen.dart';

class ProMaxSettingsScreen extends StatelessWidget {
  const ProMaxSettingsScreen({super.key});

  void _open(BuildContext context, Widget screen) =>
      Navigator.push(context, MaterialPageRoute(builder: (_) => screen));

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final l10n = AppLocalizations.of(context)!;

    return Scaffold(
      backgroundColor: cs.surface,
      appBar: ConnectionTitleBar(
        titleText: 'ProMax',
        backgroundColor: cs.surface,
      ),
      body: SafeArea(
        top: false,
        child: ListView(
          physics: const BouncingScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 120),
          children: [
            _ProMaxHero(onGhostChanged: _setGhostMode),
            SettingsCard(
              children: [
                if (Platform.isIOS && BuildProfile.selfUpdate)
                  const IosSigningTile(),
                if (BuildProfile.selfUpdate)
                  ValueListenableBuilder<bool>(
                    valueListenable: UpdateChannel.beta,
                    builder: (context, beta, _) => SettingsToggleTile(
                      icon: Symbols.science,
                      label: l10n.updateReceiveBeta,
                      subtitle: l10n.updateReceiveBetaHint,
                      value: beta,
                      onChanged: UpdateChannel.setBeta,
                    ),
                  ),
                ValueListenableBuilder<bool>(
                  valueListenable: Diagnostics.enabled,
                  builder: (context, enabled, _) => SettingsToggleTile(
                    icon: Symbols.bug_report,
                    label: l10n.diagnosticsTitle,
                    subtitle: l10n.diagnosticsHint,
                    value: enabled,
                    onChanged: Diagnostics.setEnabled,
                  ),
                ),
                ValueListenableBuilder<bool>(
                  valueListenable: Diagnostics.operationsEnabled,
                  builder: (context, enabled, _) => SettingsToggleTile(
                    icon: Symbols.monitoring,
                    label: l10n.diagnosticsOperationsTitle,
                    subtitle: l10n.diagnosticsOperationsHint,
                    value: enabled,
                    onChanged: Diagnostics.setOperationsEnabled,
                  ),
                ),
              ],
            ),
            SettingsCard(
              children: [
                SettingsNavTile(
                  icon: Symbols.devices,
                  label:
                      '${l10n.platformSettingsTitle} · ${PlatformSettings.label}',
                  onTap: () => _open(context, const PlatformSettingsScreen()),
                ),
                SettingsNavTile(
                  icon: Symbols.cloud_sync,
                  label: l10n.hubConnectionTitle,
                  onTap: () => _open(context, const HubSettingsScreen()),
                ),
              ],
            ),
            ProMaxSectionTitle(
              AppLocalizations.of(context)!.proMaxSectionAppearance,
            ),
            SettingsCard(
              children: [
                ValueListenableBuilder<String?>(
                  valueListenable: ProMaxThemePresets.selected,
                  builder: (context, id, _) => SettingsNavTile(
                    icon: Symbols.palette,
                    label: AppLocalizations.of(context)!.proMaxThemesAndGlass,
                    value:
                        ProMaxThemePresets.byId(id)?.title ??
                        AppLocalizations.of(context)!.proMaxThemeCustom,
                    onTap: () => _open(context, const ProMaxDesignScreen()),
                  ),
                ),
                ValueListenableBuilder<AtmosphereEffect>(
                  valueListenable: ProMaxAtmosphere.effect,
                  builder: (context, effect, _) => SettingsNavTile(
                    icon: atmosphereIcon(
                      effect == AtmosphereEffect.none
                          ? AtmosphereEffect.snow
                          : effect,
                    ),
                    label: AppLocalizations.of(context)!.proMaxAtmosphere,
                    value: effect.title,
                    onTap: () => _open(context, const AtmosphereScreen()),
                  ),
                ),
              ],
            ),
            ProMaxSectionTitle(
              AppLocalizations.of(context)!.proMaxSectionGhost,
            ),
            SettingsCard(
              children: [
                SettingsNavTile(
                  icon: Symbols.privacy_tip,
                  label: l10n.privacySandboxTitle,
                  onTap: () => _open(context, const PrivacySandboxScreen()),
                ),
                ValueListenableBuilder<bool>(
                  valueListenable: ProMaxSettings.ghostMode,
                  builder: (context, value, _) => SettingsToggleTile(
                    icon: Symbols.visibility_off,
                    label: l10n.proMaxSettingLabel8,
                    subtitle: l10n.proMaxSettingsGhostModeSubtitle,
                    value: value,
                    onChanged: _setGhostMode,
                  ),
                ),
                ValueListenableBuilder<bool>(
                  valueListenable: ProMaxSettings.antiRead,
                  builder: (context, value, _) => SettingsToggleTile(
                    icon: Symbols.mark_chat_read,
                    label: l10n.proMaxSettingLabel9,
                    subtitle: l10n.proMaxSettingsAntiReadSubtitle,
                    value: value,
                    onChanged: ProMaxSettings.setAntiRead,
                  ),
                ),
                ValueListenableBuilder<bool>(
                  valueListenable: ProMaxSettings.antiRead,
                  builder: (context, enabled, _) => enabled
                      ? const _ReadOnActionOptions()
                      : const SizedBox.shrink(),
                ),
                ValueListenableBuilder<bool>(
                  valueListenable: ProMaxSettings.noTyping,
                  builder: (context, value, _) => SettingsToggleTile(
                    icon: Symbols.edit_off,
                    label: AppLocalizations.of(context)!.proMaxNoTyping,
                    subtitle: AppLocalizations.of(context)!.proMaxNoTypingHint,
                    value: value,
                    onChanged: ProMaxSettings.setNoTyping,
                  ),
                ),
                ValueListenableBuilder<bool>(
                  valueListenable: ProMaxSettings.hideStoryViews,
                  builder: (context, value, _) => SettingsToggleTile(
                    icon: Symbols.auto_stories,
                    label: AppLocalizations.of(context)!.proMaxHideStoryViews,
                    subtitle: AppLocalizations.of(context)!
                        .proMaxHideStoryViewsHint,
                    value: value,
                    onChanged: ProMaxSettings.setHideStoryViews,
                  ),
                ),
                ValueListenableBuilder<bool>(
                  valueListenable: ProMaxSettings.switcherBlur,
                  builder: (context, value, _) => SettingsToggleTile(
                    icon: Symbols.blur_on,
                    label: AppLocalizations.of(context)!.proMaxSwitcherBlur,
                    subtitle: AppLocalizations.of(context)!
                        .proMaxSwitcherBlurHint,
                    value: value,
                    onChanged: ProMaxSettings.setSwitcherBlur,
                  ),
                ),
                ValueListenableBuilder<bool>(
                  valueListenable: ProMaxSettings.selfOnlineCheck,
                  builder: (context, value, _) => SettingsToggleTile(
                    icon: Symbols.radar,
                    label: l10n.proMaxSettingLabel10,
                    subtitle: l10n.proMaxSettingsSelfOnlineCheckSubtitle,
                    value: value,
                    onChanged: ProMaxSettings.setSelfOnlineCheck,
                  ),
                ),
              ],
            ),
            ProMaxSectionTitle(
              AppLocalizations.of(context)!.proMaxSectionMessages,
            ),
            SettingsCard(
              children: [
                if (BuildProfile.hiddenContentViewers) ...[
                  ValueListenableBuilder<bool>(
                    valueListenable: ProMaxSettings.viewDeleted,
                    builder: (context, value, _) => SettingsToggleTile(
                      icon: Symbols.delete_history,
                      label: l10n.proMaxSettingLabel0,
                      subtitle: l10n.proMaxSettingsViewDeletedSubtitle,
                      value: value,
                      onChanged: ProMaxSettings.setViewDeleted,
                    ),
                  ),
                  ValueListenableBuilder<bool>(
                    valueListenable: ProMaxSettings.viewRedacted,
                    builder: (context, value, _) => SettingsToggleTile(
                      icon: Symbols.history_edu,
                      label: l10n.proMaxSettingLabel1,
                      subtitle: l10n.proMaxSettingsViewRedactedSubtitle,
                      value: value,
                      onChanged: ProMaxSettings.setViewRedacted,
                    ),
                  ),
                ],
                ValueListenableBuilder<String>(
                  valueListenable: ProMaxSettings.quickReaction,
                  builder: (context, emoji, _) => SettingsNavTile(
                    icon: Symbols.add_reaction,
                    label: l10n.proMaxQuickReaction,
                    value: emoji,
                    onTap: () => _open(context, const QuickReactionScreen()),
                  ),
                ),
                ValueListenableBuilder<bool>(
                  valueListenable: ProMaxSettings.fullTimestamp,
                  builder: (context, value, _) => SettingsToggleTile(
                    icon: Symbols.schedule,
                    label: l10n.proMaxSettingLabel2,
                    subtitle: l10n.proMaxSettingsFullTimestampSubtitle,
                    value: value,
                    onChanged: ProMaxSettings.setFullTimestamp,
                  ),
                ),
                ValueListenableBuilder<bool>(
                  valueListenable: ProMaxSettings.showForward,
                  builder: (context, value, _) => SettingsToggleTile(
                    icon: Symbols.forward,
                    label: l10n.proMaxSettingLabel3,
                    subtitle: l10n.proMaxSettingsShowForwardSubtitle,
                    value: value,
                    onChanged: ProMaxSettings.setShowForward,
                  ),
                ),
                ValueListenableBuilder<bool>(
                  valueListenable: ProMaxSettings.showTypingTime,
                  builder: (context, value, _) => SettingsToggleTile(
                    icon: Symbols.timer,
                    label: l10n.proMaxSettingLabel4,
                    subtitle: l10n.proMaxSettingsTypingTimeSubtitle,
                    value: value,
                    onChanged: ProMaxSettings.setShowTypingTime,
                  ),
                ),
                ValueListenableBuilder<bool>(
                  valueListenable: ProMaxSettings.showReadStamp,
                  builder: (context, value, _) => SettingsToggleTile(
                    icon: Symbols.done_all,
                    label: l10n.proMaxSettingsReadStamp,
                    subtitle: l10n.proMaxSettingsReadStampSubtitle,
                    value: value,
                    onChanged: ProMaxSettings.setShowReadStamp,
                  ),
                ),
              ],
            ),
            ProMaxSectionTitle(
              AppLocalizations.of(context)!.proMaxSectionTools,
            ),
            SettingsCard(
              children: [
                ValueListenableBuilder<List<MessageBookmark>>(
                  valueListenable: BookmarksStore.instance.items,
                  builder: (context, items, _) => SettingsNavTile(
                    icon: Symbols.bookmarks,
                    label: AppLocalizations.of(context)!.proMaxBookmarks,
                    value: items.isEmpty ? null : '${items.length}',
                    onTap: () => _open(context, const BookmarksScreen()),
                  ),
                ),
                ValueListenableBuilder<List<MessageReminder>>(
                  valueListenable: MessageReminders.instance.items,
                  builder: (context, items, _) => SettingsNavTile(
                    icon: Symbols.alarm,
                    label: AppLocalizations.of(context)!.proMaxReminders,
                    value: items.isEmpty ? null : '${items.length}',
                    onTap: () => _open(context, const RemindersScreen()),
                  ),
                ),
                const _QuickRepliesTile(),
                SettingsNavTile(
                  icon: Symbols.lock_open,
                  label: AppLocalizations.of(context)!.proMaxOpenChatExport,
                  onTap: () => _open(context, const ExportReaderScreen()),
                ),
                SettingsNavTile(
                  icon: Symbols.extension,
                  label: AppLocalizations.of(context)!.pluginsScreenTitle,
                  onTap: () => _open(context, const PluginsScreen()),
                ),
              ],
            ),
            ProMaxSectionTitle(
              AppLocalizations.of(context)!.proMaxSectionChats,
            ),
            SettingsCard(
              children: [
                ValueListenableBuilder<bool>(
                  valueListenable: ProMaxSettings.hideAllChatsFolder,
                  builder: (context, value, _) => SettingsToggleTile(
                    icon: Symbols.folder_off,
                    label: l10n.proMaxSettingLabel5,
                    subtitle: l10n.proMaxSettingsHideAllFolderSubtitle,
                    value: value,
                    onChanged: ProMaxSettings.setHideAllChatsFolder,
                  ),
                ),
                ValueListenableBuilder<bool>(
                  valueListenable: ProMaxSettings.showHiddenChats,
                  builder: (context, value, _) => SettingsToggleTile(
                    icon: Symbols.visibility_lock,
                    label: l10n.proMaxSettingLabel6,
                    subtitle: l10n.proMaxSettingsShowHiddenChatsSubtitle,
                    value: value,
                    onChanged: ProMaxSettings.setShowHiddenChats,
                  ),
                ),
                ValueListenableBuilder<bool>(
                  valueListenable: ProMaxSettings.archiveOnPull,
                  builder: (context, value, _) => SettingsToggleTile(
                    icon: Symbols.archive,
                    label: l10n.proMaxSettingLabel7,
                    subtitle: l10n.proMaxSettingsArchiveOnPullSubtitle,
                    value: value,
                    onChanged: ProMaxSettings.setArchiveOnPull,
                  ),
                ),
              ],
            ),
            ProMaxSectionTitle(
              AppLocalizations.of(context)!.proMaxSectionDiagnostics,
            ),
            SettingsCard(
              children: [
                if (BuildProfile.digitalId)
                  SettingsNavTile(
                    icon: Symbols.badge,
                    label: AppLocalizations.of(context)!.proMaxDigitalIdNative,
                    onTap: () => _open(context, const DigitalIdScreen()),
                  ),
                ValueListenableBuilder<bool>(
                  valueListenable: ProMaxSettings.recordDebugLogs,
                  builder: (context, value, _) => SettingsToggleTile(
                    icon: Symbols.bug_report,
                    label: l10n.proMaxSettingsDebugLogsLabel,
                    subtitle: l10n.proMaxSettingsDebugLogsSubtitle,
                    value: value,
                    onChanged: ProMaxSettings.setRecordDebugLogs,
                  ),
                ),
              ],
            ),
            ProMaxSectionTitle(l10n.proMaxArchiveTitle),
            const ProMaxTransferCard(),
            const SizedBox(height: 18),
            SettingsCard(
              children: [
                SettingsNavTile(
                  icon: Symbols.language,
                  label: l10n.proMaxWebsite,
                  onTap: () => openExternalUrl(context, ProductLinks.website),
                ),
                SettingsNavTile(
                  icon: Symbols.send,
                  label: l10n.proMaxTelegram,
                  onTap: () => openExternalUrl(context, ProductLinks.telegram),
                ),
              ],
            ),
            const SizedBox(height: 18),
            Center(
              child: Text(
                AppLocalizations.of(context)!.proMaxLicenseInfo,
                style: TextStyle(color: cs.outline, fontSize: 12),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _setGhostMode(bool value) async {
    await ProMaxSettings.setGhostMode(value);
    api.refreshPresence();
  }
}

class _ProMaxHero extends StatelessWidget {
  const _ProMaxHero({required this.onGhostChanged});

  final ValueChanged<bool> onGhostChanged;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return ValueListenableBuilder<String?>(
      valueListenable: ProMaxThemePresets.selected,
      builder: (context, id, _) {
        final preset = ProMaxThemePresets.byId(id);
        final colors =
            preset?.preview ??
            [
              Color.lerp(cs.primary, Colors.black, 0.35)!,
              Color.lerp(cs.primary, Colors.black, 0.75)!,
            ];
        return Container(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppShape.card + 6),
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: colors,
            ),
            border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 46,
                    height: 46,
                    padding: const EdgeInsets.all(9),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Image.asset(
                      'assets/promax.png',
                      color: Colors.white,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'ProMax',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 22,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.4,
                          ),
                        ),
                        FutureBuilder<PackageInfo>(
                          future: PackageInfo.fromPlatform(),
                          builder: (context, snapshot) => Text(
                            snapshot.hasData
                                ? AppLocalizations.of(context)!
                                      .proMaxHeroVersion(
                                        snapshot.data!.version,
                                        preset?.title ??
                                            AppLocalizations.of(context)!
                                                .proMaxHeroCustomTheme,
                                      )
                                : AppLocalizations.of(context)!
                                      .proMaxHeroTagline,
                            style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.72),
                              fontSize: 13,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              GridView.count(
                crossAxisCount: 2,
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                mainAxisSpacing: 10,
                crossAxisSpacing: 10,
                childAspectRatio: 2.35,
                children: [
                  ValueListenableBuilder<bool>(
                    valueListenable: ProMaxSettings.ghostMode,
                    builder: (context, on, _) => _ControlTile(
                      icon: Symbols.visibility_off,
                      label: AppLocalizations.of(context)!.proMaxGhost,
                      on: on,
                      onTap: () => onGhostChanged(!on),
                    ),
                  ),
                  ValueListenableBuilder<bool>(
                    valueListenable: ProMaxSettings.antiRead,
                    builder: (context, on, _) => _ControlTile(
                      icon: Symbols.mark_chat_read,
                      label: AppLocalizations.of(context)!.proMaxAntiRead,
                      on: on,
                      onTap: () => ProMaxSettings.setAntiRead(!on),
                    ),
                  ),
                  ValueListenableBuilder<bool>(
                    valueListenable: ProMaxSettings.noTyping,
                    builder: (context, on, _) => _ControlTile(
                      icon: Symbols.edit_off,
                      label: AppLocalizations.of(context)!.proMaxNoTypingShort,
                      on: on,
                      onTap: () => ProMaxSettings.setNoTyping(!on),
                    ),
                  ),
                  ValueListenableBuilder<AtmosphereEffect>(
                    valueListenable: ProMaxAtmosphere.effect,
                    builder: (context, effect, _) => _ControlTile(
                      icon: atmosphereIcon(
                        effect == AtmosphereEffect.none
                            ? AtmosphereEffect.snow
                            : effect,
                      ),
                      label: AppLocalizations.of(context)!.proMaxAtmosphere,
                      status: effect == AtmosphereEffect.none
                          ? AppLocalizations.of(context)!.proMaxOff
                          : effect.title,
                      on: effect != AtmosphereEffect.none,
                      onTap: () => Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => const AtmosphereScreen(),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}

class _ReadOnActionOptions extends StatelessWidget {
  const _ReadOnActionOptions();

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                l10n.proMaxReadOnActionTitle,
                style: Theme.of(context).textTheme.titleSmall,
              ),
              const SizedBox(height: 6),
              Text(
                l10n.proMaxReadOnActionHint,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
        ),
        ValueListenableBuilder<bool>(
          valueListenable: ProMaxSettings.readOnReaction,
          builder: (context, value, _) => SettingsToggleTile(
            icon: Symbols.add_reaction,
            label: l10n.proMaxReadOnReaction,
            value: value,
            onChanged: ProMaxSettings.setReadOnReaction,
          ),
        ),
        ValueListenableBuilder<bool>(
          valueListenable: ProMaxSettings.readOnReply,
          builder: (context, value, _) => SettingsToggleTile(
            icon: Symbols.reply,
            label: l10n.proMaxReadOnReply,
            value: value,
            onChanged: ProMaxSettings.setReadOnReply,
          ),
        ),
        ValueListenableBuilder<bool>(
          valueListenable: ProMaxSettings.readOnSend,
          builder: (context, value, _) => SettingsToggleTile(
            icon: Symbols.send,
            label: l10n.proMaxReadOnSend,
            value: value,
            onChanged: ProMaxSettings.setReadOnSend,
          ),
        ),
      ],
    );
  }
}

class _ControlTile extends StatelessWidget {
  const _ControlTile({
    required this.icon,
    required this.label,
    required this.on,
    required this.onTap,
    this.status,
  });

  final IconData icon;
  final String label;
  final bool on;
  final VoidCallback onTap;
  final String? status;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final ink = on ? const Color(0xFF111217) : Colors.white;
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: on
              ? Colors.white.withValues(alpha: 0.94)
              : Colors.black.withValues(alpha: 0.22),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: Colors.white.withValues(alpha: on ? 0 : 0.12),
          ),
        ),
        child: Row(
          children: [
            AnimatedContainer(
              duration: const Duration(milliseconds: 220),
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: on ? cs.primary : Colors.white.withValues(alpha: 0.14),
              ),
              child: Icon(
                icon,
                size: 18,
                fill: on ? 1 : 0,
                color: on ? cs.onPrimary : Colors.white,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: ink,
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Text(
                    status ??
                        (on
                            ? AppLocalizations.of(context)!.proMaxOn
                            : AppLocalizations.of(context)!.proMaxOff),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: ink.withValues(alpha: 0.6),
                      fontSize: 12,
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
}

class ProMaxBannerCard extends StatelessWidget {
  const ProMaxBannerCard({super.key});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return ValueListenableBuilder<String?>(
      valueListenable: ProMaxThemePresets.selected,
      builder: (context, id, _) {
        final colors =
            ProMaxThemePresets.byId(id)?.preview ??
            [
              Color.lerp(cs.primary, Colors.black, 0.35)!,
              Color.lerp(cs.primary, Colors.black, 0.75)!,
            ];
        return Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(AppShape.card),
          clipBehavior: Clip.antiAlias,
          child: Ink(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: colors,
              ),
            ),
            child: InkWell(
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const ProMaxSettingsScreen()),
              ),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
                child: Row(
                  children: [
                    Container(
                      width: 42,
                      height: 42,
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.18),
                        borderRadius: BorderRadius.circular(13),
                      ),
                      child: Image.asset(
                        'assets/promax.png',
                        color: Colors.white,
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'ProMax',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 17,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            AppLocalizations.of(context)!.proMaxEntryHint,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.82),
                              fontSize: 13,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const Icon(Symbols.chevron_right, color: Colors.white),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _QuickRepliesTile extends StatefulWidget {
  const _QuickRepliesTile();

  @override
  State<_QuickRepliesTile> createState() => _QuickRepliesTileState();
}

class _QuickRepliesTileState extends State<_QuickRepliesTile> {
  int _accountId = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_resolveAccount());
  }

  Future<void> _resolveAccount() async {
    final accountId = await TokenStorage.getActiveAccountId() ?? 0;
    await QuickRepliesStore.instance.ensureLoaded(accountId);
    if (mounted) setState(() => _accountId = accountId);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: QuickRepliesStore.instance,
      builder: (context, _) {
        final count = QuickRepliesStore.instance.repliesFor(_accountId).length;
        return SettingsNavTile(
          icon: Symbols.quickreply,
          label: AppLocalizations.of(context)!.proMaxQuickReplies,
          value: count == 0 ? null : '$count',
          onTap: _accountId == 0
              ? null
              : () => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => QuickRepliesScreen(accountId: _accountId),
                  ),
                ),
        );
      },
    );
  }
}
