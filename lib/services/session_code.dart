/// A remote session code is "roomId.secret", shown by the Remote Host app and
/// pasted by the viewer. The room id never contains a dot, so the first dot is
/// always the separator (the secret itself may contain dots).
///
/// The limits mirror api/remote.js (ROOM_ID_RE and the secret length check).
class SessionCode {
  final String roomId;
  final String secret;

  const SessionCode(this.roomId, this.secret);

  static final RegExp _roomIdRe = RegExp(r'^[A-Za-z0-9_-]{12,64}$');

  /// Returns null if [input] is not a valid session code.
  static SessionCode? tryParse(String input) {
    // Pasted codes often carry spaces or a trailing newline.
    final s = input.replaceAll(RegExp(r'\s+'), '');
    final i = s.indexOf('.');
    if (i <= 0 || i == s.length - 1) return null;

    final room = s.substring(0, i);
    final secret = s.substring(i + 1);
    if (!_roomIdRe.hasMatch(room)) return null;
    if (secret.length < 16 || secret.length > 128) return null;
    return SessionCode(room, secret);
  }

  /// The string the host app should display / copy.
  String get code => '$roomId.$secret';
}