import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

import '../core/app_paths.dart';
// `show`: youtube_explode_dart also exports a `Playlist` class.
import '../core/models.dart' show ImportProgress;
import '../data/library_repository.dart';
import '../import/import_service.dart';
import 'mp3_converter.dart';

enum YouTubePhase { lookingUp, downloading, converting, importing, done, failed }

/// How a finished import ended. Set only on the last update of a video.
enum YouTubeOutcome { added, alreadyInLibrary, failed, cancelled }

/// One update from [YouTubeImportService.importVideo].
class YouTubeProgress {
  final YouTubePhase phase;
  final String message;

  /// Video title once known.
  final String? title;

  /// 0..1 while downloading when the size is known, otherwise null.
  final double? fraction;

  /// Non-null on the final update.
  final YouTubeOutcome? outcome;

  const YouTubeProgress(this.phase, this.message,
      {this.title, this.fraction, this.outcome});

  const YouTubeProgress.failed(this.message, {this.title})
      : phase = YouTubePhase.failed,
        fraction = null,
        outcome = YouTubeOutcome.failed;

  const YouTubeProgress.cancelled({this.title})
      : phase = YouTubePhase.failed,
        message = 'Cancelled.',
        fraction = null,
        outcome = YouTubeOutcome.cancelled;

  bool get finished =>
      outcome != null ||
      phase == YouTubePhase.done ||
      phase == YouTubePhase.failed;
}

/// A video or playlist link found in pasted / shared text.
class YouTubeLink {
  const YouTubeLink.video(this.id) : isPlaylist = false;
  const YouTubeLink.playlist(this.id) : isPlaylist = true;

  final String id;
  final bool isPlaylist;
}

/// Result of [YouTubeImportService.parseLinks]. No network involved.
class ParsedYouTubeLinks {
  const ParsedYouTubeLinks(this.links, this.ignored);

  /// In the order they appeared, without duplicates.
  final List<YouTubeLink> links;

  /// Link-like tokens that aren't YouTube videos or playlists.
  final List<String> ignored;

  bool get isEmpty => links.isEmpty;
  bool get isNotEmpty => links.isNotEmpty;
  int get videoCount => links.where((l) => !l.isPlaylist).length;
  int get playlistCount => links.where((l) => l.isPlaylist).length;
}

/// One video waiting to be downloaded.
class QueuedVideo {
  const QueuedVideo(this.videoId, {this.title});

  final String videoId;
  final String? title;
}

/// Result of [YouTubeImportService.resolve]: playlists expanded to videos.
class ResolvedYouTubeLinks {
  const ResolvedYouTubeLinks(this.videos, this.notes);

  final List<QueuedVideo> videos;

  /// Things the user should know (playlist capped, playlist unavailable...).
  final List<String> notes;
}

/// Downloads the audio of a YouTube video on the phone and hands the file to
/// the normal import pipeline (hash, de-duplicate, copy, tag, insert).
///
/// Saves YouTube's own AAC audio as .m4a, or converts it to MP3 on request.
/// On Android, if no AAC stream exists, the Opus/WebM stream is kept as .webm.
/// Only compiled into builds with kYouTubeImport on.
class YouTubeImportService {
  YouTubeImportService(this._importer, this._repo, this._paths);

  final ImportService _importer;
  final LibraryRepository _repo;
  final AppPaths _paths;

  bool _cancelled = false;

  /// Most videos taken from one playlist.
  static const int playlistLimit = 100;

  /// Client sets tried in order. YouTube regularly breaks one client or
  /// another, so if the default fails we fall back to the others.
  static final List<List<YoutubeApiClient>?> _clientAttempts = [
    null, // library default
    [YoutubeApiClient.androidVr],
    [YoutubeApiClient.ios],
    [YoutubeApiClient.tv],
  ];

  static final RegExp _scheme = RegExp(r'https?://', caseSensitive: false);
  static final RegExp _separators = RegExp(r'[\s,;]+');
  static final RegExp _tokenEdges =
      RegExp(r'''^[<(\["']+|[>)\]"'.!]+$''');
  static final RegExp _playlistPath =
      RegExp(r'youtube\.[^/\s]+/playlist[?/]', caseSensitive: false);
  // VideoId.parseVideoId only accepts /shorts/ links that end with the id,
  // but shared Shorts links usually carry "?si=...".
  static final RegExp _shortsPath = RegExp(
      r'youtube\.[^/\s]+/shorts/([A-Za-z0-9_-]{11})(?:[?&/]|$)',
      caseSensitive: false);

