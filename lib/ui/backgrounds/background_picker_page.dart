import 'package:flutter/material.dart';

import '../feedback.dart';
import 'background_layer.dart';
import 'background_store.dart';

/// Opens the background picker for the home page.
Future<void> openHomeBackgroundPicker(BuildContext context) {
  return Navigator.of(context).push(MaterialPageRoute<void>(
    builder: (_) => const BackgroundPickerPage(
      settingKey: BackgroundStore.homeKey,
      title: 'Home screen',
    ),
  ));
}

/// Opens the background picker for one playlist.
Future<void> openPlaylistBackgroundPicker(
    BuildContext context, int playlistId, String playlistName) {
  return Navigator.of(context).push(MaterialPageRoute<void>(
    builder: (_) => BackgroundPickerPage(
      settingKey: BackgroundStore.playlistKey(playlistId),
      title: playlistName,
      isPlaylist: true,
    ),
  ));
}

/// Choose a background for one setting key. Every choice is saved right
/// away; the preview at the top shows the result live.
class BackgroundPickerPage extends StatefulWidget {
  const BackgroundPickerPage({
    super.key,
    required this.settingKey,
    required this.title,
    this.isPlaylist = false,
  });

  /// `bg.home` or `bg.playlist.<id>`.
  final String settingKey;
  final String title;

  /// Playlists can follow the home background ("Same as home").
  final bool isPlaylist;

  @override
  State<BackgroundPickerPage> createState() => _BackgroundPickerPageState();
}

class _BackgroundPickerPageState extends State<BackgroundPickerPage> {
  late final BackgroundStore _store = BackgroundStore.of(context);

  /// Slider values while dragging; saved on release.
  double? _dimDraft;
  double? _blurDraft;
  bool _busy = false;

  BackgroundSpec? get _own => _store.spec(widget.settingKey);

  /// What the page actually shows (own spec, else the fallback).
  BackgroundSpec get _effective =>
      _own ?? (widget.isPlaylist ? _store.home : const BackgroundSpec.none());

