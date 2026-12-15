# Pulse — playback diagnosis

Read-only notes. All paths and line numbers come from upstream commit
`5d6f102b73930bafdf61965717b3397b01191c39` (Musify 10.7.2+189, see
`UPSTREAM.md`). No build was run and no app code was changed.

Owner's symptoms:

> "music loading 10s and then stop" — "if you whant to listen to it it's just horible"

---

## 1. Where a song becomes a stream link

### The chain

| Step | File | Symbol |
| --- | --- | --- |
| Tap on a song | `lib/widgets/now_playing/now_playing_controls.dart`, list pages | `audioHandler.skipToNext()` / `playPlaylistSong()` |
| Queue handling | `lib/services/audio_service.dart:1373` | `_playFromQueue()` |
| Play one song | `lib/services/audio_service.dart:1901` | `MusifyAudioHandler.playSong()` |
| Offline or online? | `lib/services/audio_service.dart:1986` | `_resolvePlaybackSource()` |
| Ask for a URL | `lib/services/audio_service.dart:2057` | `_getPlaybackUrl()` |
| URL + cache | `lib/services/common_services.dart:807` | `fetchSongStreamUrl()` |
| Manifest | `lib/services/common_services.dart:767` | `fetchBestAudioStream()` |
| Manifest (network) | `lib/services/common_services.dart:111` | `_fetchStreamManifest()` |
| Client fallback | `lib/constants/clients.dart:10` | `getManifestWithFallback()` |
| Extraction | `packages/youtube_explode_dart/lib/src/videos/streams/stream_client.dart:81` | `StreamClient.getManifest()` |
| Proxy fallback | `lib/services/proxy_manager.dart:562` | `ProxyManager.getSongManifest()` |

### Which library does the lookup

The app uses **youtube_explode_dart**, vendored in this repo at
`packages/youtube_explode_dart` (`pubspec.yaml:53-54`). It is not yt-dlp and not
a NewPipe extractor. The extraction is pure Dart: it fetches the YouTube watch
page, gets the player response, and parses `streamingData`:

`packages/youtube_explode_dart/lib/src/videos/streams/stream_client.dart:292-298`

```dart
if (requireWatchPage) {
  watchPage = await WatchPage.get(_httpClient, videoId.value);
}
final playerResponse = await _controller
    .getPlayerResponse(videoId, ytClient, watchPage: watchPage);
```

The app calls it with one client at a time, `visionOs` first and `android`
second:

`lib/constants/clients.dart:4`

```dart
const fallbackClients = [YoutubeApiClient.visionOs, YoutubeApiClient.android];
```

`lib/constants/clients.dart:20-22`

```dart
final manifest = await yt.videos.streams
    .getManifest(songId, ytClients: [client])
    .timeout(timeout);
```

### Timeouts, retries and fallbacks that exist

- **30 s manifest timeout:** `lib/services/common_services.dart:105`
  `const Duration _manifestTimeout = Duration(seconds: 30);`
- **Two clients, one after the other:** `lib/constants/clients.dart:17-31`. Each
  client is a full extraction, so a first-client failure doubles the wait. The
  library's own `tv` fallback (`stream_client.dart:159`) is disabled because the
  app passes an explicit `ytClients` list.
- **Library retry:** `packages/youtube_explode_dart/lib/src/retry.dart:15,31` —
  `var retryCount = 5;` and `await Future.delayed(const Duration(milliseconds: 500));`
  So one client can make up to 5 attempts, 500 ms apart, before the app's second
  client starts. A 403 from googlevideo is retried the same way
  (`stream_client.dart:137-143`).
- **A HEAD probe per manifest:** `stream_client.dart:137`
  `final response = await _httpClient.head(streams.first.url, headers: ...)`.
  This is one extra round trip to the CDN before playback can start.
- **Proxy fallback:** when the direct lookup throws,
  `lib/services/common_services.dart:117-129` then tries
  `ProxyManager().getSongManifestViaProxy(songId).timeout(_manifestTimeout);`
  That path downloads a proxy list and tries up to 5 proxies
  (`lib/services/proxy_manager.dart:601` `const maxAttempts = 5;`), each with its
  own timeout, all inside the same 30 s.
- **Preload timeout:** `lib/services/audio_service.dart:1522-1529` wraps the
  background preload in `.timeout(const Duration(seconds: 8), ...)`.
- **Cached-URL validation:** `lib/services/common_services.dart:107`
  `const Duration _urlValidationTimeout = Duration(seconds: 3);` used by a HEAD
  request in `_validateCachedUrl()` (`:190-196`).

