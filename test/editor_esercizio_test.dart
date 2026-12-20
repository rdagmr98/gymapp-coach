import 'package:app_pt/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

Map<String, dynamic> log(String date, List<List<num>> s) => {
  'exercise': 'Panca piana', 'date': date, 'dayName': 'Petto',
  'series': [for (final x in s) {'w': x[0], 'r': x[1]}],
};

void main() {
  testWidgets('editor esercizio: storico, carichi suggeriti, serie, salva e nuovo (344 dp, alto per vedere tutto)', (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(344, 1700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final client = Client(id: 't1', name: 'Mario', routine: [
      WorkoutDay(dayName: 'Petto', exercises: [
        ExerciseConfig(name: 'Panca piana', targetSets: 4, repsList: [8, 8, 8, 8], recoveryTime: 120),
      ]),
    ], logs: [log('2026-12-03', [[75, 8], [75, 8]]), log('2026-12-10', [[80, 8], [80, 8], [80, 7]])]);
    await tester.pumpWidget(MaterialApp(theme: ThemeData.dark(), home: ClientDetailView(client: client, onUpdate: () {})));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Petto'));
    await tester.pumpAndSettle();

    // modifica: storico del cliente e carico per 8 reps dal 1RM stimato (80×8 → 101,3 → 80 kg)
    await tester.tap(find.text('Panca piana'));
    await tester.pumpAndSettle();
    expect(find.text('STORICO DI MARIO'), findsOneWidget);
    expect(find.text('80×8   80×8   80×7'), findsOneWidget);
    expect(find.text('80 kg'), findsNWidgets(4));
    await tester.tap(find.descendant(of: find.byType(BottomSheet), matching: find.byIcon(Icons.add_rounded)).first); // serie 4 → 5, copia la precedente
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('RIR 2'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('RIR 2'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('SALVA'));
    await tester.pumpAndSettle();
    final e = client.routine.first.exercises.first;
    expect([e.targetSets, e.repsList, e.notePT], [5, [8, 8, 8, 8, 8], 'RIR 2']);

    // nuovo: «Salva e nuovo» tiene i parametri e svuota il nome
    await tester.tap(find.text('Aggiungi esercizio'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Salva e nuovo'));
    await tester.pumpAndSettle();
    expect(find.text('Scrivi o scegli un esercizio'), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, 'Croci ai cavi');
    await tester.tap(find.text('3×12'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Salva e nuovo'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'Dip');
    await tester.tap(find.text('SALVA'));
    await tester.pumpAndSettle();
    expect(client.routine.first.exercises.map((e) => '${e.name} ${e.repsList}'),
        ['Panca piana [8, 8, 8, 8, 8]', 'Croci ai cavi [12, 12, 12]', 'Dip [12, 12, 12]']);
  });
}
