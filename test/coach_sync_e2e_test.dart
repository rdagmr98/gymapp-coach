// Giro reale: prima il test e2e di gym_app (scrive clienti/e2etest.gz), poi
// GYM_SYNC_TOKEN=<token> flutter test test/coach_sync_e2e_test.dart
import 'dart:io';
import 'package:app_pt/coach_sync.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final token = Platform.environment['GYM_SYNC_TOKEN'];
  test('id cliente valido come nome file', () {
    expect(syncIdFor('2026-12-20 10:11:12.123456'), '2026-12-20101112123456');
  });
  test('legge clienti/e2etest.gz una volta sola', () async {
    SharedPreferences.setMockInitialValues({});
    await syncConfigSave(kSyncDefaultRepo, token!);
    final got = await syncPull();
    expect(got['e2etest']!.single['exercise'], 'Panca');
    expect((await syncLastSeen()).containsKey('e2etest'), isTrue);
    expect(await syncPull(), isEmpty); // 304 o sha invariato
  }, skip: token == null ? 'serve GYM_SYNC_TOKEN' : null);
  test('invia schede/e2etest.json e poi la aggiorna', () async {
    SharedPreferences.setMockInitialValues({});
    await syncConfigSave(kSyncDefaultRepo, token!);
    Map<String, dynamic> plan(int reps) => {
      'clientName': 'Prova E2E',
      'routine': [
        {'dayName': 'A', 'exercises': [{'name': 'Panca piana', 'targetSets': 3, 'repsList': [reps, reps, reps]}]},
      ],
    };
    expect(await syncPushPlan('e2etest', plan(8)), isTrue);
    expect(await syncPushPlan('e2etest', plan(10)), isTrue); // con lo sha in cache
  }, skip: token == null ? 'serve GYM_SYNC_TOKEN' : null);
}