  Future<void> _save(BackgroundSpec? spec) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    setState(() {
      _dimDraft = null;
      _blurDraft = null;
    });
    try {
      await _store.save(widget.settingKey, spec);
    } catch (e) {
      showSnack(messenger, "Couldn't save background: $e");
    }
  }

  /// Keeps the current dim strength when switching between colors.
  double _dimFor(BackgroundKind kind) {
    final own = _own;
    if (own != null && own.supportsDim && own.kind != BackgroundKind.photo &&
        kind != BackgroundKind.photo) {
      return own.dim;
    }
    return kind == BackgroundKind.photo
        ? BackgroundSpec.defaultPhotoDim
        : BackgroundSpec.defaultColorDim;
  }

  Future<void> _choosePhoto() async {
    if (_busy) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    setState(() => _busy = true);
    String? name;
    try {
      name = await _store.pickPhoto();
      if (name != null) {
        // Keep dim/blur when replacing one photo with another.
        final own = _own;
        final previous =
            own != null && own.kind == BackgroundKind.photo ? own : null;
        await _store.save(
          widget.settingKey,
          BackgroundSpec.photo(
            name,
            dim: previous?.dim ?? BackgroundSpec.defaultPhotoDim,
            blur: previous?.blur ?? 0,
          ),
        );
      }
    } catch (e) {
      final orphan = name;
      if (orphan != null) await _store.discardPhoto(orphan);
      showSnack(messenger, "Couldn't use that photo: $e");
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _dimDraft = null;
          _blurDraft = null;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _store,
      builder: (context, _) {
        final theme = Theme.of(context);
        final scheme = theme.colorScheme;
        final own = _own;
        final effective = _effective;
        var preview = effective;
        if (own != null && own.supportsDim) {
          preview = own.copyWith(dim: _dimDraft, blur: _blurDraft);
        }

        return Scaffold(
          appBar: AppBar(
            title: Text('Background · ${widget.title}',
                maxLines: 1, overflow: TextOverflow.ellipsis),
            actions: [
              TextButton(
                onPressed: own == null || _busy ? null : () => _save(null),
                child: const Text('Reset'),
              ),
            ],
          ),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
            children: [
              _Preview(spec: preview),
              const SizedBox(height: 8),
              Text(
                own == null
                    ? (widget.isPlaylist
                        ? 'Following the home screen background.'
                        : 'Using the default theme.')
                    : 'Changes are saved automatically.',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (widget.isPlaylist)
                    ChoiceChip(
                      label: const Text('Same as home'),
                      selected: own == null,
                      onSelected: _busy ? null : (_) => _save(null),
                    ),
                  ChoiceChip(
                    label: const Text('None'),
                    selected: widget.isPlaylist
                        ? own?.isNone ?? false
                        : own == null || own.isNone,
                    // Home: "none" is the same as unset, so just remove it.
                    onSelected: _busy
                        ? null
                        : (_) => _save(widget.isPlaylist
                            ? const BackgroundSpec.none()
                            : null),
                  ),
                ],
              ),
              const _SectionLabel('Colors'),
              _SwatchWrap(
                presets: kSolidPresets,
                selected: own,
                onTap: _busy
                    ? null
                    : (preset) => _save(
                        preset.toSpec(dim: _dimFor(BackgroundKind.color))),
              ),
              const _SectionLabel('Gradients'),
              _SwatchWrap(
                presets: kGradientPresets,
                selected: own,
                onTap: _busy
                    ? null
                    : (preset) => _save(
                        preset.toSpec(dim: _dimFor(BackgroundKind.gradient))),
              ),
              const _SectionLabel('Photo'),
              Align(
                alignment: Alignment.centerLeft,
                child: FilledButton.tonalIcon(
                  onPressed: _busy ? null : _choosePhoto,
                  icon: _busy
                      ? const SizedBox.square(
                          dimension: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.photo_library_outlined),
                  label: Text(own?.kind == BackgroundKind.photo
                      ? 'Choose another photo…'
                      : 'Choose photo…'),
                ),
              ),
              if (own != null && own.supportsDim) ...[
                const _SectionLabel('Readability'),
                _LabeledSlider(
                  label: 'Dim',
                  value: _dimDraft ?? own.dim,
                  max: BackgroundSpec.maxDim,
                  valueLabel: '${((_dimDraft ?? own.dim) * 100).round()}%',
                  onChanged: (v) => setState(() => _dimDraft = v),
                  onChangeEnd: (v) => _save(own.copyWith(dim: v)),
                ),
                if (own.kind == BackgroundKind.photo)
                  _LabeledSlider(
                    label: 'Blur',
                    value: _blurDraft ?? own.blur,
                    max: BackgroundSpec.maxBlur,
                    valueLabel: (_blurDraft ?? own.blur).round().toString(),
                    onChanged: (v) => setState(() => _blurDraft = v),
                    onChangeEnd: (v) => _save(own.copyWith(blur: v)),
                  ),
              ],
            ],
          ),
        );
      },
    );
  }
}

/// A miniature page (app bar + a few rows) over the background, so the user
/// can judge readability before leaving.
class _Preview extends StatelessWidget {
  const _Preview({required this.spec});

  final BackgroundSpec spec;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 260),
        child: AspectRatio(
          aspectRatio: 9 / 13,
          child: Container(
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: Theme.of(context).colorScheme.outlineVariant,
              ),
            ),
            child: BackgroundLayer(
              spec: spec,
              child: Builder(builder: (context) {
                // Read the (possibly overridden) theme below BackgroundLayer.
                final theme = Theme.of(context);
                final scheme = theme.colorScheme;
                final barColor =
                    theme.appBarTheme.backgroundColor ?? scheme.surface;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Container(
                      color: barColor,
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 10),
                      child: Row(
                        children: [
                          Icon(Icons.album_rounded,
                              size: 18, color: scheme.primary),
                          const SizedBox(width: 6),
                          Text('CASSETTE',
                              style: theme.textTheme.labelLarge?.copyWith(
                                  letterSpacing: 2,
                                  fontWeight: FontWeight.w800)),
                        ],
                      ),
                    ),
                    for (var i = 0; i < 4; i++) _PreviewRow(index: i),
                  ],
                );
              }),
            ),
          ),
        ),
      ),
    );
  }
}

