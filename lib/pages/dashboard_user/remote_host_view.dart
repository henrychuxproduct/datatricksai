import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:pointer_interceptor/pointer_interceptor.dart';

import '../../services/remote_host_service.dart';

class RemoteHostViewPage extends StatefulWidget {
  final String signalingUrl;
  final String roomId;
  final String secret;

  /// Returns the signed-in user's Firebase ID token, e.g.
  ///   () async => FirebaseAuth.instance.currentUser?.getIdToken()
  final Future<String?> Function()? idTokenProvider;

  const RemoteHostViewPage({
    super.key,
    required this.signalingUrl,
    required this.roomId,
    required this.secret,
    this.idTokenProvider,
  });

  @override
  State<RemoteHostViewPage> createState() => _RemoteHostViewPageState();
}

class _RemoteHostViewPageState extends State<RemoteHostViewPage> {
  final RemoteHostService _service = RemoteHostService();
  final RTCVideoRenderer _renderer = RTCVideoRenderer();
  final FocusNode _focusNode = FocusNode();

  String _status = 'Connecting...';
  bool _controlReady = false;
  bool _failed = false; // connection error / host went away

  // Drag state: which button (if any) is held, so moves in between
  // down/up are sent as mousemove and not as new clicks.
  String? _dragButton;
  Offset? _lastFrac;
  DateTime _lastMoveSent = DateTime.fromMillisecondsSinceEpoch(0);
  static const _moveThrottle = Duration(milliseconds: 16); // ~60fps

  // Wheel input is gathered for a few milliseconds and sent as one message,
  // so fast scrolling does not flood the connection and tiny trackpad
  // deltas are not lost.
  double _pendingScrollX = 0;
  double _pendingScrollY = 0;
  Timer? _scrollTimer;

  // Remembers which VK each physical key sent on key-down, so key-up
  // always releases the same one even if Ctrl/Shift was let go first.
  final Map<LogicalKeyboardKey, int> _downVk = {};

  static const Set<int> _modifierVks = {
    0xA0, 0xA1, 0xA2, 0xA3, 0xA4, 0xA5, 0x5B, 0x5C,
  };

  static final Map<LogicalKeyboardKey, int> _vkMap = _buildVkMap();

  static Map<LogicalKeyboardKey, int> _buildVkMap() {
    final m = <LogicalKeyboardKey, int>{
      LogicalKeyboardKey.enter: 0x0D,
      LogicalKeyboardKey.numpadEnter: 0x0D,
      LogicalKeyboardKey.backspace: 0x08,
      LogicalKeyboardKey.tab: 0x09,
      LogicalKeyboardKey.escape: 0x1B,
      LogicalKeyboardKey.space: 0x20,
      LogicalKeyboardKey.capsLock: 0x14,
      LogicalKeyboardKey.pageUp: 0x21,
      LogicalKeyboardKey.pageDown: 0x22,
      LogicalKeyboardKey.end: 0x23,
      LogicalKeyboardKey.home: 0x24,
      LogicalKeyboardKey.arrowLeft: 0x25,
      LogicalKeyboardKey.arrowUp: 0x26,
      LogicalKeyboardKey.arrowRight: 0x27,
      LogicalKeyboardKey.arrowDown: 0x28,
      LogicalKeyboardKey.insert: 0x2D,
      LogicalKeyboardKey.delete: 0x2E,
      LogicalKeyboardKey.metaLeft: 0x5B,
      LogicalKeyboardKey.metaRight: 0x5C,
      LogicalKeyboardKey.shiftLeft: 0xA0,
      LogicalKeyboardKey.shiftRight: 0xA1,
      LogicalKeyboardKey.controlLeft: 0xA2,
      LogicalKeyboardKey.controlRight: 0xA3,
      LogicalKeyboardKey.altLeft: 0xA4,
      LogicalKeyboardKey.altRight: 0xA5,
    };
    final fKeys = <LogicalKeyboardKey>[
      LogicalKeyboardKey.f1, LogicalKeyboardKey.f2, LogicalKeyboardKey.f3,
      LogicalKeyboardKey.f4, LogicalKeyboardKey.f5, LogicalKeyboardKey.f6,
      LogicalKeyboardKey.f7, LogicalKeyboardKey.f8, LogicalKeyboardKey.f9,
      LogicalKeyboardKey.f10, LogicalKeyboardKey.f11, LogicalKeyboardKey.f12,
    ];
    for (var i = 0; i < fKeys.length; i++) {
      m[fKeys[i]] = 0x70 + i; // VK_F1 = 0x70
    }
    return m;
  }

