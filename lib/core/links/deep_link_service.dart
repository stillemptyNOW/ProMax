import 'dart:async';
import 'dart:io' show Platform;

import 'package:app_links/app_links.dart';
import 'package:flutter/widgets.dart';

import '../../backend/api.dart';
import '../../frontend/debug/log_export.dart';
import '../../frontend/screens/digital_id/digital_id_web_screen.dart';
import '../../frontend/widgets/custom_notification.dart';
import '../../frontend/widgets/max_link_handler.dart';
import '../../frontend/widgets/max_link_nav.dart';
import '../../l10n/app_localizations.dart';
import '../calls/call_controller.dart';
import '../privacy/host_policy.dart';
import '../storage/app_database.dart';
import '../storage/token_storage.dart';
import '../../frontend/widgets/swipe_route.dart';
import '../../main.dart';
import '../webpush/web_push_service.dart';
import 'desktop_url_scheme.dart';
import 'max_link.dart';
import '../config/build_profile.dart';
import '../config/promax_settings_link.dart';
import '../security/app_lock.dart';
import '../../frontend/screens/profile/settings_link_import.dart';
import '../../frontend/screens/profile/web_push_screen.dart';

// #***! диплинки ProMax и MAX, а также переходы из пушей
class DeepLinkService {
  DeepLinkService._();

  static final DeepLinkService instance = DeepLinkService._();

  // #***! app_links даёт и стартовую ссылку и все последующие
  final AppLinks _appLinks = AppLinks();
  StreamSubscription<Uri>? _sub;
  StreamSubscription<SessionState>? _stateSub;
  String? _pending;
  String? _pendingSettings;
  bool _pendingLogExport = false;
  String? _pendingExternalCallback;
  PendingWebPush? _pendingWebPush;
  bool _openingWebPush = false;
  ({int? chatId, int? userId, int? callerId})? _pendingPushTarget;
  String? _lastExternalCallback;
  final Set<String> _externalCallbacksInFlight = {};
  Timer? _externalCallbackRetry;
  Timer? _webPushRetry;
  Timer? _pushTargetRetry;
  Timer? _logExportRetry;
  // #***! _ready когда дерево построено, до этого ссылки копим
  bool _ready = false;
  bool _started = false;

  // #***! подписка на ссылки и сессию
  Future<void> init() async {
    if (_started) return;
    _started = true;
    AppLock.instance.locked.addListener(_flushPending);

    await DesktopUrlScheme.register();

    _stateSub = api.stateStream.listen((state) {
      if (state == SessionState.online) _flushPending();
    });

    _sub = _appLinks.uriLinkStream.listen(_onUri);
    try {
      final initial = await _appLinks.getInitialLink();
      if (initial != null) _onUri(initial);
    } catch (_) {}
  }

  // #***! юишка готова, открываем накопленное
  void markReady() {
    _ready = true;
    _flushPending();
  }

  // #***! внешний вход, например тапнули по ссылке в тексте
  void handle(Uri uri) => _onUri(uri);

  // #***! разбор ссылки и в очередь
  void _onUri(Uri uri) {
    if (ProMaxSettingsLink.matches(uri)) {
      _pendingSettings = uri.toString();
      _flushPending();
      return;
    }
    if (_isLogExportLink(uri)) {
      _pendingLogExport = true;
      _flushPending();
      return;
    }
    final target = _parsePushTarget(uri);
    if (target != null) {
      _pendingPushTarget = target;
      _flushPending();
      return;
    }
    if (_isWebPushLink(uri)) {
      if (!Platform.isIOS) return;
      _pendingWebPush = PendingWebPush(WebPushSubscription.fromAppleLink(uri));
      _flushPending();
      return;
    }
    if (BuildProfile.digitalId && HostPolicy.isDigitalIdCallback(uri)) {
      final callbackUrl = uri.toString();
      if (callbackUrl == _lastExternalCallback ||
          _externalCallbacksInFlight.contains(callbackUrl)) {
        return;
      }
      _pendingExternalCallback = callbackUrl;
      _flushPending();
      return;
    }
    final url = _normalize(uri);
    if (url == null) return;
    _pending = url;
    _flushPending();
  }

