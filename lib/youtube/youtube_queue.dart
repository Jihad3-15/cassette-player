import 'package:flutter/foundation.dart';

import 'youtube_import_service.dart';

enum QueueItemStatus {
  pending,

  /// Looking up the video or adding the file to the library.
  working,
  downloading,
  converting,
  added,
  alreadyInLibrary,
  failed,

  /// Cancelled while running, or never started because the queue was
  /// cancelled.
  cancelled,
}

class YouTubeQueueItem {
  YouTubeQueueItem(this.videoId, {this.title});

  final String videoId;
  String? title;
  QueueItemStatus status = QueueItemStatus.pending;

  /// 0..1 while downloading, when the size is known.
  double? fraction;
  String message = 'Waiting';

  bool get isFinished => switch (status) {
        QueueItemStatus.added ||
        QueueItemStatus.alreadyInLibrary ||
        QueueItemStatus.failed ||
        QueueItemStatus.cancelled =>
          true,
        _ => false,
      };
}

/// Downloads a list of videos one after another and reports per-item status.
/// Owned by the "Add from YouTube" sheet.
class YouTubeQueue extends ChangeNotifier {
  YouTubeQueue(this._service);

  final YouTubeImportService _service;

  List<YouTubeQueueItem> _items = const [];
  List<String> _notes = const [];
  bool _running = false;
  bool _cancelRequested = false;
  bool _disposed = false;

  List<YouTubeQueueItem> get items => _items;
  List<String> get notes => _notes;
  bool get isEmpty => _items.isEmpty;
  bool get running => _running;
  bool get cancelRequested => _cancelRequested;

  /// Loaded but not started yet.
  bool get notStarted =>
      !_running && _items.every((i) => i.status == QueueItemStatus.pending);

  /// Every item has an outcome.
  bool get isFinished =>
      _items.isNotEmpty && !_running && _items.every((i) => i.isFinished);

  int count(QueueItemStatus status) =>
      _items.where((i) => i.status == status).length;

  int get finishedCount => _items.where((i) => i.isFinished).length;

  /// 0..1 across the whole queue.
  double get overallProgress {
    if (_items.isEmpty) return 0;
    var done = 0.0;
    for (final item in _items) {
      if (item.isFinished) {
        done += 1;
      } else if (item.status == QueueItemStatus.downloading) {
        done += (item.fraction ?? 0) * 0.9;
      } else if (item.status == QueueItemStatus.converting) {
        done += 0.9;
      } else if (item.status == QueueItemStatus.working &&
          item.message.startsWith('Adding')) {
        done += 0.95;
      }
    }
    return (done / _items.length).clamp(0.0, 1.0).toDouble();
  }

  void load(ResolvedYouTubeLinks resolved) {
    if (_running) return;
    _items = [
      for (final v in resolved.videos) YouTubeQueueItem(v.videoId, title: v.title),
    ];
    _notes = List.unmodifiable(resolved.notes);
    _cancelRequested = false;
    _notify();
  }

  void clear() {
    if (_running) return;
    _items = const [];
    _notes = const [];
    _cancelRequested = false;
    _notify();
  }

  /// Processes every pending item in order. [asMp3] applies to all of them.
  Future<void> run({required bool asMp3}) async {
    if (_running || _items.isEmpty) return;
    _running = true;
    _cancelRequested = false;
    _notify();
    // Leftovers from a download Android cut short when the app was closed.
    await _service.cleanTempFiles();
    try {
      for (final item in _items) {
        if (item.isFinished) continue;
        if (_cancelRequested || _disposed) {
          item
            ..status = QueueItemStatus.cancelled
            ..fraction = null
            ..message = 'Skipped (cancelled).';
          continue;
        }
        try {
          await for (final progress in _service.importVideo(item.videoId,
              asMp3: asMp3, knownTitle: item.title)) {
            _apply(item, progress);
            _notify();
          }
        } catch (e) {
          item
            ..status = QueueItemStatus.failed
            ..message = 'Unexpected error: $e';
        }
        if (!item.isFinished) {
          item
            ..status = _cancelRequested
                ? QueueItemStatus.cancelled
                : QueueItemStatus.failed
            ..message = _cancelRequested ? 'Cancelled.' : 'Stopped unexpectedly.';
        }
        item.fraction = null;
        _notify();
      }
    } finally {
      _running = false;
      await _service.cleanTempFiles();
      _notify();
    }
  }

  /// Stops the current item (its partial file is deleted) and skips the rest.
  void cancel() {
    if (!_running || _cancelRequested) return;
    _cancelRequested = true;
    _service.cancel();
    _notify();
  }

  static void _apply(YouTubeQueueItem item, YouTubeProgress progress) {
    final title = progress.title;
    if (title != null) item.title = title;
    item.message = progress.message;
    item.fraction = progress.fraction;
    switch (progress.outcome) {
      case YouTubeOutcome.added:
        item.status = QueueItemStatus.added;
      case YouTubeOutcome.alreadyInLibrary:
        item.status = QueueItemStatus.alreadyInLibrary;
      case YouTubeOutcome.failed:
        item.status = QueueItemStatus.failed;
      case YouTubeOutcome.cancelled:
        item.status = QueueItemStatus.cancelled;
      case null:
        item.status = switch (progress.phase) {
          YouTubePhase.downloading => QueueItemStatus.downloading,
          YouTubePhase.converting => QueueItemStatus.converting,
          YouTubePhase.failed => QueueItemStatus.failed,
          _ => QueueItemStatus.working,
        };
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    if (_running) {
      _cancelRequested = true;
      _service.cancel();
    }
    super.dispose();
  }
}
