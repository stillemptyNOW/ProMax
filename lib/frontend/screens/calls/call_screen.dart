import 'dart:async';
import 'dart:math' show cos, pi;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart'
    show MediaStream, RTCVideoRenderer, RTCVideoViewObjectFit;
import 'package:material_symbols_icons/symbols.dart';
import 'package:promax_effects/promax_effects.dart';

import '../../../backend/modules/messages.dart' show ContactCache;
import '../../../core/cache/info_cache.dart';
import '../../../core/calls/active_call.dart';
import '../../../core/calls/call_controller.dart';
import '../../../core/calls/call_info.dart';
import '../../../core/calls/call_pip.dart';
import '../../../core/calls/call_session.dart';
import '../../../core/calls/call_tones.dart';
import '../../../core/calls/camera_devices.dart';
import '../../../core/calls/screen_share.dart';
import '../../../core/config/app_colors.dart';
import '../../../core/config/call_no_mute.dart';
import '../../../core/config/call_lighting.dart';
import '../../../core/utils/format.dart';
import '../../../core/utils/screen_wake.dart';
import '../../../l10n/app_localizations.dart';
import '../../widgets/call_video_view.dart';
import '../../widgets/call_screen_light.dart';
import '../../widgets/custom_notification.dart';
import '../../widgets/glossy_pill.dart';
import '../../widgets/hint_bubble.dart';
import '../../widgets/animated_slash_icon.dart';
import '../../widgets/lottie_slash_icon.dart';
import '../../widgets/sheet_helpers.dart';
import '../../widgets/small_spinner.dart';
import 'call_mask_sheet.dart';
import 'call_mic_sheet.dart';
import 'call_lighting_sheet.dart';
import 'call_participants_sheet.dart';
import 'promax_hub.dart';
import '../../../core/config/app_fonts.dart';
import '../../../core/utils/user_facing_error.dart';
import '../../widgets/chrome_glass.dart';
import '../../widgets/liquid_glass.dart';

class CallScreen extends StatefulWidget {
  final String name;
  final String? avatarUrl;
  final CallSession? session;
  final IncomingCall? incoming;
  final bool isGroup;
  final bool autoAccept;

  const CallScreen({
    super.key,
    required this.name,
    this.avatarUrl,
    this.session,
    this.incoming,
    this.isGroup = false,
    this.autoAccept = false,
  });

  @override
  State<CallScreen> createState() => _CallScreenState();
}

class _CallScreenState extends State<CallScreen> with TickerProviderStateMixin {
  CallSession? _session;
  StreamSubscription<CallSessionState>? _stateSub;
  StreamSubscription<void>? _canceledSub;
  StreamSubscription<IncomingDecision>? _decisionSub;
  StreamSubscription<void>? _infoSub;
  StreamSubscription<void>? _proMaxSub;
  StreamSubscription<CallChatMessage>? _chatSub;
  StreamSubscription<MediaStream>? _remoteStreamSub;
  bool _chatOpen = false;
  CallSessionState _state = CallSessionState.connecting;
  bool _incomingPending = false;
  ProMaxVoice _incomingVoice = ProMaxVoice.normal;
  bool _showIncomingVoices = false;

  bool _isMuted = false;
  bool _isSpeaker = false;
  bool _selfOnMain = false;
  bool _lightOn = false;
  bool _lightBusy = false;
  CallLighting _lighting = const CallLighting();
  bool get _selfieLight =>
      _lightOn && _session?.frontCamera == true && _session?.localVideo == true;

  late final AnimationController _dotsController;
  late final AnimationController _videoController;
  final RTCVideoRenderer _remoteRenderer = RTCVideoRenderer();
  final RTCVideoRenderer _localRenderer = RTCVideoRenderer();
  final Map<int, RTCVideoRenderer> _tileRenderers = {};
  StreamSubscription<int>? _tileStreamSub;
  bool _rendererReady = false;
  bool _localRendererReady = false;
  bool _videoAttached = false;
  MediaStream? _pendingStream;

  Color? _seedKey;
  ColorScheme? _scheme;

  late String _name = widget.name;
  late String? _avatarUrl = widget.avatarUrl;

  final Map<int, _PeerInfo> _peerInfo = {};

  bool get _isGroup => widget.isGroup || (_session?.participantCount ?? 0) > 2;

  void _onTileStream(int id) {
    final stream = _session?.streamOf(id);
    final existing = _tileRenderers[id];
    if (existing != null) {
      existing.srcObject = stream;
      if (mounted) setState(() {});
      return;
    }
    if (stream == null) return;
    unawaited(_createTileRenderer(id, stream));
  }

  Future<void> _createTileRenderer(int id, MediaStream stream) async {
    final renderer = RTCVideoRenderer();
    await renderer.initialize();
    if (!mounted) {
      await renderer.dispose();
      return;
    }
    renderer.srcObject = stream;
    _tileRenderers[id] = renderer;
    setState(() {});
  }

  RTCVideoRenderer? _tileRenderer(CallParticipant p) {
    if (p.isSelf) return null;
    final own = _tileRenderers[p.id];
    final src = own?.srcObject;
    if (src != null && src.getVideoTracks().isNotEmpty) return own;
    return _tileVideoReady ? _remoteRenderer : null;
  }

  bool get _tileVideoReady {
    if (_session?.topology == 'SERVER') return false;
    final others = (_session?.participants ?? const <CallParticipant>[])
        .where((x) => !x.isSelf)
        .length;
    if (others != 1) return false;
    final src = _remoteRenderer.srcObject;
    return src != null && src.getVideoTracks().isNotEmpty;
  }

