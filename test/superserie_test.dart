import 'package:app_pt/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

List<ExerciseConfig> giorno(List<int> g) => [
      for (var i = 0; i < g.length; i++)
        ExerciseConfig(name: 'E$i', targetSets: 3, repsList: [10, 10, 10], recoveryTime: 90, supersetGroup: g[i]),
    ];
List<int> gruppi(List<ExerciseConfig> ex) => [for (final e in ex) e.supersetGroup];

void main() {
  test('superserie: collega, scollega, orfani e numerazione', () {
    final ex = giorno([0, 0, 0, 0]);
    collega(ex, 0);
    expect(gruppi(ex), [1, 1, 0, 0]);
    collega(ex, 2);
    expect(gruppi(ex), [1, 1, 2, 2]);
    collega(ex, 1); // unisce le due superserie in un circuito
    expect(gruppi(ex), [1, 1, 1, 1]);
    collega(ex, 1); // lo spezza di nuovo
    expect(gruppi(ex), [1, 1, 2, 2]);
    collega(ex, 0); // scollega: nessun esercizio resta da solo in un gruppo
    expect(gruppi(ex), [0, 0, 1, 1]);
    // vecchie schede coi numeri a mano: orfani e gruppi non consecutivi
    final vecchio = giorno([3, 0, 3, 5, 5, 1]);
    sistemaSuperserie(vecchio);
    expect(gruppi(vecchio), [0, 0, 0, 1, 1, 0]);
  });

  testWidgets('editor: «In superserie con» collega al precedente come il pulsante Collega', (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(344, 1700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final client = Client(id: 't1', name: 'Mario', routine: [
      WorkoutDay(dayName: 'Gambe', exercises: giorno([0, 0])),
    ]);
    final ex = client.routine.first.exercises;
    await tester.pumpWidget(MaterialApp(theme: ThemeData.dark(), home: ClientDetailView(client: client, onUpdate: () {})));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Gambe'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('E1'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('In superserie con E0'), 200,
        scrollable: find.descendant(of: find.byType(BottomSheet), matching: find.byType(Scrollable)).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('In superserie con E0'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('SALVA'));
    await tester.pumpAndSettle();
    expect(gruppi(ex), [1, 1]);

    // nuovo esercizio collegato all'ultimo: diventa circuito
    await tester.tap(find.text('Aggiungi esercizio'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'E2');
    await tester.scrollUntilVisible(find.text('In superserie con E1'), 200,
        scrollable: find.descendant(of: find.byType(BottomSheet), matching: find.byType(Scrollable)).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('In superserie con E1'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('SALVA'));
    await tester.pumpAndSettle();
    expect(gruppi(ex), [1, 1, 1]);

    // riaprendo E1 lo switch è acceso; spegnendolo E0 resta da solo e si scollega
    await tester.tap(find.text('E1'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('In superserie con E0'), 200,
        scrollable: find.descendant(of: find.byType(BottomSheet), matching: find.byType(Scrollable)).first);
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(find.widgetWithText(SwitchListTile, 'In superserie con E0')).value, isTrue);
    await tester.tap(find.text('In superserie con E0'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('SALVA'));
    await tester.pumpAndSettle();
    expect(gruppi(ex), [0, 1, 1]);
  });
}
