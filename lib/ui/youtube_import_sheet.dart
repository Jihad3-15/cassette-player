import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../youtube/youtube_import_service.dart';
import '../youtube/youtube_queue.dart';

/// Opens the "Add from YouTube" sheet. Only reachable in builds made with
/// kYouTubeImport on. [initialText] prefills the links box (e.g. a link shared
/// from the YouTube app); without it the clipboard is checked for a link.
Future<void> showYouTubeImport(BuildContext context, {String? initialText}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    isDismissible: false,
    enableDrag: false,
    showDragHandle: true,
    builder: (_) => YouTubeImportSheet(initialText: initialText),
  );
}

class YouTubeImportSheet extends StatefulWidget {
  const YouTubeImportSheet({super.key, this.initialText});

  final String? initialText;

  @override
  State<YouTubeImportSheet> createState() => _YouTubeImportSheetState();
}

class _YouTubeImportSheetState extends State<YouTubeImportSheet> {
  final _links = TextEditingController();
  late final YouTubeQueue _queue;
  bool _confirmed = false;
  bool _asMp3 = true;
  bool _resolving = false;
  String? _resolveError;

  @override
  void initState() {
    super.initState();
    _queue = YouTubeQueue(context.read<YouTubeImportService>())
      ..addListener(_onQueueChanged);
    _links.addListener(_onTextChanged);
    final initial = widget.initialText?.trim();
    if (initial != null && initial.isNotEmpty) {
      _links.text = initial;
    } else {
      _prefillFromClipboard();
    }
  }

  void _onQueueChanged() {
    if (mounted) setState(() {});
  }

  void _onTextChanged() {
    setState(() => _resolveError = null);
  }