  @override
  void initState() {
    super.initState();
    unawaited(_loadLighting());
    ActiveCall.instance.enterScreen();
    unawaited(ScreenWake.instance.acquire(this));
    _dotsController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1400),
    )..repeat();
    _videoController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 420),
    );
    _remoteRenderer.addListener(_reportPipSize);
    _initRenderer();

    _incomingPending = widget.session == null && widget.incoming != null;
    if (widget.session != null) _bind(widget.session!);

    final incoming = widget.incoming;
    if (incoming != null && (_name.isEmpty || _avatarUrl == null)) {
      _resolvePeerInfo(incoming.callerId);
    }
    if (incoming != null) {
      _canceledSub = CallController.instance.incomingCanceled.listen((_) {
        if (mounted && _incomingPending) _close();
      });
      _decisionSub = CallController.instance.incomingDecisions.listen((d) {
        if (!mounted || !_incomingPending) return;
        if (d.call.conversationId != incoming.conversationId) return;
        unawaited(d.accept ? _accept() : _decline());
      });
    }
    if (widget.autoAccept && incoming != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _incomingPending) _accept();
      });
    } else if (_incomingPending) {
      unawaited(CallTones.instance.play(CallTone.ringtone));
    }
    if (_desktop) unawaited(_countCameras());
    _lifecycle = AppLifecycleListener(onResume: _reportScreenShareInterruption);
  }

  bool get _desktop =>
      defaultTargetPlatform == TargetPlatform.windows ||
      defaultTargetPlatform == TargetPlatform.linux ||
      defaultTargetPlatform == TargetPlatform.macOS;

  int _cameraCount = 0;

  Future<void> _countCameras() async {
    final cameras = await CameraDevices.cameras();
    if (mounted) setState(() => _cameraCount = cameras.length);
  }

  Future<void> _resolvePeerInfo(int id) async {
    var name = ContactCache.get(id);
    var avatar = ContactCache.getAvatar(id);
    if (name == null || avatar == null) {
      final info = await ContactInfoFetch.get(id);
      if (info != null) {
        name ??= info.displayName;
        avatar ??= info.avatarUrl;
        if (name != null) ContactCache.put(id, name);
        ContactCache.putAvatar(id, avatar);
      }
    }
    if (!mounted) return;
    setState(() {
      if (name != null && name.isNotEmpty) _name = name;
      if (avatar != null && avatar.isNotEmpty) _avatarUrl = avatar;
    });
    _publishActiveCall();
  }

  Future<void> _initRenderer() async {
    await _remoteRenderer.initialize();
    await _localRenderer.initialize();
    if (!mounted) return;
    _rendererReady = true;
    _localRendererReady = true;
    if (_pendingStream != null) {
      _remoteRenderer.srcObject = _pendingStream;
      _pendingStream = null;
    }
    _syncLocalPreview();
    setState(() {});
  }

  void _reportPipSize() {
    CallPip.instance.reportVideoSize(
      _remoteRenderer.videoWidth,
      _remoteRenderer.videoHeight,
    );
  }

  void _attachStream(MediaStream stream) {
    if (!_rendererReady) {
      _pendingStream = stream;
      return;
    }
    final hasVideo = stream.getVideoTracks().isNotEmpty;
    if (!identical(_remoteRenderer.srcObject, stream)) {
      _remoteRenderer.srcObject = stream;
    } else if (hasVideo && !_videoAttached) {
      _remoteRenderer.srcObject = null;
      _remoteRenderer.srcObject = stream;
    } else {
      return;
    }
    if (hasVideo) _videoAttached = true;
    if (mounted) setState(() {});
  }

  void _syncVideo() {
    if (_session?.peerVideo == true) {
      _videoController.forward();
    } else {
      _videoController.reverse();
    }
  }

  ColorScheme _darkScheme(BuildContext context) {
    final seed = Theme.of(context).colorScheme.primary;
    if (_seedKey != seed || _scheme == null) {
      _seedKey = seed;
      _scheme = ColorScheme.fromSeed(
        seedColor: seed,
        brightness: Brightness.dark,
      );
    }
    return _scheme!;
  }

  void _bind(CallSession session) {
    _session = session;
    _state = session.currentState;
    _syncTone(_state);
    _stateSub = session.stateStream.listen(_onState);
    _infoSub = session.infoUpdates.listen((_) {
      if (!mounted) return;
      _isMuted = session.isMuted;
      _resolveParticipants();
      _syncVideo();
      _syncLocalPreview();
      _isSpeaker = session.isSpeaker;
      setState(() {});
      _publishActiveCall();
    });
    _remoteStreamSub = session.remoteStreamStream.listen(_attachStream);
    _tileStreamSub = session.participantStreamUpdates.listen(_onTileStream);
    _proMaxSub = session.peerProMaxDetected.listen((_) => _showProMaxBadge());
    _chatSub = session.chatMessages.listen(_onChatMessage);
    if (session.peerIsProMax) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _showProMaxBadge());
    }
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _reportScreenShareInterruption(),
    );
    final existing = session.remoteStream;
    if (existing != null) _attachStream(existing);
    _resolveParticipants();
    _syncVideo();
    _isSpeaker = session.isSpeaker;
    _publishActiveCall();
    if (session.currentState == CallSessionState.ended) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _close());
    }
  }

  void _publishActiveCall() {
    final session = _session;
    if (session == null) return;
    ActiveCall.instance.attach(
      session: session,
      name: _name,
      avatarUrl: _avatarUrl,
      isGroup: _isGroup,
    );
  }

  void _showProMaxBadge() {
    if (!mounted) return;
    final l10n = AppLocalizations.of(context)!;
    showCustomNotification(context, l10n.callProMaxDetectedNotification);
  }

  void _onChatMessage(CallChatMessage message) {
    if (!mounted || message.mine || _chatOpen) return;
    showCustomNotification(context, message.text);
  }

  Future<void> _openProMaxHub() async {
    final session = _session;
    if (session == null) return;
    setState(() => _chatOpen = true);
    await showProMaxHub(
      context,
      session: session,
      scheme: _darkScheme(context),
    );
    if (mounted) setState(() => _chatOpen = false);
  }

  void _resolveParticipants() {
    final session = _session;
    if (session == null) return;
    for (final p in session.participants) {
      final ext = p.externalId;
      if (ext == null || p.isSelf || _peerInfo.containsKey(ext)) continue;
      _peerInfo[ext] = const _PeerInfo(resolving: true);
      unawaited(_resolveParticipant(ext));
    }
  }

  Future<void> _resolveParticipant(int id) async {
    var name = ContactCache.get(id);
    var avatar = ContactCache.getAvatar(id);
    if (name == null) {
      final info = await ContactInfoFetch.get(id);
      if (info != null) {
        name = info.displayName;
        avatar ??= info.avatarUrl;
        if (name != null) ContactCache.put(id, name);
        ContactCache.putAvatar(id, avatar);
      }
    }
    if (!mounted) return;
    setState(() => _peerInfo[id] = _PeerInfo(name: name, avatar: avatar));
  }

  void _onState(CallSessionState state) {
    if (!mounted) return;
    setState(() => _state = state);
    _syncTone(state);
    if (state == CallSessionState.ended) _close();
  }

  void _syncTone(CallSessionState state) {
    if (state == CallSessionState.ringing &&
        _session?.role == CallRole.caller) {
      unawaited(CallTones.instance.play(CallTone.ringback));
    } else {
      unawaited(CallTones.instance.stop());
    }
  }

  Future<void> _accept() async {
    final incoming = widget.incoming;
    if (incoming == null || !_incomingPending) return;
    unawaited(CallTones.instance.stop());
    setState(() {
      _incomingPending = false;
      _state = CallSessionState.connecting;
    });
    try {
      final session = await CallController.instance.acceptIncoming(
        incoming,
        initialVoice: _incomingVoice,
      );
      if (!mounted) return;
      _bind(session);
      if (session.voiceEffect != _incomingVoice) {
        showCustomNotification(
          context,
          AppLocalizations.of(context)!.proMaxEffectFailed,
        );
      }
    } catch (_) {
      _close();
    }
  }

  Future<void> _decline() async {
    unawaited(CallTones.instance.stop());
    final incoming = widget.incoming;
    if (incoming != null) {
      await CallController.instance.rejectIncoming(incoming);
    }
    _close();
  }

  Future<void> _hangup() async {
    final session = _session;
    if (session != null) {
      await session.hangup();
    }
    _close();
  }

  void _close() {
    if (!mounted) return;
    Navigator.of(context).maybePop();
  }

  Future<void> _toggleMute() async {
    final next = !_isMuted;
    setState(() => _isMuted = next);
    await _session?.setMuted(next);
  }

  Future<void> _toggleSpeaker() async {
    final session = _session;
    if (session == null) return;
    final next = !session.isSpeaker;
    setState(() => _isSpeaker = next);
    await session.setSpeaker(next);
  }

  bool _videoBusy = false;
  final GlobalKey _screenShareKey = GlobalKey();
  late final AppLifecycleListener _lifecycle;

  Future<void> _toggleVideo() async {
    final session = _session;
    if (session == null || _videoBusy) return;
    final l10n = AppLocalizations.of(context)!;
    setState(() => _videoBusy = true);
    await WidgetsBinding.instance.endOfFrame;
    try {
      await session.setVideoEnabled(!session.localVideo);
    } catch (e) {
      if (mounted) {
        showCustomNotification(context, l10n.callCameraUnavailable(e));
      }
    } finally {
      _syncLocalPreview();
      if (mounted) setState(() => _videoBusy = false);
    }
  }

  Future<void> _toggleScreen() async {
    final session = _session;
    if (session == null || _videoBusy) return;
    final l10n = AppLocalizations.of(context)!;
    final starting = !session.localScreen;
    setState(() => _videoBusy = true);
    await WidgetsBinding.instance.endOfFrame;
    String? hint;
    try {
      await session.setScreenSharing(starting);
      if (starting && session.localScreen) {
        hint = session.screenShareFollowsApp
            ? l10n.callScreenShareStartedInApp
            : l10n.callScreenShareStarted;
      }
    } on ScreenShareException catch (e) {
      hint = switch (e.failure) {
        ScreenShareFailure.denied => l10n.callScreenShareDenied,
        ScreenShareFailure.service => l10n.callScreenShareServiceFailed,
        ScreenShareFailure.noPicture => l10n.callScreenShareNoPicture,
        ScreenShareFailure.capture => l10n.callScreenShareFailed(
          userFacingError(e.cause ?? e),
        ),
      };
    } catch (e) {
      hint = l10n.callScreenShareFailed(userFacingError(e));
    } finally {
      _syncLocalPreview();
      if (mounted) setState(() => _videoBusy = false);
    }
    if (hint != null) _showScreenShareHint(hint);
  }

  void _reportScreenShareInterruption() {
    if (!mounted || _session?.takeScreenShareInterruption() != true) return;
    _showScreenShareHint(
      AppLocalizations.of(context)!.callScreenShareStoppedInBackground,
    );
  }

  void _showScreenShareHint(String text) {
    if (!mounted) return;
    final anchor = _screenShareKey.currentContext;
    if (anchor == null) {
      showCustomNotification(context, text);
      return;
    }
    showHintBubble(anchor, text, duration: const Duration(seconds: 4));
  }

  void _syncLocalPreview() {
    if (!_localRendererReady) return;
    _localRenderer.srcObject = _session?.localVideoStream;
    if (_session?.localVideo != true && _session?.localScreen != true) {
      _selfOnMain = false;
    }
    if (_session?.localVideo != true && _lightOn) {
      _lightOn = false;
      unawaited(ProMaxEffects.restoreScreenBrightness());
    }
  }

  Future<void> _loadLighting() async {
    final value = await CallLighting.load();
    if (mounted) setState(() => _lighting = value);
  }

  Future<void> _turnLightOff() async {
    final session = _session;
    if (session?.effectsAvailable == true) {
      await ProMaxEffects.restoreScreenBrightness();
    }
    if (session?.localVideo == true && !session!.frontCamera) {
      await session.setCameraTorch(false);
    }
    if (mounted) setState(() => _lightOn = false);
  }

  Future<void> _toggleLight() async {
    final session = _session;
    if (session == null || !session.localVideo || _lightBusy) return;
    setState(() => _lightBusy = true);
    try {
      if (_lightOn) {
        await _turnLightOff();
      } else {
        if (session.frontCamera) {
          await ProMaxEffects.setScreenLight(_lighting.brightness);
        } else {
          await session.setCameraTorch(true);
        }
        if (mounted && identical(_session, session) && session.localVideo) {
          setState(() => _lightOn = true);
        } else {
          await ProMaxEffects.restoreScreenBrightness();
          if (!session.frontCamera) await session.setCameraTorch(false);
        }
      }
    } catch (_) {
      if (mounted) {
        showCustomNotification(
          context,
          'Не удалось включить подсветку выбранной камеры',
        );
      }
    } finally {
      if (mounted) setState(() => _lightBusy = false);
    }
  }

  Future<void> _showLighting() async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => FractionallySizedBox(
        heightFactor: 0.85,
        child: CallLightingSheet(
          initial: _lighting,
          onChanged: (value) {
            setState(() => _lighting = value);
            if (_lightOn && _session?.frontCamera == true) {
              unawaited(ProMaxEffects.setScreenLight(value.brightness));
            }
          },
        ),
      ),
    );
    await _lighting.save();
  }

  void _swapVideo() {
    if (_session?.localVideo != true && _session?.localScreen != true) return;
    setState(() => _selfOnMain = !_selfOnMain);
  }

  Future<void> _switchCamera() async {
    final session = _session;
    if (session == null || _videoBusy || !session.localVideo) return;
    final l10n = AppLocalizations.of(context)!;
    setState(() => _videoBusy = true);
    try {
      await _turnLightOff();
      await session.switchCamera();
    } catch (e) {
      if (mounted) {
        showCustomNotification(context, l10n.callCameraUnavailable(e));
      }
    } finally {
      _syncLocalPreview();
      if (mounted) setState(() => _videoBusy = false);
    }
  }

  Future<void> _showVoiceEffects() async {
    final session = _session;
    if (session == null) return;
    final l10n = AppLocalizations.of(context)!;
    final selected = await _chooseCallEffect(
      l10n.proMaxCallVoice,
      _voiceNames(l10n),
      session.voiceEffect.index,
    );
    if (selected == null || !mounted || _session != session) return;
    try {
      await session.setVoiceEffect(ProMaxVoice.values[selected]);
      if (mounted) setState(() {});
    } catch (_) {
      if (mounted) showCustomNotification(context, l10n.proMaxEffectFailed);
    }
  }

  List<String> _voiceNames(AppLocalizations l10n) => [
    l10n.proMaxVoiceNormal,
    l10n.proMaxVoiceDeep,
    l10n.proMaxVoiceHelium,
    l10n.proMaxVoiceRobot,
    l10n.proMaxVoiceRadio,
  ];

  Future<void> _showFaceMasks() async {
    final session = _session;
    if (session == null || !session.localVideo) return;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (_) => CallMaskSheet(
        initial: session.faceMask,
        onSelected: (mask) => _applyFaceMask(session, mask),
      ),
    );
  }

  Future<bool> _applyFaceMask(CallSession session, ProMaxMask mask) async {
    if (!mounted || _session != session || !session.localVideo) return false;
    try {
      await session.setFaceMask(mask);
      if (mounted) setState(() {});
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<int?> _chooseCallEffect(
    String title,
    List<String> labels,
    int selected,
  ) {
    return showModalBottomSheet<int>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) {
        final cs = Theme.of(sheetContext).colorScheme;
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(
                    title,
                    style: const TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                for (var index = 0; index < labels.length; index++)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: ListTile(
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(18),
                      ),
                      tileColor: selected == index
                          ? cs.primaryContainer
                          : cs.surfaceContainerHigh,
                      title: Text(labels[index]),
                      trailing: selected == index
                          ? Icon(Symbols.check_circle, color: cs.primary)
                          : null,
                      onTap: () => Navigator.pop(sheetContext, index),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  void dispose() {
    if (_session?.effectsAvailable == true) {
      unawaited(ProMaxEffects.restoreScreenBrightness());
    }
    if (_lightOn && _session?.frontCamera == false) {
      unawaited(_session!.setCameraTorch(false));
    }
    _lifecycle.dispose();
    ActiveCall.instance.leaveScreen();
    unawaited(ScreenWake.instance.release(this));
    unawaited(CallTones.instance.stop());
    _stateSub?.cancel();
    _canceledSub?.cancel();
    _decisionSub?.cancel();
    _infoSub?.cancel();
    _proMaxSub?.cancel();
    _chatSub?.cancel();
    _remoteStreamSub?.cancel();
    _tileStreamSub?.cancel();
    for (final renderer in _tileRenderers.values) {
      renderer.srcObject = null;
      renderer.dispose();
    }
    _tileRenderers.clear();
    _dotsController.dispose();
    _videoController.dispose();
    _remoteRenderer.removeListener(_reportPipSize);
    if (_rendererReady) _remoteRenderer.srcObject = null;
    _remoteRenderer.dispose();
    if (_localRendererReady) _localRenderer.srcObject = null;
    _localRenderer.dispose();
    super.dispose();
  }

  void _showParticipants() {
    final session = _session;
    if (session == null) return;
    final l10n = AppLocalizations.of(context)!;
    showCallParticipantsSheet(
      context,
      session: session,
      scheme: _darkScheme(context),
      resolve: (p) {
        if (p.isSelf) {
          return CallParticipantView(
            name: l10n.callParticipantYou,
            avatarUrl: _avatarUrl,
          );
        }
        final ext = p.externalId;
        final info = ext != null ? _peerInfo[ext] : null;
        return CallParticipantView(
          name: info?.name?.isNotEmpty == true
              ? info!.name!
              : l10n.callParticipantFallback,
          avatarUrl: info?.avatar,
        );
      },
    );
  }

  void _showMicrophones() {
    final session = _session;
    if (session == null) return;
    showCallMicrophoneSheet(
      context,
      session: session,
      scheme: _darkScheme(context),
    );
  }

  void _showInfoSheet() {
    final cs = _darkScheme(context);
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      backgroundColor: cs.surfaceContainerHigh,
      shape: kSheetShape,
      builder: (_) => Theme(
        data: Theme.of(context).copyWith(colorScheme: cs),
        child: _CallInfoSheet(
          session: _session,
          incoming: widget.incoming,
          name: _displayName,
          renderer: _remoteRenderer,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = _darkScheme(context);
    final group = _isGroup && !_incomingPending;

    final Widget body = group && !_selfOnMain
        ? _buildGroupBody(cs)
        : AnimatedBuilder(
            animation: _videoController,
            builder: (context, _) => _buildBody(
              cs,
              avatar: _buildAvatar(cs),
              name: _buildName(cs),
              status: _buildStatus(cs),
              peerBar: _peerStateBar(cs),
              controls: _buildControls(cs),
            ),
          );

    return Theme(
      data: Theme.of(context).copyWith(colorScheme: cs),
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle.light.copyWith(
          statusBarColor: Colors.transparent,
          systemNavigationBarColor: cs.surface,
          systemNavigationBarIconBrightness: Brightness.light,
        ),
        child: Scaffold(
          backgroundColor: cs.surface,
          body: Stack(
            children: [
              body,
              if (_session?.localVideo == true || _session?.localScreen == true)
                _localPreview(cs),
            ],
          ),
        ),
      ),
    );
  }

  Widget _localPreview(ColorScheme cs) {
    final renderer = _selfOnMain ? _remoteRenderer : _localRenderer;
    return Positioned(
      right: 16,
      top: MediaQuery.of(context).padding.top + 56,
      child: SafeArea(
        child: GestureDetector(
          onTap: _swapVideo,
          child: Container(
            width: 96,
            height: 140,
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              color: cs.surfaceContainerHighest,
              border: Border.all(color: cs.outlineVariant, width: 1),
            ),
            child: renderer.srcObject != null
                ? CallVideoView(
                    renderer: renderer,
                    mirror:
                        !_selfOnMain &&
                        _session?.localScreen != true &&
                        _session?.frontCamera == true,
                    objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
                    placeholder: _localPreviewIcon(cs),
                  )
                : _localPreviewIcon(cs),
          ),
        ),
      ),
    );
  }

  Widget _localPreviewIcon(ColorScheme cs) => Center(
    child: Icon(
      _session?.localScreen == true ? Symbols.screen_share : Symbols.videocam,
      color: cs.onSurfaceVariant,
      size: 28,
    ),
  );

  Widget _buildGroupBody(ColorScheme cs) {
    final l10n = AppLocalizations.of(context)!;
    final participants = _session?.participants ?? const <CallParticipant>[];
    return Stack(
      fit: StackFit.expand,
      children: [
        if (_selfieLight)
          Positioned.fill(child: CallScreenLight(lighting: _lighting)),
        SafeArea(
          child: Column(
            children: [
              _buildTopBar(cs, 0),
              const SizedBox(height: 4),
              _groupHeader(cs, participants.length),
              const SizedBox(height: 8),
              Expanded(
                child: participants.isEmpty
                    ? Center(
                        child: _statusWithDots(cs, l10n.callStatusConnecting),
                      )
                    : _participantGrid(cs, participants),
              ),
              const SizedBox(height: 12),
              _activeControls(cs),
              const SizedBox(height: 24),
            ],
          ),
        ),
      ],
    );
  }

  Widget _groupHeader(ColorScheme cs, int count) {
    final l10n = AppLocalizations.of(context)!;
    final String subtitle;
    if (count == 0) {
      subtitle = l10n.callGroupConnecting;
    } else if (count <= 1) {
      subtitle = l10n.callGroupWaitingParticipants;
    } else {
      subtitle = l10n.chatCallParticipants(count);
    }
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Column(
        children: [
          Text(
            _displayName,
            textAlign: TextAlign.center,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: cs.onSurface,
              fontSize: 24,
              fontWeight: FontWeight.w700,
              fontFamily: displayFontOf(context),
            ),
          ),
          const SizedBox(height: 2),
          InkWell(
            onTap: count > 0 ? _showParticipants : null,
            borderRadius: BorderRadius.circular(8),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    subtitle,
                    style: TextStyle(color: cs.onSurfaceVariant, fontSize: 14),
                  ),
                  if (count > 0) ...[
                    const SizedBox(width: 4),
                    Icon(
                      Symbols.chevron_right,
                      size: 16,
                      color: cs.onSurfaceVariant,
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _participantGrid(ColorScheme cs, List<CallParticipant> ps) {
    final cols = ps.length <= 1
        ? 1
        : ps.length <= 4
        ? 2
        : 3;
    return GridView.count(
      crossAxisCount: cols,
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 4),
      mainAxisSpacing: 14,
      crossAxisSpacing: 14,
      childAspectRatio: 0.84,
      children: [for (final p in ps) _participantTile(cs, p)],
    );
  }

  Widget _participantTile(ColorScheme cs, CallParticipant p) {
    final l10n = AppLocalizations.of(context)!;
    final ext = p.externalId;
    final info = ext != null ? _peerInfo[ext] : null;
    final name = p.isSelf
        ? l10n.callParticipantYou
        : (info?.name?.isNotEmpty == true
              ? info!.name!
              : l10n.callParticipantFallback);
    final url = p.isSelf ? _avatarUrl : info?.avatar;
    final muted = p.isSelf ? _isMuted : !p.audioEnabled;
    final speaking = !muted && _session?.isSpeaking(p.id) == true;
    final renderer = _tileRenderer(p);
    final showVideo =
        !p.isSelf && (p.videoEnabled || p.screenSharing) && renderer != null;

    return GlossyPill(
      color: cs.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(20),
      depth: 6,
      borderSide: speaking
          ? const BorderSide(color: kSuccessGreen, width: 2.5)
          : null,
      padding: EdgeInsets.all(showVideo ? 0 : 12),
      child: showVideo
          ? _videoTile(cs, renderer, name, muted, p.handRaised, p.screenSharing)
          : _avatarTile(cs, name, url, muted, p.handRaised, p.screenSharing),
    );
  }

  Widget _avatarTile(
    ColorScheme cs,
    String name,
    String? url,
    bool muted,
    bool hand,
    bool screen,
  ) {
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final size = constraints.biggest.shortestSide.clamp(48.0, 96.0);
              return Center(
                child: SizedBox(
                  width: size,
                  height: size,
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      _circleAvatar(size, cs, name: name, url: url),
                      if (hand)
                        Positioned(
                          top: -2,
                          right: -2,
                          child: _tileBadge(
                            cs,
                            Symbols.front_hand,
                            cs.tertiaryContainer,
                            cs.onTertiaryContainer,
                          ),
                        ),
                      if (screen)
                        Positioned(
                          top: -2,
                          left: -2,
                          child: _tileBadge(
                            cs,
                            Symbols.screen_share,
                            cs.primaryContainer,
                            cs.onPrimaryContainer,
                          ),
                        ),
                      if (muted)
                        Positioned(
                          bottom: -2,
                          right: -2,
                          child: _tileBadge(
                            cs,
                            Symbols.mic_off,
                            cs.surfaceContainerHighest,
                            cs.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
        const SizedBox(height: 8),
        Text(
          name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: cs.onSurface,
            fontSize: 13,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }

  Widget _videoTile(
    ColorScheme cs,
    RTCVideoRenderer renderer,
    String name,
    bool muted,
    bool hand,
    bool screen,
  ) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(20),
      child: Stack(
        fit: StackFit.expand,
        children: [
          CallVideoView(
            renderer: renderer,
            objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
            placeholder: ColoredBox(color: cs.surfaceContainerHighest),
          ),
          Positioned(
            left: 8,
            right: 8,
            bottom: 8,
            child: Row(
              children: [
                if (muted)
                  Padding(
                    padding: const EdgeInsets.only(right: 4),
                    child: Icon(
                      Symbols.mic_off,
                      size: 16,
                      color: Colors.white,
                      fill: 1,
                    ),
                  ),
                Flexible(
                  child: Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      shadows: [Shadow(blurRadius: 4, color: Colors.black)],
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (hand)
            Positioned(
              top: 8,
              right: 8,
              child: _tileBadge(
                cs,
                Symbols.front_hand,
                cs.tertiaryContainer,
                cs.onTertiaryContainer,
              ),
            ),
          if (screen)
            Positioned(
              top: 8,
              left: 8,
              child: _tileBadge(
                cs,
                Symbols.screen_share,
                cs.primaryContainer,
                cs.onPrimaryContainer,
              ),
            ),
        ],
      ),
    );
  }

  Widget _tileBadge(ColorScheme cs, IconData icon, Color bg, Color fg) {
    return Container(
      padding: const EdgeInsets.all(5),
      decoration: BoxDecoration(
        color: bg,
        shape: BoxShape.circle,
        border: Border.all(color: cs.surface, width: 2),
      ),
      child: Icon(icon, size: 14, color: fg, fill: 1),
    );
  }

  Widget _buildBody(
    ColorScheme cs, {
    required Widget avatar,
    required Widget name,
    required Widget status,
    required Widget? peerBar,
    required Widget controls,
  }) {
    final t = _selfOnMain
        ? 1.0
        : Curves.easeInOut.transform(_videoController.value);
    final renderer = _selfOnMain ? _localRenderer : _remoteRenderer;
    final showVideo = t > 0.001 && renderer.srcObject != null;

    return Stack(
      fit: StackFit.expand,
      children: [
        if (showVideo)
          Center(
            child: Opacity(
              opacity: t,
              child: FractionallySizedBox(
                widthFactor: 0.62 + 0.38 * t,
                heightFactor: 0.46 + 0.54 * t,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(24 * (1 - t)),
                  child: RepaintBoundary(
                    child: CallVideoView(
                      renderer: renderer,
                      mirror:
                          _selfOnMain &&
                          _session?.localScreen != true &&
                          _session?.frontCamera == true,
                      objectFit:
                          (_selfOnMain
                              ? _session?.localScreen == true
                              : _session?.participants.any(
                                      (p) => !p.isSelf && p.screenSharing,
                                    ) ==
                                    true)
                          ? RTCVideoViewObjectFit.RTCVideoViewObjectFitContain
                          : RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
                    ),
                  ),
                ),
              ),
            ),
          ),
        if (t > 0.001)
          IgnorePointer(
            child: Opacity(opacity: t, child: _videoScrim(cs)),
          ),
        if (_selfieLight)
          Positioned.fill(child: CallScreenLight(lighting: _lighting)),
        SafeArea(
          child: Column(
            children: [
              _buildTopBar(cs, t),
              const Spacer(flex: 2),
              _collapse(t, avatar),
              SizedBox(height: 36 * (1 - t)),
              _collapse(t, name),
              SizedBox(height: 12 * (1 - t)),
              _collapse(t, status),
              if (peerBar != null) ...[
                SizedBox(height: 14 * (1 - t)),
                _collapse(t, peerBar),
              ],
              const Spacer(flex: 5),
              controls,
              const SizedBox(height: 24),
            ],
          ),
        ),
      ],
    );
  }

  Widget _collapse(double t, Widget child) {
    if (t <= 0.001) return child;
    if (t >= 0.999) return const SizedBox.shrink();
    return Opacity(
      opacity: 1 - t,
      child: ClipRect(
        child: Align(
          alignment: Alignment.topCenter,
          heightFactor: 1 - t,
          child: child,
        ),
      ),
    );
  }

  Widget _videoScrim(ColorScheme cs) {
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            cs.surface.withValues(alpha: 0.55),
            Colors.transparent,
            Colors.transparent,
            cs.surface.withValues(alpha: 0.65),
          ],
          stops: const [0.0, 0.34, 0.70, 1.0],
        ),
      ),
    );
  }

  Widget _buildTopBar(ColorScheme cs, double t) {
    final l10n = AppLocalizations.of(context)!;
    final showTimer =
        t > 0.001 &&
        _session != null &&
        _state == CallSessionState.active &&
        _session!.mediaConnected;
    return Container(
      height: 48,
      decoration: _selfieLight
          ? BoxDecoration(
              color: cs.surface.withValues(alpha: 0.9),
              borderRadius: BorderRadius.circular(24),
            )
          : null,
      child: Stack(
        children: [
          Align(
            alignment: Alignment.centerLeft,
            child: IconButton(
              onPressed: () => Navigator.of(context).maybePop(),
              tooltip: l10n.callTooltipMinimize,
              icon: Icon(
                Symbols.close_fullscreen,
                color: cs.onSurface,
                weight: 500,
                size: 26,
              ),
            ),
          ),
          if (_session != null)
            Align(
              alignment: Alignment.centerRight,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_session?.peerIsProMax == true)
                    IconButton(
                      onPressed: _openProMaxHub,
                      tooltip: l10n.callTooltipProMaxHub,
                      icon: Icon(
                        Symbols.auto_awesome,
                        color: cs.primary,
                        weight: 500,
                        size: 26,
                      ),
                    ),
                  IconButton(
                    onPressed: _showMicrophones,
                    tooltip: l10n.callTooltipMicrophone,
                    icon: Icon(
                      Symbols.settings_voice,
                      color: cs.onSurface,
                      weight: 500,
                      size: 26,
                    ),
                  ),
                  IconButton(
                    onPressed: _showInfoSheet,
                    tooltip: l10n.callInfoTitle,
                    icon: Icon(
                      Symbols.info,
                      color: cs.onSurface,
                      weight: 500,
                      size: 26,
                    ),
                  ),
                ],
              ),
            ),
          if (showTimer)
            Align(
              alignment: Alignment.center,
              child: Opacity(
                opacity: t,
                child: _ElapsedText(
                  session: _session!,
                  style: TextStyle(
                    color: cs.onSurface,
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget? _peerStateBar(ColorScheme cs) {
    final l10n = AppLocalizations.of(context)!;
    final session = _session;
    if (session == null) return null;
    final pills = <Widget>[
      if (session.peerMuted)
        _statePill(cs, Symbols.mic_off, l10n.callPeerMicOff),
      if (session.peerVideo)
        _statePill(cs, Symbols.videocam, l10n.callPeerCameraOn),
    ];
    if (pills.isEmpty) return null;
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      alignment: WrapAlignment.center,
      children: pills,
    );
  }

  Widget _statePill(ColorScheme cs, IconData icon, String label) {
    return ChromeGlassBuilder(
      builder: (context, liquid) => GlossyPill(
        liquid: liquid,
        color: cs.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(100),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        depth: 5,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 16, color: cs.onSurfaceVariant, fill: 1),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                color: cs.onSurfaceVariant,
                fontSize: 13,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildAvatar(ColorScheme cs) {
    final avatarSize = (MediaQuery.of(context).size.shortestSide * 0.42).clamp(
      128.0,
      172.0,
    );
    return _avatarCircle(avatarSize, cs);
  }

  String get _displayName =>
      _name.isEmpty ? AppLocalizations.of(context)!.callUnknownName : _name;

  Widget _avatarCircle(double size, ColorScheme cs) =>
      _circleAvatar(size, cs, name: _displayName, url: _avatarUrl);

  Widget _circleAvatar(
    double size,
    ColorScheme cs, {
    required String name,
    String? url,
  }) {
    return Container(
      width: size,
      height: size,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: cs.surfaceContainerHighest,
        border: Border.all(
          color: Colors.white.withValues(alpha: 0.10),
          width: 1.5,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.35),
            blurRadius: 24,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: (url != null && url.isNotEmpty)
          ? CachedNetworkImage(
              imageUrl: url,
              fit: BoxFit.cover,
              memCacheWidth: 420,
              memCacheHeight: 420,
              errorWidget: (_, _, _) => _avatarFallback(size, cs, name),
            )
          : _avatarFallback(size, cs, name),
    );
  }

  Widget _avatarFallback(double size, ColorScheme cs, String name) {
    final letter = (name.isEmpty ? '?' : name[0]).toUpperCase();
    return Container(
      color: cs.primaryContainer,
      alignment: Alignment.center,
      child: Text(
        letter,
        style: TextStyle(
          color: cs.onPrimaryContainer,
          fontSize: size * 0.38,
          fontWeight: FontWeight.w600,
          fontFamily: displayFontOf(context),
        ),
      ),
    );
  }

  Widget _buildName(ColorScheme cs) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 32),
      child: Text(
        _displayName,
        textAlign: TextAlign.center,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: cs.onSurface,
          fontSize: 30,
          fontWeight: FontWeight.w600,
          fontFamily: displayFontOf(context),
          height: 1.1,
        ),
      ),
    );
  }

  Widget _buildStatus(ColorScheme cs) {
    final l10n = AppLocalizations.of(context)!;
    if (!_incomingPending && _state == CallSessionState.active) {
      final session = _session;
      if (session == null) return const SizedBox.shrink();
      if (!session.mediaConnected) {
        return _statusWithDots(cs, l10n.callStatusConnecting);
      }
      return _ElapsedText(
        session: session,
        style: TextStyle(
          color: cs.onSurfaceVariant,
          fontSize: 16,
          fontWeight: FontWeight.w500,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      );
    }

    if (_incomingPending) {
      return Text(
        l10n.callIncoming,
        style: TextStyle(color: cs.onSurfaceVariant, fontSize: 16),
      );
    }

    String text;
    switch (_state) {
      case CallSessionState.connecting:
        text = l10n.callStatusConnecting;
      case CallSessionState.ringing:
        text = l10n.callStatusRinging;
      case CallSessionState.active:
        text = '';
      case CallSessionState.ended:
        text = l10n.callStatusEnded;
    }

    return _statusWithDots(cs, text);
  }

  Widget _statusWithDots(ColorScheme cs, String text) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(text, style: TextStyle(color: cs.onSurfaceVariant, fontSize: 16)),
        const SizedBox(width: 4),
        _CallingDots(animation: _dotsController, color: cs.onSurfaceVariant),
      ],
    );
  }

  Widget _buildControls(ColorScheme cs) {
    if (_incomingPending) return _incomingControls(cs);
    return _activeControls(cs);
  }

  Widget _incomingControls(ColorScheme cs) {
    final l10n = AppLocalizations.of(context)!;
    final answer = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 56),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          _CallButton(
            icon: Symbols.call_end,
            label: l10n.callDecline,
            background: kDangerRed,
            foreground: Colors.white,
            glass: false,
            onTap: _decline,
          ),
          _CallButton(
            icon: Symbols.call,
            label: l10n.callAccept,
            background: kSuccessGreen,
            foreground: Colors.white,
            glass: false,
            onTap: _accept,
          ),
        ],
      ),
    );
    if (!ProMaxEffects.supported || widget.autoAccept) return answer;
    final names = _voiceNames(l10n);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        TextButton.icon(
          onPressed: () =>
              setState(() => _showIncomingVoices = !_showIncomingVoices),
          icon: const Icon(Symbols.record_voice_over),
          label: Text('${l10n.proMaxCallVoice} · ${names[_incomingVoice.index]}'),
        ),
        if (_showIncomingVoices)
          Wrap(
            spacing: 8,
            alignment: WrapAlignment.center,
            children: [
              for (final voice in ProMaxVoice.values)
                ChoiceChip(
                  label: Text(names[voice.index]),
                  selected: _incomingVoice == voice,
                  onSelected: (_) => setState(() {
                    _incomingVoice = voice;
                    _showIncomingVoices = false;
                  }),
                ),
            ],
          ),
        const SizedBox(height: 8),
        answer,
      ],
    );
  }

  Future<void> _showMoreControls() async {
    final session = _session;
    if (session == null) return;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) {
        Widget item(IconData icon, String label, VoidCallback action) =>
            ListTile(
              leading: Icon(icon),
              title: Text(label),
              onTap: () {
                Navigator.pop(sheetContext);
                action();
              },
            );
        return SafeArea(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (session.effectsAvailable)
                  item(
                    Symbols.record_voice_over,
                    'Изменить голос',
                    _showVoiceEffects,
                  ),
                if (session.effectsAvailable && session.localVideo)
                  item(
                    Symbols.face_retouching_natural,
                    'Маски для лица',
                    _showFaceMasks,
                  ),
                if (session.effectsAvailable)
                  item(
                    Symbols.tune,
                    'Настроить подсветку для селфи',
                    _showLighting,
                  ),
                item(Symbols.mic, 'Выбрать микрофон', _showMicrophones),
                item(Symbols.group, 'Участники звонка', _showParticipants),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _screenShareChip(
    ColorScheme cs,
    AppLocalizations l10n, {
    required bool liquid,
  }) {
    final sharing = _session?.localScreen == true;
    final foreground = sharing ? cs.onPrimary : cs.onSurface;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: ActionChip(
        key: _screenShareKey,
        avatar: LottieSlashIcon(
          asset: 'assets/lottie/ic_screen_share_on_to_off.json',
          slashed: sharing,
          color: foreground,
          size: 20,
        ),
        label: Text(
          sharing ? l10n.callScreenShareStopAction : l10n.callScreenShareAction,
          style: TextStyle(color: foreground),
        ),
        tooltip: sharing ? null : l10n.callScreenShareHint,
        backgroundColor: sharing
            ? cs.primary
            : (liquid ? Colors.transparent : cs.surfaceContainerHigh),
        side: liquid && !sharing ? BorderSide.none : null,
        onPressed: _videoBusy ? null : _toggleScreen,
      ),
    );
  }

  Widget _glassChipRow(Widget chips) {
    const radius = BorderRadius.all(Radius.circular(26));
    return LiquidGlassSurface(
      borderRadius: radius,
      child: ClipRRect(
        borderRadius: radius,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
          child: chips,
        ),
      ),
    );
  }

  Widget _activeControls(ColorScheme cs) {
    final l10n = AppLocalizations.of(context)!;
    final video = _session?.localVideo == true;
    return ChromeGlassBuilder(
      builder: (context, liquid) =>
          _activeControlsLayout(cs, l10n, video, liquid),
    );
  }

  Widget _activeControlsLayout(
    ColorScheme cs,
    AppLocalizations l10n,
    bool video,
    bool liquid,
  ) {
    Widget action(
      IconData icon,
      String label,
      VoidCallback onTap, {
      Widget? graphic,
      bool busy = false,
    }) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: ActionChip(
        avatar: graphic ?? Icon(icon, size: 20, color: cs.onSurface),
        label: Text(label),
        backgroundColor: liquid ? Colors.transparent : cs.surfaceContainerHigh,
        side: liquid ? BorderSide.none : null,
        onPressed: busy ? null : onTap,
      ),
    );
    final chips = SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          if (video && (!_desktop || _cameraCount > 1))
            action(
              Symbols.cameraswitch,
              'Камера',
              _switchCamera,
              busy: _videoBusy,
            ),
          if (video)
            action(
              Symbols.swap_horiz,
              _selfOnMain ? 'Собеседник крупно' : 'Я крупно',
              _swapVideo,
            ),
          if (video && _session?.effectsAvailable == true)
            action(
              Symbols.flash_on,
              'Свет',
              _toggleLight,
              busy: _lightBusy,
              graphic: LottieSlashIcon(
                asset: 'assets/lottie/ic_flash_on_to_off.json',
                slashed: !_lightOn,
                color: cs.onSurface,
                size: 20,
              ),
            ),
          _screenShareChip(cs, l10n, liquid: liquid),
          action(Symbols.more_horiz, 'Ещё', _showMoreControls),
        ],
      ),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          liquid ? _glassChipRow(chips) : chips,
          const SizedBox(height: 12),
          Row(
            children: [
              if (!_desktop)
                Expanded(
                  child: _CallButton(
                    icon: _isSpeaker ? Symbols.volume_up : Symbols.volume_down,
                    label: l10n.callSpeaker,
                    background: _isSpeaker
                        ? cs.primary
                        : cs.surfaceContainerHighest,
                    glassTint: _isSpeaker ? cs.primary : null,
                    foreground: _isSpeaker ? cs.onPrimary : cs.onSurface,
                    onTap: _toggleSpeaker,
                  ),
                ),
              Expanded(
                child: _CallButton(
                  icon: Symbols.videocam,
                  slashedIcon: Symbols.videocam_off,
                  slashed: !video,
                  label: l10n.callVideoLabel,
                  background: video ? cs.primary : cs.surfaceContainerHighest,
                  glassTint: video ? cs.primary : null,
                  foreground: video ? cs.onPrimary : cs.onSurface,
                  busy: _videoBusy,
                  onTap: _toggleVideo,
                ),
              ),
              Expanded(
                child: _CallButton(
                  icon: Symbols.mic,
                  slashedIcon: Symbols.mic_off,
                  slashed: _isMuted,
                  label: _isMuted
                      ? (CallNoMute.enabled
                            ? l10n.callMicStillLive
                            : l10n.callUnmute)
                      : l10n.callMute,
                  background: _isMuted
                      ? cs.primary
                      : cs.surfaceContainerHighest,
                  glassTint: _isMuted ? cs.primary : null,
                  foreground: _isMuted ? cs.onPrimary : cs.onSurface,
                  onTap: _toggleMute,
                  onLongPress: _showMicrophones,
                ),
              ),
              Expanded(
                child: _CallButton(
                  icon: Symbols.call_end,
                  label: l10n.callEndButton,
                  background: kDangerRed,
                  foreground: Colors.white,
                  glass: false,
                  onTap: _hangup,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _PeerInfo {
  final String? name;
  final String? avatar;
  final bool resolving;

  const _PeerInfo({this.name, this.avatar, this.resolving = false});
}

class _CallingDots extends StatelessWidget {
  final Animation<double> animation;
  final Color color;

  const _CallingDots({required this.animation, required this.color});

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: animation,
      builder: (context, _) {
        final v = animation.value;
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: List.generate(3, (i) {
            final phase = (v + i / 3) % 1.0;
            final alpha = 0.3 + 0.7 * (0.5 - 0.5 * cos(phase * 2 * pi));
            return Padding(
              padding: const EdgeInsets.symmetric(horizontal: 1.5),
              child: Container(
                width: 4,
                height: 4,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: color.withValues(alpha: alpha),
                ),
              ),
            );
          }),
        );
      },
    );
  }
}

class _CallButton extends StatelessWidget {
  final IconData icon;
  final IconData? slashedIcon;
  final bool slashed;
  final String label;
  final Color background;
  final Color foreground;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final bool busy;
  final bool glass;
  final Color? glassTint;

  const _CallButton({
    required this.icon,
    required this.label,
    required this.background,
    required this.foreground,
    required this.onTap,
    this.onLongPress,
    this.slashedIcon,
    this.slashed = false,
    this.busy = false,
    this.glass = true,
    this.glassTint,
  });

  Widget _buildIcon() {
    final crossed = slashedIcon;
    if (crossed == null) {
      return Icon(icon, color: foreground, size: 26, fill: 1);
    }
    return AnimatedSlashIcon(
      icon: icon,
      slashedIcon: crossed,
      slashed: slashed,
      color: foreground,
      size: 26,
      fill: 1,
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          width: 62,
          height: 62,
          child: ChromeGlassBuilder(
            builder: (context, liquid) => GlossyPill(
              liquid: liquid && glass,
              glassTint: glassTint,
              color: background,
              borderRadius: BorderRadius.circular(31),
              onTap: busy ? null : onTap,
              onLongPress: busy ? null : onLongPress,
              depth: 9,
              child: Center(
                child: busy
                    ? SmallSpinner(size: 22, color: foreground)
                    : _buildIcon(),
              ),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Text(
          label,
          style: TextStyle(
            color: cs.onSurfaceVariant,
            fontSize: 12,
            fontWeight: FontWeight.w500,
          ),
        ),
      ],
    );
  }
}

class _ElapsedText extends StatefulWidget {
  final CallSession session;
  final TextStyle style;

  const _ElapsedText({required this.session, required this.style});

  @override
  State<_ElapsedText> createState() => _ElapsedTextState();
}

class _ElapsedTextState extends State<_ElapsedText> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Text(
      formatSecondsMmSs(widget.session.elapsedSeconds, padMinutes: true),
      style: widget.style,
    );
  }
}

