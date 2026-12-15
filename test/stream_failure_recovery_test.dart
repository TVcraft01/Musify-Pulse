import 'package:flutter_test/flutter_test.dart';
import 'package:musify/services/playback_recovery.dart';

void main() {
  group('clampResumePosition', () {
    test('keeps a position in the middle of the song', () {
      expect(
        clampResumePosition(
          const Duration(minutes: 1),
          const Duration(minutes: 3),
        ),
        const Duration(minutes: 1),
      );
    });

    test('never resumes within the end guard of the song', () {
      expect(
        clampResumePosition(
          const Duration(minutes: 2, seconds: 59, milliseconds: 500),
          const Duration(minutes: 3),
        ),
        const Duration(minutes: 2, seconds: 59),
      );
    });

    test('keeps the position when the duration is unknown', () {
      expect(
        clampResumePosition(const Duration(seconds: 42), null),
        const Duration(seconds: 42),
      );
      expect(
        clampResumePosition(const Duration(seconds: 42), Duration.zero),
        const Duration(seconds: 42),
      );
    });

    test('treats a negative position as the start', () {
      expect(
        clampResumePosition(
          const Duration(seconds: -5),
          const Duration(minutes: 3),
        ),
        Duration.zero,
      );
    });

    test('falls back to the start when the song is shorter than the guard', () {
      expect(
        clampResumePosition(
          const Duration(seconds: 5),
          const Duration(seconds: 1),
        ),
        Duration.zero,
      );
    });
  });

  group('isAtEndOfTrack', () {
    test('reports the end and the end guard as the end', () {
      expect(
        isAtEndOfTrack(
          const Duration(minutes: 3),
          const Duration(minutes: 3),
        ),
        isTrue,
      );
      expect(
        isAtEndOfTrack(
          const Duration(minutes: 2, seconds: 59, milliseconds: 500),
          const Duration(minutes: 3),
        ),
        isTrue,
      );
    });

    test('reports the middle of the song as not the end', () {
      expect(
        isAtEndOfTrack(
          const Duration(minutes: 1),
          const Duration(minutes: 3),
        ),
        isFalse,
      );
    });

    test('reports unknown duration as not the end', () {
      expect(isAtEndOfTrack(const Duration(seconds: 30), null), isFalse);
      expect(isAtEndOfTrack(const Duration(seconds: 30), Duration.zero), isFalse);
    });
  });

  group('nextStreamFailureStep', () {
    test('retries while fresh-link attempts are left', () {
      expect(
        nextStreamFailureStep(
          attemptsMade: 0,
          maxAttempts: 2,
          hasNextQueueItem: false,
        ),
        StreamFailureStep.retry,
      );
      expect(
        nextStreamFailureStep(
          attemptsMade: 1,
          maxAttempts: 2,
          hasNextQueueItem: true,
        ),
        StreamFailureStep.retry,
      );
    });

    test('moves to the next queue item after the last attempt', () {
      expect(
        nextStreamFailureStep(
          attemptsMade: 2,
          maxAttempts: 2,
          hasNextQueueItem: true,
        ),
        StreamFailureStep.nextSong,
      );
    });

    test('stops only when the queue has nothing next', () {
      expect(
        nextStreamFailureStep(
          attemptsMade: 2,
          maxAttempts: 2,
          hasNextQueueItem: false,
        ),
        StreamFailureStep.stop,
      );
    });
  });

  group('RecentFirstOrder', () {
    test('starts with the fallback order', () {
      final order = RecentFirstOrder<String>(fallbackOrder: const ['a', 'b']);
      expect(order.order, ['a', 'b']);
    });

    test('tries the last successful value first and keeps the fallback', () {
      final order = RecentFirstOrder<String>(fallbackOrder: const ['a', 'b']);
      order.remember('b');
      expect(order.order, ['b', 'a']);
      order.remember('a');
      expect(order.order, ['a', 'b']);
    });

    test('never duplicates a value that is not in the fallback list', () {
      final order = RecentFirstOrder<String>(fallbackOrder: const ['a', 'b']);
      order.remember('c');
      order.remember('b');
      expect(order.order, ['b', 'c', 'a']);
    });

    test('keeps at most capacity entries and forgets the oldest', () {
      final order = RecentFirstOrder<String>(
        fallbackOrder: const ['a', 'b'],
        capacity: 1,
      );
      order.remember('b');
      order.remember('a');
      expect(order.order, ['a', 'b']);
    });

    test('reset returns to the fallback order', () {
      final order = RecentFirstOrder<String>(fallbackOrder: const ['a', 'b']);
      order.remember('b');
      order.reset();
      expect(order.order, ['a', 'b']);
    });
  });
}