class _PreviewRow extends StatelessWidget {
  const _PreviewRow({required this.index});

  final int index;

  static const _titles = ['Side A', 'Mixtape', 'Late night', 'Road trip'];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Row(
        children: [
          Container(
            width: 32,
            height: 32,
            decoration: BoxDecoration(
              color: scheme.primaryContainer,
              borderRadius: BorderRadius.circular(6),
            ),
            child: Icon(Icons.music_note_rounded,
                size: 18, color: scheme.onPrimaryContainer),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(_titles[index % _titles.length],
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium),
                Text('Artist name',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall
                        ?.copyWith(color: scheme.onSurfaceVariant)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 24, bottom: 8),
      child: Text(text,
          style: theme.textTheme.titleSmall
              ?.copyWith(color: theme.colorScheme.primary)),
    );
  }
}

class _SwatchWrap extends StatelessWidget {
  const _SwatchWrap({
    required this.presets,
    required this.selected,
    required this.onTap,
  });

  final List<BackgroundPreset> presets;
  final BackgroundSpec? selected;
  final ValueChanged<BackgroundPreset>? onTap;

  @override
  Widget build(BuildContext context) {
    final current = selected;
    return Wrap(
      spacing: 12,
      runSpacing: 12,
      children: [
        for (final preset in presets)
          _Swatch(
            preset: preset,
            selected: current != null && preset.matches(current),
            onTap: onTap == null ? null : () => onTap!(preset),
          ),
      ],
    );
  }
}

class _Swatch extends StatelessWidget {
  const _Swatch({
    required this.preset,
    required this.selected,
    required this.onTap,
  });

  final BackgroundPreset preset;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final colors = [for (final c in preset.colors) Color(c)];
    final first = colors.first;
    // Pick a check-mark color that contrasts with the swatch.
    final checkColor =
        ThemeData.estimateBrightnessForColor(first) == Brightness.dark
            ? Colors.white
            : Colors.black;
    return Tooltip(
      message: preset.name,
      child: Semantics(
        button: true,
        selected: selected,
        label: preset.isGradient ? '${preset.name} gradient' : preset.name,
        child: InkWell(
          onTap: onTap,
          customBorder: const CircleBorder(),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 150),
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: colors.length == 1 ? first : null,
              gradient: colors.length > 1
                  ? LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: colors,
                    )
                  : null,
              border: Border.all(
                color: selected ? scheme.primary : scheme.outlineVariant,
                width: selected ? 3 : 1,
              ),
            ),
            child: selected ? Icon(Icons.check, color: checkColor) : null,
          ),
        ),
      ),
    );
  }
}

class _LabeledSlider extends StatelessWidget {
  const _LabeledSlider({
    required this.label,
    required this.value,
    required this.max,
    required this.valueLabel,
    required this.onChanged,
    required this.onChangeEnd,
  });

  final String label;
  final double value;
  final double max;
  final String valueLabel;
  final ValueChanged<double> onChanged;
  final ValueChanged<double> onChangeEnd;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        SizedBox(width: 48, child: Text(label)),
        Expanded(
          child: Slider(
            value: value.clamp(0.0, max).toDouble(),
            max: max,
            label: valueLabel,
            onChanged: onChanged,
            onChangeEnd: onChangeEnd,
          ),
        ),
        SizedBox(
          width: 44,
          child: Text(valueLabel, textAlign: TextAlign.end),
        ),
      ],
    );
  }
}