### Timeouts that are missing

- `fetchSongStreamUrl()` itself has no overall deadline. A cache miss plus a
  direct failure plus the proxy fallback can take far longer than 30 s in total.
- `buildAudioSource()` (`lib/services/audio_service.dart:2381`) awaits the
  SponsorBlock lookup with no timeout when the feature is on:
  `lib/services/audio_service.dart:2453` `final segments = await getSkipSegments(songId);`
  and the underlying request uses the generic 10 s proxy timeout
  (`lib/services/common_services.dart:639` → `ProxyManager().getProxiedResponse`).
  SponsorBlock is off by default (`lib/services/settings_manager.dart:56-57`).
- No timeout, retry or replacement exists for a stream that dies **after** the
  first sound. See section 3.

---

## 2. Tap to first sound

Ordered, with the slow steps marked. Numbers are the code that runs.

1. **Tap.** The tap handler calls `playPlaylistSong()` →
   `addPlaylistToQueue()` → `_playFromQueue()` → `playSong()`
   (`lib/services/audio_service.dart:1373`, `:1901`).
2. **The current song is paused at once.** `playSong()` pauses before it has a
   new URL: `audioPlayer.pause()` at `lib/services/audio_service.dart:1930`.
   From here the app is silent:
   `await audioPlayer.pause();`
3. **Offline check.** Hive lookup and `File.exists()` per song;
   `_resolveOfflineAndSetPaths()` (`:1856`). Fast. **Not slow.**
4. **URL cache lookup.** `fetchSongStreamUrl()` →
   `_getCachedSongUrl()` (`lib/services/common_services.dart:137`). A cache entry
   is reused only while it is younger than 3 h (`:820`) and its `expire` query
   parameter has not passed (`:179`). **SLOW when the entry is older than 1 h:**
   it then makes a blocking HEAD request to googlevideo with a 3 s timeout
   (`:193-196`), and deletes the entry and resolves again if the HEAD fails.
5. **Manifest resolution (cache miss).** `fetchBestAudioStream()` (`:767`) →
   `_fetchStreamManifest()` (`:111`) → `getManifestWithFallback()`
   (`lib/constants/clients.dart:10`). This is the **slowest step**: watch page
   fetch, player API call, signature handling, a HEAD probe, and on failure up
   to 5 retries 500 ms apart per client, then a second client that repeats all
   of it. **SLOW.**
6. **Proxy attempt (on direct failure).** `getSongManifestViaProxy()`:
   proxy-list download plus up to 5 proxies with 5 s timeouts. **SLOW, worst
   case ≈ 30 s.**
7. **"Loading" state is shown.** Only now: `_emitOptimisticLoadingState()`
   (`lib/services/audio_service.dart:1950`). During steps 4–6 the UI has not yet
   said "loading".
8. **SponsorBlock lookup** (only if enabled): `buildAudioSource()` awaits
   `checkIfSponsorBlockIsAvailable()` → `getSkipSegments()`
   (`lib/services/audio_service.dart:2417`, `:2453`; `common_services.dart:676`).
   One HTTP call, 10 s default timeout, plus the device proxy hop.
   **SLOW when enabled.**
9. **Player opens the stream.** `audioPlayer.setAudioSource(audioSource)` with a
   30 s timeout (`lib/services/audio_service.dart:2119-2121`). ExoPlayer does
   DNS, TLS, redirects and requests the first bytes. ExoPlayer reaches the
   `localhost` header proxy first for googlevideo URLs
   (`android/app/src/main/res/xml/network_security_config.xml:2-3`).
10. **Play.** `audioPlayer.play()` is fired without `await`
    (`lib/services/audio_service.dart:2161`). Start needs
    `bufferForPlaybackDuration: 500ms` (`:58`). Then sound.

**What explains a wait of about ten seconds:** step 5, manifest resolution. On a
normal run it is one watch page + one player call + one HEAD probe (a few
seconds). When the first client's streams are rejected, the 500 ms retries and
the second client add several more seconds, and the unlucky case continues into
step 6. A cached URL older than an hour adds the 3 s validation in step 4 before
that. Ten seconds is the expected result of two full extraction attempts plus
one failed validation.

---

## 3. Why playback stops part way

### The player

**just_audio 0.10.6** (`pubspec.yaml:38`), which uses **ExoPlayer (media3)** on
Android. The app configures ExoPlayer's load control directly
(`lib/services/audio_service.dart:55-60`):

