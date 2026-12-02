import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

import '../../core/app_paths.dart';
import '../../data/library_repository.dart';

/// What is painted behind a page.
enum BackgroundKind { none, color, gradient, photo }

/// A background choice, stored as JSON in the settings table.
///
/// JSON format (key `bg.home` or `bg.playlist.<id>`):
///   {"v":1,"kind":"none"}
///   {"v":1,"kind":"color","colors":[4293952059],"dim":0.45}
///   {"v":1,"kind":"gradient","colors":[4293952059,4290073628],"dim":0.45}
///   {"v":1,"kind":"photo","photo":"bg_1733..._123.jpg","dim":0.4,"blur":0}
///
/// Colors are 32-bit ARGB ints. `photo` is a bare file name inside
/// `<AppPaths.root>/backgrounds/` (not an absolute path: the iOS app container
/// path changes between installs/updates). `dim` (0..0.8) is the strength of
/// a readability overlay in the theme's surface color: it darkens in dark
/// mode and lightens in light mode, so text always stays legible. `blur` is a
/// Gaussian sigma (0..20) for photos.
@immutable
class BackgroundSpec {
  const BackgroundSpec._({
    required this.kind,
    this.colors = const <int>[],
    this.photo,
    this.dim = 0,
    this.blur = 0,
  });

  const BackgroundSpec.none() : this._(kind: BackgroundKind.none);

  BackgroundSpec.color(int color, {double dim = defaultColorDim})
      : this._(
          kind: BackgroundKind.color,
          colors: List<int>.unmodifiable(<int>[color]),
          dim: _clampDim(dim),
        );

  BackgroundSpec.gradient(int from, int to, {double dim = defaultColorDim})
      : this._(
          kind: BackgroundKind.gradient,
          colors: List<int>.unmodifiable(<int>[from, to]),
          dim: _clampDim(dim),
        );

  BackgroundSpec.photo(String fileName,
      {double dim = defaultPhotoDim, double blur = 0})
      : this._(
          kind: BackgroundKind.photo,
          photo: fileName,
          dim: _clampDim(dim),
          blur: _clampBlur(blur),
        );

  static const double maxDim = 0.8;
  static const double maxBlur = 20;
  static const double defaultColorDim = 0.45;
  static const double defaultPhotoDim = 0.4;

  final BackgroundKind kind;

  /// ARGB colors: one for [BackgroundKind.color], two for gradients.
  final List<int> colors;

  /// File name inside the backgrounds folder, for [BackgroundKind.photo].
  final String? photo;

  /// Readability overlay strength, 0..[maxDim].
  final double dim;

  /// Blur sigma for photos, 0..[maxBlur].
  final double blur;

  bool get isNone => kind == BackgroundKind.none;

  /// Whether [dim] applies (everything except none).
  bool get supportsDim => kind != BackgroundKind.none;

  BackgroundSpec copyWith({double? dim, double? blur}) => BackgroundSpec._(
        kind: kind,
        colors: colors,
        photo: photo,
        dim: dim == null ? this.dim : _clampDim(dim),
        blur: blur == null ? this.blur : _clampBlur(blur),
      );

  Map<String, Object?> toJson() => <String, Object?>{
        'v': 1,
        'kind': kind.name,
        if (colors.isNotEmpty) 'colors': colors,
        if (photo != null) 'photo': photo,
        if (kind != BackgroundKind.none) 'dim': dim,
        if (kind == BackgroundKind.photo) 'blur': blur,
      };

  String encode() => jsonEncode(toJson());