  Future<void> _prefillFromClipboard() async {
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      final text = data?.text?.trim();
      if (!mounted || text == null || _links.text.isNotEmpty) return;
      if (YouTubeImportService.parseLinks(text).isNotEmpty) _links.text = text;
    } catch (_) {
      // Clipboard access is optional.
    }
  }

  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim();
    if (!mounted || text == null || text.isEmpty) return;
    final current = _links.text.trimRight();
    _links.text = current.isEmpty ? text : '$current\n$text';
    _links.selection = TextSelection.collapsed(offset: _links.text.length);
  }

  /// Expands playlists, then starts right away when there were none (the
  /// count is already shown under the box) or shows the queue to confirm.
  Future<void> _prepare() async {
    final service = context.read<YouTubeImportService>();
    final parsed = YouTubeImportService.parseLinks(_links.text);
    if (parsed.isEmpty) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _resolving = true;
      _resolveError = null;
    });
    final resolved = await service.resolve(parsed);
    if (!mounted) return;
    setState(() => _resolving = false);
    if (resolved.videos.isEmpty) {
      setState(() => _resolveError = resolved.notes.isEmpty
          ? 'No videos found.'
          : resolved.notes.join('\n'));
      return;
    }
    _queue.load(resolved);
    if (parsed.playlistCount == 0 && resolved.notes.isEmpty) _start();
  }

  void _start() {
    unawaited(_queue.run(asMp3: _asMp3));
  }

  void _addMore() {
    _queue.clear();
    _links.clear();
  }

  @override
  void dispose() {
    _queue
      ..removeListener(_onQueueChanged)
      ..dispose();
    _links.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final busy = _queue.running || _resolving;

    return PopScope(
      canPop: !busy,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
            20, 0, 20, 20 + MediaQuery.viewInsetsOf(context).bottom),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Add from YouTube', style: theme.textTheme.titleLarge),
              const SizedBox(height: 4),
              Text(
                'Saves the audio on this phone. Nothing is uploaded.',
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: 16),
              if (_queue.isEmpty) ..._buildInput(theme) else ..._buildQueue(theme),
            ],
          ),
        ),
      ),
    );
  }

  // ---- Step 1: links, options, rights ----

  List<Widget> _buildInput(ThemeData theme) {
    final parsed = YouTubeImportService.parseLinks(_links.text);
    final hasText = _links.text.trim().isNotEmpty;
    final resolveError = _resolveError;

    return [
      TextField(
        controller: _links,
        enabled: !_resolving,
        keyboardType: TextInputType.multiline,
        minLines: 1,
        maxLines: 5,
        autocorrect: false,
        enableSuggestions: false,
        decoration: InputDecoration(
          labelText: 'YouTube links',
          hintText: 'Videos or playlists, one per line',
          border: const OutlineInputBorder(),
          helperText: hasText && parsed.isNotEmpty ? _summary(parsed) : null,
          helperMaxLines: 3,
          errorText: hasText && parsed.isEmpty
              ? 'No YouTube video or playlist links found'
              : null,
          suffixIcon: IconButton(
            tooltip: 'Paste',
            icon: const Icon(Icons.content_paste),
            onPressed: _resolving ? null : _paste,
          ),
        ),
      ),
      const SizedBox(height: 8),
      ..._buildOptions(enabled: !_resolving),
      if (resolveError != null) ...[
        const SizedBox(height: 8),
        Text(resolveError,
            style: theme.textTheme.bodyMedium
                ?.copyWith(color: theme.colorScheme.error)),
      ],
      if (_resolving) ...[
        const SizedBox(height: 12),
        const LinearProgressIndicator(),
        const SizedBox(height: 8),
        Text('Reading playlist…', style: theme.textTheme.bodyMedium),
      ],
      const SizedBox(height: 16),
      Row(
        children: [
          Expanded(
            child: OutlinedButton(
                onPressed: _resolving ? null : () => Navigator.of(context).pop(),
                child: const Text('Close')),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: FilledButton.icon(
              onPressed:
                  parsed.isNotEmpty && _confirmed && !_resolving ? _prepare : null,
              icon: const Icon(Icons.download),
              label: Text(parsed.playlistCount > 0 ? 'Continue' : 'Save audio'),
            ),
          ),
        ],
      ),
    ];
  }

  List<Widget> _buildOptions({required bool enabled}) {
    return [
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        value: _asMp3,
        onChanged: enabled ? (v) => setState(() => _asMp3 = v) : null,
        title: const Text('Save as MP3'),
        subtitle: Text(_asMp3
            ? 'Converted on the phone. Plays anywhere; slightly lower quality.'
            : 'Keeps YouTube\'s original audio (.m4a). Best quality.'),
      ),
      CheckboxListTile(
        contentPadding: EdgeInsets.zero,
        controlAffinity: ListTileControlAffinity.leading,
        value: _confirmed,
        onChanged: enabled ? (v) => setState(() => _confirmed = v ?? false) : null,
        title: const Text('I have the right to save this'),
        subtitle: const Text(
            'My own uploads, Creative Commons, or audio the creator lets people download.'),
      ),
    ];
  }

  static String _summary(ParsedYouTubeLinks parsed) {
    final parts = <String>[
      if (parsed.videoCount > 0)
        '${parsed.videoCount} video${parsed.videoCount == 1 ? '' : 's'}',
      if (parsed.playlistCount > 0)
        '${parsed.playlistCount} playlist${parsed.playlistCount == 1 ? '' : 's'} '
            '(up to ${YouTubeImportService.playlistLimit} videos each)',
    ];
    var text = parts.join(' + ');
    if (parsed.ignored.isNotEmpty) {
      final n = parsed.ignored.length;
      text += '. Ignoring $n link${n == 1 ? '' : 's'} that '
          '${n == 1 ? "isn't a YouTube video or playlist" : "aren't YouTube videos or playlists"}.';
    }
    return text;
  }

  // ---- Step 2: queue (review, running, finished) ----

  List<Widget> _buildQueue(ThemeData theme) {
    final queue = _queue;
    final total = queue.items.length;
    final notStarted = queue.notStarted;
    final finished = queue.isFinished;

    final String headline;
    if (notStarted) {
      headline = '$total video${total == 1 ? '' : 's'} ready to save';
    } else if (finished) {
      headline = _resultSummary(queue);
    } else if (queue.cancelRequested) {
      headline = 'Cancelling…';
    } else {
      final current = (queue.finishedCount + 1).clamp(1, total);
      headline = 'Saving $current of $total…';
    }

    return [
      Text(headline, style: theme.textTheme.titleSmall),
      const SizedBox(height: 8),
      LinearProgressIndicator(value: notStarted ? 0 : queue.overallProgress),
      for (final note in queue.notes) ...[
        const SizedBox(height: 8),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.info_outline,
                size: 18, color: theme.colorScheme.onSurfaceVariant),
            const SizedBox(width: 8),
            Expanded(child: Text(note, style: theme.textTheme.bodySmall)),
          ],
        ),
      ],
      if (queue.running) ...[
        const SizedBox(height: 8),
        Text(
          'Keep Cassette open until this finishes. Android may stop downloads '
          'when the app is in the background.',
          style: theme.textTheme.bodySmall,
        ),
      ],
      const SizedBox(height: 8),
      ConstrainedBox(
        constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.4),
        child: ListView.builder(
          shrinkWrap: true,
          itemCount: total,
          itemBuilder: (context, i) => _QueueTile(item: queue.items[i]),
        ),
      ),
      if (notStarted) ...[
        const SizedBox(height: 8),
        // Same options as step 1; still editable before starting.
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: _asMp3,
          onChanged: (v) => setState(() => _asMp3 = v),
          title: const Text('Save as MP3'),
        ),
      ],
      const SizedBox(height: 16),
      if (queue.running)
        OutlinedButton(
          onPressed: queue.cancelRequested ? null : queue.cancel,
          child: const Text('Cancel'),
        )
      else if (notStarted)
        Row(
          children: [
            Expanded(
              child: OutlinedButton(
                  onPressed: queue.clear, child: const Text('Back')),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: FilledButton.icon(
                onPressed: _start,
                icon: const Icon(Icons.download),
                label: Text('Save $total'),
              ),
            ),
          ],
        )
      else
        Row(
          children: [
            Expanded(
              child: OutlinedButton(
                  onPressed: _addMore, child: const Text('Add more')),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: FilledButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('Done')),
            ),
          ],
        ),
    ];
  }

  static String _resultSummary(YouTubeQueue queue) {
    final added = queue.count(QueueItemStatus.added);
    final already = queue.count(QueueItemStatus.alreadyInLibrary);
    final failed = queue.count(QueueItemStatus.failed);
    final cancelled = queue.count(QueueItemStatus.cancelled);
    final parts = <String>[
      if (added > 0) '$added added',
      if (already > 0) '$already already in library',
      if (failed > 0) '$failed failed',
      if (cancelled > 0) '$cancelled cancelled',
    ];
    return parts.isEmpty ? 'Finished' : parts.join(' · ');
  }
}