  /// Finds every YouTube video and playlist link in [text] (one per line,
  /// separated by spaces, or pasted together without a separator).
  ///
  /// A watch link that also carries `list=` is treated as that one video;
  /// only `youtube.com/playlist?list=...` links count as playlists.
  static ParsedYouTubeLinks parseLinks(String text) {
    final spaced = text.replaceAllMapped(_scheme, (m) => ' ${m[0]}');
    final tokens = spaced
        .split(_separators)
        .map((t) => t.replaceAll(_tokenEdges, ''))
        .where((t) => t.isNotEmpty)
        .toList();

    final links = <YouTubeLink>[];
    final ignored = <String>[];
    final seen = <String>{};
    void add(YouTubeLink link) {
      if (seen.add('${link.isPlaylist ? 'p' : 'v'}:${link.id}')) {
        links.add(link);
      }
    }

    for (final token in tokens) {
      final lower = token.toLowerCase();
      if (lower.contains('youtube.') || lower.contains('youtu.be')) {
        if (_playlistPath.hasMatch(token)) {
          final playlistId = PlaylistId.parsePlaylistId(token);
          if (playlistId != null) {
            add(YouTubeLink.playlist(playlistId));
            continue;
          }
        }
        final videoId = _videoIdFromUrl(token);
        if (videoId != null) {
          add(YouTubeLink.video(videoId));
        } else {
          ignored.add(token);
        }
      } else if (tokens.length == 1 && VideoId.validateVideoId(token)) {
        // A bare 11-character video id on its own.
        add(YouTubeLink.video(token));
      } else if (lower.contains('://') || lower.startsWith('www.')) {
        ignored.add(token);
      }
      // Other words (e.g. "Check this out") are ignored silently.
    }
    return ParsedYouTubeLinks(links, ignored);
  }

  static String? _videoIdFromUrl(String url) {
    final noFragment = url.split('#').first;
    return VideoId.parseVideoId(noFragment) ??
        _shortsPath.firstMatch(noFragment)?.group(1);
  }

  /// Returns the first video id in [text], or null if there is none.
  static String? videoIdFrom(String text) {
    for (final link in parseLinks(text).links) {
      if (!link.isPlaylist) return link.id;
    }
    return null;
  }

  /// Expands playlists into their videos (at most [playlistLimit] each) and
  /// drops duplicates. Never throws; problems are reported in `notes`.
  Future<ResolvedYouTubeLinks> resolve(ParsedYouTubeLinks parsed) async {
    final videos = <QueuedVideo>[];
    final notes = <String>[];
    final seen = <String>{};
    void addVideo(String id, String? title) {
      if (seen.add(id)) videos.add(QueuedVideo(id, title: title));
    }

    YoutubeExplode? yt;
    try {
      for (final link in parsed.links) {
        if (!link.isPlaylist) {
          addVideo(link.id, null);
          continue;
        }
        final client = yt ??= YoutubeExplode();

        var label = 'A playlist';
        int? total;
        try {
          final playlist = await client.playlists.get(link.id);
          if (playlist.title.trim().isNotEmpty) {
            label = 'Playlist "${playlist.title.trim()}"';
          }
          total = playlist.videoCount;
        } catch (_) {
          // Metadata is optional; the video list below decides.
        }

        var count = 0;
        var more = false;
        try {
          await for (final video in client.playlists.getVideos(link.id)) {
            if (count >= playlistLimit) {
              more = true;
              break;
            }
            count++;
            addVideo(video.id.value, video.title);
          }
        } catch (e) {
          notes.add(count == 0
              ? "$label couldn't be opened: ${_describe(e)}"
              : 'Only the first $count videos of ${_lowerFirst(label)} could be read: ${_describe(e)}');
          continue;
        }
        if (count == 0) {
          notes.add('$label is empty, private, or unavailable.');
        } else if (more) {
          notes.add('Only the first $playlistLimit videos of '
              '${_lowerFirst(label)} will be saved'
              '${total != null && total > playlistLimit ? ' (it has $total)' : ''}.');
        }
      }
    } finally {
      yt?.close();
    }
    return ResolvedYouTubeLinks(videos, notes);
  }