  /// With Ctrl/Alt/Win held, letters and digits must go as real key
  /// presses (so Ctrl+C, Ctrl+V, Alt+Tab ... work) instead of text.
  int? _letterDigitVk(LogicalKeyboardKey key) {
    final label = key.keyLabel;
    if (label.length != 1) return null;
    final c = label.toUpperCase().codeUnitAt(0);
    final isLetter = c >= 0x41 && c <= 0x5A;
    final isDigit = c >= 0x30 && c <= 0x39;
    return (isLetter || isDigit) ? c : null;
  }

  @override
  void initState() {
    super.initState();
    // On web, right-click would otherwise open the browser's own menu
    // instead of reaching the remote machine.
    if (kIsWeb) BrowserContextMenu.disableContextMenu();
    _focusNode.addListener(_onFocusChange);
    _renderer.onResize = () {
      if (mounted) setState(() {});
    };
    _init();
  }

  void _onFocusChange() {
    if (!_focusNode.hasFocus) {
      _service.releaseAllKeys();
      _downVk.clear();
    }
  }

  Future<void> _init() async {
    await _renderer.initialize();
    if (!mounted) return;

    _service.onRemoteStream = (stream) {
      if (mounted) setState(() => _renderer.srcObject = stream);
    };
    _service.onStatusChange = (s) {
      if (mounted) setState(() => _status = s);
    };
    _service.onControlChannelReady = () {
      if (mounted) {
        setState(() {
          _controlReady = true;
          _failed = false;
          _status = 'Connected - control active';
        });
      }
    };
    _service.onHostDisconnected = () {
      if (mounted) {
        setState(() {
          _controlReady = false;
          _failed = true;
          _renderer.srcObject = null;
          _status = 'The host disconnected.';
        });
      }
    };
    _service.onError = (e) {
      if (mounted) {
        setState(() {
          _controlReady = false;
          _failed = true;
          _status = e;
        });
      }
    };

    await _service.connect(
      signalingUrl: widget.signalingUrl,
      roomId: widget.roomId,
      secret: widget.secret,
      idTokenProvider: widget.idTokenProvider,
    );
  }

  /// Drops the current attempt and connects again (e.g. the host was not
  /// online yet when the page opened).
  Future<void> _retry() async {
    await _service.disconnect();
    if (!mounted) return;
    setState(() {
      _renderer.srcObject = null;
      _controlReady = false;
      _dragButton = null;
      _failed = false;
      _status = 'Connecting...';
    });
    await _service.connect(
      signalingUrl: widget.signalingUrl,
      roomId: widget.roomId,
      secret: widget.secret,
      idTokenProvider: widget.idTokenProvider,
    );
  }

  @override
  void dispose() {
    if (kIsWeb) BrowserContextMenu.enableContextMenu();
    _focusNode.removeListener(_onFocusChange);
    _focusNode.dispose();
    _scrollTimer?.cancel();
    _service.disconnect();
    _renderer.srcObject = null;
    _renderer.dispose();
    super.dispose();
  }