class _QueueTile extends StatelessWidget {
  const _QueueTile({required this.item});

  final YouTubeQueueItem item;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final fraction = item.fraction;

    final Widget leading;
    final String subtitle;
    Color? subtitleColor;
    switch (item.status) {
      case QueueItemStatus.pending:
        leading = Icon(Icons.schedule, color: scheme.onSurfaceVariant);
        subtitle = 'Waiting';
      case QueueItemStatus.working:
        leading = const _Spinner();
        subtitle = item.message;
      case QueueItemStatus.downloading:
        leading = _Spinner(value: fraction);
        subtitle = fraction == null
            ? item.message
            : 'Downloading ${(fraction * 100).round()}%';
      case QueueItemStatus.converting:
        leading = const _Spinner();
        subtitle = 'Converting to MP3…';
      case QueueItemStatus.added:
        leading = Icon(Icons.check_circle, color: scheme.primary);
        subtitle = item.message;
      case QueueItemStatus.alreadyInLibrary:
        leading = Icon(Icons.library_music_outlined, color: scheme.primary);
        subtitle = 'Already in your library';
      case QueueItemStatus.failed:
        leading = Icon(Icons.error_outline, color: scheme.error);
        subtitle = 'Failed: ${item.message}';
        subtitleColor = scheme.error;
      case QueueItemStatus.cancelled:
        leading = Icon(Icons.block, color: scheme.onSurfaceVariant);
        subtitle = item.message;
    }

    return ListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      leading: SizedBox(width: 28, height: 28, child: Center(child: leading)),
      title: Text(
        item.title ?? 'Video ${item.videoId}',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(
        subtitle,
        maxLines: 3,
        overflow: TextOverflow.ellipsis,
        style: subtitleColor == null ? null : TextStyle(color: subtitleColor),
      ),
    );
  }
}

class _Spinner extends StatelessWidget {
  const _Spinner({this.value});

  final double? value;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 22,
      height: 22,
      child: CircularProgressIndicator(value: value, strokeWidth: 2.5),
    );
  }
}