  /// Stops the download or conversion in progress. Partial files are deleted.
  void cancel() {
    _cancelled = true;
    Mp3Converter.cancel();
  }

  Directory get _tmpDir => Directory(p.join(_paths.root.path, 'youtube_tmp'));

  /// Deletes leftovers in the download folder, e.g. from a download that was
  /// interrupted because Android closed the app. Call only while nothing is
  /// downloading.
  Future<void> cleanTempFiles() async {
    try {
      final dir = _tmpDir;
      if (await dir.exists()) await dir.delete(recursive: true);
    } catch (_) {
      // Best effort.
    }
  }

  /// Imports the first video in [link]. Kept for single-link callers.
  Stream<YouTubeProgress> importLink(String link, {bool asMp3 = false}) {
    final id = videoIdFrom(link);
    if (id == null) {
      return Stream.value(
          const YouTubeProgress.failed("That isn't a YouTube video link."));
    }
    return importVideo(id, asMp3: asMp3);
  }

  /// Downloads and imports one video. With [asMp3] the audio is converted to
  /// MP3 before it's added; if the conversion fails, the original .m4a/.webm
  /// is kept instead. Videos downloaded before (and still in the library) are
  /// skipped without downloading. [knownTitle] is shown until the real title
  /// is fetched.
  Stream<YouTubeProgress> importVideo(String videoId,
      {bool asMp3 = false, String? knownTitle}) async* {
    _cancelled = false;
    final id = videoId;

    String? existingHash;
    try {
      existingHash = await _repo.hashForYouTubeVideo(id);
    } catch (_) {
      // If the lookup fails, download as usual; the import pipeline still
      // de-duplicates identical files.
    }
    if (existingHash != null) {
      yield YouTubeProgress(YouTubePhase.done, 'Already in your library.',
          title: knownTitle, outcome: YouTubeOutcome.alreadyInLibrary);
      return;
    }

    final yt = YoutubeExplode();
    File? file;
    File? mp3File;
    try {
      yield YouTubeProgress(YouTubePhase.lookingUp, 'Looking up video…',
          title: knownTitle);

      Video? fetched;
      Object? lookupError;
      try {
        fetched = await yt.videos.get(id).timeout(const Duration(seconds: 30));
      } catch (e) {
        lookupError = e;
      }
      if (_cancelled) {
        yield YouTubeProgress.cancelled(title: knownTitle);
        return;
      }
      if (fetched == null) {
        yield YouTubeProgress.failed(_describe(lookupError ?? 'unknown'),
            title: knownTitle);
        return;
      }
      final video = fetched;
      final title = video.title;
      if (video.isLive) {
        yield YouTubeProgress.failed("Live streams can't be saved.",
            title: title);
        return;
      }

      final tmpDir = _tmpDir;
      try {
        await tmpDir.create(recursive: true);
      } catch (e) {
        yield YouTubeProgress.failed(_describe(e), title: title);
        return;
      }

      Object? lastError;
      var downloaded = false;
      for (final clients in _clientAttempts) {
        if (_cancelled) break;
        AudioOnlyStreamInfo? info;
        try {
          final manifest = await yt.videos.streams
              .getManifest(id, ytClients: clients)
              .timeout(const Duration(seconds: 30));
          info = _pickStream(manifest);
        } catch (e) {
          lastError = e;
          continue;
        }
        if (info == null) continue;

        final ext = info.container == StreamContainer.webM ? 'webm' : 'm4a';
        final target = File(p.join(tmpDir.path, '${_fileStem(video)}.$ext'));
        file = target;
        final total = info.size.totalBytes;
        var received = 0;
        var lastShown = -1.0;
        IOSink? sink;
        try {
          sink = target.openWrite();
          yield YouTubeProgress(YouTubePhase.downloading, 'Downloading…',
              title: title, fraction: total > 0 ? 0 : null);
          await for (final chunk in yt.videos.streams
              .get(info)
              .timeout(const Duration(seconds: 30))) {
            if (_cancelled) break;
            sink.add(chunk);
            received += chunk.length;
            final double? fraction = total > 0
                ? (received / total).clamp(0.0, 1.0).toDouble()
                : null;
            if (fraction == null || fraction - lastShown >= 0.01) {
              lastShown = fraction ?? lastShown;
              yield YouTubeProgress(
                YouTubePhase.downloading,
                'Downloading… ${_mb(received)}${total > 0 ? ' of ${_mb(total)}' : ''}',
                title: title,
                fraction: fraction,
              );
            }
          }
          await sink.flush();
          await sink.close();
          sink = null;
          if (_cancelled) break;
          // A stream that stops early is a failed download, not a short song.
          if (received == 0 || (total > 0 && received < total * 0.98)) {
            throw const _DownloadEndedEarly();
          }
          downloaded = true;
          break;
        } catch (e) {
          lastError = e;
          try {
            await sink?.close();
          } catch (_) {}
          await _deleteQuietly(target);
          file = null;
          // Another client can't fix a full or unwritable disk.
          if (e is FileSystemException) break;
        }
      }

      if (_cancelled) {
        yield YouTubeProgress.cancelled(title: title);
        return;
      }
      final saved = file;
      if (!downloaded || saved == null) {
        yield YouTubeProgress.failed(
          lastError == null
              ? 'YouTube offered no audio stream this phone can play for this video.'
              : _describe(lastError),
          title: title,
        );
        return;
      }

      var toImport = saved;
      var note = '';
      if (asMp3) {
        yield YouTubeProgress(YouTubePhase.converting, 'Converting to MP3…',
            title: title);
        final (tagTitle, tagArtist) =
            _splitStem(p.basenameWithoutExtension(saved.path));
        final mp3 =
            await Mp3Converter.convert(saved, title: tagTitle, artist: tagArtist);
        if (mp3 != null) mp3File = mp3;
        if (_cancelled) {
          yield YouTubeProgress.cancelled(title: title);
          return;
        }
        if (mp3 != null) {
          toImport = mp3;
        } else {
          note =
              " MP3 conversion failed, so it was kept as .${p.extension(saved.path).replaceFirst('.', '')}.";
        }
      }

      yield YouTubeProgress(YouTubePhase.importing, 'Adding to your library…',
          title: title);
      // Same digest LocalImportService computes for the source file before
      // copying it (SHA-256 of the file bytes, hex), so it matches the
      // content_hash stored for the track.
      var hash = '';
      ImportProgress? result;
      try {
        hash = (await sha256.bind(toImport.openRead()).first).toString();
        await for (final progress in _importer.importFiles([toImport.path])) {
          result = progress;
        }
      } catch (e) {
        yield YouTubeProgress.failed(
            'Downloaded, but adding it to the library failed: ${_describe(e)}',
            title: title);
        return;
      }

      if (result != null && result.added > 0) {
        await _record(id, hash);
        await _saveThumbnail(video, hash);
        yield YouTubeProgress(
            YouTubePhase.done,
            'Added to your library${toImport.path.endsWith('.mp3') ? ' as MP3' : ''}.$note',
            title: title,
            outcome: YouTubeOutcome.added);
      } else if (result != null && result.duplicates > 0) {
        // The identical file is already in the library.
        await _record(id, hash);
        yield YouTubeProgress(YouTubePhase.done, 'Already in your library.',
            title: title, outcome: YouTubeOutcome.alreadyInLibrary);
      } else {
        yield YouTubeProgress.failed(
            "Downloaded, but the audio file couldn't be read, so it wasn't added.",
            title: title);
      }
    } finally {
      await _deleteQuietly(file);
      await _deleteQuietly(mp3File);
      yt.close();
    }
  }

