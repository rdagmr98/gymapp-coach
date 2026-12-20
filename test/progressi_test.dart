import 'package:app_pt/main.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 3 esercizi × 5 sessioni: Panca piana in crescita, Trazioni a corpo libero,
/// Squat in calo e senza 'date' (file vecchio).
List<Map<String, dynamic>> fakeLogs(DateTime now) {
  final logs = <Map<String, dynamic>>[];
  for (var i = 0; i < 5; i++) {
    final d = now.subtract(Duration(days: (4 - i) * 6)).toIso8601String();
    logs.add({
      'exercise': 'Panca piana',
      'series': [
        {'w': 70 + i * 2.5, 'r': 10},
        {'w': 75 + i * 2.5, 'r': 8},
        {'w': 80, 'r': null},
      ],
      'date': d,
      'dayName': 'Push',
      'session_id': 's$i',
    });
    logs.add({
      'exercise': 'Trazioni alla sbarra',
      'series': [
        {'w': 0, 'r': 6 + i},
        {'w': 0.0, 'r': 5},
      ],
      'date': d,
      'dayName': 'Pull',
      'session_id': 's$i',
    });
    logs.add({
      'exercise': 'Squat',
      'series': [
        {'w': 100 - i * 5, 'r': 5},
        {'w': 90.0, 'r': 8.0},
      ],
    });
  }
  return logs;
}

void main() {
  test('1RM di Epley con int/double/null', () {
    expect(estimated1RM([
      {'w': 80, 'r': 10},
      {'w': 100.0, 'r': 1},
    ]), closeTo(80 * (1 + 10 / 30), 1e-9));
    expect(estimated1RM([
      {'w': 120, 'r': 1},
      {'w': 100, 'r': 3},
    ]), 120);
    expect(estimated1RM([
      {'w': null, 'r': 12},
      {'w': 60, 'r': null},
    ]), 60);
    expect(estimated1RM(null), 0);
  });

  test('ordinamento per miglioramento, corpo libero in reps, sessione unica in fondo', () {
    final now = DateTime(2026, 12, 8, 20);
    final logs = [
      ...fakeLogs(now),
      {
        'exercise': 'Curl',
        'series': [
          {'w': 20, 'r': 10},
        ],
        'date': now.toIso8601String(),
        'dayName': 'Braccia',
      },
    ];
    final ex = buildExerciseProgress(logs);
    expect(ex.map((e) => e.name).toList(), [
      'Trazioni alla sbarra', // 6 → 10 reps: +67%
      'Panca piana', // 1RM 95 → 107,7: +13%
      'Squat', // in calo
      'Curl', // una sola sessione
    ]);
    final traz = ex[0];
    expect(traz.bodyweight, isTrue);
    expect(traz.unit, 'reps');
    expect(traz.last.value, 10);
    final panca = ex[1];
    expect(panca.bodyweight, isFalse);
    expect(panca.sessions.first.value, closeTo(75 * (1 + 8 / 30), 1e-9));
    expect((panca.last.best.w, panca.last.best.r), (85, 8)); // 107,7 > 80×10 = 106,7
    expect(ex[2].trend, -1);
    expect(ex[3].hasTrend, isFalse);

    final s = buildProgressSummary(logs, ex, now);
    expect(s.lastDate, now);
    expect(s.lastDayName, 'Braccia');
    expect(s.sessionsLast4Weeks, 6); // s0..s4 + Curl senza session_id
    expect((s.improving, s.stable, s.declining, s.single), (2, 0, 1, 1));
    expect(formatDataIt(DateTime(2026, 12, 8), now: now), 'mar 8 dic');
  });

  test('log senza data: ordine di arrivo, nessun crash con campi strani', () {
    final ex = buildExerciseProgress([
      {'exercise': 'Rematore', 'series': [{'w': '50', 'r': 10}]},
      {'exercise': ' rematore ', 'series': [{'w': 55, 'r': 10}]},
      {'exercise': 'Vuoto', 'series': []},
      {'exercise': null, 'series': 'boh'},
      {'series': [{'w': 0, 'r': 0}]},
    ]);
    expect(ex.single.sessions.map((s) => s.best.w), [50, 55]);
    expect(ex.single.trend, 1);
  });

  test('log salvati per atleta con chiave separata', () async {
    SharedPreferences.setMockInitialValues({});
    final c = Client(id: 'abc', name: 'Mario', routine: [], logs: fakeLogs(DateTime(2026, 12, 8)));
    await saveClientLogs(c);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('clients_data'), isNull);
    expect(loadClientLogs(prefs, 'abc').length, 15);
    await deleteClientLogs('abc');
    expect(loadClientLogs(prefs, 'abc'), isEmpty);
  });

  for (final size in const [Size(344, 800), Size(690, 700), Size(1200, 800)]) {
    testWidgets('scheda PROGRESSI a ${size.width.toInt()}x${size.height.toInt()}', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final client = Client(id: 't1', name: 'Mario', routine: [], logs: fakeLogs(DateTime.now()));
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          home: ClientDetailView(client: client, onUpdate: () {}),
        ),
      );
      await tester.tap(find.text('PROGRESSI'));
      await tester.pumpAndSettle();

      expect(find.text('AGGIORNA STORICO / IMPORTA LOG'), findsOneWidget);
      expect(find.text('RIEPILOGO'), findsOneWidget);
      // a 344 dp la card VALUTAZIONE porta gli esercizi sotto lo schermo
      await tester.scrollUntilVisible(find.text('Squat'), 200,
          scrollable: find.descendant(of: find.byType(ProgressiTab), matching: find.byType(Scrollable)).first);
      expect(find.text('Panca piana'), findsOneWidget);
      expect(find.text('Trazioni alla sbarra'), findsOneWidget);
      expect(find.text('Squat'), findsOneWidget);
      expect(find.text('10 reps'), findsOneWidget); // trazioni: solo chip reps
      expect(find.text('85 kg'), findsOneWidget); // panca: serie migliore 85 × 8
      expect(find.text('8 reps'), findsNWidgets(2));
      expect(tester.takeException(), isNull);

      // dettaglio esercizio + tooltip del grafico
      await tester.ensureVisible(find.text('Squat'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Squat'));
      await tester.pumpAndSettle();
      expect(find.textContaining('STORICO'), findsOneWidget);
      expect(find.text('Data non disponibile'), findsWidgets);
      await tester.tapAt(tester.getCenter(find.byType(LineChart).last));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Trazioni alla sbarra'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Trazioni alla sbarra'));
      await tester.pumpAndSettle();
      expect(find.text('S1'), findsWidgets);
      expect(find.textContaining(' kg'), findsNothing); // corpo libero: solo reps
      expect(tester.takeException(), isNull);
    });
  }
}