  /// Parses a stored value. Returns null for anything malformed.
  static BackgroundSpec? decode(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final json = jsonDecode(raw);
      if (json is! Map) return null;
      final kindName = json['kind'];
      final dim = _asDouble(json['dim']) ?? 0;
      final colors = <int>[
        if (json['colors'] is List)
          for (final c in json['colors'] as List)
            if (c is int) c & 0xFFFFFFFF,
      ];
      switch (kindName) {
        case 'none':
          return const BackgroundSpec.none();
        case 'color':
          if (colors.isEmpty) return null;
          return BackgroundSpec.color(colors.first, dim: dim);
        case 'gradient':
          if (colors.length < 2) return null;
          return BackgroundSpec.gradient(colors[0], colors[1], dim: dim);
        case 'photo':
          final photo = json['photo'];
          if (photo is! String || !isValidPhotoName(photo)) return null;
          return BackgroundSpec.photo(photo,
              dim: dim, blur: _asDouble(json['blur']) ?? 0);
      }
    } catch (_) {
      // Corrupt value: treat as unset.
    }
    return null;
  }

  /// Only bare file names we generated are accepted, never paths.
  static bool isValidPhotoName(String name) =>
      name.isNotEmpty &&
      name == p.basename(name) &&
      !name.startsWith('.') &&
      !name.contains('/') &&
      !name.contains(r'\');

  static double? _asDouble(Object? v) => v is num ? v.toDouble() : null;

  static double _clampDim(double v) =>
      v.isNaN ? 0 : v.clamp(0.0, maxDim).toDouble();

  static double _clampBlur(double v) =>
      v.isNaN ? 0 : v.clamp(0.0, maxBlur).toDouble();

  @override
  bool operator ==(Object other) =>
      other is BackgroundSpec &&
      other.kind == kind &&
      listEquals(other.colors, colors) &&
      other.photo == photo &&
      other.dim == dim &&
      other.blur == blur;

  @override
  int get hashCode =>
      Object.hash(kind, Object.hashAll(colors), photo, dim, blur);
}

/// A named swatch in the preset palette.
@immutable
class BackgroundPreset {
  const BackgroundPreset(this.name, this.colors);
  final String name;

  /// One color (solid) or two (gradient), ARGB.
  final List<int> colors;

  bool get isGradient => colors.length > 1;

  BackgroundSpec toSpec({double dim = BackgroundSpec.defaultColorDim}) =>
      isGradient
          ? BackgroundSpec.gradient(colors[0], colors[1], dim: dim)
          : BackgroundSpec.color(colors[0], dim: dim);

  bool matches(BackgroundSpec spec) =>
      (spec.kind == BackgroundKind.gradient) == isGradient &&
      spec.kind != BackgroundKind.none &&
      spec.kind != BackgroundKind.photo &&
      listEquals(spec.colors, colors);
}

/// Solid colors: warm cassette tones first, then a few cool ones.
const List<BackgroundPreset> kSolidPresets = [
  BackgroundPreset('Amber', [0xFFE0861A]),
  BackgroundPreset('Mustard', [0xFFD9A93B]),
  BackgroundPreset('Terracotta', [0xFFC0603A]),
  BackgroundPreset('Brick', [0xFF8E3B2E]),
  BackgroundPreset('Cream', [0xFFF1E3C6]),
  BackgroundPreset('Walnut', [0xFF5A3A26]),
  BackgroundPreset('Teal', [0xFF2F7A78]),
  BackgroundPreset('Navy', [0xFF22325C]),
];

/// Two-color gradients: warm/retro first, then a few cool ones.
const List<BackgroundPreset> kGradientPresets = [
  BackgroundPreset('J-card', [0xFFF0A23B, 0xFFB5541C]),
  BackgroundPreset('Sunset strip', [0xFFFF9A5A, 0xFF9C3D6B]),
  BackgroundPreset('Peach fuzz', [0xFFFFD3A5, 0xFFE07A5F]),
  BackgroundPreset('Rust & cream', [0xFFF3DFB0, 0xFFB5543A]),
  BackgroundPreset('Walnut deck', [0xFF9A6A45, 0xFF2E1D14]),
  BackgroundPreset('Vinyl night', [0xFF4A2C5E, 0xFF140E1F]),
  BackgroundPreset('Ocean tape', [0xFF4FA3A5, 0xFF1F3A5F]),
  BackgroundPreset('Midnight drive', [0xFF3A4E8C, 0xFF0F172E]),
];

