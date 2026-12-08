import 'dart:async';
import 'dart:convert';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'http_signaling_client.dart';

// Address of the signaling API deployed on Vercel (api/remote.js).
// This is the stable production alias, not the per-deployment URL.
const String kRemoteHostSignalingUrl =
    'https://remote-signaling-lyart.vercel.app/api/remote';

// The always-on public room. Must equal PUBLIC_ROOM_ID on Vercel and
// kPublicRoomId in the host app. It is not a secret: viewers must still be
// signed in, and only the host app (which knows PUBLIC_ROOM_SECRET) can open it.
const String kPublicRoomId = 'datatricks-support-host';

// The server ignores the viewer secret for the public room, but the client
// always sends one, so this is just a filler value.
const String kPublicRoomViewerSecret = 'public-room-viewer-no-secret';

// Add a TURN server here if viewer and host are on networks that cannot
// reach each other directly (very common on mobile data / CGNAT). Example:
//   [{'urls': 'turn:turn.example.com:3478', 'username': 'u', 'credential': 'p'}]
// The SAME server must also be given to the host app.
const List<Map<String, dynamic>> kExtraIceServers = [];

/// Connects this website (the "viewer") to the Remote Host desktop app.
/// Setup messages travel through the Vercel signaling API; once the WebRTC
/// connection is up, video and input go directly peer-to-peer.
///
/// Needs http_signaling_client.dart in the same folder and `http` in pubspec.
class RemoteHostService {
  HttpSignalingClient? _signaling;
  RTCPeerConnection? _peerConnection;
  RTCDataChannel? _controlChannel;
  Timer? _helloTimer;
  Timer? _offerTimer;

  // Signaling messages are handled strictly one after another, so an ICE
  // candidate can never overtake the offer it belongs to.
  Future<void> _messageChain = Future.value();
  List<Map<String, dynamic>> _extraIceServers = const [];

  bool _hostReady = false;
  bool _remoteDescriptionSet = false;
  bool _connected = false;
  bool _intentionalClose = false;
  final List<RTCIceCandidate> _pendingIce = [];
  final Set<int> _heldKeys = <int>{};

  void Function(MediaStream stream)? onRemoteStream;
  void Function(String status)? onStatusChange;

  /// Fired once input is genuinely safe to send: the control channel is
  /// open AND the host has confirmed it is ready.
  void Function()? onControlChannelReady;
  void Function()? onHostDisconnected;
  void Function(String error)? onError;

  bool get isReady =>
      _hostReady &&
      _controlChannel?.state == RTCDataChannelState.RTCDataChannelOpen;

  /// [idTokenProvider] should return the signed-in user's Firebase ID token:
  ///   () async => FirebaseAuth.instance.currentUser?.getIdToken()
  Future<void> connect({
    required String signalingUrl,
    required String roomId,
    required String secret,
    Future<String?> Function()? idTokenProvider,
    List<Map<String, dynamic>> extraIceServers = kExtraIceServers,
  }) async {
    _intentionalClose = false;
    _extraIceServers = extraIceServers;

    if (signalingUrl.contains('your-project.vercel.app')) {
      onError?.call(
          'Signaling URL is not configured. Set kRemoteHostSignalingUrl in '
          'remote_host_service.dart to your deployed '
          'https://<project>.vercel.app/api/remote address.');
      return;
    }

    onStatusChange?.call('Contacting signaling server...');

    final client = HttpSignalingClient(
      endpoint: signalingUrl.trim(),
      roomId: roomId,
      role: 'viewer',
      secret: secret,
      idTokenProvider: idTokenProvider,
    );
    _signaling = client;
    client.onError = (e) => onError?.call(e);
    client.onMessage = _enqueueMessage;
    client.onEvent = (e) {
      if (e['type'] == 'host-left') {
        _hostReady = false;
        onHostDisconnected?.call();
      }
    };

    final joined = await client.open();
    if (joined == null) return; // error already reported (wrong secret, host offline, ...)

    // The page may have been closed while we were waiting on the network.
    if (_intentionalClose || _signaling != client) return;

    if (!await _createPeer(client)) return;

    client.startPolling();
    _armOfferTimer();
    onStatusChange?.call('Waiting for host...');
  }

  void _armOfferTimer() {
    _offerTimer?.cancel();
    _offerTimer = Timer(const Duration(seconds: 45), () {
      if (!_remoteDescriptionSet && !_intentionalClose) {
        onError?.call(
            'The host did not respond. Make sure the host app is sharing, then try again.');
      }
    });
  }

