import 'package:atrament/core/utils/constants.dart';
import 'package:atrament/platform/interstitial_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final service = InterstitialService.instance;
  final t0 = DateTime(2026, 11, 21, 12, 0, 0);
  const nineMinutes = Duration(minutes: 9);
  var clock = t0;
  var attempts = 0;
  var shows = true;

  /// A fresh start: the given saved values, then the service re-reads them.
  void freshStart(Map<String, Object> saved) {
    SharedPreferences.setMockInitialValues(saved);
    service.simulateRestartForTesting();
    service.clockForTesting = () => clock;
    service.showAttemptForTesting = () async {
      attempts++;
      return shows;
    };
  }

  int ms(DateTime d) => d.millisecondsSinceEpoch;

  setUp(() {
    clock = t0;
    attempts = 0;
    shows = true;
    service.resetCountersForTesting();
    service.clockForTesting = () => clock;
    service.showAttemptForTesting = () async {
      attempts++;
      return shows;
    };
    SharedPreferences.setMockInitialValues({});
  });

  tearDown(service.resetCountersForTesting);

  group('the rules', () {
    test('the tally is 1 and the gap is nine minutes', () {
      expect(InterstitialService.actionThreshold, 1);
      expect(InterstitialService.minGap, nineMinutes);
    });

    test('no earlier ad means the gap has elapsed', () {
      expect(InterstitialService.gapElapsed(t0, null), isTrue);
    });

    test('8 min 59 s after the last ad is too soon', () {
      final last = t0.subtract(const Duration(minutes: 8, seconds: 59));
      expect(InterstitialService.gapElapsed(t0, ms(last)), isFalse);
    });

    test('exactly 9 minutes is enough', () {
      expect(InterstitialService.gapElapsed(t0, ms(t0.subtract(nineMinutes))),
          isTrue);
    });

    test('a clock that moved backwards never blocks ads', () {
      expect(
        InterstitialService.gapElapsed(t0, ms(t0.add(const Duration(hours: 3)))),
        isTrue,
      );
    });
  });

  group('every counted action can fire an ad', () {
    final actions = <String, Future<void> Function()>{
      'note saved': service.recordNoteSave,
      'note created': service.recordNoteCreate,
      'notebook created': service.recordNotebookCreate,
      'Edit chosen': service.recordNoteEdit,
      'export finished': service.showAfterExport,
      'text shared': service.recordNoteShare,
      'note deleted': service.recordNoteDelete,
      'notebook deleted': service.showAfterNotebookDelete,
      'back from Settings': service.recordSettingsReturn,
      'back from a notebook': service.recordNotebookBack,
      'paper style chosen': service.recordPaperStyleChange,
    };

    for (final entry in actions.entries) {
      test('${entry.key} makes an ad due and shows it', () async {
        await entry.value();

        expect(attempts, 1);
        expect(service.isAdPending, isFalse);
      });
    }

    test('the counter never builds up: it stays at zero', () async {
      await service.recordNoteSave();
      await service.recordNoteCreate();

      expect(service.pendingActionCount, 0);
    });
  });

  group('the gap', () {
    test('after an ad, the next action inside 9 minutes waits', () async {
      await service.recordNoteSave();
      expect(attempts, 1);

      clock = t0.add(const Duration(minutes: 5));
      await service.recordNoteCreate();

      expect(attempts, 1);
      expect(service.isAdPending, isTrue);
    });

    test('a waiting ad shows on the first action after the gap', () async {
      await service.recordNoteSave();
      clock = t0.add(const Duration(minutes: 5));
      await service.recordNoteCreate();
      expect(attempts, 1);

      clock = t0.add(nineMinutes);
      await service.recordNoteEdit();

      expect(attempts, 2);
      expect(service.isAdPending, isFalse);
    });

    test('several actions inside the gap still make just one ad', () async {
      await service.recordNoteSave();
      clock = t0.add(const Duration(minutes: 2));
      for (var i = 0; i < 6; i++) {
        await service.recordNoteSave();
      }
      expect(attempts, 1);

      clock = t0.add(nineMinutes);
      await service.recordNoteSave();

      expect(attempts, 2);
    });
  });

  group('the first ad also waits 9 minutes from install', () {
    test('an action 3 minutes after install does not show an ad', () async {
      freshStart({AppConstants.prefInstallDate: ms(t0.subtract(const Duration(minutes: 3)))});

      await service.recordNoteCreate();

      expect(attempts, 0);
      expect(service.isAdPending, isTrue);
    });

    test('8 min 59 s after install is still too soon', () async {
      freshStart({
        AppConstants.prefInstallDate:
            ms(t0.subtract(const Duration(minutes: 8, seconds: 59))),
      });

      await service.recordNoteCreate();

      expect(attempts, 0);
    });

    test('exactly 9 minutes after install the first ad can show', () async {
      freshStart({AppConstants.prefInstallDate: ms(t0.subtract(nineMinutes))});

      await service.recordNoteCreate();

      expect(attempts, 1);
    });

    test('the waiting first ad shows on the first action after 9 minutes',
        () async {
      freshStart({AppConstants.prefInstallDate: ms(t0.subtract(const Duration(minutes: 3)))});
      await service.recordNoteCreate();
      await service.recordNoteSave();
      expect(attempts, 0);

      clock = t0.add(const Duration(minutes: 7)); // 10 minutes after install
      await service.recordNoteEdit();

      expect(attempts, 1);
    });

    test('an install long ago does not hold the first ad', () async {
      freshStart({AppConstants.prefInstallDate: ms(t0.subtract(const Duration(days: 30)))});

      await service.recordNoteSave();

      expect(attempts, 1);
    });

    test('with no install date the wait starts at the first run and is saved',
        () async {
      freshStart({});

      await service.recordNoteSave();
      expect(attempts, 0);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getInt(InterstitialService.prefBaselineMs), ms(t0));

      clock = t0.add(nineMinutes);
      await service.recordNoteSave();
      expect(attempts, 1);
    });

    test('the install wait does not apply once an ad has been shown',
        () async {
      freshStart({
        AppConstants.prefInstallDate: ms(t0.subtract(const Duration(minutes: 3))),
        InterstitialService.prefLastShownMs: ms(t0.subtract(const Duration(minutes: 20))),
      });

      await service.recordNoteSave();

      expect(attempts, 1);
    });
  });

  group('a failed attempt', () {
    test('stays pending and retries after 60 s, not before', () async {
      shows = false;
      await service.recordNoteSave();
      expect(attempts, 1);
      expect(service.isAdPending, isTrue);

      clock = t0.add(const Duration(seconds: 30));
      await service.recordNoteSave();
      expect(attempts, 1);

      clock = t0.add(const Duration(seconds: 61));
      await service.recordNoteSave();
      expect(attempts, 2);

      shows = true;
      clock = t0.add(const Duration(seconds: 130));
      await service.recordNoteSave();
      expect(attempts, 3);
      expect(service.isAdPending, isFalse);
    });
  });

  group('persistence across restarts', () {
    test('a waiting ad is saved and survives a restart', () async {
      freshStart({AppConstants.prefInstallDate: ms(t0.subtract(const Duration(minutes: 3)))});
      await service.recordNoteSave();
      expect(service.isAdPending, isTrue);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool(InterstitialService.prefPending), isTrue);

      freshStart({
        InterstitialService.prefPending: true,
        AppConstants.prefInstallDate: ms(t0.subtract(const Duration(minutes: 20))),
      });
      await service.recordNoteSave();

      expect(attempts, 1);
    });

    test('the time of the last ad is read back after a restart', () async {
      final shown = DateTime(2026, 11, 21, 9, 30);
      freshStart({InterstitialService.prefLastShownMs: ms(shown)});

      expect(await service.lastShownAt(), shown);
    });

    test('lastShownAt is null when no ad was ever shown', () async {
      freshStart({});

      expect(await service.lastShownAt(), isNull);
    });

    test('a shown ad stores its time for the next gap', () async {
      await service.recordNoteSave();

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getInt(InterstitialService.prefLastShownMs), ms(t0));
    });
  });
}