  // #***! открываем когда есть контекст и живая сессия
  void _flushPending() {
    final context = ProMaxApp.overlayContext;

    if (_pendingLogExport) {
      if (context == null) {
        _logExportRetry ??= Timer(const Duration(milliseconds: 300), () {
          _logExportRetry = null;
          _flushPending();
        });
      } else {
        _pendingLogExport = false;
        exportDebugLog(context);
      }
    }

    if (_pendingExternalCallback != null) {
      if (context == null ||
          AppLock.instance.locked.value ||
          api.state != SessionState.online) {
        _externalCallbackRetry ??= Timer(const Duration(milliseconds: 300), () {
          _externalCallbackRetry = null;
          _flushPending();
        });
      } else {
        final url = _pendingExternalCallback!;
        _pendingExternalCallback = null;
        _handleExternalCallback(context, url);
      }
    }

    final pendingWebPush = _pendingWebPush;
    if (_ready && pendingWebPush != null && !_openingWebPush) {
      if (context == null || !context.mounted) {
        _retryWebPush();
      } else {
        unawaited(_handleWebPush(context, pendingWebPush));
      }
    }

    if (_pendingPushTarget != null) {
      if (!_ready || AppLock.instance.locked.value) return;
      if (context == null || api.state != SessionState.online) {
        _pushTargetRetry ??= Timer(const Duration(milliseconds: 300), () {
          _pushTargetRetry = null;
          _flushPending();
        });
      } else {
        final target = _pendingPushTarget!;
        _pendingPushTarget = null;
        unawaited(_openPushTarget(context, target));
      }
    }

    if (!_ready || context == null) return;
    if (_pendingSettings != null && !AppLock.instance.locked.value) {
      final link = _pendingSettings!;
      _pendingSettings = null;
      unawaited(importProMaxSettingsLink(context, link));
    }
    final pending = _pending;
    if (pending == null) return;
    final needsConnection = MaxLink.parse(pending)?.needsConnection ?? true;
    if (needsConnection && api.state != SessionState.online) return;
    _pending = null;
    tryHandleMaxLink(context, pending);
  }

  // #***! вернулись из браузера после госуслуг
  Future<void> _handleExternalCallback(BuildContext context, String url) async {
    if (!_externalCallbacksInFlight.add(url)) return;
    try {
      final callback = webAppModule.digitalIdCallback(url);
      await pushSwipeable<void>(
        context,
        (_) => DigitalIdWebScreen(initialCallback: callback),
      );
      if (callback.hasLaunched) _lastExternalCallback = url;
    } finally {
      _externalCallbacksInFlight.remove(url);
    }
  }

  ({int? chatId, int? userId, int? callerId})? _parsePushTarget(Uri uri) {
    if (uri.scheme.toLowerCase() != 'promax') return null;

    final segments = <String>[
      if (uri.host.isNotEmpty) uri.host,
      ...uri.pathSegments,
    ].where((s) => s.isNotEmpty).toList();
    if (segments.length != 1 || segments.first != 'open') return null;

    final params = uri.queryParameters;
    final chatId = int.tryParse(params['chatId']?.trim() ?? '');
    final userId = int.tryParse(params['userId']?.trim() ?? '');
    final callerId = int.tryParse(params['callerId']?.trim() ?? '');
    if (chatId == null && userId == null && callerId == null) return null;

    return (chatId: chatId, userId: userId, callerId: callerId);
  }

  // #***! переход из пуша в чат или сообщение
  Future<void> _openPushTarget(
    BuildContext context,
    ({int? chatId, int? userId, int? callerId}) target,
  ) async {
    final chatId = target.chatId;
    if (chatId != null && chatId != 0) {
      await openChatById(context, chatId);
      return;
    }

    final callerId = target.callerId;
    if (callerId != null && callerId > 0) {
      final account = await TokenStorage.getActiveAccountId();
      final calls = CallController.instance;
      if (await calls.waitForIncomingFrom(callerId) ||
          calls.isBusy ||
          calls.pendingIncoming != null ||
          await TokenStorage.getActiveAccountId() != account ||
          !context.mounted ||
          AppLock.instance.locked.value) {
        return;
      }
      showCustomNotification(
        context,
        AppLocalizations.of(context)!.callWebPushUnavailable,
      );
    }
    final userId = target.userId ?? callerId;
    if (userId == null || userId <= 0) return;

    final accountId = await TokenStorage.getActiveAccountId();
    if (accountId == null) {
      if (context.mounted) await openContactById(context, userId);
      return;
    }

    final existing = await AppDatabase.findDialogChatByParticipant(
      accountId,
      userId,
    );
    if (!context.mounted) return;
    await openChatById(context, existing ?? (accountId ^ userId));
  }