  /// Builds a fresh RTCPeerConnection and wires all of its callbacks.
  /// Events from an older, replaced connection are ignored.
  Future<bool> _createPeer(HttpSignalingClient client) async {
    final pc = await createPeerConnection({
      'iceServers': <Map<String, dynamic>>[
        {'urls': 'stun:stun.l.google.com:19302'},
        ..._extraIceServers,
      ],
    });
    if (_intentionalClose || _signaling != client) {
      await pc.close();
      return false;
    }
    _peerConnection = pc;

    pc.onTrack = (RTCTrackEvent event) async {
      if (_peerConnection != pc) return;
      if (event.streams.isNotEmpty) {
        onRemoteStream?.call(event.streams[0]);
      } else if (event.track.kind == 'video') {
        // Some platforms deliver the track without a stream: wrap it.
        final s = await createLocalMediaStream('remote-screen');
        await s.addTrack(event.track);
        if (_peerConnection == pc) onRemoteStream?.call(s);
      }
    };

    // The host creates the control channel; we receive it here.
    pc.onDataChannel = (RTCDataChannel channel) {
      if (_peerConnection != pc) return;
      _controlChannel = channel;
      channel.onMessage = _handleHostMessage;
      channel.onDataChannelState = (state) {
        if (_controlChannel != channel) return;
        if (state == RTCDataChannelState.RTCDataChannelOpen) {
          _startHelloLoop();
        } else if (state == RTCDataChannelState.RTCDataChannelClosed) {
          final wasReady = _hostReady;
          _hostReady = false;
          if (wasReady && !_intentionalClose) onHostDisconnected?.call();
        }
      };
      // It may already be open by the time we get it.
      if (channel.state == RTCDataChannelState.RTCDataChannelOpen) {
        _startHelloLoop();
      }
    };

    pc.onIceCandidate = (RTCIceCandidate candidate) {
      if (_peerConnection != pc) return;
      _signaling?.send({
        'type': 'ice',
        'candidate': candidate.candidate,
        'sdpMid': candidate.sdpMid,
        'sdpMLineIndex': candidate.sdpMLineIndex,
      });
    };

    pc.onConnectionState = (RTCPeerConnectionState state) {
      if (_peerConnection != pc) return;
      switch (state) {
        case RTCPeerConnectionState.RTCPeerConnectionStateConnected:
          _connected = true;
          // Signaling is only needed for setup. Keep polling for a few more
          // seconds so the last messages get acknowledged (otherwise stale
          // ones would confuse the next visit), then stop to save requests.
          final sig = _signaling;
          Future.delayed(const Duration(seconds: 3), () {
            if (_signaling == sig) sig?.stopPolling();
          });
          onStatusChange?.call('Connected');
          break;
        case RTCPeerConnectionState.RTCPeerConnectionStateDisconnected:
          onStatusChange?.call('Connection interrupted...');
          break;
        case RTCPeerConnectionState.RTCPeerConnectionStateFailed:
          _hostReady = false;
          if (_connected) {
            onHostDisconnected?.call();
          } else {
            onError?.call(
                'Connection failed. The two networks could not reach each other - '
                'a TURN server is usually needed (see kExtraIceServers).');
          }
          break;
        case RTCPeerConnectionState.RTCPeerConnectionStateClosed:
          if (_connected && !_intentionalClose) {
            _hostReady = false;
            onHostDisconnected?.call();
          }
          break;
        default:
          break;
      }
    };

    return true;
  }

  /// The host made a NEW offer (it restarted its side). The old connection
  /// can't be reused, so throw it away and start clean.
  Future<void> _resetPeer() async {
    final client = _signaling;
    if (client == null || _intentionalClose) return;

    _helloTimer?.cancel();
    _hostReady = false;
    _connected = false;
    _remoteDescriptionSet = false;
    _pendingIce.clear();

    final oldChannel = _controlChannel;
    final oldPc = _peerConnection;
    _controlChannel = null;
    _peerConnection = null;
    try {
      await oldChannel?.close();
    } catch (_) {}
    try {
      await oldPc?.close();
    } catch (_) {}

    await _createPeer(client);
    if (!client.isPolling) client.startPolling();
    _armOfferTimer();
    onStatusChange?.call('Host restarted the session - reconnecting...');
  }

  void _enqueueMessage(Map<String, dynamic> msg) {
    _messageChain = _messageChain.then((_) => _handleSignalingMessage(msg));
  }

  Future<void> _handleSignalingMessage(Map<String, dynamic> msg) async {
    try {
      switch (msg['type']) {
        case 'offer':
          if (_remoteDescriptionSet) await _resetPeer();
          final pc = _peerConnection;
          if (pc == null) return;
          await pc.setRemoteDescription(
            RTCSessionDescription(
                msg['sdp'] as String, (msg['sdpType'] as String?) ?? 'offer'),
          );
          _remoteDescriptionSet = true;
          _offerTimer?.cancel();
          for (final c in _pendingIce) {
            await _addCandidateSafely(pc, c);
          }
          _pendingIce.clear();

          final answer = await pc.createAnswer();
          await pc.setLocalDescription(answer);
          _signaling?.send(
              {'type': 'answer', 'sdp': answer.sdp, 'sdpType': answer.type});
          onStatusChange?.call('Answer sent - waiting for video...');
          break;

        case 'ice':
          final cand = msg['candidate'] as String?;
          if (cand == null || cand.isEmpty) return; // end-of-candidates
          final ice = RTCIceCandidate(
            cand,
            msg['sdpMid'] as String?,
            (msg['sdpMLineIndex'] as num?)?.toInt(),
          );
          final pc2 = _peerConnection;
          if (!_remoteDescriptionSet || pc2 == null) {
            _pendingIce.add(ice);
          } else {
            await _addCandidateSafely(pc2, ice);
          }
          break;
      }
    } catch (e) {
      onError?.call('Signaling message failed: $e');
    }
  }

