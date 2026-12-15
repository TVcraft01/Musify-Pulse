# Pulse — state of this tree

Pulse is an Android music app. It is a fork of **Musify** by Valeri Gokadze
(GPL-3.0). The UI, the app name and the package name (`musify`) are unchanged.
Only the playback code differs from upstream.

| Field | Value |
| --- | --- |
| Upstream | https://github.com/gokadzev/Musify |
| Base commit | `5d6f102b73930bafdf61965717b3397b01191c39` (2026-12-10, "build: update Flutter SDK version to 3.50.2") |
| App version | `10.7.2+189` (`pubspec.yaml`) |
| Licence | GNU GPL-3.0, `LICENSE`, not modified |
| Extractor | vendored `packages/youtube_explode_dart` |
| Player | `just_audio` 0.10.6 (ExoPlayer / media3) on Android |

No network destination, account, ad or server was added. Nothing in release
builds logs playback timing: `logPlaybackTiming()` returns at once unless
`kDebugMode` is true (`lib/services/playback_timing.dart`).

## Fix A — the song stopped part way

Before: `playbackEventStream` had an `onError` that only wrote a log line. When
a googlevideo stream died mid-track, the app went silent and stayed silent.

Now the error starts a recovery in `lib/services/audio_service.dart`:

- `_recoverFromStreamFailure()` (`:907`) reads the player's live `position`,
  refuses to act on a paused player (`_playbackRequested`), refuses the end of
  a song (`isAtEndOfTrack`), and skips local, live and offline songs.
- `_reloadSongAt()` (`:996`) drops the bad cached link
  (`invalidateSongStreamCache`), resolves a fresh one, keeps the matching
  headers (`buildAudioSource`), sets the new source, then seeks back with
  `clampResumePosition()` and plays. It never shows a loading state and never
  changes the media item.
- At most 2 fresh links per song per failure, 600 ms apart
  (`_maxStreamRecoveryAttempts`, `_streamRecoveryDelay`). Then the next queue
  item starts, and only with nothing left does playback stop
  (`_finishFailedStream`).
- A skip or a new tap during recovery cancels it (`_streamRecoveryAborted`,
  `_songTransitionCounter`). A failure during a load is checked once more after
  the load settles.

Pure logic lives in `lib/services/playback_recovery.dart` (no Flutter imports),
so it can be tested without a device.

## Fix B — about ten seconds from tap to first sound

- The cached stream link no longer blocks playback: `_getCachedSongUrl()` in
  `lib/services/common_services.dart` returns it at once and checks an old
  entry in the background (`_revalidateCachedSongUrl`). No 3 s HEAD request
  stands between the tap and the audio.
- The clients that worked last in this session are tried first
  (`RecentFirstOrder<YoutubeApiClient>` in `lib/services/playback_recovery.dart`,
  used by `playbackClientOrder()` in `lib/constants/clients.dart`). The normal
  fallback chain is still behind them. Session only: nothing is written to disk.
- The first extraction attempt now has an 8 s deadline (`firstAttemptTimeout`)
  instead of the full 30 s, so a dead route fails fast. The retry count is not
  raised.
- Debug-only timing marks: `tap`, `extraction start`, `extraction end`,
  `stream url ready`, `source loaded`, `first audio` with milliseconds
  (`logPlaybackTiming`). They appear in the in-app debug log as `[timing]`
  lines in a debug build only.

## Music blending (crossfade)

Songs blend into each other instead of a hard cut. This is local only: no
server, no account, no new network call. The next song uses the same stream
link cache and preload path as a normal next track.

Settings, under **Playback** on the settings screen
(`lib/screens/settings_page.dart`):

| Setting | Key in the `settings` box | Default | Values |
| --- | --- | --- | --- |
| Blend songs into each other | `crossfadeEnabled` | on | on / off |
| Blend length | `crossfadeDurationSeconds` | 6 | 1 to 12 seconds |
| Blend when I skip | `crossfadeOnSkip` | off | on / off |

The values are read in `lib/services/settings_manager.dart`. Wrong or
out-of-range saved values fall back to the defaults or are clamped.

How it plays:

- Near the end of a song (the last 6 seconds by default) the active
  `just_audio` player fades out and one extra `AudioPlayer` fades in the next
  queue item. Both use equal-power curves (`lib/services/crossfade.dart`), so
  the loudness stays steady through the fade.
- When the fade ends, the extra player becomes the active player and the old
  player is stopped and disposed. At most two players exist, and the second
  one only lives while a fade runs.
- The handler's listeners (position, state, duration, playback state) move to
  the new active player in `_bindPlayerStreams()`. The lock screen,
  notification, queue and UI keep working because they talk to the same
  audio handler and media item stream.
- **Gapless albums:** if the next song is the next track of the same album
  (see the next section), no fade runs: the album stays on the gapless player
  path. Live streams, repeat-one and the same song never fade.
- **Blend when I skip:** off by default. When on, tapping next, previous or a
  queue item fades from the current position. When off, a skip stays instant.
- A pause, stop, seek, queue edit or another skip during a fade cancels it,
  restores the volume and releases the extra player.
- A fade never runs longer than the rest of the current song or half of a
  very short track.