/// Finds the preset a spec was made from, if any.
BackgroundPreset? presetFor(BackgroundSpec spec) {
  for (final preset in [...kSolidPresets, ...kGradientPresets]) {
    if (preset.matches(spec)) return preset;
  }
  return null;
}

/// Short human description, e.g. "Photo", "J-card gradient".
String describeBackground(BackgroundSpec spec) {
  switch (spec.kind) {
    case BackgroundKind.none:
      return 'Default theme';
    case BackgroundKind.photo:
      return 'Photo';
    case BackgroundKind.color:
      final preset = presetFor(spec);
      return preset == null ? 'Color' : preset.name;
    case BackgroundKind.gradient:
      final preset = presetFor(spec);
      return preset == null ? 'Gradient' : '${preset.name} gradient';
  }
}

/// Holds every `bg.*` setting in memory and keeps it in sync with
/// [LibraryRepository.settingChanges]. Listen to it (ChangeNotifier) to
/// rebuild when any background changes.
///
/// One instance per repository; get it with [BackgroundStore.of].
class BackgroundStore extends ChangeNotifier {
  BackgroundStore._(this._repo, this._paths) {
    // The store lives as long as the app, so this is never cancelled.
    _repo.settingChanges.listen(_onSettingChanged);
    unawaited(_load());
  }

  static const String prefix = 'bg.';
  static const String homeKey = 'bg.home';
  static String playlistKey(int playlistId) => 'bg.playlist.$playlistId';

  static final Expando<BackgroundStore> _instances =
      Expando<BackgroundStore>('BackgroundStore');

  /// The app-wide store, created on first use from the [LibraryRepository]
  /// and [AppPaths] providers. Does not register a dependency, so wrap uses
  /// in a [ListenableBuilder] to react to changes.
  static BackgroundStore of(BuildContext context) {
    final repo = context.read<LibraryRepository>();
    return _instances[repo] ??=
        BackgroundStore._(repo, context.read<AppPaths>());
  }

  final LibraryRepository _repo;
  final AppPaths _paths;

  final Map<String, BackgroundSpec> _specs = <String, BackgroundSpec>{};

  /// Keys written or changed after the initial load started; the load
  /// result must not overwrite them.
  final Set<String> _touched = <String>{};
  bool _loaded = false;
  int _picking = 0;

  bool get loaded => _loaded;

  Directory get directory => Directory(p.join(_paths.root.path, 'backgrounds'));

  File photoFile(String fileName) => File(p.join(directory.path, fileName));

  /// The stored spec for [key], or null when unset.
  BackgroundSpec? spec(String key) => _specs[key];

  /// Home page background (none when unset).
  BackgroundSpec get home => _specs[homeKey] ?? const BackgroundSpec.none();

  /// A playlist's own background, falling back to the home background when
  /// the playlist has none of its own. Falling back to home (rather than to
  /// the plain theme) keeps the app looking cohesive; a playlist can still
  /// opt out explicitly by storing `{"kind":"none"}`.
  BackgroundSpec forPlaylist(int playlistId) =>
      _specs[playlistKey(playlistId)] ?? home;

  /// Saves [spec] under [key] (null removes it) and deletes the previously
  /// copied photo if nothing references it any more.
  Future<void> save(String key, BackgroundSpec? spec) async {
    final old = _specs[key];
    await _repo.setSetting(key, spec?.encode());
    _touched.add(key);
    _apply(key, spec);
    final oldPhoto = old?.photo;
    if (oldPhoto != null && oldPhoto != spec?.photo) {
      await discardPhoto(oldPhoto);
    }
  }

