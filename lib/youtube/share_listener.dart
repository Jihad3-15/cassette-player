import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:receive_sharing_intent/receive_sharing_intent.dart';

import '../core/features.dart';
import '../ui/youtube_import_sheet.dart';

/// "Share to Cassette" on Android: when text (a YouTube link) is shared to
/// Cassette, opens the Add-from-YouTube sheet prefilled with it.
///
/// Must sit below the app's Navigator (it wraps `home:`), so its context can
/// open the sheet. Does nothing unless kYouTubeImport is on, and only listens
/// on Android: the iOS side of receive_sharing_intent needs a Share Extension
/// and an App Group, which this app doesn't have.
class YouTubeShareListener extends StatefulWidget {
  const YouTubeShareListener({super.key, required this.child});

  final Widget child;

  @override
  State<YouTubeShareListener> createState() => _YouTubeShareListenerState();
}

class _YouTubeShareListenerState extends State<YouTubeShareListener> {
  StreamSubscription<List<SharedMediaFile>>? _sub;
  bool _sheetOpen = false;
  String? _openText;
  String? _pending;
  String? _lastText;
  DateTime? _lastAt;

  static bool get _enabled => kYouTubeImport && Platform.isAndroid;

  @override
  void initState() {
    super.initState();
    if (!_enabled) return;
    final sharing = ReceiveSharingIntent.instance;
    // Shares that arrive while the app is running.
    _sub = sharing.getMediaStream().listen(_onShared, onError: (Object _) {});
    // The share that launched the app.
    _loadInitial(sharing);
  }

  Future<void> _loadInitial(ReceiveSharingIntent sharing) async {
    try {
      final media = await sharing.getInitialMedia();
      _onShared(media);
      // Consumed: don't hand the same share out again.
      await sharing.reset();
    } catch (_) {
      // Sharing is a convenience; never break startup over it.
    }
  }

  void _onShared(List<SharedMediaFile> files) {
    final text = files
        .where((f) =>
            f.type == SharedMediaType.text || f.type == SharedMediaType.url)
        .map((f) => f.path.trim())
        .where((t) => t.isNotEmpty)
        .join('\n');
    if (text.isEmpty || !mounted) return;
    // The plugin can report one share twice (initial + stream); drop repeats.
    final now = DateTime.now();
    final lastAt = _lastAt;
    if (text == _lastText &&
        lastAt != null &&
        now.difference(lastAt) < const Duration(seconds: 3)) {
      return;
    }
    _lastText = text;
    _lastAt = now;
    if (_sheetOpen) {
      // Android can redeliver the share that opened the sheet; ignore that.
      if (text != _openText) _pending = text;
      return;
    }
    // Wait for the first frame so the Navigator and HomePage are built.
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        unawaited(_open(text));
      })
      ..ensureVisualUpdate();
  }

  Future<void> _open(String text) async {
    if (!mounted || _sheetOpen) {
      if (_sheetOpen && text != _openText) _pending = text;
      return;
    }
    _sheetOpen = true;
    _openText = text;
    try {
      await showYouTubeImport(context, initialText: text);
    } finally {
      _sheetOpen = false;
      _openText = null;
    }
    final next = _pending;
    _pending = null;
    if (next != null && mounted) unawaited(_open(next));
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
