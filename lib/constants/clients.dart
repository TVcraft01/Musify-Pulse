/*
 *     Copyright (C) 2026 Valeri Gokadze
 *
 *     Musify is free software: you can redistribute it and/or modify
 *     it under the terms of the GNU General Public License as published by
 *     the Free Software Foundation, either version 3 of the License, or
 *     (at your option) any later version.
 *
 *     Musify is distributed in the hope that it will be useful,
 *     but WITHOUT ANY WARRANTY; without even the implied warranty of
 *     MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 *     GNU General Public License for more details.
 *
 *     You should have received a copy of the GNU General Public License
 *     along with this program.  If not, see <https://www.gnu.org/licenses/>.
 *
 *
 *     For more information about Musify, including how to contribute,
 *     please visit: https://github.com/gokadzev/Musify
 */

import 'package:musify/services/playback_recovery.dart';
import 'package:musify/services/playback_timing.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

/// Clients tried in order - the next one is used only if the previous fails
const fallbackClients = [YoutubeApiClient.visionOs, YoutubeApiClient.android];

/// The first client of an extraction gets a shorter deadline than the rest, so
/// a dead route fails fast instead of using the whole manifest timeout.
const firstAttemptTimeout = Duration(seconds: 8);

/// Clients that served the last few songs in this session, most recent first.
/// Session only: nothing is written to disk or sent anywhere.
final _recentClients = RecentFirstOrder<YoutubeApiClient>(
  fallbackOrder: fallbackClients,
);

/// The order to try clients in: recent winners first, then [fallbackClients].
List<YoutubeApiClient> playbackClientOrder() => _recentClients.order;

// Client that produced the stream URL of each song, so playback can send
// the matching headers.
final Map<String, YoutubeApiClient> _songClients = {};

Future<StreamManifest> getManifestWithFallback(
  YoutubeExplode yt,
  String songId, {
  required Duration timeout,
}) async {
  Object? lastError;
  StackTrace? lastStack;

  final clients = playbackClientOrder();
  for (var i = 0; i < clients.length; i++) {
    final client = clients[i];
    final attemptTimeout = i == 0 && timeout > firstAttemptTimeout
        ? firstAttemptTimeout
        : timeout;
    final stopwatch = Stopwatch()..start();
    logPlaybackTiming(
      'extraction start song=$songId client=${_clientName(client)}',
    );
    try {
      final manifest = await yt.videos.streams
          .getManifest(songId, ytClients: [client])
          .timeout(attemptTimeout);
      if (manifest.audioOnly.isEmpty) {
        throw VideoUnavailableException('No audio streams for "$songId"');
      }
      _songClients[songId] = client;
      _recentClients.remember(client);
      logPlaybackTiming(
        'extraction end song=$songId ok ${stopwatch.elapsedMilliseconds}ms',
      );
      return manifest;
    } catch (e, s) {
      lastError = e;
      lastStack = s;
      logPlaybackTiming(
        'extraction end song=$songId failed ${stopwatch.elapsedMilliseconds}ms',
      );
    }
  }

  Error.throwWithStackTrace(lastError!, lastStack!);
}

/// Human-readable client name for timing logs only.
String _clientName(YoutubeApiClient client) {
  final context = client.payload['context'];
  if (context is Map) {
    final inner = context['client'];
    if (inner is Map) {
      final name = inner['clientName'];
      if (name != null) return name.toString();
    }
  }
  return 'unknown';
}

/// Headers googlevideo.com expects for URLs minted by the client that served
/// [songId]; a mismatched User-Agent can cause HTTP 403.
Map<String, String> streamPlaybackHeaders(String? songId) {
  final client = _songClients[songId] ?? fallbackClients.first;
  final userAgent = client.payload['context']?['client']?['userAgent'];
  return {
    if (userAgent is String) 'user-agent': userAgent,
    for (final entry in client.headers.entries) entry.key: '${entry.value}',
  };
}