class _CallInfoSheet extends StatelessWidget {
  final CallSession? session;
  final IncomingCall? incoming;
  final String name;
  final RTCVideoRenderer renderer;

  const _CallInfoSheet({
    required this.session,
    required this.incoming,
    required this.name,
    required this.renderer,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final cs = Theme.of(context).colorScheme;
    final info = session?.info;

    final rows = <List<String>>[];
    void add(String k, String? v) {
      if (v != null && v.isNotEmpty) rows.add([k, v]);
    }

    add(l10n.callInfoClient, _clientLine(info));
    add(l10n.callInfoPlatform, info?.peerPlatform);
    add(l10n.callInfoCountry, incoming?.country);
    final isContact = incoming?.isContact;
    if (isContact != null) {
      add(
        l10n.callInfoInContacts,
        isContact ? l10n.callValueYes : l10n.callValueNo,
      );
    }
    add(l10n.callInfoPeerIp, info?.peerIp);
    add(l10n.callInfoPeerNetwork, info?.peerNetwork);
    add(l10n.callInfoPath, info?.path);
    add(l10n.callInfoCodec, info?.audioCodec);
    add(l10n.callInfoServer, info?.region);
    add(l10n.callInfoTopology, info?.topology);
    add(l10n.callInfoConversationId, info?.conversationId);
    if (info?.dtlsFingerprint != null) {
      add('DTLS', _shortFp(info!.dtlsFingerprint!));
    }
    if (session != null) {
      add(
        l10n.callInfoStatus,
        session!.mediaConnected
            ? l10n.callStatusValueConnected
            : l10n.callStatusValueConnecting,
      );
      add(
        l10n.callInfoPeerMic,
        session!.peerMuted ? l10n.callMicValueOff : l10n.callMicValueOn,
      );
      add(
        l10n.callInfoPeerCamera,
        session!.peerCamera ? l10n.callCameraValueOn : l10n.callCameraValueOff,
      );
    }

    final vtracks = renderer.srcObject?.getVideoTracks().length ?? 0;
    add(
      l10n.callInfoVideoTrack,
      vtracks > 0 ? l10n.callInfoVideoTrackPresent(vtracks) : l10n.callValueNo,
    );
    final w = renderer.value.width.toInt();
    final h = renderer.value.height.toInt();
    add(l10n.callInfoVideoSize, (w > 0 && h > 0) ? '$w×$h' : '—');
    add(
      l10n.callInfoFrameRendering,
      renderer.renderVideo ? l10n.callValueYes : l10n.callValueNo,
    );

    final badges = <Widget>[
      _badge(cs, Symbols.call, l10n.callBadgeAudio),
      if (session?.mediaConnected == true)
        _badge(cs, Symbols.enhanced_encryption, 'DTLS-SRTP'),
      if (info?.record == true)
        _badge(cs, Symbols.radio_button_checked, l10n.callBadgeRecording),
      if (info?.denoise == true)
        _badge(cs, Symbols.noise_control_on, l10n.callBadgeNoiseSuppression),
      if (info?.animoji == true)
        _badge(cs, Symbols.mood, l10n.callBadgeAnimoji),
    ];

    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                l10n.callInfoTitle,
                style: TextStyle(
                  color: cs.onSurface,
                  fontSize: 20,
                  fontWeight: FontWeight.w700,
                  fontFamily: displayFontOf(context),
                ),
              ),
              const SizedBox(height: 2),
              Text(
                name,
                style: TextStyle(color: cs.onSurfaceVariant, fontSize: 14),
              ),
              const SizedBox(height: 16),
              Wrap(spacing: 8, runSpacing: 8, children: badges),
              if (session?.mediaConnected == true) ...[
                const SizedBox(height: 10),
                Text(
                  l10n.callEncryptionScope,
                  style: TextStyle(
                    color: cs.onSurfaceVariant,
                    fontSize: 12,
                    height: 1.35,
                  ),
                ),
              ],
              const SizedBox(height: 16),
              if (rows.isEmpty)
                Text(
                  l10n.callInfoNoDataYet,
                  style: TextStyle(color: cs.onSurfaceVariant, fontSize: 14),
                ),
              for (final r in rows)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: 150,
                        child: Text(
                          r[0],
                          style: TextStyle(
                            color: cs.onSurfaceVariant,
                            fontSize: 13,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: SelectableText(
                          r[1],
                          style: TextStyle(
                            color: cs.onSurface,
                            fontSize: 14,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  String? _clientLine(CallInfo? info) {
    if (info == null) return null;
    final engine = info.peerEngine;
    if (engine == null || engine == 'неизвестно') return null;
    return engine;
  }

  String _shortFp(String fp) => fp.length > 34 ? '${fp.substring(0, 34)}…' : fp;

  Widget _badge(ColorScheme cs, IconData icon, String label) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(100),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 15, color: cs.onSurfaceVariant, fill: 1),
          const SizedBox(width: 6),
          Text(
            label,
            style: TextStyle(
              color: cs.onSurface,
              fontSize: 12,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }
}