```dart
androidLoadControl: AndroidLoadControl(
  maxBufferDuration: Duration(seconds: 60),
  bufferForPlaybackDuration: Duration(milliseconds: 500),
  bufferForPlaybackAfterRebufferDuration: Duration(seconds: 3),
),
```

media_kit is only a desktop backend, through the vendored
`packages/just_audio_media_kit` (`pubspec.yaml:39-41`), so it is not involved on
Android.

### How the URL expires

The player does not get a stable file. It gets a `googlevideo.com` URL from
`StreamInfo.url` (`lib/services/common_services.dart:836`). That URL:

- carries an `expire` query parameter. The app reads it and refuses cached URLs
  past it: `lib/services/common_services.dart:179-188`,
  `._subtract(_urlExpiryMargin)`.
- is tied to the YouTube client that minted it. The vendored code says so
  itself: `stream_client.dart:22-27` — "YouTube's googlevideo.com CDN ties a
  streaming URL to the identity of the client that requested it (in particular
  its `User-Agent`) ... yields an HTTP 403".
  The app sends matching headers for non-live googlevideo URLs
  (`lib/services/audio_service.dart:2401-2411`, `streamPlaybackHeaders()` in
  `lib/constants/clients.dart:37`). A URL kept for hours, or one whose header
  set no longer matches, will 403.
- can be revoked or rate-limited by YouTube for the client that made it. That is
  what the library's 403 retry and the switch between `visionOs` and `android`
  are for.

Because playback is a progressive HTTP stream over a single range request,
ExoPlayer only notices the problem when its buffer runs dry and the next range
request fails.

### What the app does when the stream fails

The load path has recovery; the playing path has none.

Load path (`lib/services/audio_service.dart:2119-2130`): `setAudioSource` is
wrapped in `.timeout(_songTransitionTimeout)` (30 s), and the `catch` calls
`_retryPlayWithFreshUrl()` with `invalidateCache: true`
(`:2214-2227`). That drops the cached URL
(`invalidateSongStreamCache`, `common_services.dart:759`) and resolves again.
If the retry also fails, `_handlePlaybackError()` (`:853`) skips to the next
song after 2 s, and after 3 consecutive errors it stops:

`lib/services/audio_service.dart:861-864`

```dart
if (_consecutiveErrors >= _maxConsecutiveErrors) {
  logger.log('Max consecutive errors reached. Stopping playback.');
  unawaited(stop());
```

Mid-stream path: **nothing.** `playbackEventStream` has an `onError` that only
writes to the log:

`lib/services/audio_service.dart:239-244`

```dart
onError: (error, stackTrace) {
  _logStreamError('Playback event stream error', error, stackTrace);
},
```

and `_logStreamError` is just `logger.log(message, ...)` (`:233-235`). The one
automatic retry is guarded by a flag that is cleared on every load:

`lib/services/audio_service.dart:278-283`

```dart
if (state.processingState == ProcessingState.idle &&
    !state.playing &&
    _lastError != null) {
  Future.microtask(_handlePlaybackError);
}
```

`_lastError` is set to `null` at the start of `playSong()` (`:1915`). A stream
that dies after playback started usually sets no `_lastError`, so this branch
does not fire. The result is exactly what the owner reports: the music plays,
then stops, with no message and no recovery.

### Can it resume at the same position?

**No.** Nothing saves the position before a failed load. `_retryPlayWithFreshUrl()`
(`:2232-2262`) builds a new `AudioSource` and hands it to
`_setAudioSourceAndPlay()`; that method never calls `seek()`. So even the load
retry starts the song again at 0:00. `seek()` itself is a plain pass-through
(`:1827-1839`) with no retry and no re-resolve.

---

## 4. Caching

| What | Stored where | For how long | Code |
| --- | --- | --- | --- |
| Stream URL | Hive box `cache`, key `song_<ytid>_<quality>_url` | 3 h, and never past the URL's `expire` value − 1 min | `lib/services/common_services.dart:820-840`, `:179-188` |
| Cached URL freshness check | HEAD request to googlevideo | revalidated after 1 h, 3 s timeout | `lib/services/common_services.dart:106`, `:190-196` |
| Resolved `AudioOnlyStreamInfo` | in memory, 50 entries | 1 h | `lib/services/common_services.dart:724-750` |
| Downloaded song | `<app documents>/Musify/tracks/<ytid>.m4a` | for ever, until the user removes it | `lib/services/io_service.dart:26-42`, `lib/main.dart:309`, `makeSongOffline()` `common_services.dart:918` |
| Downloaded artwork | `<app documents>/Musify/artworks/<ytid>.jpg` | with the song | `lib/services/io_service.dart:39-42` |
| Offline song list | Hive box `userNoBackup`, key `offlineSongs` | for ever | `lib/services/common_services.dart:63-65` |
| SponsorBlock segments | with the offline song only | with the song | `lib/services/common_services.dart:1110-1170` |