  /// Maps a position on the page to a 0..1 fraction of the actual video
  /// content, accounting for letterboxing. With [clamp] true, positions
  /// outside the video snap to its nearest edge (used while dragging and
  /// on release, so a button can never be left held down on the host).
  Offset? _mapToFraction(Offset local, Size container, {bool clamp = false}) {
    final videoW = _renderer.videoWidth.toDouble();
    final videoH = _renderer.videoHeight.toDouble();
    if (videoW == 0 || videoH == 0 || container.isEmpty) return null;

    final videoAspect = videoW / videoH;
    final containerAspect = container.width / container.height;

    double contentW, contentH, offsetX, offsetY;
    if (containerAspect > videoAspect) {
      contentH = container.height;
      contentW = contentH * videoAspect;
      offsetX = (container.width - contentW) / 2;
      offsetY = 0;
    } else {
      contentW = container.width;
      contentH = contentW / videoAspect;
      offsetX = 0;
      offsetY = (container.height - contentH) / 2;
    }

    double relX = local.dx - offsetX;
    double relY = local.dy - offsetY;
    final outside = relX < 0 || relY < 0 || relX > contentW || relY > contentH;
    if (outside && !clamp) return null;

    relX = relX.clamp(0.0, contentW).toDouble();
    relY = relY.clamp(0.0, contentH).toDouble();
    return Offset(relX / contentW, relY / contentH);
  }

  void _handlePointerDown(PointerDownEvent event, Size size) {
    _focusNode.requestFocus();
    if (!_controlReady) return;
    final frac = _mapToFraction(event.localPosition, size);
    if (frac == null) return;

    final button = (event.buttons & kSecondaryButton != 0) ? 'right' : 'left';
    _dragButton = button;
    _lastFrac = frac;
    _service.sendMouseDown(frac.dx, frac.dy, button: button);
  }

  void _handlePointerMove(PointerMoveEvent event, Size size) {
    if (!_controlReady || _dragButton == null) return;
    _sendThrottledMove(event.localPosition, size, clamp: true);
  }

  void _handlePointerHover(PointerHoverEvent event, Size size) {
    if (!_controlReady) return;
    _sendThrottledMove(event.localPosition, size);
  }

  void _sendThrottledMove(Offset pos, Size size, {bool clamp = false}) {
    final now = DateTime.now();
    if (now.difference(_lastMoveSent) < _moveThrottle) return;

    final frac = _mapToFraction(pos, size, clamp: clamp);
    if (frac == null) return;

    _lastMoveSent = now;
    _lastFrac = frac;
    _service.sendMouseMove(frac.dx, frac.dy);
  }

  void _handlePointerUp(PointerUpEvent event, Size size) {
    final button = _dragButton;
    _dragButton = null;
    if (!_controlReady || button == null) return;

    final frac =
        _mapToFraction(event.localPosition, size, clamp: true) ?? _lastFrac;
    if (frac == null) return;
    _service.sendMouseUp(frac.dx, frac.dy, button: button);
  }

  void _handlePointerCancel(PointerCancelEvent event) {
    final button = _dragButton;
    _dragButton = null;
    final frac = _lastFrac;
    if (!_controlReady || button == null || frac == null) return;
    _service.sendMouseUp(frac.dx, frac.dy, button: button);
  }

  void _handlePointerSignal(PointerSignalEvent event, Size size) {
    if (!_controlReady || event is! PointerScrollEvent) return;

    // The host scrolls whatever is under ITS cursor, so we must know where
    // our pointer is on the shared screen. Over the black bars: ignore.
    final frac = _mapToFraction(event.localPosition, size);
    if (frac == null) return;

    // Flutter reports scroll in logical pixels (browser delta / pixel ratio).
    // Multiply back so one wheel notch is the usual ~100, whatever the
    // display scaling or browser zoom is.
    final dpr = MediaQuery.of(context).devicePixelRatio;
    final dx = event.scrollDelta.dx * dpr;
    final dy = event.scrollDelta.dy * dpr;

    // Claim the wheel event. Without this Flutter tells the browser nobody
    // used it, and the browser then applies its own default action.
    GestureBinding.instance.pointerSignalResolver.register(event, (_) {
      _lastFrac = frac;
      _service.sendMouseMove(frac.dx, frac.dy); // park the host cursor here
      _queueScroll(dx, dy);
    });
  }

