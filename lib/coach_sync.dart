import 'dart:convert';
import 'package:archive/archive.dart' as arc;
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

/// Tempo reale con gym_app: i clienti che accettano il collegamento (arriva dentro la scheda)
/// caricano lo storico gzip su clienti/<syncId>.gz del repo GitHub privato del coach; qui lo si legge.
/// Il coach non scrive mai sul repo: niente conflitti.

/// Incrementato a ogni log arrivato: le schermate aperte si ridisegnano.
final syncTick = ValueNotifier(0);

/// L'id cliente è DateTime.toString() (spazi, due punti): nel nome file solo lettere, cifre, - e _.
String syncIdFor(String clientId) => clientId.replaceAll(RegExp(r'[^\w-]'), '');

const kSyncDefaultRepo = 'rdagmr98/gymcoach-sync';

Future<({String repo, String token})?> syncConfig() async {
  final p = await SharedPreferences.getInstance();
  final repo = (p.getString('sync_repo') ?? '').trim(), token = (p.getString('sync_token') ?? '').trim();
  return repo.isEmpty || token.isEmpty ? null : (repo: repo, token: token);
}

Future<void> syncConfigSave(String repo, String token) async {
  final p = await SharedPreferences.getInstance();
  await p.setString('sync_repo', repo.trim());
  await p.setString('sync_token', token.trim());
  for (final k in ['sync_etag', 'sync_shas']) {
    await p.remove(k);
  }
}

/// Quando ogni cliente collegato ha inviato l'ultima volta (syncId → data), solo per chi ha il file nel repo.
Future<Map<String, DateTime>> syncLastSeen() async {
  final raw = (await SharedPreferences.getInstance()).getString('sync_at');
  final m = raw == null ? const {} : jsonDecode(raw) as Map;
  return {for (final e in m.entries) '${e.key}': DateTime.tryParse('${e.value}') ?? DateTime(2000)};
}

/// Scarica i file cambiati dall'ultima lettura: syncId → logs. La lista usa l'ETag: se nulla è cambiato
/// GitHub risponde 304 e la richiesta non consuma quota, quindi si può interrogare ogni minuto.
/// Lancia [http.ClientException] o simili se offline; 401 = token scaduto o revocato.
Future<Map<String, List<Map<String, dynamic>>>> syncPull() async {
  final cfg = await syncConfig();
  if (cfg == null) return {};
  final p = await SharedPreferences.getInstance();
  final h = {'Authorization': 'Bearer ${cfg.token}', 'Accept': 'application/vnd.github+json'};
  final etag = p.getString('sync_etag');
  final r = await http.get(
    Uri.https('api.github.com', '/repos/${cfg.repo}/contents/clienti'),
    headers: {...h, 'If-None-Match': ?etag},
  );
  if (r.statusCode == 304) return {};
  if (r.statusCode == 401) throw const SyncAuthException();
  // 404: cartella non ancora creata (nessun cliente collegato)
  final files = r.statusCode == 200 ? jsonDecode(r.body) as List : const [];
  final shas = Map<String, dynamic>.from(jsonDecode(p.getString('sync_shas') ?? '{}'));
  final seen = Map<String, dynamic>.from(jsonDecode(p.getString('sync_at') ?? '{}'));
  final present = <String>{};
  final out = <String, List<Map<String, dynamic>>>{};
  var complete = true;
  for (final f in files) {
    final name = '${f['name']}';
    if (!name.endsWith('.gz')) continue;
    final id = name.substring(0, name.length - 3);
    present.add(id);
    if (shas[id] == f['sha']) continue;
    try {
      final raw = await http.get(
        Uri.https('api.github.com', '/repos/${cfg.repo}/contents/clienti/$name'),
        headers: {...h, 'Accept': 'application/vnd.github.raw'},
      );
      if (raw.statusCode != 200) throw Exception('${raw.statusCode}');
      final data = jsonDecode(utf8.decode(arc.GZipDecoder().decodeBytes(raw.bodyBytes))) as Map;
      out[id] = [for (final l in data['logs'] as List) Map<String, dynamic>.from(l as Map)];
      shas[id] = f['sha'];
      seen[id] = '${data['syncedAt'] ?? DateTime.now().toIso8601String()}';
    } catch (_) {
      complete = false; // riprova alla prossima lettura: l'ETag non si salva
    }
  }
  seen.removeWhere((id, _) => !present.contains(id)); // cliente scollegato
  await p.setString('sync_shas', jsonEncode(shas));
  await p.setString('sync_at', jsonEncode(seen));
  final newTag = r.headers['etag'];
  if (complete && newTag != null) await p.setString('sync_etag', newTag);
  return out;
}

/// Scheda del cliente collegato su schede/<syncId>.json: GymApp la applica alla prossima apertura.
/// sha in cache; su 409/422 (sha mancante o vecchio) lo rilegge.
Future<bool> syncPushPlan(String syncId, Map<String, dynamic> envelope) async {
  final cfg = await syncConfig();
  if (cfg == null) return false;
  final p = await SharedPreferences.getInstance();
  final h = {'Authorization': 'Bearer ${cfg.token}', 'Accept': 'application/vnd.github+json'};
  final url = Uri.https('api.github.com', '/repos/${cfg.repo}/contents/schede/$syncId.json');
  final shas = Map<String, dynamic>.from(jsonDecode(p.getString('sync_plan_shas') ?? '{}'));
  final content = base64Encode(utf8.encode(jsonEncode({...envelope, 'updatedAt': DateTime.now().toIso8601String()})));
  Future<http.Response> put(Object? sha) => http.put(
    url,
    headers: h,
    body: jsonEncode({'message': 'scheda $syncId', 'content': content, 'sha': ?sha}),
  );
  var r = await put(shas[syncId]);
  if (r.statusCode == 409 || r.statusCode == 422) {
    final g = await http.get(url, headers: h);
    r = await put(g.statusCode == 200 ? jsonDecode(g.body)['sha'] : null);
  }
  if (r.statusCode != 200 && r.statusCode != 201) return false;
  shas[syncId] = jsonDecode(r.body)['content']['sha'];
  await p.setString('sync_plan_shas', jsonEncode(shas));
  return true;
}

class SyncAuthException implements Exception {
  const SyncAuthException();
  @override
  String toString() => 'Token GitHub non valido o scaduto';
}