**No audio bytes are cached for streaming.** The player is given
`AudioSource.uri(...)` (`lib/services/audio_service.dart:2391`, `:2405`), not
`LockCachingAudioSource`, so every streamed song is fetched again from
googlevideo. Only the URL and the small amount of ExoPlayer RAM buffering live
between plays.

Note the two different lifetimes: 3 h in the URL cache versus the URL's own
`expire` value, which is why a long pause can still produce a 403 on a URL that
the cache considers valid.

---

## 5. The next track

It is **partly preloaded: the link is, the audio is not.**

After a song starts, the app waits 2 s and then warms the next three entries:

- `lib/services/audio_service.dart:2174`
  `Future.delayed(const Duration(seconds: 2), _preloadUpcomingSongs);`
- `_preloadUpcomingSongs()` (`:1457`) walks up to `_queueLookahead = 3`
  entries (`:129`), skipping offline songs and songs already warmed.
- `_preloadSingleSongControlled()` (`:1507`) calls `fetchSongStreamUrl()` with an
  8 s timeout (`:1522-1529`) and records only the ytid on success
  (`:1542-1543`). The URL lands in the Hive cache.
- At most 2 preloads run at once (`:130`).

When the next track starts, `playSong()` still calls
`fetchSongStreamUrl()` (`:2054`), gets the warm URL from cache, builds a **new**
`AudioSource.uri` and calls `setAudioSource()` (`:2119`). ExoPlayer then opens a
fresh connection to googlevideo and fetches the first bytes. So the preload
removes step 5 of section 2 (the manifest fetch) but not step 9 (the player's own
connection and initial buffering). A true preload — a second player already
holding the next stream — does not exist.

The preload also competes with playback for bandwidth and CPU while the current
song is starting.

---

## 6. Fix plan (no code yet)

**Cache resolved links with their expiry.** Keep the current Hive URL cache but
store the record as `{url, client, expireAt, resolvedAt}` so a cached entry can be
trusted until its real `expire` time instead of an arbitrary 3 h, and so the
headers sent with it are always the ones that minted it. On a cache hit, skip the
HEAD validation entirely: a URL that is inside its expiry window is good, and a
failure at play time is cheaper to handle with a retry than with a 3 s HEAD on
every play. Resolve in the background (a small worker that keeps the next few
queue entries warm) so the tap never waits on the network.

**Preload the next track.** Create a second `AudioPlayer` and load the next
queue entry into it ahead of time, muted, so the following song starts from an
already-open stream. Alternatively, when the next-track URL is warmed, prefetch
the first few hundred kilobytes into a range cache the player can read. Either
way the tap must not cause a new ExoPlayer open and buffer.

**Retry with a fresh link when a stream dies and resume at the same position.**
Subscribe to `playbackEventStream` errors and to the gap between
`bufferedPosition` and `position`. On an error, snapshot `position`, mark the
cached URL stale with `invalidateSongStreamCache()`, resolve a fresh URL, and
call `setAudioSource` again followed by `seek(savedPosition)`. Keep the counter
and back-off bounded (for example 3 attempts, then surface an error instead of
silently stopping). This replaces the current log-and-stop behaviour, and it
also fixes the load retry, which today restarts at 0:00.

**A bigger buffer ahead.** `maxBufferDuration` is 60 s and
`bufferForPlaybackDuration` is 500 ms (`lib/services/audio_service.dart:57-58`),
which means the player starts on almost no audio and is one interrupted range
request away from silence. Raise the amount buffered ahead (for example 2–3
minutes of media, and a start threshold of 2–3 s), so a slow segment or a
transient CDN error is absorbed instead of stopping the song. Keep
`bufferForPlaybackAfterRebufferDuration` short so a genuine resume feels quick.

**Seek that does not stall.** A seek on a progressive HTTP stream can require a
new range request; if the connection is dead the seek hangs with no feedback.
Add a seek wrapper with a deadline: if the position does not move within a
couple of seconds, re-resolve the URL and re-load at the requested position.
Cancel the previous in-flight seek when a new one arrives, so dragging the
slider does not queue up range requests.