- The equalizer is applied to the new active player after each fade.
- Debug builds write `[timing] crossfade start` and `crossfade done` lines.

## Gapless albums (no gap between tracks)

**Cause.** Every track was loaded as a one-item source. At the end of a song
ExoPlayer reached `ProcessingState.completed` (`lib/services/audio_service.dart`
line 1182). The handler then ran `_handleSongCompletion()` (line 1471) →
`skipToNext()` → `_playFromQueue()` → `playSong()` →
`_setAudioSourceAndPlay()`, which called `setAudioSource()` for the next track
(line 2779, now after the fix) and only then `play()` (line 2824).
`setAudioSource` replaces the player playlist and starts a fresh native load,
so the output is silent while the next source is opened, decoded and buffered.
The old preload (`_preloadSingleSongControlled`, line 2130) only fetched and
cached the stream URL; it did not give the player any audio to pre-buffer.

- **Downloads vs streams:** both had the gap. A local or downloaded file skips
  the URL lookup, so its gap is shorter, but it still went through
  `setAudioSource` after `completed`. A stream also waits for the link lookup
  and the network connection/buffer, so its gap is longer.
- **Not the cause:** audio focus is held by the app's shared audio session and
  is not dropped between tracks; the equalizer is created once per player, not
  rebuilt per track; metadata and notification updates are sent after the load
  starts, not before it.
- **Second cause:** song maps from YouTube/YouTube Music (`returnSongLayout`,
  `lib/utilities/formatter.dart` line 68) carry no `album` field. The earlier
  gapless check compared album and artist, so it never matched tracks of an
  album opened from the album page.

**Fix.** `lib/services/audio_service.dart`:

- An album playlist now tags its queue entries with a gapless group
  (`albumGaplessGroup()` in `lib/services/crossfade.dart`, also used by the
  album page's shuffle button). `isGaplessPair()` matches that group, and
  still matches album + artist when both are present.
- While a track plays, `_appendGaplessTracks()` resolves and appends the next
  two tracks of the same album to the same `just_audio` player playlist with
  `addAudioSource()`. ExoPlayer buffers the next item in the same player and
  advances to it by itself.
- `_handlePlayerIndexChanged()` follows that automatic advance. It updates the
  queue index, media item, history, listening stats and queue-entry mapping
  without calling `setAudioSource()`, without a second `play()` request and
  without creating a second player. No silence, no click from the app, no new
  audio session.
- `_gaplessAllowed` and `_gaplessSourceStarted()` keep the new path separate
  from music blending: repeat-one, an end-of-song sleep timer, live streams and
  an active fade disable lookahead. The player's shuffle mode stays off (the
  handler already shuffles the queue list itself) so playlist order is queue
  order. Queue edits, reorder, shuffle, stop and stream recovery trim the
  appended items with `removeAudioSourceRange`. A crossfade only starts for
  non-gapless pairs, and after a fade finishes the new active player starts its
  own gapless run. The last track of an album can still blend into the first
  track of another album.

**Test.** `test/gapless_playback_test.dart` uses a fake `just_audio` platform
and the real `MusifyAudioHandler`. Before the fix it failed: the playing
playlist still had only one child. It now passes and checks that:

- the second album track is in the same player playlist before the first ends;
- the fake player then moves from index 0 to index 1 by itself;
- the handler follows it (`currentQueueIndex` 0 → 1, media item changes);
- the player is loaded once, `play()` is called once, and only one player is
  created (no reload, no play restart, no extra/crossfade player).

## What is still broken or not proven

- **Not tested on a phone.** No Flutter SDK was on the machine during the
  stream-recovery fixes, so their unit test (16 cases) was unexecuted at that
  time. It runs now (see below).
- **Music blending and gapless albums are not tested on a phone.**
  `flutter analyze` and the unit/player tests pass, but no device run happened
  yet. The audible album hand-over over real streams, the volume ramp, the
  equalizer after a fade, and the lock screen and notification controls during
  a transition are unverified.
- **No real measurement** of the tap-to-sound time. Fix B removes known waits;
  the gain is not measured.
- **No true preload outside an album run.** Same-album tracks are appended to
  the player playlist ahead of time, but the transition from the last album
  track to a different album (when blending is off) still uses a fresh
  `setAudioSource` and can have a gap.
- **Buffer is unchanged:** `bufferForPlaybackDuration` 500 ms,
  `maxBufferDuration` 60 s. A dead range request can still empty the buffer.
- **Seek has no deadline.** A seek on a dead stream can still hang.
- **SponsorBlock lookup has no timeout** when the feature is on (off by default).
- **No overall deadline** on `fetchSongStreamUrl()`; the proxy fallback can
  still take up to about 30 s.

## How to build

```
flutter pub get
flutter gen-l10n
flutter analyze
flutter test test/stream_failure_recovery_test.dart
flutter test test/crossfade_test.dart
flutter test test/gapless_playback_test.dart
flutter build apk --release
```

The APK lands in `build/app/outputs/flutter-apk/app-release.apk`.
`docs/NOTES.md` holds the full read-only diagnosis (line numbers there refer to
the code before the fixes). `UPSTREAM.md` holds the fork attribution.