  Future<void> _record(String videoId, String hash) async {
    try {
      await _repo.recordYouTubeVideo(videoId, hash);
    } catch (_) {
      // Only costs a re-download next time.
    }
  }

  /// Highest-bitrate original-language audio. AAC (.m4a) first since it plays
  /// everywhere; Opus/WebM only on Android, where ExoPlayer can play it.
  AudioOnlyStreamInfo? _pickStream(StreamManifest manifest) {
    final candidates = manifest.audioOnly
        .where((s) => s.audioTrack == null || s.audioTrack!.audioIsDefault)
        .toList()
      ..sort((a, b) => b.bitrate.compareTo(a.bitrate));
    for (final s in candidates) {
      if (s.container == StreamContainer.mp4) return s;
    }
    if (Platform.isAndroid) {
      for (final s in candidates) {
        if (s.container == StreamContainer.webM) return s;
      }
    }
    return null;
  }

  /// The import pipeline reads "Artist - Title" from the file name when a file
  /// has no tags, which YouTube's audio files don't, so the name carries them.
  static String _fileStem(Video video) {
    final title = video.title
        .replaceAll(_noise, '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    final author = video.author
        .replaceAll(RegExp(r'\s*-\s*Topic$'), '')
        .replaceAll(RegExp(r'VEVO$'), '')
        .trim();
    final stem =
        (title.contains(' - ') || author.isEmpty) ? title : '$author - $title';
    var safe = stem
        .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1F]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (safe.length > 120) safe = safe.substring(0, 120).trim();
    return safe.isEmpty ? video.id.value : safe;
  }

