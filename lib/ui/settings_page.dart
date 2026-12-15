import 'package:flutter/material.dart';

import '../core/models.dart';
import '../playback/audio_init.dart';
import 'backgrounds/background_layer.dart';
import 'backgrounds/background_picker_page.dart';
import 'backgrounds/background_store.dart';
import 'widgets/library_builder.dart';

/// App settings: backgrounds for the home screen and playlists, and the
/// status of the lock screen / notification controls.
class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final store = BackgroundStore.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: LibraryBuilder<List<Playlist>>(
        load: (repo) => repo.playlists(),
        builder: (context, playlists) => ListenableBuilder(
          listenable: store,
          builder: (context, _) {
            final theme = Theme.of(context);
            final scheme = theme.colorScheme;
            final home = store.spec(BackgroundStore.homeKey);
            return ListView(
              children: [
                const _Header('Backgrounds'),
                ListTile(
                  leading: _Thumb(spec: store.home),
                  title: const Text('Home screen'),
                  subtitle: Text(home == null
                      ? 'Default theme'
                      : describeBackground(home)),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => openHomeBackgroundPicker(context),
                ),
                const _Header('Playlists'),
                if (playlists.isEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                    child: Text(
                      'No playlists yet. Playlists follow the home screen '
                      'background unless you give them their own.',
                      style: theme.textTheme.bodyMedium
                          ?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ),
                for (final p in playlists)
                  ListTile(
                    leading: _Thumb(spec: store.forPlaylist(p.id)),
                    title: Text(p.name,
                        maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: Text(_playlistSubtitle(store, p.id)),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () =>
                        openPlaylistBackgroundPicker(context, p.id, p.name),
                  ),
                const _Header('Playback'),
                ListTile(
                  leading: Icon(audioBackgroundError == null
                      ? Icons.check_circle_outline
                      : Icons.error_outline),
                  title: const Text('Lock screen & notification controls'),
                  subtitle: Text(audioBackgroundError == null
                      ? 'On. While music plays, swipe down from the top of the '
                          'screen for play/pause and skip. If they don\'t show, '
                          'allow notifications for Cassette in your phone\'s '
                          'Settings > Apps > Cassette > Notifications.'
                      : 'Not available: $audioBackgroundError'),
                ),
                const SizedBox(height: 24),
              ],
            );
          },
        ),
      ),
    );
  }

  static String _playlistSubtitle(BackgroundStore store, int playlistId) {
    final own = store.spec(BackgroundStore.playlistKey(playlistId));
    return own == null ? 'Same as home' : describeBackground(own);
  }
}

class _Header extends StatelessWidget {
  const _Header(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 8),
      child: Text(
        text,
        style: theme.textTheme.titleSmall
            ?.copyWith(color: theme.colorScheme.primary),
      ),
    );
  }
}

/// Small rounded preview of a background.
class _Thumb extends StatelessWidget {
  const _Thumb({required this.spec});

  final BackgroundSpec spec;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: 40,
      height: 40,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: spec.isNone
          ? ColoredBox(
              color: scheme.surfaceContainerHighest,
              child: Icon(Icons.format_color_reset_outlined,
                  size: 20, color: scheme.onSurfaceVariant),
            )
          : BackgroundFill(spec: spec),
    );
  }
}