  /// Lets the user pick an image and copies it into the backgrounds folder.
  /// Returns the new file name, or null if the user cancelled. Throws if the
  /// copy fails.
  Future<String?> pickPhoto() async {
    _picking++;
    try {
      // FileType.image opens the photo library on iOS and an image/* picker
      // on Android. Both hand back a readable (cached) file path.
      final result = await FilePicker.platform.pickFiles(
        type: FileType.image,
        allowMultiple: false,
      );
      if (result == null || result.files.isEmpty) return null;
      final source = result.files.first.path;
      if (source == null || source.isEmpty) {
        throw const FileSystemException('The picked image has no file path');
      }
      await directory.create(recursive: true);
      final name = _uniqueName(source);
      final dest = photoFile(name);
      final tmp = File('${dest.path}.part');
      try {
        await File(source).copy(tmp.path);
        await tmp.rename(dest.path);
      } catch (_) {
        await _deleteQuietly(tmp);
        rethrow;
      }
      return name;
    } finally {
      _picking--;
    }
  }

  /// Deletes a copied photo unless some setting still uses it.
  Future<void> discardPhoto(String fileName) async {
    if (!BackgroundSpec.isValidPhotoName(fileName)) return;
    final inUse = _specs.values.any((s) => s.photo == fileName);
    if (inUse) return;
    await _deleteQuietly(photoFile(fileName));
  }

  // ---------------------------------------------------------------------------

  Future<void> _load() async {
    try {
      final rows = await _repo.settingsWithPrefix(prefix);
      for (final entry in rows.entries) {
        if (_touched.contains(entry.key)) continue;
        final spec = BackgroundSpec.decode(entry.value);
        if (spec != null) _specs[entry.key] = spec;
      }
    } catch (_) {
      // Backgrounds are cosmetic; fall back to the default theme.
    }
    _loaded = true;
    notifyListeners();
    await _deleteOrphans();
  }

  Future<void> _onSettingChanged(String key) async {
    if (!key.startsWith(prefix)) return;
    _touched.add(key);
    try {
      final raw = await _repo.getSetting(key);
      _apply(key, BackgroundSpec.decode(raw));
    } catch (_) {
      // Keep the cached value.
    }
  }

  void _apply(String key, BackgroundSpec? spec) {
    final current = _specs[key];
    if (current == spec) return;
    if (spec == null) {
      _specs.remove(key);
    } else {
      _specs[key] = spec;
    }
    notifyListeners();
  }

  /// Removes copied photos no setting points at (e.g. left behind by a
  /// crash, or a playlist deleted elsewhere). Skipped while a pick is in
  /// progress so a just-copied file is never removed.
  Future<void> _deleteOrphans() async {
    if (_picking > 0) return;
    try {
      final dir = directory;
      if (!await dir.exists()) return;
      final used = <String>{
        for (final s in _specs.values)
          if (s.photo != null) s.photo!,
      };
      await for (final entity in dir.list(followLinks: false)) {
        if (_picking > 0) return;
        if (entity is! File) continue;
        if (used.contains(p.basename(entity.path))) continue;
        await _deleteQuietly(entity);
      }
    } catch (_) {
      // Best effort.
    }
  }

  static final math.Random _random = math.Random();

  static const Set<String> _imageExtensions = {
    'jpg',
    'jpeg',
    'png',
    'webp',
    'gif',
    'bmp',
    'heic',
    'heif',
  };

  static String _uniqueName(String sourcePath) {
    var ext = p.extension(sourcePath).toLowerCase();
    if (ext.startsWith('.')) ext = ext.substring(1);
    if (!_imageExtensions.contains(ext)) ext = 'jpg';
    final stamp = DateTime.now().microsecondsSinceEpoch;
    final salt = _random.nextInt(1 << 30);
    return 'bg_${stamp}_$salt.$ext';
  }

  static Future<void> _deleteQuietly(File file) async {
    try {
      if (await file.exists()) await file.delete();
    } catch (_) {
      // Best effort.
    }
  }
}