  // A stale candidate from an earlier host session must not break the new one.
  Future<void> _addCandidateSafely(
      RTCPeerConnection pc, RTCIceCandidate c) async {
    try {
      await pc.addCandidate(c);
    } catch (_) {}
  }

  // --- Control channel handshake ---------------------------------------

  void _startHelloLoop() {
    _helloTimer?.cancel();
    var tries = 0;
    _sendControl({'type': 'hello'});
    _helloTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (_hostReady || ++tries > 15) {
        t.cancel();
        return;
      }
      _sendControl({'type': 'hello'});
    });
  }

  void _handleHostMessage(RTCDataChannelMessage message) {
    if (message.isBinary) return;
    try {
      final data = jsonDecode(message.text) as Map<String, dynamic>;
      if (data['type'] == 'meta' && data['ready'] != null && !_hostReady) {
        _hostReady = true;
        _helloTimer?.cancel();
        onControlChannelReady?.call();
      }
    } catch (_) {
      // Not a JSON meta message - ignore.
    }
  }

  void _sendControl(Map<String, dynamic> msg) {
    final ch = _controlChannel;
    if (ch == null || ch.state != RTCDataChannelState.RTCDataChannelOpen) return;
    ch.send(RTCDataChannelMessage(jsonEncode(msg)));
  }

  // --- Sending input to the host ----------------------------------------
  // fx / fy are fractions 0..1 of the video content; the host multiplies
  // them by the live size of the shared region.

  void sendMouseMove(double fx, double fy) => _sendMouse('mousemove', fx, fy);

  void sendClick(double fx, double fy) {
    sendMouseDown(fx, fy, button: 'left');
    sendMouseUp(fx, fy, button: 'left');
  }

  void sendRightClick(double fx, double fy) {
    sendMouseDown(fx, fy, button: 'right');
    sendMouseUp(fx, fy, button: 'right');
  }

  void sendMouseDown(double fx, double fy, {String button = 'left'}) =>
      _sendMouse('mousedown', fx, fy, button: button);

  void sendMouseUp(double fx, double fy, {String button = 'left'}) =>
      _sendMouse('mouseup', fx, fy, button: button);

  void _sendMouse(String action, double fx, double fy, {String? button}) {
    if (!isReady) return;
    _sendControl({
      'action': action,
      'fx': fx.clamp(0.0, 1.0),
      'fy': fy.clamp(0.0, 1.0),
      if (button != null) 'button': button,
    });
  }

  void sendScroll(double deltaX, double deltaY) {
    if (!isReady) return;
    _sendControl({'action': 'scroll', 'dx': deltaX, 'dy': deltaY});
  }

  void sendKeyDown(int vk) {
    if (!isReady) return;
    _heldKeys.add(vk);
    _sendControl({'action': 'keydown', 'vk': vk});
  }

  void sendKeyUp(int vk) {
    if (!isReady) return;
    _heldKeys.remove(vk);
    _sendControl({'action': 'keyup', 'vk': vk});
  }

  void sendTypeChar(String char) {
    if (!isReady || char.isEmpty) return;
    _sendControl({'action': 'typechar', 'char': char});
  }

  /// Releases every key this viewer has pressed (call on focus loss).
  void releaseAllKeys() {
    for (final vk in _heldKeys.toList()) {
      _sendControl({'action': 'keyup', 'vk': vk});
    }
    _heldKeys.clear();
  }

  Future<void> disconnect() async {
    _intentionalClose = true;
    _helloTimer?.cancel();
    _offerTimer?.cancel();
    releaseAllKeys();
    // Tell the host right away that we are leaving, so it can get ready for
    // the next visit instead of waiting for the connection to time out.
    _sendControl({'type': 'bye'});
    final signaling = _signaling;
    final channel = _controlChannel;
    final pc = _peerConnection;
    _signaling = null;
    _controlChannel = null;
    _peerConnection = null;
    try {
      await signaling?.close();
    } catch (_) {}
    if (channel != null) {
      await Future.delayed(const Duration(milliseconds: 150)); // let 'bye' go out
    }
    try {
      await channel?.close();
    } catch (_) {}
    try {
      await pc?.close();
    } catch (_) {}
    _hostReady = false;
    _connected = false;
    _remoteDescriptionSet = false;
    _pendingIce.clear();
  }
}