  bool _isWebPushLink(Uri uri) =>
      uri.scheme == 'promax' &&
      (uri.host == 'webpush' ||
          (uri.host.isEmpty && uri.pathSegments.firstOrNull == 'webpush'));

  void _retryWebPush() {
    _webPushRetry ??= Timer(const Duration(milliseconds: 500), () {
      _webPushRetry = null;
      _flushPending();
    });
  }

  Future<void> _handleWebPush(
    BuildContext context,
    PendingWebPush pending,
  ) async {
    _openingWebPush = true;
    try {
      final accountId = await TokenStorage.getActiveAccountId();
      if (_pendingWebPush != pending) return;
      final decision = pending.resolve(
        accountId,
        available: context.mounted && !AppLock.instance.locked.value,
      );
      if (decision == WebPushDecision.wait || !context.mounted) return;
      _pendingWebPush = null;
      if (decision == WebPushDecision.reject || accountId == null) {
        final l10n = AppLocalizations.of(context)!;
        showCustomNotification(
          context,
          l10n.webPushLinkFailed(l10n.settingsLinkInvalid),
        );
        return;
      }
      final subscription = pending.subscription!;
      await pushSwipeable<void>(
        context,
        (_) => WebPushScreen(
          pendingLink: (accountId: accountId, subscription: subscription),
        ),
      );
    } finally {
      _openingWebPush = false;
      if (_pendingWebPush != null && !AppLock.instance.locked.value) {
        _retryWebPush();
      }
    }
  }

  // #***! специальная ссылка для выгрузки лога
  bool _isLogExportLink(Uri uri) {
    final scheme = uri.scheme.toLowerCase();
    final host = uri.host.toLowerCase();
    final segments = <String>[
      if (scheme == 'promax' && host.isNotEmpty) host,
      ...uri.pathSegments,
    ].where((s) => s.isNotEmpty).toList();

    if (scheme == 'promax') {
      return segments.length == 1 && segments.first == 'export-logs';
    }
    if (scheme == 'https' || scheme == 'http') {
      return {'proma-x.xyz', 'boriskino.qd.je'}.contains(host) &&
          segments.length == 1 &&
          segments.first == 'export-logs';
    }
    return false;
  }

  String? _normalize(Uri uri) {
    final scheme = uri.scheme.toLowerCase();

    if (scheme == 'https' || scheme == 'http') {
      final host = uri.host.toLowerCase();
      if (host == 'max.ru' || host == 'www.max.ru') return uri.toString();
      return null;
    }

    if (scheme == 'promax' || scheme == 'max') {
      final segments = <String>[
        if (uri.host.isNotEmpty && uri.host.toLowerCase() != 'max.ru') uri.host,
        ...uri.pathSegments,
      ].where((s) => s.isNotEmpty).toList();
      if (segments.isEmpty) return null;
      final query = uri.query.isNotEmpty ? '?${uri.query}' : '';
      return 'https://max.ru/${segments.join('/')}$query';
    }

    return null;
  }

  void dispose() {
    AppLock.instance.locked.removeListener(_flushPending);
    _logExportRetry?.cancel();
    _logExportRetry = null;
    _externalCallbackRetry?.cancel();
    _externalCallbackRetry = null;
    _pendingWebPush = null;
    _ready = false;
    _webPushRetry?.cancel();
    _webPushRetry = null;
    _pushTargetRetry?.cancel();
    _pushTargetRetry = null;
    _sub?.cancel();
    _sub = null;
    _stateSub?.cancel();
    _stateSub = null;
    _started = false;
  }
}
