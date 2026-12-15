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

/// Plain helpers for playback recovery. No Flutter, no plugins: the unit
/// tests in `test/stream_failure_recovery_test.dart` exercise them directly.

/// Position to reload at after a stream died, clamped so a recovery never
/// jumps to the end of the song (which would look like a finished track).
Duration clampResumePosition(
  Duration position,
  Duration? duration, {
  Duration endGuard = const Duration(seconds: 1),
}) {
  if (position <= Duration.zero) return Duration.zero;
  if (duration == null || duration <= Duration.zero) return position;

  var limit = duration - endGuard;
  if (limit <= Duration.zero) limit = Duration.zero;
  return position > limit ? limit : position;
}

/// Whether [position] is at the end of a song of [duration].
///
/// A failure reported here is a finished track, not a broken stream, so it
/// must not trigger a reload.
bool isAtEndOfTrack(
  Duration position,
  Duration? duration, {
  Duration endGuard = const Duration(seconds: 1),
}) {
  if (duration == null || duration <= Duration.zero) return false;

  var limit = duration - endGuard;
  if (limit <= Duration.zero) limit = Duration.zero;
  return position >= limit;
}

/// What to do when a stream fails.
enum StreamFailureStep {
  /// Load a fresh stream link and continue in place.
  retry,

  /// Give up on this song and start the next queue item.
  nextSong,

  /// No queue item is left: stop.
  stop,
}

/// Decides the next step after a stream failure. [attemptsMade] counts the
/// fresh-link attempts already used for this failure.
StreamFailureStep nextStreamFailureStep({
  required int attemptsMade,
  required int maxAttempts,
  required bool hasNextQueueItem,
}) {
  if (attemptsMade < maxAttempts) return StreamFailureStep.retry;
  return hasNextQueueItem ? StreamFailureStep.nextSong : StreamFailureStep.stop;
}

/// A small, session-only record of which values worked recently.
///
/// Used to try the YouTube client that served the last songs first, while the
/// full [fallbackOrder] stays behind it.
class RecentFirstOrder<T> {
  RecentFirstOrder({required this.fallbackOrder, this.capacity = 3})
    : assert(capacity > 0, 'capacity must be positive');

  final List<T> fallbackOrder;
  final int capacity;
  final List<T> _recent = <T>[];

  /// Most recent success first, then [fallbackOrder] without duplicates.
  List<T> get order {
    final result = <T>[];
    for (final item in _recent) {
      if (!result.contains(item)) result.add(item);
    }
    for (final item in fallbackOrder) {
      if (!result.contains(item)) result.add(item);
    }
    return result;
  }

  /// Records [value] as the most recent success.
  void remember(T value) {
    _recent.remove(value);
    _recent.insert(0, value);
    while (_recent.length > capacity) {
      _recent.removeLast();
    }
  }

  void reset() => _recent.clear();
}
