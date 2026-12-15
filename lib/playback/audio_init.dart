import 'package:audio_session/audio_session.dart';
import 'package:just_audio_background/just_audio_background.dart';

/// Null when background playback (notification / lock screen / pull-down
/// controls) started fine; otherwise why it didn't. Shown in Settings.
String? audioBackgroundError;

/// Sets up background playback (notification, lock screen, headset buttons)
/// and configures the audio session for music. Call once from main() before
/// any AudioPlayer is created.
Future<void> initAudioBackground() async {
  try {
    await JustAudioBackground.init(
      androidNotificationChannelId: 'com.jihad.cassette.channel.audio',
      androidNotificationChannelName: 'Playback',
      // One-colour notification icon (written by tool/patch_platforms.py).
      // The full-colour app icon can't be used as a notification icon.
      androidNotificationIcon: 'drawable/ic_stat_cassette',
      // Keep the playback service in the foreground even while paused, so
      // Android doesn't kill it (which used to stop the music after a while
      // and leave the controls dead until the app was reopened).
      androidNotificationOngoing: false,
      androidStopForegroundOnPause: false,
    );
    audioBackgroundError = null;
  } catch (e) {
    // Foreground playback still works without it.
    audioBackgroundError = e.toString();
  }
  try {
    final session = await AudioSession.instance;
    await session.configure(const AudioSessionConfiguration.music());
  } catch (_) {
    // Fall back to the platform's default audio session.
  }
}