  /// "Artist - Title" (the file stem built by [_fileStem]) back into parts.
  static (String, String?) _splitStem(String stem) {
    final i = stem.indexOf(' - ');
    if (i > 0) {
      return (stem.substring(i + 3).trim(), stem.substring(0, i).trim());
    }
    return (stem, null);
  }

  static final RegExp _noise = RegExp(
    r'\s*[\(\[]\s*(official\s*(music\s*)?(video|audio|visualizer|lyric\s*video)|'
    r'lyrics?(\s*video)?|audio|visualizer|hd|hq|4k)\s*[\)\]]',
    caseSensitive: false,
  );

  Future<void> _saveThumbnail(Video video, String hash) async {
    final urls = [video.thumbnails.maxResUrl, video.thumbnails.highResUrl];
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      for (final url in urls) {
        try {
          final request = await client.getUrl(Uri.parse(url));
          final response = await request.close();
          if (response.statusCode != 200) {
            await response.drain<void>();
            continue;
          }
          final bytes = <int>[];
          await for (final chunk in response) {
            bytes.addAll(chunk);
            if (bytes.length > 5 * 1024 * 1024) break;
          }
          if (bytes.length < 1024 || bytes.length > 5 * 1024 * 1024) continue;
          final out = File(p.join(_paths.artworkDir.path, '$hash.jpg'));
          await out.writeAsBytes(bytes, flush: true);
          await _repo.setArtworkForHash(hash, out.path);
          return;
        } catch (_) {
          // Try the next size; artwork is optional.
        }
      }
    } finally {
      client.close(force: true);
    }
  }

  static String _lowerFirst(String s) =>
      s.isEmpty ? s : s[0].toLowerCase() + s.substring(1);

  /// A specific, user-facing reason for [e].
  static String _describe(Object e) {
    // Subclasses before their parents (both extend VideoUnplayableException).
    if (e is VideoRequiresPurchaseException) {
      return 'This video has to be bought on YouTube.';
    }
    if (e is VideoUnavailableException) {
      return 'This video is unavailable (private, removed or blocked in your region).';
    }
    if (e is VideoUnplayableException) {
      return "YouTube won't allow this video to be saved (age-restricted, members-only or similar).";
    }
    if (e is RequestLimitExceededException) {
      return 'YouTube is limiting requests from this phone right now. Wait a while and try again.';
    }
    if (e is TransientFailureException) {
      return 'YouTube had a temporary problem. Try again in a minute.';
    }
    if (e is _DownloadEndedEarly) {
      return 'The download stopped part-way. Check your connection and try again.';
    }
    if (e is TimeoutException) {
      return 'YouTube stopped responding (timed out). Check your connection and try again.';
    }
    if (e is TlsException) {
      return "Couldn't make a secure connection to YouTube. Check the phone's date and time, or the network you're on.";
    }
    if (e is SocketException) {
      return 'No internet connection, or YouTube could not be reached.';
    }
    if (e is HttpException) {
      return 'The connection to YouTube broke during the download. Try again.';
    }
    if (e is FileSystemException) {
      // ENOSPC is 28 on both Android (Linux) and iOS (Darwin).
      if (e.osError?.errorCode == 28) {
        return 'Not enough free space on the phone.';
      }
      return "Couldn't write the file to the phone's storage.";
    }
    if (e is FatalFailureException || e is YoutubeExplodeException) {
      return 'YouTube refused the request. The downloader may need an update.';
    }
    return 'YouTube blocked the download. The downloader may need an update.';
  }

  static String _mb(int bytes) =>
      '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';

  static Future<void> _deleteQuietly(File? file) async {
    if (file == null) return;
    try {
      if (await file.exists()) await file.delete();
    } catch (_) {}
  }
}

class _DownloadEndedEarly implements Exception {
  const _DownloadEndedEarly();
}