  void _queueScroll(double dx, double dy) {
    _pendingScrollX += dx;
    _pendingScrollY += dy;
    _scrollTimer ??= Timer(const Duration(milliseconds: 25), () {
      _scrollTimer = null;
      final sx = _pendingScrollX;
      final sy = _pendingScrollY;
      _pendingScrollX = 0;
      _pendingScrollY = 0;
      if (_controlReady && (sx != 0 || sy != 0)) _service.sendScroll(sx, sy);
    });
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (!_controlReady) return KeyEventResult.ignored;
    final key = event.logicalKey;

    if (event is KeyDownEvent || event is KeyRepeatEvent) {
      int? vk = _vkMap[key];
      final kb = HardwareKeyboard.instance;
      final shortcut = kb.isControlPressed || kb.isAltPressed || kb.isMetaPressed;
      if (vk == null && shortcut) vk = _letterDigitVk(key);

      if (vk != null) {
        // Do not spam repeats of held modifiers.
        if (event is KeyRepeatEvent && _modifierVks.contains(vk)) {
          return KeyEventResult.handled;
        }
        _downVk[key] = vk;
        _service.sendKeyDown(vk);
      } else if (event.character != null && event.character!.isNotEmpty) {
        _service.sendTypeChar(event.character!);
      }
      return KeyEventResult.handled;
    }

    if (event is KeyUpEvent) {
      final vk = _downVk.remove(key);
      if (vk != null) _service.sendKeyUp(vk);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  // --- UI ---------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF020408),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1400),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _buildHeader(),
                  const SizedBox(height: 12),
                  Expanded(child: _buildScreenArea()),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Back button (the only way out) + the "Verify Datatricks" title.
  /// Leaving the page disposes this State, which stops the feed.
  Widget _buildHeader() {
    return Row(
      children: [
        IconButton(
          tooltip: 'Back to dashboard',
          icon: const Icon(Icons.arrow_back_rounded, color: Colors.white),
          onPressed: () => Navigator.of(context).maybePop(),
        ),
        const SizedBox(width: 4),
        const Text(
          'Verify Datatricks',
          style: TextStyle(
            color: Colors.white,
            fontSize: 20,
            fontWeight: FontWeight.w800,
          ),
        ),
      ],
    );
  }

  /// The framed area that shows the remote screen and captures input.
  Widget _buildScreenArea() {
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: Colors.black,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0x1AFFFFFF)),
      ),
      child: Focus(
        focusNode: _focusNode,
        autofocus: true,
        onKeyEvent: _handleKey,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final size = constraints.biggest;
            return Listener(
              behavior: HitTestBehavior.opaque,
              onPointerDown: (e) => _handlePointerDown(e, size),
              onPointerMove: (e) => _handlePointerMove(e, size),
              onPointerUp: (e) => _handlePointerUp(e, size),
              onPointerCancel: _handlePointerCancel,
              onPointerHover: (e) => _handlePointerHover(e, size),
              onPointerSignal: (e) => _handlePointerSignal(e, size),
              child: MouseRegion(
                cursor: _controlReady
                    ? SystemMouseCursors.precise
                    : SystemMouseCursors.basic,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    Center(
                      child: _renderer.srcObject == null
                          ? _buildPlaceholder()
                          : RTCVideoView(
                              _renderer,
                              objectFit: RTCVideoViewObjectFit
                                  .RTCVideoViewObjectFitContain,
                            ),
                    ),
                    // On Flutter web the video is a browser <video> element
                    // that swallows every click before Flutter sees it. This
                    // transparent layer sits between the video and the
                    // Listener above, so mouse input reaches our handlers.
                    if (_renderer.srcObject != null)
                      Positioned.fill(
                        child: PointerInterceptor(
                          child: const SizedBox.expand(),
                        ),
                      ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildPlaceholder() {
    if (_failed) {
      return Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.desktop_access_disabled_rounded,
                color: Colors.white38, size: 44),
            const SizedBox(height: 14),
            Text(
              _status,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white70, fontSize: 15),
            ),
            const SizedBox(height: 18),
            ElevatedButton.icon(
              onPressed: _retry,
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: const Text('Try again'),
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF6366F1),
                foregroundColor: Colors.white,
                padding:
                    const EdgeInsets.symmetric(horizontal: 22, vertical: 14),
              ),
            ),
          ],
        ),
      );
    }
    return const CircularProgressIndicator(color: Colors.white54);
  }
}