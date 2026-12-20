import 'package:app_pt/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

ExerciseConfig ex(String n, int s, int r) =>
    ExerciseConfig(name: n, targetSets: s, repsList: List.filled(s, r), recoveryTime: 90);

void main() {
  testWidgets('composizione scheda: riepilogo, duplica, rimuovi e annulla (344 dp)', (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(344, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final client = Client(id: 't1', name: 'Mario', routine: [
      WorkoutDay(dayName: 'Petto', exercises: [ex('Panca piana', 4, 8), ex('Croci ai cavi', 3, 12)]),
    ]);
    await tester.pumpWidget(MaterialApp(theme: ThemeData.dark(), home: ClientDetailView(client: client, onUpdate: () {})));
    await tester.pumpAndSettle();

    // 4×(40+90)+120 + 3×(40+90)+120 = 1150 s → ~19 min
    expect(find.text('2 esercizi · 7 serie · ~19 min'), findsOneWidget);
    expect(find.text('SERIE PER GRUPPO (TUTTA LA SCHEDA)'), findsOneWidget);

    await tester.tap(find.text('Petto'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Rimuovi').first);
    await tester.pumpAndSettle();
    expect(client.routine.first.exercises.map((e) => e.name), ['Croci ai cavi']);
    await tester.tap(find.text('ANNULLA'));
    await tester.pumpAndSettle();
    expect(client.routine.first.exercises.map((e) => e.name), ['Panca piana', 'Croci ai cavi']);

    await tester.tap(find.text('Duplica'));
    await tester.pumpAndSettle();
    expect(client.routine.map((d) => d.dayName), ['Petto', 'Petto (2)']);
    expect(identical(client.routine[0].exercises.first, client.routine[1].exercises.first), isFalse);
  });
}
