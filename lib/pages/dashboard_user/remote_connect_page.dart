import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import '../../services/remote_host_service.dart' show kRemoteHostSignalingUrl;
import 'remote_host_view.dart';

/// Minimal form that opens RemoteHostViewPage. The person at the host PC
/// reads the Room ID and Secret off the host app and gives them to the
/// viewer. Later you can replace this with values stored in Firestore.
///
/// Paths assume this file sits next to remote_host_view.dart; adjust the
/// two imports if yours live elsewhere.
class RemoteConnectPage extends StatefulWidget {
  const RemoteConnectPage({super.key});

  @override
  State<RemoteConnectPage> createState() => _RemoteConnectPageState();
}

class _RemoteConnectPageState extends State<RemoteConnectPage> {
  final _url = TextEditingController(text: kRemoteHostSignalingUrl);
  final _room = TextEditingController();
  final _secret = TextEditingController();

  @override
  void dispose() {
    _url.dispose();
    _room.dispose();
    _secret.dispose();
    super.dispose();
  }

  void _connect() {
    final room = _room.text.trim();
    if (room.isEmpty || _secret.text.trim().isEmpty) return;
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => RemoteHostViewPage(
        signalingUrl: _url.text.trim(),
        roomId: room,
        secret: _secret.text.trim(),
        idTokenProvider: () async => FirebaseAuth.instance.currentUser?.getIdToken(),
      ),
    ));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Connect to a remote host')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: _url,
                  decoration: const InputDecoration(
                    labelText: 'Signaling API URL',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: _room,
                  decoration: const InputDecoration(
                    labelText: 'Room ID',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: _secret,
                  obscureText: true,
                  decoration: const InputDecoration(
                    labelText: 'Secret',
                    border: OutlineInputBorder(),
                  ),
                  onSubmitted: (_) => _connect(),
                ),
                const SizedBox(height: 20),
                ElevatedButton.icon(
                  onPressed: _connect,
                  icon: const Icon(Icons.desktop_windows),
                  label: const Padding(
                    padding: EdgeInsets.symmetric(vertical: 14),
                    child: Text('Connect'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}