import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;

/// HTTPS signaling client for the Vercel API (api/remote.js).
///
/// Put this SAME file in both projects:
///   * the Windows host app   (next to host_signaling_service.dart)
///   * the website            (lib/services/, next to remote_host_service.dart)
///
/// Needs `http` in pubspec.yaml (flutter pub add http).
///
/// It replaces the WebSocket: outgoing messages are batched every 250 ms,
/// incoming ones are fetched by polling. Delivered messages are acknowledged
/// on the next poll, so a lost response never loses an offer or candidate.
class HttpSignalingClient {
  HttpSignalingClient({
    required this.endpoint,
    required this.roomId,
    required this.role, // 'host' or 'viewer'
    required this.secret,
    this.idTokenProvider, // viewer only: Firebase ID token
    this.pollInterval = const Duration(seconds: 1),
  });

  final String endpoint; // e.g. https://remote-signaling.vercel.app/api/remote
  final String roomId;
  final String role;
  final String secret;
  final Future<String?> Function()? idTokenProvider;
  final Duration pollInterval;

  /// offer / answer / ice messages from the other side.
  void Function(Map<String, dynamic> message)? onMessage;

  /// Room events: {type:'viewer-joined', replayed:bool} (host),
  /// {type:'host-left'} (viewer).
  void Function(Map<String, dynamic> event)? onEvent;

  void Function(String error)? onError;

  final List<Map<String, dynamic>> _outbox = [];
  final List<String> _toAck = [];
  final Set<String> _seen = {};
  Timer? _pollTimer;
  Timer? _flushTimer;
  bool _polling = false;
  bool _closed = false;
  bool _fatal = false;
  bool _failureReported = false;
  bool _hostLeftNotified = false;
  int _joinCountSeen = 0;

  bool get isPolling => _pollTimer != null;

  Future<Map<String, dynamic>?> _post(Map<String, dynamic> body) async {
    final payload = <String, dynamic>{
      'roomId': roomId,
      'role': role,
      'secret': secret,
      ...body,
    };
    try {
      if (role == 'viewer' && idTokenProvider != null) {
        final token = await idTokenProvider!();
        if (token != null) payload['idToken'] = token;
      }
      final res = await http
          .post(
            Uri.parse(endpoint),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode(payload),
          )
          .timeout(const Duration(seconds: 15));

      Map<String, dynamic> data;
      try {
        data = jsonDecode(res.body) as Map<String, dynamic>;
      } catch (_) {
        data = {};
      }

      if (res.statusCode >= 200 && res.statusCode < 300) {
        _failureReported = false;
        return data;
      }
      if ({400, 401, 403, 404}.contains(res.statusCode)) _fatal = true;
      _reportError(
          (data['message'] as String?) ?? 'Signaling error (${res.statusCode})');
      return null;
    } catch (e) {
      _reportError('Signaling request failed: $e');
      return null;
    }
  }

  void _reportError(String message) {
    if (_failureReported) return;
    _failureReported = true;
    onError?.call(message);
  }

  /// Host: creates/claims the room.  Viewer: joins it.
  /// Returns the server reply, or null on failure (error already reported).
  Future<Map<String, dynamic>?> open() async {
    final data = await _post({'action': 'open'});
    if (data != null && role == 'host') {
      _joinCountSeen = (data['joinCount'] as num?)?.toInt() ?? 0;
    }
    return data;
  }

  void startPolling() {
    if (_closed || _fatal) return;
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(pollInterval, (_) => _pollOnce());
    _pollOnce();
  }

  void stopPolling() {
    _pollTimer?.cancel();
    _pollTimer = null;
  }

  Future<void> _pollOnce() async {
    if (_polling || _closed) return;
    _polling = true;
    try {
      final acking = List<String>.from(_toAck);
      final data = await _post({'action': 'poll', 'ack': acking});
      if (_closed) return;
      if (data == null) {
        if (_fatal) stopPolling();
        return;
      }
      _toAck.removeWhere(acking.contains);

      final msgs = (data['messages'] as List?) ?? const [];
      for (final raw in msgs) {
        final m = Map<String, dynamic>.from(raw as Map);
        final id = m.remove('id') as String?;
        if (id == null) continue;
        _toAck.add(id);
        if (!_seen.add(id)) continue; // already handled
        onMessage?.call(m);
      }

      if (role == 'host') {
        final count = (data['joinCount'] as num?)?.toInt() ?? 0;
        if (count > _joinCountSeen) {
          _joinCountSeen = count;
          onEvent?.call({
            'type': 'viewer-joined',
            'replayed': data['lastJoinReplayed'] == true,
          });
        }
      } else if (data['hostOnline'] == false && !_hostLeftNotified) {
        _hostLeftNotified = true;
        onEvent?.call({'type': 'host-left'});
      }
    } finally {
      _polling = false;
    }
  }

  /// Queues a message (offer / answer / ice) for the other side.
  void send(Map<String, dynamic> msg) {
    if (_closed) return;
    _outbox.add(msg);
    _flushTimer ??= Timer(const Duration(milliseconds: 250), _flush);
  }

  Future<void> _flush() async {
    _flushTimer = null;
    if (_outbox.isEmpty || _closed || _fatal) return;

    final batch = _outbox.take(50).toList();
    _outbox.removeRange(0, batch.length);

    final data = await _post({'action': 'send', 'messages': batch});
    if (data == null) {
      if (!_fatal && !_closed) {
        _outbox.insertAll(0, batch); // retry shortly
        _flushTimer ??= Timer(const Duration(seconds: 1), _flush);
      }
      return;
    }
    if (_outbox.isNotEmpty && !_closed) {
      _flushTimer ??= Timer(const Duration(milliseconds: 250), _flush);
    }
  }

  /// Host only: wipe both message queues before making a brand-new offer.
  Future<void> reset() async {
    _outbox.clear();
    await _post({'action': 'reset'});
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    stopPolling();
    _flushTimer?.cancel();
    _flushTimer = null;
    _outbox.clear();
    await _post({'action': 'close'}); // host: deletes the room; viewer: leaves
  }
}