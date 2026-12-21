import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as scala;
import 'package:archive/archive.dart' as arc;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:path_provider/path_provider.dart';
import 'package:app_links/app_links.dart';
import 'package:file_picker/file_picker.dart';
import 'package:url_launcher/url_launcher.dart';
import 'exercise_catalog.dart';
import 'gif_exercise_catalog.dart';
import 'progress_analysis.dart';
import 'coach_sync.dart';
import 'workout_templates.dart';

// MethodChannel per condivisione nativa e lettura file
const _gymFileChannel = MethodChannel('gym_file_reader');

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const GymCoachApp());
}

class GymCoachApp extends StatelessWidget {
  const GymCoachApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark().copyWith(
        primaryColor: const Color(0xFFFFD700),
        scaffoldBackgroundColor: const Color(0xFF0A0A0A),
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFFFFD700),
          surface: Color(0xFF1E1E1E),
        ),
      ),
      // Android 15+ con targetSdk 35+ impone l'edge-to-edge: con i 3 tasti la barra copriva i pulsanti in fondo
      builder: (context, child) => ColoredBox(
        color: const Color(0xFF0A0A0A),
        child: SafeArea(top: false, left: false, right: false, child: child!),
      ),
      // Usiamo lo stesso AuthGuard dell'app client
      home: const AuthGuardPT(),
    );
  }
}

class AuthGuardPT extends StatefulWidget {
  const AuthGuardPT({super.key});
  @override
  State<AuthGuardPT> createState() => _AuthGuardPTState();
}

class _AuthGuardPTState extends State<AuthGuardPT> {
  bool _isAuthorized = false;
  String _deviceId = "";
  final TextEditingController _keyController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _checkAuth();
  }

  void _checkAuth() async {
    final prefs = await SharedPreferences.getInstance();
    bool auth = prefs.getBool('is_authorized_pt') ?? false;

    // Recuperiamo l'ID salvato
    String? savedId = prefs.getString('saved_device_id');

    if (savedId == null) {
      // Se è il primo avvio in assoluto, generiamo un ID casuale di 4 cifre
      int randomId = scala.Random().nextInt(9000) + 1000; // Tra 1000 e 9999
      savedId = randomId.toString();
      // Lo salviamo per i futuri avvii
      await prefs.setString('saved_device_id', savedId);
    }

    setState(() {
      _isAuthorized = auth;
      _deviceId = savedId!;
    });
  }

  void _verifyKey() async {
    int idNum = int.parse(_deviceId);
    // STESSA FORMULA DEL CLIENT
    int expectedKey = (idNum * 2) + 566;

    if (_keyController.text == expectedKey.toString()) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('is_authorized_pt', true);
      setState(() => _isAuthorized = true);
    } else {
      HapticFeedback.vibrate();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text("CHIAVE ERRATA"),
          backgroundColor: Colors.red,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_isAuthorized) return const PTDashboard();

    return Scaffold(
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(40),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(
                Icons.admin_panel_settings,
                size: 80,
                color: Colors.amber,
              ),
              const SizedBox(height: 30),
              const Text(
                "COACH DASHBOARD",
                style: TextStyle(letterSpacing: 3, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 10),
              Text(
                "DEVICE ID: $_deviceId",
                style: const TextStyle(color: Colors.white24, fontSize: 12),
              ),
              const SizedBox(height: 20),
              TextField(
                controller: _keyController,
                textAlign: TextAlign.center,
                keyboardType: TextInputType.number,
                style: const TextStyle(
                  fontSize: 32,
                  fontWeight: FontWeight.bold,
                  color: Colors.amber,
                ),
                decoration: const InputDecoration(
                  hintText: "••••",
                  border: InputBorder.none,
                ),
              ),
              const SizedBox(height: 40),
              SizedBox(
                width: double.infinity,
                height: 50,
                child: ElevatedButton(
                  onPressed: _verifyKey,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.amber,
                    foregroundColor: Colors.black,
                  ),
                  child: const Text("SBLOCCA ACCESSO"),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

ExerciseInfo? resolveTemplateExerciseInfo(String rawName) {
  final cleaned = rawName.trim();
  final direct = findAnyExercise(cleaned);
  if (direct != null) return direct;
  for (final part in cleaned.split('/')) {
    final normalizedPart = part.trim();
    final info = findAnyExercise(normalizedPart);
    if (info != null) return info;
  }
  final normalized = normalizeExerciseLookup(cleaned);
  for (final ex in [...kGifCatalog, ...kExerciseCatalog]) {
    final candidates = <String>{ex.name, ex.nameEn, ...ex.aliases, ex.gifSlug};
    for (final candidate in candidates) {
      if (normalizeExerciseLookup(candidate) == normalized) {
        return ex;
      }
    }
  }
  return null;
}

// --- MODELLI DATI ---
const String kExerciseAnimationExtension = 'webp';

String exerciseAnimationAssetPath(String slug) =>
    'assets/gif/$slug.$kExerciseAnimationExtension';

class ExerciseConfig {
  String name;
  int targetSets;
  List<int> repsList;
  int recoveryTime;
  int interExercisePause;
  String notePT;
  String noteCliente;
  // 0 = normale, 1+ = gruppo superserie
  int supersetGroup;

  /// GIF slug personalizzato per esercizi non in catalogo (es. 'barbell-curl').
  String? gifFilename;
  bool useQuarterStep;

  /// Esercizio a tempo (cardio): durata in secondi, 0 = serie x reps.
  int cardioSeconds;
  bool get isCardio => cardioSeconds > 0;

  /// gym_app propone le serie di avvicinamento ai carichi prima di questo esercizio.
  bool warmup;

  ExerciseConfig({
    required this.name,
    required this.targetSets,
    required this.repsList,
    required this.recoveryTime,
    this.interExercisePause = 120,
    this.notePT = "",
    this.noteCliente = "",
    this.supersetGroup = 0,
    this.gifFilename,
    this.useQuarterStep = false,
    this.cardioSeconds = 0,
    this.warmup = false,
  });

  Map<String, dynamic> toJson() => {
    'name': name,
    'targetSets': targetSets,
    'repsList': repsList,
    'recoveryTime': recoveryTime,
    'interExercisePause': interExercisePause,
    'notePT': notePT,
    'noteCliente': noteCliente,
    'supersetGroup': supersetGroup,
    if (gifFilename != null) 'gifFilename': gifFilename,
    if (useQuarterStep) 'useQuarterStep': useQuarterStep,
    if (cardioSeconds > 0) 'cardioSeconds': cardioSeconds,
    if (warmup) 'warmup': true,
  };

  factory ExerciseConfig.fromJson(Map<String, dynamic> json) => ExerciseConfig(
    name: json['name'],
    targetSets: json['targetSets'],
    repsList: List<int>.from(json['repsList']),
    recoveryTime: json['recoveryTime'],
    interExercisePause: json['interExercisePause'] ?? 120,
    notePT: json['notePT'] ?? "",
    noteCliente: json['noteCliente'] ?? "",
    supersetGroup: (json['supersetGroup'] as num?)?.toInt() ?? 0,
    gifFilename: json['gifFilename'] as String?,
    useQuarterStep: json['useQuarterStep'] == true,
    cardioSeconds: (json['cardioSeconds'] as num?)?.toInt() ?? 0,
    warmup: json['warmup'] == true,
  );
}

final Map<String, String?> _autoImgCache = {};
final Map<String, ExerciseInfo?> _infoCache = {};

ExerciseInfo? exerciseInfo(ExerciseConfig e) => _infoCache.putIfAbsent('${e.name}#${e.gifFilename}',
    () => (e.gifFilename != null ? findByGifSlug(e.gifFilename!) : null) ?? findAnyExercise(e.name));

/// Durata stimata della sessione: ~40 s a serie + recupero + cambio esercizio, cardio a tempo.
/// Superserie coerenti: ogni gruppo è una fila di almeno 2 esercizi consecutivi, numerati 1, 2, 3… in ordine.
/// Dopo collega, elimina e riordina non restano gruppi da un esercizio solo (gym_app li tratterebbe da superserie).
void sistemaSuperserie(List<ExerciseConfig> ex) {
  var n = 0;
  for (var i = 0; i < ex.length;) {
    final g = ex[i].supersetGroup;
    var j = i + 1;
    while (g > 0 && j < ex.length && ex[j].supersetGroup == g) {
      j++;
    }
    final nuovo = j - i >= 2 ? ++n : 0;
    for (var k = i; k < j; k++) {
      ex[k].supersetGroup = nuovo;
    }
    i = j;
  }
}

bool collegati(List<ExerciseConfig> ex, int i) =>
    i >= 0 && i + 1 < ex.length && ex[i].supersetGroup > 0 && ex[i].supersetGroup == ex[i + 1].supersetGroup;

/// Collega l'esercizio i al successivo (2 = superserie, 3+ = circuito) o, se già collegati, li separa.
void collega(List<ExerciseConfig> ex, int i) {
  final g = ex[i].supersetGroup;
  final nuovo = ex.fold(0, (m, e) => scala.max(m, e.supersetGroup)) + 1;
  if (collegati(ex, i)) {
    for (var k = i + 1; k < ex.length && ex[k].supersetGroup == g; k++) {
      ex[k].supersetGroup = nuovo;
    }
  } else {
    final a = g > 0 ? g : nuovo, old = ex[i + 1].supersetGroup;
    ex[i].supersetGroup = a;
    for (var k = i + 1; k < ex.length && (k == i + 1 || (old > 0 && ex[k].supersetGroup == old)); k++) {
      ex[k].supersetGroup = a;
    }
  }
  sistemaSuperserie(ex);
}

// ponytail: stima grezza (ignora superserie e avvicinamento), basta per l'ordine di grandezza
int sessionMinutes(WorkoutDay d) => (d.exercises.fold<int>(0, (s, e) =>
    s + (e.isCardio ? e.cardioSeconds : e.targetSets * (40 + e.recoveryTime)) + e.interExercisePause) / 60).round();

int sessionSets(WorkoutDay d) => d.exercises.fold(0, (s, e) => s + (e.isCardio ? 0 : e.targetSets));

/// Serie per gruppo muscolare (categoria del catalogo) su tutta la scheda, cardio e "altro" esclusi.
Map<String, int> setsPerGroup(List<WorkoutDay> days) {
  final n = <String, int>{};
  for (final e in days.expand((d) => d.exercises)) {
    final c = e.isCardio ? null : exerciseInfo(e)?.category;
    if (c == null || c == 'cardio' || c == 'altro') continue;
    n[c] = (n[c] ?? 0) + e.targetSets;
  }
  return n;
}

/// In quanti giorni della scheda compare il gruppo.
int groupFrequency(List<WorkoutDay> days, String group) => days.where((d) => setsPerGroup([d]).containsKey(group)).length;

/// Colore per fascia di serie a settimana: sotto 10 poche, 10-20 fascia tipica per la crescita, oltre 20 tante.
// ponytail: soglie fisse da letteratura ipertrofia, assume un giro di scheda a settimana
Color volumeColor(int sets) => sets < 10 ? Colors.white60 : (sets <= 20 ? Colors.greenAccent : Colors.orangeAccent);

/// Immagine muscoli del giorno dagli esercizi (categoria del catalogo): petto+spalle+tricipiti = push,
/// dorso+bicipiti = pull, gambe+glutei = gambe, altrimenti il muscolo più presente.
String? autoMuscleImage(List<ExerciseConfig> ex) {
  if (ex.isEmpty) return null;
  final key = ex.map((e) => '${e.name}#${e.gifFilename}').join('|');
  return _autoImgCache.putIfAbsent(key, () {
    const known = {'petto', 'dorso', 'spalle', 'braccia', 'bicipiti', 'tricipiti', 'gambe', 'glutei'};
    final n = <String, int>{};
    for (final e in ex) {
      final info = exerciseInfo(e);
      if (info == null) continue;
      var c = info.category;
      if (c == 'braccia' && info.muscleImages.isNotEmpty) c = info.muscleImages.first.replaceAll('.png', '');
      if (known.contains(c)) n[c] = (n[c] ?? 0) + 1;
    }
    if (n.isEmpty) return null;
    final k = n.keys.toSet();
    bool only(Set<String> s) => k.length > 1 && k.difference(s).isEmpty;
    if (k.contains('petto') && only({'petto', 'spalle', 'tricipiti'})) return 'push.png';
    if (k.contains('dorso') && only({'dorso', 'bicipiti'})) return 'pull.png';
    if (only({'bicipiti', 'tricipiti', 'braccia'})) return 'braccia.png';
    if (only({'gambe', 'glutei'})) return 'gambe.png';
    return '${n.entries.reduce((a, b) => a.value >= b.value ? a : b).key}.png';
  });
}

class WorkoutDay {
  String dayName;
  List<String> bodyParts;
  /// Immagine scelta; se manca la si ricava dagli esercizi (segue le modifiche alla scheda).
  String? chosenMuscleImage;
  String? get muscleImage => chosenMuscleImage ?? autoMuscleImage(exercises);
  set muscleImage(String? v) => chosenMuscleImage = v;
  List<ExerciseConfig> exercises;
  WorkoutDay({
    required this.dayName,
    List<String>? bodyParts,
    String? muscleImage,
    required this.exercises,
  }) : bodyParts = bodyParts ?? [],
       chosenMuscleImage = muscleImage;
  Map<String, dynamic> toJson() => {
    'dayName': dayName,
    'bodyParts': bodyParts,
    'muscleImage': chosenMuscleImage,
    'exercises': exercises.map((e) => e.toJson()).toList(),
  };
  factory WorkoutDay.fromJson(Map<String, dynamic> json) => WorkoutDay(
    dayName: json['dayName'] ?? 'Giorno',
    bodyParts: json['bodyParts'] != null
        ? List<String>.from(json['bodyParts'])
        : (json['bodyPart'] != null &&
                  json['bodyPart'] != 'altro' &&
                  json['bodyPart'] != 'nessuno'
              ? [json['bodyPart'] as String]
              : []),
    muscleImage: json['muscleImage'] as String?,
    exercises: (json['exercises'] as List? ?? [])
        .map((e) => ExerciseConfig.fromJson(e))
        .toList(),
  );
}

const Map<String, IconData> kBodyPartIcons = {
  'petto': Icons.fitness_center_rounded,
  'schiena': Icons.rowing_rounded,
  'gambe': Icons.directions_walk_rounded,
  'spalle': Icons.accessibility_new_rounded,
  'braccia': Icons.sports_gymnastics_rounded,
  'core': Icons.self_improvement_rounded,
  'full_body': Icons.accessibility_new_rounded,
  'cardio': Icons.favorite_border_rounded,
  'glutei': Icons.directions_run_rounded,
  'altro': Icons.bolt_rounded,
};
const Map<String, String> kBodyPartNames = {
  'nessuno': 'Nessuna',
  'petto': 'Petto',
  'schiena': 'Schiena',
  'gambe': 'Gambe',
  'spalle': 'Spalle',
  'braccia': 'Braccia',
  'core': 'Core',
  'full_body': 'Full Body',
  'cardio': 'Cardio',
  'glutei': 'Glutei',
  'altro': 'Altro',
};

const List<Map<String, String>> kMuscleImages = [
  {'file': 'petto.png', 'label': 'Petto'},
  {'file': 'dorso.png', 'label': 'Dorso'},
  {'file': 'spalle.png', 'label': 'Spalle'},
  {'file': 'braccia.png', 'label': 'Braccia'},
  {'file': 'bicipiti.png', 'label': 'Bicipiti'},
  {'file': 'tricipiti.png', 'label': 'Tricipiti'},
  {'file': 'gambe.png', 'label': 'Gambe'},
  {'file': 'quadricipiti.png', 'label': 'Quadricipiti'},
  {'file': 'femorali.png', 'label': 'Femorali'},
  {'file': 'glutei.png', 'label': 'Glutei'},
  {'file': 'push.png', 'label': 'Push'},
  {'file': 'pull.png', 'label': 'Pull'},
];

/// JSON di una scheda, in chiaro o come codice `GYM1:` (gzip + base64url).
dynamic _decodePayload(String payload) {
  var raw = payload.trim();
  if (raw.startsWith('GYM1:')) {
    final b64 = raw.substring(5).replaceAll(RegExp(r'\s'), '');
    final padded = b64.padRight(b64.length + (4 - b64.length % 4) % 4, '=');
    final bytes = base64Url.decode(padded);
    raw = utf8.decode(arc.GZipDecoder().decodeBytes(bytes));
  }
  return jsonDecode(raw);
}

List<dynamic> _templateDays(Map<String, dynamic> template) {
  final directDays = template['days'];
  if (directDays is List) return directDays;
  final payload = template['payload'] as String?;
  if (payload == null || payload.isEmpty) return const [];
  final decoded = _decodePayload(payload);
  if (decoded is Map<String, dynamic>) {
    final routine = decoded['routine'];
    if (routine is List) return routine;
  }
  return decoded is List ? decoded : const [];
}

/// File `.workout` (o codice copiato) → (giorni, nome atleta se il file lo contiene).
/// Lancia FormatException se non è una scheda.
(List<dynamic>, String?) parseSchedaFile(String text) {
  var t = text.replaceFirst('\uFEFF', '').trim();
  if (t.startsWith('TIPO:SCHEDA_GYM')) t = t.substring(15).trim();
  if (t.startsWith('TIPO:')) throw const FormatException('non è una scheda');
  final decoded = _decodePayload(t);
  final days = decoded is Map ? decoded['routine'] : decoded;
  if (days is! List ||
      days.isEmpty ||
      days.any((d) => d is! Map || d['exercises'] is! List)) {
    throw const FormatException('non è una scheda');
  }
  final name = decoded is Map ? '${decoded['clientName'] ?? ''}'.trim() : '';
  return (days, name.isEmpty ? null : name);
}

/// Giorno di un template o di un file importato → WorkoutDay del coach.
WorkoutDay workoutDayFromTemplate(Map dayData) {
  final rawDay = Map<String, dynamic>.from(dayData);
  // i template di gym_app chiamano 'dorso' quello che il coach chiama 'schiena'
  rawDay['bodyParts'] = [
    for (final p in (rawDay['bodyParts'] as List? ?? const []))
      p == 'dorso' ? 'schiena' : p,
  ];
  rawDay['exercises'] = (rawDay['exercises'] as List? ?? const []).map((e) {
    final rawEx = Map<String, dynamic>.from(e as Map);
    // i template di gym_app hanno già nome e gif giusti
    if (rawEx['gifFilename'] != null) return rawEx;
    final rawName = rawEx['name'] as String? ?? 'Esercizio';
    final resolved = resolveTemplateExerciseInfo(rawName);
    rawEx['name'] = resolved?.name ?? rawName.trim();
    rawEx['gifFilename'] ??= resolved?.gifSlug;
    return rawEx;
  }).toList();
  return WorkoutDay.fromJson(rawDay);
}

final List<Map<String, dynamic>> kCuratedWorkoutTemplates = [
  {
    'name': 'Gianmarco Signature',
    'desc': '5 giorni · petto / dorso / gambe / spalle / braccia',
    'payload':
        'GYM1:H4sIAApl5WkC_81XXU_bMBT9K1ae4wnYQGxvtHxsEkwRZU9THxznklhz7Mx2KAXx33cdp12bhCJNootaVdW1Y5_j43vuzXPEpQDlvrMSoi_RlWCqZIbrKI6Mrp1QGP35HGVs2c5IwDk_mupsmTDjLI5HVROcx1FZWy7hW8lyP7cJf6hUjvPhEQwXFmyzngqLzUrhCnLDeIEbkQkoXpDEgLX4gGMmBzcDv8MnRAOVvRbW4eOncfOZ-yDXD2CWd8Iv9_kgjoRyYC7avRJWW4wfHuGA0g6SO9zzhxNSPD0xA-Smlk5UegEmChOmzVl4ZBiwdQXGgrvCg6iiL7hGLu4vhYQWvPXgaRnA09SDp1UD_iVeM_wq8oJMWSqBTI221sN9R3L_wqNAiJR7iJSvIW5QOEdgoKzQSpCSqTo1YmQMsrpMU5Cyf_wJcKcNk6SVaWTAK-A0A_6L3stl9DL3wP9m2rk2tpdpFmng0_1cy_zsXbl2zdwq00Z2CpI5WtVSZnqhNsVb-cKtXowMsQXmIKNGL1b5v3XpkAssyYTZRr8RAg_ZjvA3YQeXmjnD0BAcOTMlSVaq7GJxeBCvvntkEijYFi1lpty4Q51MumJlCt1MyptgL4-a8K48moB0xP6umeucyumQtvH-NUYndDQA3FD3GnJy8dgaeQf5x209j-PDo_2KKSGnsAbXQT2tjSQzyGo30mzy6DmCHAI-NqtdQ-2kyKxiaFq9ahOivSQJ8Z2dXaFrmYEJ7ZwvPN4m2dgE3GrhbIu530acySdUmlwarRyTYnf6vOaFJ-_f_9x7gBQt0W4VJCz94JugWz_wShOw7V6NAcS93z1ykgFzIDNUZVtNWm7irRJ1uncGa1W2qAxQSDQ22EboN_rqVoeDgQw5ecdighfK79Rl0fGPicEMF6xrIGkb7jlIO7Cz0AqO5F_p3I-Hi-0-Lyg8BKtAfPinWwCaqsXZgyAZZl460Av-fwqhh3IL3bRPngHVigrF5fqNtkepYGXZe4UdCxWjK6ABYU-QpLYF8e2hV2V8Wmg8ca-C8dcKHa9CuLT7RrTBQZuMjY5Ec_4eeRc4thecM26YEuM7-raNWymw9m1nGgfa7Ezn-PkDop31-TMTAAA',
  },
  {
    'name': 'Ivan A/B',
    'desc': '2 giorni · upper / lower',
    'payload':
        'GYM1:H4sIAApl5WkC_82VUWvbMBDHv4rQsw1Nuo2tb03WjUG6GZq3EcJZvsXHZElIctqs7LvvZJs2c9Y-ZsYgzJ18-p3811-PUmlCE79Cg_JKftmDkZn0to1kOPD9UVZwGJLXnMEH9IoChi5n-kQBRoEoCAzwlAh-h_EOI895w7XQhRWFyB_M5tnsInufvduksLJ79Ic1pRIfLjJJJqK_GeoX0AaOz-acMDZiseZ1ZP--7IixD4TWoQ8YPzOzk1c8fUc_PpHGga1Eo-rceQxB_s6ekVH9FB95GAFf_gv4jLiOkbZV4jqCXUEUt6Dq9Eumhash5q7VurL35q_t5RgexAJCsJOTRECIWOUKSo25t_fH4MvWa6GsEQvSrGpCP7UtL8GXqHWumPSE_BZ85KSdGHMNTYN-QN4k6GdXWbzkKivciaI7t6828zbr-jmn6HF3aiiJ9uYhoglkzYh4frr9Z8bFJ7IRclLN1DyFecfivqttqyv0vSCSGSY3hImRh4ZinTe9U-dhYD7VyrX-xQ4k2NbRg6aJdVG1Tdk5jO75cg9c_ph_7UmRo0gCSCxhP7UOvHXI11Kox9fSN169RqhE6gDdiwf2fzdgB85t7Di3R8d3w88fY9uharUJAAA',
  },
  {
    'name': 'Angela 3 Day',
    'desc': '3 giorni · split personalizzata',
    'payload':
        'GYM1:H4sIAApl5WkC_82Wb2_aMBDGv0qU11gCtkms7ygr2ws6ocFeTVXlOAc54diZ_7RlVb_7ziR0WdKiVZpClAghX-z8zr7nyT3GQiIo95XnEF_EU7UFyeNBbLR3qGjox2Oc8n0VXnqbURAewAi0YA9hVcW4EjxaIldhvuNmC24Fjp55T8tBYRdoHU2YDA7XTRgU-g7Mfo1hgY_DQYzKgbmqVl9yb2l8NKaA0g6Wa3pLXP6fHaChHLC-AGPBfSboIr6gx7e4maOEiiwBJTJWGLA2fhr8AfZSwj665NbqnhFb4A5SJngigRl9X8f-pnOuaJejT8BTiRvXYH_XZu-Q3FR0LD3S1dC_YBGtM-Ntv5gzLG5diVWDXRsUWKDDiGM043d4skZGwwHdXe91AawgSab6XtXR5yZUfLQ8VHzfqFOfJwlIyeyOBMgE7XsGJn66CQnUrUbKV62GprDvxenUJoPj3WFy4TQYReo2A2JHWhW7nnlMQUi3aeBqKHSapF44bU5qtKyc0bBjmfIj29td5UzEbWOZeSMjoVV0zZVPDEZTSS9X3GF_tSqIuZXDNTeOgrp32BnPczAVdMNXFrB9zVZWPz13h5O5REndDIKBvjUGAbF-EJTOiz5_3i-qhG273wqoVw8OlEWt_kGqXQPDM1sDOhR7g3fc5O0atinIVaa9TMGUxUDSFCLDVid-3qqwObqM5TyQAbMVcbtQpvIXtb_R3GjluMSelcqzJ24CHzOcFn-BfkE_pk3_4W_6cWmOb0th8t9SkCXkMYkbun4D0U-glBEOAAA',
  },
  {
    'name': 'Elisa PPL',
    'desc': '3 giorni · pull / push / legs',
    'payload':
        'GYM1:H4sIAApl5WkC_9WWwW7bMAyGX0Xw2QKabgO23lY33Q7dFjS5DUGgyExMTJY8Sm6aFX33UbFbGE2Q9ZRqsA-2RMuf6Z8_9ZBpg2DDd1VDdpGNDXqV5Rm5NqDlkZ8PWam2_eykNUbwLQfAPZBGD34XYrv5b0pX_JS4dRsOCYrWEKYQOOY9LwmNv0Ef-IGP-e6Yx0Ht7oC2M4wLfDrLM7QBaNyvPlGt5_HROU9YF2Ay47dk3XWx44ZuwLcNkIfwhcGb7ILD17i6RgM9mQcVoJTkNrLuILPH_Jn7RgXRs7_gfrfPfUJqo4JsOOel29ghb9GSEcqIQt05cam8d0lha7U0IDVDDqFvXa0sKiuuQJUGV-GfEhmd8XlCbuoJZflEONQIrEXMe2LCNrDuMz2PsMNa9dWxWi0q8EFMCLyP2o_iV2mpKALKJgIeqtmCnEahnWV62y4Jk4Iv23q5BGPkymyH1D_45RWrS8wINTRifB_AenQ2KXrXUy7CjnIBz5SDT7kmsLrqFJRm7v0v9k6piSsBaIg-rVxrSqCU5e9rDNWT8KXvibt6GH7LZ_OHW5vgFgakDB61p9GHfHQebfVNfofpECUpXn7Pr6K_HrGrOH1Iain4794_mf5ueUcRvekSjbIagdLaWPgI-LK7vc6Ldk35tH055vigBX3FRswqru-QmCoqbBahA_u_thDzx79h3fVZEQwAAA',
  },
  {
    'name': 'Gaetano PPL',
    'desc': '3 giorni · pull / push / legs',
    'payload':
        'GYM1:H4sIAApl5WkC_82Wb2-bMBDGvwry6zCl3R9tfbdmbTUp2dCSd1UUHeYKVo3NbNOUVf3uOwONUkqjvAooURTZ5vy788NzfmJcClTuF-TILtgNoAOl2YQZXTqhaOz2iSVQtfNRKSVNxjqpIjDO0jSLDXAugK0nLC8tl_gzh9QvLmjxh0Kl9AA-ouHCoq3jqSbYAnhGWwR_9JaWODApuiX6oJ9pfyzsXFhHD3yZfK0_Z9O1H-f6AU21Ej7Gt-mECeXQXLUbRFBaGj87pwmlHUYr2og1_2d1ptgM2LJAY9HdUKIFu6Dlqbi7FhJbOIvgMAmN3oZ5w8meJzt0XwesgkuwVnfYP_WwD0HOIZbo-fe55-CCtuwHsc-mk5fvCckluNCLJtFbtU89K40MuFbBpZCguECDYyt6DCZGKUNOqG_QQQYzeNBHyGWYujdS6UVf0FtOeXWpP_ZSnxA5gzxH0zKvPfW-Sdmsa1K2AHpj-zzKZoc8amY0F7X2FqDK2IixCS8p87hW3p2sXp1eDQ7CK0-M8V2vhEpbk-qgR8jvgx_0c1B0dU84IXBBQJvEU-2hLjNdygRNEBm01lur91YYXUvIhcte-lhoW-iw8ND76XyX_6h3BNQl0IA8RjanPYOd2GVDGBqg8MdnMLhtvZdAx8HmmNqug6WQxz0GVg8fcjCK1ahzbKKUmL5V4PJvSVeUg71-8EO0nvHVrYpKfPXoUFmhVYf2vGtaJ64w7rg6wL69j8pgPW33DrIygotCuOM62QAiNrrA0F8iunfW37R7hpAEPgUs3tXHGHqxblk3rmbd9Grm2qDiWa-VDKubnafa-9LfwA2dBhrvqevn_68FreTfDgAA',
  },
  {
    'name': 'Valentina 4/4',
    'desc': '4 giorni · split completa',
    'payload':
        'GYM1:H4sIAApl5WkC_82Y0U7bMBSGX8XKzW6SDWiZgDsosE2CrYJuu5gQOnFOU6uOndkO0CHeZ--xF9txUlhpSmGlrSJFVZs48Xdi-_9_9zbgUqBynyHDYC_4BpJ-CAVBGBhd0Dc6--M2SGA0bvFdmyFdYJvv2tQm1smoC8ZZanURBllhucRPGaS-aV5I-TZXKbXDGzRcWLTl01T1qBNw7BT4wHcSBg5Miu4c_bNa1Dvm9kRYRzdsboQ74fsLf47rKzSjnvD3726EgVAOzdH44V0oLJ3f3KILSjvs9qiToPreKavE6oQtcjQW3QcqMQ_2qHkq-seCSq_AJLjIwyf6WgV34QPwGWbgtEHGtWIHQoLiAk3D4GMwMUoZxXRL5HuMjL6erKJLleGIHYC1ulnoFsFhEnGIJU5TP3r3p6CK2IgV4p9TR2_-_GaFBSaBXRVyiGqRmpIii8vxmKqnZwQXuXCCgWAduBLNGgqjc6Q1YAfTa-AL9T5ASJgvAHN2dONQWaFVs_j1GPPSlZiX-IA5UcuxQcUHrGvQ2in8rRr-gvBLmDl2SCs24oZGA80kf8cUxD__xW-H5VGjb72IvsVuWAY3i-DzCu7uwgPX_WPref_4WUByv0rm-cg5NXTzNbldn41rljbPODl2J5jOnHhTpFshwb5i-i1kf5hGeYk2xdvQte55Z67vjyJn-3FScDKOZiEPRH4J92QTxPv9vlbJs15QHmvEfZAiWShampMSBLLPzqBcknMn8k6pQzuzpGh13JzoIuPpHkWJwloBivWuPdtC6rm7avU0FWPkSsanRLT1khBuB_PEs4t8yA7po2mKmRPTZeLBHjme5mtITF996qMESJ2kcmwn_y9LI6HScZjty9GjCE4uBaxLAwwNLyL2CanuBvvyF0V1dmy0ciBXqldLCFB9j1nXgXERtA1FUy9i-wkjXqsV_xPeCrJexMwMWNfe8bEgentVKbD9vIClsnA4N_95m-8NSDFd80zeVVyT7qMzUN5-Dml7IkXfNW3jV-FFyT3eVAjsFEY2L_9xT7Vg9Ft3mnoq_Pk3y0B6b9Mz_55ZqicvxR4qd5t--WUhp7SgSbl003LFALIMTZ35BXvp14noUvbSF3d_AeQpIbSyFQAA',
  },
  {
    'name': 'Andrea 4/4',
    'desc': '4 giorni · split completa',
    'payload':
        'GYM1:H4sIAApl5WkC_9WXX0_bMBDAv4qV50RraZEYb6WDDQmmCvo2VdPFuTbWHDuzHWiH-O47JwGytupQ2cBIfajs2P7d_7u7iEuByn2FAqPjaKQygxDFkdGVE4qWvt1FGaza7f6HIe2lOltNwDhLu7M4KirLJZ4XsKBPVCVlHOESDRcWbX1eNYcvged0JbvSt3SJA7NAd43-lgG9h6W9ENbRgf5B3O_FRzO_yPUNmtVU-As-9uJIKIfmtL19ApWl9f4BbSjtcDKlV6Lm_7iWCpsFW5VoLLrPJFUZHdPnCzE_ExJbMovgMEuMvk2KBjK6jx-5L8Cxlj0wbgkuKUnhmb5VXeIrLMBpg4xrxU6EBMUFmtDoUzApSpmkdCTxL3oDvG_FT43gohROMBBsDDciMG6jSyRwm6-DnxlUPGcTg9YGxpxVRVr7if1BGk-4IXw0XfhxZeRuVz_YlOENHJ0TZ3Q_8-RPKfXgJSn1-mdFMbJT9OGG6LUFX1UB1mN2LfZFlGyakyXdX2l7r-1vuSi_u4atm1J1AUqAYp8QMinmAYKbFjHJHhDXND5Ks4pTXQgswL3C4QGtG9Yg5-wKap_fqeyj2P8OybNfkZoTXWI83R_MpqI8ulvBhzXr4Z6sA7ZkBSz3Qm7g1jPQ4CUZaGw0F3UGugRVpUY8Iy6O3qZ-zOWqa6oJ5UtgEwoYCK0x8rU4Keta3PWtHK1rSrRvi3xfFBo594gN-bZO-jrXlczQhC2ELYTLH_AT2zJv2mMkf9HYwKhLRQNShFcQHj1fNoib6aqJgXNFM6ACB7tFaPPW_qlruH_qEjUiJp2Z4SlE1vLZ8D93VIOtln3rduqdFfcLXLDTpUNlhVahTXe4SPCRbQ3aDxsB8jazxZaZqC3LbCTpaQpyEep4t1UCkH6M1uwErNWhFTtIJW7HvqTEQzLpoMbQHIqC6tgG8DNa1t6Lctw_aVln978BapFsfKsUAAA',
  },
];

List<Map<String, dynamic>> get kAllWorkoutTemplates => [
  ...kCuratedWorkoutTemplates,
  ...kWorkoutTemplates,
];

String _limitToOneEmoji(String s) {
  final RegExp emojiRe = RegExp(
    r'[\u{1F300}-\u{1F9FF}]|[\u{2600}-\u{27BF}]|[\u{FE00}-\u{FE0F}]',
    unicode: true,
  );
  final matches = emojiRe.allMatches(s).toList();
  if (matches.length <= 1) return s;
  String result = s;
  for (int i = matches.length - 1; i >= 1; i--) {
    result = result.replaceRange(matches[i].start, matches[i].end, '');
  }
  return result.trim();
}

class Client {
  String id, name;
  List<WorkoutDay> routine;
  /// Log dell'atleta (.gymlog): salvati a parte, chiave `logs_<id>`
  /// (vedi saveClientLogs / loadClientLogs), non dentro 'clients_data'.
  List<Map<String, dynamic>> performanceLogs;

  Client({
    required this.id,
    required this.name,
    required this.routine,
    List<Map<String, dynamic>>? logs,
  }) : performanceLogs = logs ?? [];

  // performanceLogs resta fuori da 'clients_data' (formato invariato)
  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'routine': routine.map((e) => e.toJson()).toList(),
  };

  factory Client.fromJson(Map<String, dynamic> json) => Client(
    id: json['id'],
    name: json['name'],
    routine: (json['routine'] as List)
        .map((e) => WorkoutDay.fromJson(e))
        .toList(),
    logs: [], // i log si caricano a parte con loadClientLogs
  );
}

// ─── PERSISTENZA LOG PER ATLETA ──────────────────────────────────────────────
String clientLogsKey(String clientId) => 'logs_$clientId';

List<Map<String, dynamic>> loadClientLogs(
  SharedPreferences prefs,
  String clientId,
) {
  final raw = prefs.getString(clientLogsKey(clientId));
  if (raw == null || raw.isEmpty) return [];
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! List) return [];
    return [
      for (final e in decoded)
        if (e is Map) Map<String, dynamic>.from(e),
    ];
  } catch (e) {
    debugPrint('Log atleta $clientId illeggibili: $e');
    return [];
  }
}

Future<void> saveClientLogs(Client c) async {
  try {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(clientLogsKey(c.id), jsonEncode(c.performanceLogs));
  } catch (e) {
    debugPrint('Salvataggio log di ${c.name} fallito: $e');
  }
}

Future<void> deleteClientLogs(String clientId) async {
  final prefs = await SharedPreferences.getInstance();
  await prefs.remove(clientLogsKey(clientId));
}

class PTDashboard extends StatefulWidget {
  const PTDashboard({super.key});

  @override
  State<PTDashboard> createState() => _PTDashboardState();
}

class _PTDashboardState extends State<PTDashboard> with WidgetsBindingObserver {
  // 1. Aggiunto Observer
  List<Client> clients = [];
  late AppLinks _appLinks;
  StreamSubscription<Uri>? _linkSubscription;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(
      this,
    ); // 2. Registra l'ascolto per il "resume"
    _loadData().then((_) => _syncPull());
    _initDeepLinks();
    _checkClipboardForLog(); // 3. Controllo immediato all'avvio
    // ponytail: polling ogni minuto solo ad app aperta; con ETag la risposta 304 non consuma quota GitHub
    _syncTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) _syncPull();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this); // Rimuove l'ascolto
    _linkSubscription?.cancel();
    _syncTimer?.cancel();
    _planTimer?.cancel();
    super.dispose();
  }

  Timer? _syncTimer;
  Map<String, DateTime> _syncSeen = {};
  bool _syncBusy = false;

  /// Log dei clienti collegati in tempo reale (GymApp li invia dopo ogni allenamento).
  Future<String?> _syncPull() async {
    if (_syncBusy) return null;
    _syncBusy = true;
    try {
      final got = await syncPull();
      for (final c in clients) {
        final logs = got[syncIdFor(c.id)];
        if (logs == null) continue;
        c.performanceLogs = logs;
        await saveClientLogs(c);
      }
      final seen = await syncLastSeen();
      if (!mounted) return null;
      setState(() => _syncSeen = seen);
      if (got.isNotEmpty) syncTick.value++;
      await _syncPushPlans();
      return null;
    } catch (e) {
      return '$e';
    } finally {
      _syncBusy = false;
    }
  }

  Timer? _planTimer;

  /// Schede modificate dei clienti collegati: inviate a GymApp (confronto con l'ultima inviata).
  Future<void> _syncPushPlans() async {
    final p = await SharedPreferences.getInstance();
    final sent = Map<String, dynamic>.from(jsonDecode(p.getString('sync_plan_sent') ?? '{}'));
    for (final c in List.of(clients)) {
      final id = syncIdFor(c.id);
      if (!_syncSeen.containsKey(id)) continue; // non collegato
      final routine = jsonEncode(c.routine.map((e) => e.toJson()).toList());
      if (sent[id] == routine) continue;
      try {
        if (await syncPushPlan(id, {'clientName': c.name, 'routine': jsonDecode(routine)})) sent[id] = routine;
      } catch (_) {
        // offline: riprova alla prossima lettura (ogni minuto)
      }
    }
    await p.setString('sync_plan_sent', jsonEncode(sent));
  }

  static String _fa(DateTime t) {
    final d = DateTime.now().difference(t);
    if (d.inMinutes < 2) return 'adesso';
    if (d.inHours < 1) return '${d.inMinutes} min fa';
    if (d.inDays < 1) return '${d.inHours} h fa';
    return d.inDays == 1 ? 'ieri' : '${d.inDays} giorni fa';
  }

  Future<void> _syncSettings() async {
    final p = await SharedPreferences.getInstance();
    final repo = TextEditingController(text: p.getString('sync_repo') ?? kSyncDefaultRepo);
    final token = TextEditingController(text: p.getString('sync_token') ?? '');
    if (!mounted) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text("Tempo reale con GymApp"),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                "Con il token impostato, le schede che condividi portano il collegamento: "
                "il cliente che accetta in GymApp ti invia i progressi dopo ogni allenamento "
                "e li vedi qui senza che ti mandi file.\n\n"
                "1. Tocca «Crea token su GitHub»: nome, permesso e scadenza sono già compilati.\n"
                "2. In «Repository access» scegli «Only select repositories» → ${repo.text.split('/').last}.\n"
                "3. «Generate token», copialo, torna qui e tocca «Incolla».\n\n"
                "Il token viaggia dentro la scheda: non pubblicarla mai sulla pagina del Logbook.",
                style: const TextStyle(fontSize: 13, color: Colors.white70),
              ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                icon: const Icon(Icons.open_in_new_rounded, size: 18),
                label: const Text("Crea token su GitHub"),
                // repo non precompilabile via URL (docs GitHub): si sceglie a mano, passo 2
                onPressed: () => launchUrl(
                  Uri.parse('https://github.com/settings/personal-access-tokens/new'
                      '?name=GymCoach%20tempo%20reale&description=Schede%20e%20progressi%20con%20GymApp'
                      '&expires_in=none&contents=write'),
                  mode: LaunchMode.externalApplication,
                ),
              ),
              const SizedBox(height: 16),
              const Text("Repo GitHub privato", style: TextStyle(fontSize: 12, color: Colors.white54)),
              TextField(controller: repo),
              const SizedBox(height: 12),
              const Text("Token", style: TextStyle(fontSize: 12, color: Colors.white54)),
              TextField(
                controller: token,
                obscureText: true,
                decoration: InputDecoration(
                  suffixIcon: IconButton(
                    tooltip: 'Incolla',
                    icon: const Icon(Icons.content_paste_rounded),
                    onPressed: () async {
                      final t = (await Clipboard.getData(Clipboard.kTextPlain))?.text?.trim();
                      if (t != null && t.isNotEmpty) token.text = t;
                    },
                  ),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text("ANNULLA")),
          ElevatedButton(onPressed: () => Navigator.pop(c, true), child: const Text("SALVA")),
        ],
      ),
    );
    if (ok != true) return;
    await syncConfigSave(repo.text, token.text);
    final err = token.text.trim().isEmpty ? null : await _syncPull();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(token.text.trim().isEmpty
          ? "Tempo reale disattivato"
          : err == null
              ? "Collegato. Ricondividi la scheda ai clienti per attivarlo."
              : "Errore: $err"),
      backgroundColor: err == null ? Colors.green : Colors.red,
    ));
  }

  /// Backup di tutti gli atleti con schede e progressi (il token non ci va).
  Future<void> _esportaBackup() async {
    final data = jsonEncode({
      'tipo': 'BACKUP_GYMCOACH',
      'creato': DateTime.now().toIso8601String(),
      'clienti': [for (final c in clients) {...c.toJson(), 'logs': c.performanceLogs}],
    });
    final d = DateTime.now();
    final name = 'gymcoach_backup_${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}.json';
    final bytes = Uint8List.fromList(utf8.encode(data));
    try {
      if (!kIsWeb && (Platform.isAndroid || Platform.isIOS)) {
        final file = File('${(await getTemporaryDirectory()).path}/$name');
        await file.writeAsBytes(bytes, flush: true);
        await _gymFileChannel.invokeMethod('shareFile', {'path': file.path, 'name': name});
      } else {
        await FilePicker.platform.saveFile(fileName: name, bytes: bytes);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text("Backup non riuscito: $e")));
      }
    }
  }

  Future<void> _ripristinaBackup() async {
    final res = await FilePicker.platform.pickFiles(withData: true);
    if (res == null || res.files.isEmpty) return;
    final f = res.files.single;
    final List<Client> nuovi;
    try {
      final text = f.bytes != null
          ? utf8.decode(f.bytes!, allowMalformed: true)
          : await File(f.path!).readAsString();
      final m = jsonDecode(text.replaceFirst('\uFEFF', '')) as Map;
      if (m['tipo'] != 'BACKUP_GYMCOACH') throw const FormatException();
      nuovi = [
        for (final j in m['clienti'] as List)
          Client.fromJson(Map<String, dynamic>.from(j as Map))
            ..performanceLogs = [
              for (final l in (j['logs'] as List? ?? const [])) Map<String, dynamic>.from(l as Map),
            ],
      ];
    } catch (_) {
      _mostraErroreImportazione("Il file non è un backup di GymCoach.");
      return;
    }
    if (!mounted) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text("Ripristina backup"),
        content: Text(
          "I ${clients.length} atleti attuali vengono sostituiti dai ${nuovi.length} del backup, con schede e progressi.",
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text("ANNULLA")),
          ElevatedButton(onPressed: () => Navigator.pop(c, true), child: const Text("RIPRISTINA")),
        ],
      ),
    );
    if (ok != true) return;
    setState(() => clients = nuovi);
    await _saveData();
    for (final c in nuovi) {
      await saveClientLogs(c);
    }
  }

  // QUESTO FA SCATTARE L'INCOLLA QUANDO TORNI NELL'APP (da WhatsApp ad esempio)
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _checkClipboardForLog();
      _syncPull();
    }
  }

  // --- LOGICA IDENTICA AL CLIENTE ---
  Future<void> _checkClipboardForLog() async {
    try {
      ClipboardData? data = await Clipboard.getData(Clipboard.kTextPlain);
      if (data != null && data.text != null) {
        String text = data.text!.trim();
        if (text.startsWith("TIPO:PROGRESSI_GYM")) {
          // Puliamo la clipboard subito per evitare loop
          await Clipboard.setData(const ClipboardData(text: ""));

          final (logs, clientName) = _validaEParseLogs(text);
          if (mounted) _autoAssegnaOChiedi(logs, clientName);
        }
      }
    } catch (e) {
      debugPrint("Errore clipboard: $e");
    }
  }

  // ─── VALIDAZIONE JSON LOG ─────────────────────────────────────────────────

  /// Valida e parsa un file/testo progressi (.gymlog). Lancia un'eccezione con
  /// messaggio chiaro. Restituisce (logs, clientName).
  (List<Map<String, dynamic>>, String?) _validaEParseLogs(String input) {
    input = input.trim();
    if (input.isEmpty) throw "Il testo è vuoto.";

    // Tipo sbagliato?
    if (input.startsWith("TIPO:SCHEDA_GYM")) {
      throw "Questo è un file scheda (.workout) per l'atleta, non un file progressi.\n\nL'atleta deve usare 'Invia progressi' nell'app Gym Logbook e inviarti il file .gymlog.";
    }

    // Rimuovi header
    if (input.startsWith("TIPO:PROGRESSI_GYM")) {
      input = input.substring(input.indexOf('\n') + 1).trim();
    }
    if (input.isEmpty) throw "Il file è vuoto dopo l'intestazione.";

    // Parsa JSON
    dynamic decoded;
    try {
      decoded = jsonDecode(input);
    } catch (_) {
      throw "Il testo non è un JSON valido.\n\nAssicurati di copiare l'intero contenuto senza modifiche.";
    }

    List<Map<String, dynamic>> logs;
    String? clientName;

    if (decoded is List) {
      if (decoded.isEmpty) throw "Nessuna sessione trovata nel file.";
      logs = decoded.map((e) => Map<String, dynamic>.from(e as Map)).toList();
    } else if (decoded is Map) {
      if (decoded.containsKey('logs')) {
        final raw = decoded['logs'];
        if (raw is! List || raw.isEmpty)
          throw "Nessuna sessione trovata nel file.";
        clientName = decoded['clientName'] as String?;
        logs = raw.map((e) => Map<String, dynamic>.from(e as Map)).toList();
      } else if (decoded.containsKey('routine')) {
        throw "Questo sembra una scheda allenamento (.workout), non un file progressi.\n\nL'atleta deve inviarti un file .gymlog tramite 'Invia progressi'.";
      } else {
        throw "Struttura JSON non riconosciuta.\nManca la chiave 'logs' o l'elenco sessioni.";
      }
    } else {
      throw "Formato non riconosciuto. Atteso un array o oggetto JSON.";
    }

    return (logs, clientName);
  }

  /// Mostra un dialog di errore con messaggio dettagliato.
  void _mostraErroreImportazione(String messaggio) {
    if (!mounted) return;
    showDialog(
      context: context,
      builder: (c) => AlertDialog(
        backgroundColor: const Color(0xFF1C1C1E),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Row(
          children: [
            Icon(Icons.error_outline, color: Colors.red, size: 22),
            SizedBox(width: 8),
            Text(
              "Importazione fallita",
              style: TextStyle(color: Colors.white, fontSize: 16),
            ),
          ],
        ),
        content: Text(
          messaggio,
          style: const TextStyle(
            color: Colors.white70,
            fontSize: 14,
            height: 1.5,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text(
              "OK",
              style: TextStyle(
                color: Colors.amber,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ─────────────────────────────────────────────────────────────────────────

  void _initDeepLinks() async {
    _appLinks = AppLinks();
    _linkSubscription = _appLinks.uriLinkStream.listen(
      (uri) => _gestisciFileInEntrata(uri),
    );

    // CORRETTO: getInitialLink() risolve l'errore "undefined"
    final initialUri = await _appLinks.getInitialLink();
    if (initialUri != null) _gestisciFileInEntrata(initialUri);
  }

  void _gestisciFileInEntrata(Uri uri) async {
    try {
      String content;
      if (uri.scheme == 'content') {
        final bytes = await _gymFileChannel.invokeMethod<List<int>>(
          'readBytes',
          uri.toString(),
        );
        content = utf8.decode(bytes!);
      } else {
        content = await File(uri.toFilePath()).readAsString();
      }

      if (content.replaceFirst('﻿', '').trimLeft().startsWith('TIPO:SCHEDA_GYM')) {
        _importaSchedaDaTesto(content);
        return;
      }
      final (logs, clientName) = _validaEParseLogs(content);
      _autoAssegnaOChiedi(logs, clientName);
    } catch (e) {
      debugPrint("Errore file in entrata: $e");
      if (mounted) _mostraErroreImportazione(e.toString());
    }
  }

  // POPUP PER ASSEGNARE I DATI ALL'ATLETA GIUSTO
  /// Auto-assegna i log all'atleta con nome corrispondente.
  /// Se il nome non matcha nessun cliente, mostra il dialog manuale.
  void _autoAssegnaOChiedi(
    List<Map<String, dynamic>> logs,
    String? clientName,
  ) {
    if (clientName != null && clientName.trim().isNotEmpty) {
      final match = clients.where(
        (c) => c.name.trim().toLowerCase() == clientName.trim().toLowerCase(),
      );
      if (match.isNotEmpty) {
        final atleta = match.first;
        setState(() => atleta.performanceLogs = logs);
        _saveData();
        saveClientLogs(atleta);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text("Progressi di ${atleta.name} aggiornati!"),
              backgroundColor: Colors.green,
            ),
          );
        }
        return;
      }
    }
    // Fallback: nessun match → dialog manuale
    _mostraDialogoAssociazione(logs, suggestedName: clientName);
  }

  void _mostraDialogoAssociazione(
    List<Map<String, dynamic>> logs, {
    String? suggestedName,
  }) {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (c) => AlertDialog(
        backgroundColor: const Color(0xFF1C1C1E),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              "Assegna progressi",
              style: TextStyle(color: Colors.amber),
            ),
            if (suggestedName != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  "Atleta nel file: $suggestedName",
                  overflow: TextOverflow.ellipsis,
                  maxLines: 1,
                  style: const TextStyle(color: Colors.white54, fontSize: 12),
                ),
              ),
          ],
        ),
        content: const Text("A quale atleta vuoi assegnare questi dati?"),
        actions: [
          ...clients.map(
            (atleta) => TextButton(
              onPressed: () {
                setState(() => atleta.performanceLogs = logs);
                _saveData();
                saveClientLogs(atleta);
                Navigator.pop(c);
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text("Dati di ${atleta.name} aggiornati!")),
                );
              },
              child: Text(atleta.name.toUpperCase()),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text("ANNULLA", style: TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );
  }

  // ─── IMPORT SCHEDA (.workout) ────────────────────────────────────────────

  static String _normName(String s) =>
      s.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

  /// Carica un file .workout: crea l'atleta se non esiste, altrimenti chiede
  /// se sostituirgli la scheda (gli altri dati dell'atleta restano).
  Future<void> _importaSchedaWorkout() async {
    final res = await FilePicker.platform.pickFiles(withData: true);
    if (res == null || res.files.isEmpty) return;
    final f = res.files.single;
    final text = f.bytes != null
        ? utf8.decode(f.bytes!, allowMalformed: true)
        : (!kIsWeb && f.path != null ? await File(f.path!).readAsString() : '');
    await _importaSchedaDaTesto(text);
  }

  /// Usato anche da "Apri con" (file .workout in entrata).
  Future<void> _importaSchedaDaTesto(String text) async {
    final List<WorkoutDay> routine;
    String? nome;
    try {
      final (days, fileName) = parseSchedaFile(text);
      routine = [for (final d in days) workoutDayFromTemplate(d as Map)];
      nome = fileName;
    } catch (e) {
      debugPrint('Import scheda: $e');
      _mostraErroreImportazione(
        "Il file selezionato non è una scheda valida.\n\n"
        "Seleziona un file .workout (creato con GymCoach).",
      );
      return;
    }
    if (!mounted) return;
    nome ??= await _chiediNomeAtleta();
    if (nome == null || nome.trim().isEmpty || !mounted) return;
    final key = _normName(nome);
    final esistente = clients.where((c) => _normName(c.name) == key).firstOrNull;

    void fatto(String msg) {
      _saveData();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(msg), backgroundColor: Colors.green),
      );
    }

    if (esistente == null) {
      final n = nome.trim();
      setState(
        () => clients.add(
          Client(id: DateTime.now().toString(), name: n, routine: routine),
        ),
      );
      fatto("Atleta $n creato con ${routine.length} sessioni");
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text("${esistente.name} esiste già"),
        content: Text(
          "Sostituire la sua scheda con quella del file (${routine.length} sessioni)? "
          "Progressi e nome restano invariati.",
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text("ANNULLA"),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text("SOSTITUISCI"),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => esistente.routine = routine);
    fatto("Scheda di ${esistente.name} sostituita");
  }

  Future<String?> _chiediNomeAtleta() {
    final ctrl = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text("Nome atleta"),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(
            hintText: "Il file non contiene il nome",
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text("ANNULLA"),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(c, ctrl.text.trim()),
            child: const Text("IMPORTA"),
          ),
        ],
      ),
    );
  }

  // --- MANTIENI I TUOI METODI DI CARICAMENTO SOTTO ---
  Future<void> _loadData() async {
    final prefs = await SharedPreferences.getInstance();
    final String? data = prefs.getString('clients_data');
    if (data != null) {
      final loaded = (jsonDecode(data) as List)
          .map((e) => Client.fromJson(e))
          .toList();
      for (final c in loaded) {
        c.performanceLogs = loadClientLogs(prefs, c.id);
        // schede fatte coi vecchi numeri 1-5: niente gruppi orfani o spezzati
        for (final d in c.routine) {
          sistemaSuperserie(d.exercises);
        }
      }
      setState(() => clients = loaded);
      _copiaEsterna();
    }
  }

  Future<void> _saveData() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      'clients_data',
      jsonEncode(clients.map((e) => e.toJson()).toList()),
    );
    // ponytail: 5 s di quiete, così una sessione di modifiche fa un solo commit per cliente
    _planTimer?.cancel();
    _planTimer = Timer(const Duration(seconds: 5), _syncPushPlans);
    _copiaEsterna();
  }

  /// Copia delle schede in Android/data/com.example.app_pt/files: le altre app non la vedono, adb sì.
  // ponytail: serve per leggere le schede dal PC senza toccare il telefono; si cancella con l'app
  Future<void> _copiaEsterna() async {
    if (kIsWeb || !Platform.isAndroid) return;
    try {
      final dir = await getExternalStorageDirectory();
      if (dir != null) {
        await File('${dir.path}/clients_data.json').writeAsString(jsonEncode(clients.map((e) => e.toJson()).toList()));
      }
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text("COACH DASHBOARD"),
        actions: [
          IconButton(
            icon: const Icon(Icons.upload_file),
            tooltip: "Importa scheda (.workout)",
            onPressed: _importaSchedaWorkout,
          ),
          PopupMenuButton<int>(
            onSelected: (v) => [_syncSettings, _esportaBackup, _ripristinaBackup][v](),
            itemBuilder: (_) => const [
              PopupMenuItem(value: 0, child: ListTile(leading: Icon(Icons.sync_rounded), title: Text("Tempo reale con GymApp"))),
              PopupMenuItem(value: 1, child: ListTile(leading: Icon(Icons.save_alt_rounded), title: Text("Esporta backup"))),
              PopupMenuItem(value: 2, child: ListTile(leading: Icon(Icons.restore_rounded), title: Text("Ripristina backup"))),
            ],
          ),
        ],
      ),
      body: clients.isEmpty
          ? const Center(
              child: Text(
                "Nessun atleta.\nTocca + per aggiungerne uno\no importa un file .workout dall'icona in alto.",
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.white38),
              ),
            )
          : Column(children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 4, 4),
                child: Row(children: [
                  Expanded(
                    child: TextField(
                      controller: _cercaCtrl,
                      onChanged: (_) => setState(() {}),
                      decoration: InputDecoration(
                        isDense: true,
                        hintText: 'Cerca tra ${clients.length} atleti',
                        prefixIcon: const Icon(Icons.search_rounded),
                        suffixIcon: _cercaCtrl.text.isEmpty
                            ? null
                            : IconButton(
                                icon: const Icon(Icons.close_rounded),
                                onPressed: () => setState(_cercaCtrl.clear),
                              ),
                        filled: true,
                        fillColor: Colors.white.withAlpha(12),
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: _perRecenti ? 'Ordine: ultimo allenamento' : 'Ordine: alfabetico',
                    icon: Icon(_perRecenti ? Icons.history_rounded : Icons.sort_by_alpha_rounded),
                    onPressed: () => setState(() => _perRecenti = !_perRecenti),
                  ),
                ]),
              ),
              Expanded(child: _listaAtleti()),
            ]),
      floatingActionButton: FloatingActionButton(
        onPressed: _addClient,
        child: const Icon(Icons.person_add),
      ),
    );
  }

  final _cercaCtrl = TextEditingController();
  bool _perRecenti = false;

  /// Ultimo allenamento registrato (dai progressi), null se nessuno.
  static DateTime? _ultimoAllenamento(Client c) {
    DateTime? m;
    for (final l in c.performanceLogs) {
      final d = _logDate(l['date']);
      if (d != null && (m == null || d.isAfter(m))) m = d;
    }
    return m;
  }

  static String _giorniFa(DateTime d) {
    final n = DateUtils.dateOnly(DateTime.now()).difference(DateUtils.dateOnly(d)).inDays;
    return n <= 0 ? 'oggi' : (n == 1 ? 'ieri' : '$n giorni fa');
  }

  Widget _listaAtleti() {
    final q = _normName(_cercaCtrl.text);
    final ultimo = {for (final c in clients) c: _ultimoAllenamento(c)};
    final visibili = [for (final c in clients) if (q.isEmpty || _normName(c.name).contains(q)) c]
      ..sort(_perRecenti
          ? (a, b) => (ultimo[b] ?? DateTime(0)).compareTo(ultimo[a] ?? DateTime(0))
          : (a, b) => _normName(a.name).compareTo(_normName(b.name)));
    return RefreshIndicator(
      onRefresh: _syncPull,
      child: visibili.isEmpty
          ? ListView(physics: const AlwaysScrollableScrollPhysics(), children: [
              Padding(
                padding: const EdgeInsets.all(32),
                child: Text('Nessun atleta per «${_cercaCtrl.text.trim()}»',
                    textAlign: TextAlign.center, style: const TextStyle(color: Colors.white38)),
              ),
            ])
          : ListView.builder(
              physics: const AlwaysScrollableScrollPhysics(),
              // spazio sotto per il FAB, che altrimenti copre l'ultimo atleta
              padding: const EdgeInsets.only(top: 4, bottom: 96),
              itemCount: visibili.length,
              itemBuilder: (ctx, k) {
                final c = visibili[k];
                final serie = c.routine.fold(0, (n, d) => n + d.exercises.fold(0, (m, e) => m + (e.isCardio ? 0 : e.targetSets)));
                return ListTile(
                  leading: CircleAvatar(
                    backgroundColor: Theme.of(ctx).colorScheme.primary.withAlpha(40),
                    foregroundColor: Theme.of(ctx).colorScheme.primary,
                    child: Text(
                      c.name.trim().isEmpty ? '?' : c.name.trim()[0].toUpperCase(),
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ),
                  title: Text(c.name, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.bold)),
                  subtitle: Text(
                    [
                      c.routine.isEmpty
                          ? "Nessuna scheda"
                          : "${c.routine.length} ${c.routine.length == 1 ? 'sessione' : 'sessioni'} · $serie serie",
                      if (ultimo[c] case final d?) "allenato ${_giorniFa(d)}",
                      if (_syncSeen[syncIdFor(c.id)] case final t?) "in tempo reale · ${_fa(t)}",
                    ].join(' · '),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white38, fontSize: 12),
                  ),
                  trailing: PopupMenuButton<int>(
                    icon: const Icon(Icons.more_vert_rounded, color: Colors.white38),
                    onSelected: (v) {
                      final i = clients.indexOf(c);
                      [_duplicateClient, _renameClient, _confirmDeleteClient][v](i);
                    },
                    itemBuilder: (_) => const [
                      PopupMenuItem(value: 0, child: ListTile(leading: Icon(Icons.copy_outlined), title: Text("Duplica scheda"))),
                      PopupMenuItem(value: 1, child: ListTile(leading: Icon(Icons.edit_outlined), title: Text("Rinomina"))),
                      PopupMenuItem(
                        value: 2,
                        child: ListTile(
                          leading: Icon(Icons.delete_outline, color: Colors.redAccent),
                          title: Text("Elimina", style: TextStyle(color: Colors.redAccent)),
                        ),
                      ),
                    ],
                  ),
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => ClientDetailView(client: c, onUpdate: _saveData)),
                  ).then((_) => setState(() {})),
                );
              },
            ),
    );
  }

  void _renameClient(int index) {
    final ctrl = TextEditingController(text: clients[index].name);
    showDialog(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text("Rinomina atleta"),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(labelText: "Nuovo nome"),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text("ANNULLA"),
          ),
          ElevatedButton(
            onPressed: () {
              if (ctrl.text.trim().isNotEmpty) {
                setState(() => clients[index].name = ctrl.text.trim());
                _saveData();
                Navigator.pop(c);
              }
            },
            child: const Text("SALVA"),
          ),
        ],
      ),
    );
  }

  // ponytail: deep-clone via JSON roundtrip — same path as persist
  void _duplicateClient(int index) {
    final ctrl = TextEditingController(text: "${clients[index].name} (copia)");
    showDialog(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text("Duplica scheda"),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(labelText: "Nome nuovo cliente"),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text("ANNULLA"),
          ),
          ElevatedButton(
            onPressed: () {
              final name = ctrl.text.trim();
              if (name.isEmpty) return;
              final copy = Client.fromJson(clients[index].toJson());
              copy.id = DateTime.now().toString();
              copy.name = name;
              setState(() => clients.add(copy));
              _saveData();
              Navigator.pop(c);
            },
            child: const Text("DUPLICA"),
          ),
        ],
      ),
    );
  }

  void _confirmDeleteClient(int index) {
    showDialog(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text("Elimina atleta"),
        content: Text(
          "Sei sicuro di voler eliminare ${clients[index].name}?\n\nTutti i dati e la scheda verranno persi.",
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text("ANNULLA"),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
            ),
            onPressed: () {
              final removed = clients[index];
              setState(() => clients.removeAt(index));
              _saveData();
              deleteClientLogs(removed.id);
              Navigator.pop(c);
            },
            child: const Text("ELIMINA"),
          ),
        ],
      ),
    );
  }

  void _addClient() {
    String n = "";
    showDialog(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text("Nuovo Atleta"),
        content: TextField(onChanged: (v) => n = v),
        actions: [
          ElevatedButton(
            onPressed: () {
              if (n.isNotEmpty) {
                setState(
                  () => clients.add(
                    Client(id: DateTime.now().toString(), name: n, routine: []),
                  ),
                );
                _saveData();
              }
              Navigator.pop(c);
            },
            child: const Text("SALVA"),
          ),
        ],
      ),
    );
  }
}

// --- DETTAGLIO CLIENTE E ANALISI ---
class ClientDetailView extends StatefulWidget {
  final Client client;
  final VoidCallback onUpdate;
  const ClientDetailView({
    super.key,
    required this.client,
    required this.onUpdate,
  });

  @override
  State<ClientDetailView> createState() => _ClientDetailViewState();
}

class _ClientDetailViewState extends State<ClientDetailView>
    with TickerProviderStateMixin {
  void _collega(WorkoutDay day, int i) {
    setState(() => collega(day.exercises, i));
    widget.onUpdate();
  }

  /// Tra due esercizi: «Collega in superserie», oppure il gruppo e «scollega».
  Widget _collegaRow(WorkoutDay day, int i) {
    final ex = day.exercises;
    final g = ex[i].supersetGroup;
    final linked = collegati(ex, i);
    final size = linked ? ex.where((e) => e.supersetGroup == g).length : 0;
    return Padding(
      padding: const EdgeInsets.only(left: 20),
      child: Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          onPressed: () => _collega(day, i),
          style: TextButton.styleFrom(
            foregroundColor: linked ? Colors.deepPurpleAccent : Colors.white38,
            visualDensity: VisualDensity.compact,
          ),
          icon: Icon(linked ? Icons.link_rounded : Icons.add_link_rounded, size: 18),
          label: Text(
            linked ? '${size > 2 ? 'CIRCUITO' : 'SUPERSERIE'} · scollega' : 'Collega in superserie',
            style: TextStyle(fontSize: 12, fontWeight: linked ? FontWeight.w800 : FontWeight.w500),
          ),
        ),
      ),
    );
  }

  // [label da mostrare, nome esatto nel catalogo]
  final List<MapEntry<String, String>> exSuggestions = const [
    MapEntry("Panca piana", "Panca Piana"),
    MapEntry("Pectoral machine", "Peck Deck"),
    MapEntry("Distensioni manubri", "Distensioni con Manubri"),
    MapEntry("Croci ai cavi", "High Cable Crossover"),
    MapEntry("Pulldown", "Cable Straight Arm Pulldown"),
    MapEntry("Lat machine", "Lat Machine"),
    MapEntry("Pulley", "Pulley Basso"),
    MapEntry("Rematore", "Rematore con Bilanciere"),
    MapEntry("Shoulder Press", "Lento Avanti"),
    MapEntry("Alzate laterali", "Alzate Laterali"),
    MapEntry("Curl", "Curl con Bilanciere"),
    MapEntry("Curl hammer", "Curl Martello"),
    MapEntry("Pushdown corda", "Rope Pushdown"),
    MapEntry("Pushdown barra", "V Bar Pushdown"),
    MapEntry("Stacchi rumeni", "Romanian Deadlift"),
    MapEntry("Squat", "Squat con Bilanciere"),
    MapEntry("Leg press", "Leg Press"),
    MapEntry("Leg extension", "Leg Extension"),
    MapEntry("Leg curl", "Leg Curl"),
    MapEntry("Hip thrust", "Hip Thrust"),
    MapEntry("Stacchi", "Stacchi da Terra"),
  ];
  final List<Map<String, dynamic>> setSuggestions = [
    {"label": "4x6", "sets": 4, "reps": 6},
    {"label": "4x8", "sets": 4, "reps": 8},
    {"label": "4x10", "sets": 4, "reps": 10},
    {"label": "4x12", "sets": 4, "reps": 12},
    {"label": "3x8", "sets": 3, "reps": 8},
    {"label": "3x10", "sets": 3, "reps": 10},
    {"label": "3x12", "sets": 3, "reps": 12},
    {"label": "3x15", "sets": 3, "reps": 15},
    {
      "label": "12-10-8-6",
      "sets": 4,
      "repsList": [12, 10, 8, 6],
    },
    {
      "label": "10-8-8-6",
      "sets": 4,
      "repsList": [10, 8, 8, 6],
    },
    {
      "label": "12-10-10-8",
      "sets": 4,
      "repsList": [12, 10, 10, 8],
    },
    {
      "label": "12-10-8",
      "sets": 3,
      "repsList": [12, 10, 8],
    },
    {
      "label": "10-8-6",
      "sets": 3,
      "repsList": [10, 8, 6],
    },
    {
      "label": "6-8-10",
      "sets": 3,
      "repsList": [6, 8, 10],
    },
    {
      "label": "6-8-8-10",
      "sets": 4,
      "repsList": [6, 8, 8, 10],
    },
  ];

  late final AnimationController _wiggleCtrl;
  late final TabController _tabController;
  bool _isReordering = false;

  @override
  void initState() {
    super.initState();
    _wiggleCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 180),
    );
    _tabController = TabController(length: 2, vsync: this);
    syncTick.addListener(_onSync);
    // ponytail: i file in arrivo (.gymlog e .workout) li gestisce solo la dashboard;
    // un secondo listener qui leggeva i content:// con File.fromUri e mostrava un errore.
  }

  @override
  void dispose() {
    syncTick.removeListener(_onSync);
    _wiggleCtrl.dispose();
    _tabController.dispose();
    super.dispose();
  }

  void _onSync() => setState(() {});

  void _setReordering(bool value) {
    if (_isReordering == value) return;
    setState(() => _isReordering = value);
    if (value) {
      _wiggleCtrl.repeat(reverse: true);
    } else {
      _wiggleCtrl.stop();
      _wiggleCtrl.value = 0.5;
    }
  }

  Widget _reorderCue({required int index, required Widget child}) {
    return AnimatedBuilder(
      animation: _wiggleCtrl,
      child: child,
      builder: (_, wiggleChild) {
        final direction = index.isEven ? -1.0 : 1.0;
        final angle = _isReordering
            ? direction * (0.008 + (_wiggleCtrl.value * 0.01))
            : 0.0;
        return Transform.rotate(angle: angle, child: wiggleChild);
      },
    );
  }

  // ─── VALIDAZIONE JSON LOG (duplicato in questa view) ────────────────────

  (List<Map<String, dynamic>>, String?) _validaEParseLogs(String input) {
    input = input.trim();
    if (input.isEmpty) throw "Il testo è vuoto.";
    if (input.startsWith("TIPO:SCHEDA_GYM")) {
      throw "Questo è un file scheda (.workout) per l'atleta, non un file progressi.\n\nL'atleta deve usare 'Invia progressi' e inviarti il file .gymlog.";
    }
    if (input.startsWith("TIPO:PROGRESSI_GYM")) {
      input = input.substring(input.indexOf('\n') + 1).trim();
    }
    if (input.isEmpty) throw "Il file è vuoto dopo l'intestazione.";
    dynamic decoded;
    try {
      decoded = jsonDecode(input);
    } catch (_) {
      throw "Il testo non è un JSON valido.\n\nAssicurati di copiare l'intero contenuto senza modifiche.";
    }
    List<Map<String, dynamic>> logs;
    String? clientName;
    if (decoded is List) {
      if (decoded.isEmpty) throw "Nessuna sessione trovata nel file.";
      logs = decoded.map((e) => Map<String, dynamic>.from(e as Map)).toList();
    } else if (decoded is Map) {
      if (decoded.containsKey('logs')) {
        final raw = decoded['logs'];
        if (raw is! List || raw.isEmpty)
          throw "Nessuna sessione trovata nel file.";
        clientName = decoded['clientName'] as String?;
        logs = raw.map((e) => Map<String, dynamic>.from(e as Map)).toList();
      } else if (decoded.containsKey('routine')) {
        throw "Questo sembra una scheda (.workout), non un file progressi.\n\nL'atleta deve inviarti un file .gymlog.";
      } else {
        throw "Struttura JSON non riconosciuta. Manca la chiave 'logs'.";
      }
    } else {
      throw "Formato non riconosciuto. Atteso un array o oggetto JSON.";
    }
    return (logs, clientName);
  }

  void _mostraErroreImportazione(String messaggio) {
    if (!mounted) return;
    showDialog(
      context: context,
      builder: (c) => AlertDialog(
        backgroundColor: const Color(0xFF1C1C1E),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Row(
          children: [
            Icon(Icons.error_outline, color: Colors.red, size: 22),
            SizedBox(width: 8),
            Text(
              "Importazione fallita",
              style: TextStyle(color: Colors.white, fontSize: 16),
            ),
          ],
        ),
        content: Text(
          messaggio,
          style: const TextStyle(
            color: Colors.white70,
            fontSize: 14,
            height: 1.5,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text(
              "OK",
              style: TextStyle(
                color: Colors.amber,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ────────────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.client.name.toUpperCase()),
        bottom: TabBar(
          controller: _tabController,
          tabs: const [
            Tab(text: "PROTOCOLLO"),
            Tab(text: "PROGRESSI"),
          ],
        ),
      ),
      body: TabBarView(
        controller: _tabController,
        children: [_buildRoutineList(), _buildAnalytics()],
      ),
    );
  }

  void _reorderSessions(int oldIndex, int newIndex) {
    if (newIndex > oldIndex) newIndex -= 1;
    setState(() {
      final day = widget.client.routine.removeAt(oldIndex);
      widget.client.routine.insert(newIndex, day);
    });
    widget.onUpdate();
  }

  void _reorderExercises(int dayIdx, int oldIndex, int newIndex) {
    if (newIndex > oldIndex) newIndex -= 1;
    setState(() {
      final ex = widget.client.routine[dayIdx].exercises.removeAt(oldIndex);
      widget.client.routine[dayIdx].exercises.insert(newIndex, ex);
      sistemaSuperserie(widget.client.routine[dayIdx].exercises);
    });
    widget.onUpdate();
  }

  /// Serie per gruppo muscolare su tutta la scheda: si vede subito cosa manca o è troppo.
  Widget _volumeCard() {
    final g = setsPerGroup(widget.client.routine).entries.toList()..sort((a, b) => b.value - a.value);
    if (g.isEmpty) return const SizedBox.shrink();
    return Card(
      margin: const EdgeInsets.only(top: 12, bottom: 4),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('SERIE PER GRUPPO (TUTTA LA SCHEDA)',
                style: TextStyle(color: Colors.white54, fontSize: 11, fontWeight: FontWeight.bold, letterSpacing: 0.5)),
            const SizedBox(height: 2),
            const Text('×N = giorni in cui compare · verde 10-20 serie, fascia tipica a settimana',
                style: TextStyle(color: Colors.white38, fontSize: 11)),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final e in g)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    decoration: BoxDecoration(
                      color: Colors.white.withAlpha(12),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: Colors.white10),
                    ),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      Icon(kBodyPartIcons[e.key] ?? Icons.fitness_center_rounded, size: 14, color: Colors.amber),
                      const SizedBox(width: 6),
                      Text('${e.key[0].toUpperCase()}${e.key.substring(1)} ',
                          style: const TextStyle(color: Colors.white70, fontSize: 12)),
                      Text('${e.value}', style: TextStyle(color: volumeColor(e.value), fontSize: 12, fontWeight: FontWeight.bold)),
                      Text(' ×${groupFrequency(widget.client.routine, e.key)}', style: const TextStyle(color: Colors.white38, fontSize: 11)),
                    ]),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  void _rimuoviEsercizio(WorkoutDay day, int exIdx) {
    final gruppi = [for (final e in day.exercises) e.supersetGroup];
    final ex = day.exercises.removeAt(exIdx);
    setState(() => sistemaSuperserie(day.exercises));
    widget.onUpdate();
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text('${ex.name} rimosso'),
        action: SnackBarAction(
          label: 'ANNULLA',
          onPressed: () {
            if (!mounted) return;
            setState(() {
              day.exercises.insert(exIdx.clamp(0, day.exercises.length), ex);
              // ripristina anche le superserie che l'eliminazione aveva sciolto
              if (day.exercises.length == gruppi.length) {
                for (var k = 0; k < gruppi.length; k++) {
                  day.exercises[k].supersetGroup = gruppi[k];
                }
              }
            });
            widget.onUpdate();
          },
        ),
      ));
  }

  Widget _buildRoutineList() => ListView(
    padding: const EdgeInsets.all(15),
    children: [
      Row(
        children: [
          Expanded(
            child: ElevatedButton.icon(
              onPressed: _addSession,
              icon: const Icon(Icons.add),
              label: const Text("NUOVA SESSIONE"),
            ),
          ),
          const SizedBox(width: 10),
          ElevatedButton(
            onPressed: _mostraTemplateDialog,
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF2A2A2A),
              foregroundColor: Colors.amber,
              side: const BorderSide(color: Colors.amber, width: 1),
            ),
            child: const Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.library_books_outlined, size: 16),
                SizedBox(width: 6),
                Text("TEMPLATE"),
              ],
            ),
          ),
        ],
      ),
      _volumeCard(),
      ReorderableListView.builder(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        buildDefaultDragHandles: false,
        itemCount: widget.client.routine.length,
        onReorderStart: (_) => _setReordering(true),
        onReorderEnd: (_) => _setReordering(false),
        onReorder: _reorderSessions,
        itemBuilder: (ctx, dayIdx) {
          final day = widget.client.routine[dayIdx];
          final dayCard = Card(
            key: ObjectKey(day),
            margin: const EdgeInsets.symmetric(vertical: 8),
            child: ExpansionTile(
              title: Row(
                children: [
                  GestureDetector(
                    onTap: () => _changeBodyPartDialog(dayIdx),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.white.withAlpha(15),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: Colors.white10),
                      ),
                      child: Icon(
                        kBodyPartIcons[day.bodyParts.firstOrNull] ??
                            Icons.fitness_center_rounded,
                        size: 22,
                        color: Colors.amber,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          day.dayName,
                          overflow: TextOverflow.ellipsis,
                          maxLines: 1,
                          style: const TextStyle(
                            color: Colors.amber,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        if (day.exercises.isNotEmpty)
                          Text(
                            '${day.exercises.length} esercizi · ${sessionSets(day)} serie · ~${sessionMinutes(day)} min',
                            overflow: TextOverflow.ellipsis,
                            maxLines: 2,
                            style: const TextStyle(color: Colors.white38, fontSize: 11),
                          ),
                      ],
                    ),
                  ),
                  // Bottone immagine muscolare
                  GestureDetector(
                    onTap: () => _changeMuscleImageDialog(dayIdx),
                    child: Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                        color: Colors.white.withAlpha(15),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: Colors.white10),
                        image: day.muscleImage != null
                            ? DecorationImage(
                                image: AssetImage(
                                  'assets/muscle/${day.muscleImage}',
                                ),
                                fit: BoxFit.cover,
                              )
                            : null,
                      ),
                      child: day.muscleImage == null
                          ? const Icon(
                              Icons.add_photo_alternate_outlined,
                              color: Colors.white38,
                              size: 20,
                            )
                          : null,
                    ),
                  ),
                  const SizedBox(width: 4),
                  ReorderableDragStartListener(
                    index: dayIdx,
                    child: Padding(
                      padding: const EdgeInsets.all(6),
                      child: Icon(
                        Icons.drag_indicator_rounded,
                        color: _isReordering ? Colors.amber : Colors.white54,
                        size: 22,
                      ),
                    ),
                  ),
                ],
              ),
              children: [
                ReorderableListView.builder(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  buildDefaultDragHandles: false,
                  itemCount: day.exercises.length,
                  onReorderStart: (_) => _setReordering(true),
                  onReorderEnd: (_) => _setReordering(false),
                  onReorder: (oldIndex, newIndex) =>
                      _reorderExercises(dayIdx, oldIndex, newIndex),
                  itemBuilder: (_, exIdx) {
                    final ex = day.exercises[exIdx];
                    final exerciseTile = GestureDetector(
                      key: ObjectKey(ex),
                      onTap: () => _addExDialog(dayIdx, editIndex: exIdx),
                      child: Container(
                      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                      decoration: BoxDecoration(
                        color: const Color(0xFF1C1C1E),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: ex.supersetGroup > 0 ? Colors.deepPurple.withAlpha(120) : Colors.white10,
                          width: ex.supersetGroup > 0 ? 1.5 : 1,
                        ),
                      ),
                      child: Row(
                        children: [
                          // GIF thumbnail
                          ClipRRect(
                            borderRadius: const BorderRadius.only(
                              topLeft: Radius.circular(14),
                              bottomLeft: Radius.circular(14),
                            ),
                            child: ex.gifFilename != null
                                ? Image.asset(
                                    exerciseAnimationAssetPath(ex.gifFilename!),
                                    width: 70,
                                    height: 70,
                                    fit: BoxFit.cover,
                                    gaplessPlayback: true,
                                    errorBuilder: (_, __, ___) => _noGifPlaceholder(),
                                  )
                                : (() {
                                    final found = findAnyExercise(ex.name);
                                    return found?.gifSlug != null
                                        ? Image.asset(
                                            exerciseAnimationAssetPath(found!.gifSlug),
                                            width: 70,
                                            height: 70,
                                            fit: BoxFit.cover,
                                            gaplessPlayback: true,
                                            errorBuilder: (_, __, ___) => _noGifPlaceholder(),
                                          )
                                        : _noGifPlaceholder();
                                  })(),
                          ),
                          const SizedBox(width: 10),
                          // Info
                          Expanded(
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 10),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      if (ex.supersetGroup > 0)
                                        Container(
                                          margin: const EdgeInsets.only(right: 6),
                                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                          decoration: BoxDecoration(
                                            color: Colors.deepPurple,
                                            borderRadius: BorderRadius.circular(6),
                                          ),
                                          child: Text(
                                            'S${ex.supersetGroup}',
                                            style: const TextStyle(fontSize: 9, color: Colors.white, fontWeight: FontWeight.bold),
                                          ),
                                        ),
                                      Flexible(
                                        child: Text(
                                          ex.name,
                                          overflow: TextOverflow.ellipsis,
                                          maxLines: 1,
                                          style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w600),
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    ex.isCardio
                                        ? '${(ex.cardioSeconds / 60).toStringAsFixed(ex.cardioSeconds % 60 == 0 ? 0 : 1)} min a tempo'
                                        : '${ex.targetSets} serie · ${ex.repsList.join('-')} reps · ${ex.recoveryTime}s riposo',
                                    style: const TextStyle(color: Colors.white38, fontSize: 11),
                                  ),
                                  if (ex.notePT.isNotEmpty) ...[
                                    const SizedBox(height: 2),
                                    Text(
                                      '${ex.notePT}',
                                      style: const TextStyle(color: Colors.amber, fontSize: 10),
                                      overflow: TextOverflow.ellipsis,
                                      maxLines: 1,
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                          // Azioni: tocco sulla card = modifica
                          IconButton(
                            tooltip: 'Rimuovi',
                            icon: const Icon(Icons.remove_circle_outline, color: Colors.redAccent, size: 20),
                            onPressed: () => _rimuoviEsercizio(day, exIdx),
                          ),
                          ReorderableDragStartListener(
                            index: exIdx,
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(0, 8, 8, 8),
                              child: Icon(
                                Icons.drag_indicator_rounded,
                                color: _isReordering ? Colors.amber : Colors.white54,
                                size: 22,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    );
                    return ReorderableDelayedDragStartListener(
                      key: ObjectKey(ex),
                      index: exIdx,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _reorderCue(index: exIdx, child: exerciseTile),
                          if (exIdx < day.exercises.length - 1) _collegaRow(day, exIdx),
                        ],
                      ),
                    );
                  },
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
                  child: SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      onPressed: () => _addExDialog(dayIdx),
                      icon: const Icon(Icons.add_rounded, size: 18),
                      label: const Text('Aggiungi esercizio'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.amber,
                        side: const BorderSide(color: Colors.amber, width: 1),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                        padding: const EdgeInsets.symmetric(vertical: 12),
                      ),
                    ),
                  ),
                ),
                const Divider(height: 1, color: Colors.white10),
                // Azioni sessione (OverflowBar: su schermi stretti o testo grande va a capo invece di sforare)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  child: TextButtonTheme(
                    data: TextButtonThemeData(
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        visualDensity: VisualDensity.compact,
                      ),
                    ),
                    child: OverflowBar(
                    alignment: MainAxisAlignment.spaceBetween,
                    children: [
                      // Rinomina
                      TextButton.icon(
                        icon: const Icon(
                          Icons.drive_file_rename_outline,
                          size: 16,
                          color: Colors.blueAccent,
                        ),
                        label: const Text(
                          'Rinomina',
                          style: TextStyle(
                            color: Colors.blueAccent,
                            fontSize: 13,
                          ),
                        ),
                        onPressed: () {
                          final ctrl = TextEditingController(text: day.dayName);
                          showDialog(
                            context: context,
                            builder: (c) => AlertDialog(
                              backgroundColor: const Color(0xFF1C1C1E),
                              title: const Text(
                                'Rinomina sessione',
                                style: TextStyle(color: Colors.white),
                              ),
                              content: TextField(
                                controller: ctrl,
                                autofocus: true,
                                style: const TextStyle(color: Colors.white),
                                decoration: const InputDecoration(
                                  enabledBorder: UnderlineInputBorder(
                                    borderSide: BorderSide(
                                      color: Colors.white24,
                                    ),
                                  ),
                                ),
                              ),
                              actions: [
                                TextButton(
                                  onPressed: () => Navigator.pop(c),
                                  child: const Text('ANNULLA'),
                                ),
                                ElevatedButton(
                                  onPressed: () {
                                    if (ctrl.text.trim().isNotEmpty) {
                                      setState(
                                        () => day.dayName = ctrl.text.trim(),
                                      );
                                      widget.onUpdate();
                                    }
                                    Navigator.pop(c);
                                  },
                                  child: const Text('OK'),
                                ),
                              ],
                            ),
                          );
                        },
                      ),
                      TextButton.icon(
                        icon: const Icon(Icons.copy_rounded, size: 16, color: Colors.blueAccent),
                        label: const Text('Duplica', style: TextStyle(color: Colors.blueAccent, fontSize: 13)),
                        onPressed: () {
                          // nome unico: in gym_app lo storico segue il nome del giorno
                          var n = 2;
                          while (widget.client.routine.any((x) => x.dayName == '${day.dayName} ($n)')) {
                            n++;
                          }
                          final copia = WorkoutDay.fromJson(jsonDecode(jsonEncode(day.toJson())))
                            ..dayName = '${day.dayName} ($n)';
                          setState(() => widget.client.routine.insert(dayIdx + 1, copia));
                          widget.onUpdate();
                        },
                      ),
                      // Elimina sessione
                      TextButton.icon(
                        icon: const Icon(
                          Icons.delete_outline,
                          size: 16,
                          color: Colors.redAccent,
                        ),
                        label: const Text(
                          'Elimina',
                          style: TextStyle(
                            color: Colors.redAccent,
                            fontSize: 13,
                          ),
                        ),
                        onPressed: () {
                          showDialog(
                            context: context,
                            builder: (c) => AlertDialog(
                              backgroundColor: const Color(0xFF1C1C1E),
                              title: const Text(
                                'Elimina sessione?',
                                style: TextStyle(color: Colors.white),
                              ),
                              content: Text(
                                'Vuoi eliminare "${day.dayName}" e tutti i suoi esercizi?',
                                style: const TextStyle(color: Colors.white70),
                              ),
                              actions: [
                                TextButton(
                                  onPressed: () => Navigator.pop(c),
                                  child: const Text('ANNULLA'),
                                ),
                                ElevatedButton(
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: Colors.redAccent,
                                  ),
                                  onPressed: () {
                                    setState(
                                      () => widget.client.routine.removeAt(
                                        dayIdx,
                                      ),
                                    );
                                    widget.onUpdate();
                                    Navigator.pop(c);
                                  },
                                  child: const Text(
                                    'ELIMINA',
                                    style: TextStyle(color: Colors.white),
                                  ),
                                ),
                              ],
                            ),
                          );
                        },
                      ),
                    ],
                  ),
                  ),
                ),
              ],
            ),
          );
          return ReorderableDelayedDragStartListener(
            key: ObjectKey(day),
            index: dayIdx,
            child: _reorderCue(index: dayIdx, child: dayCard),
          );
        },
      ),
      const SizedBox(height: 20),
      ElevatedButton.icon(
        onPressed: _condividiSchedaFile,
        icon: const Icon(Icons.send),
        label: const Text("INVIA SCHEDA ALL'ATLETA"),
        style: ElevatedButton.styleFrom(
          backgroundColor: Colors.amber,
          foregroundColor: Colors.black,
          minimumSize: const Size.fromHeight(48),
        ),
      ),
    ],
  );

  Widget _buildAnalytics() => ProgressiTab(
    logs: widget.client.performanceLogs,
    routine: widget.client.routine,
    onImport: _importLogDialog,
  );

  void _addExDialog(int dayIdx, {int? editIndex}) {
    final ex = widget.client.routine[dayIdx].exercises;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: const Color(0xFF1C1C1E),
      constraints: const BoxConstraints(maxWidth: 760),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (_) => _ExerciseEditor(
        client: widget.client,
        dayIdx: dayIdx,
        editIndex: editIndex,
        schemes: setSuggestions,
        openArchive: _apriArchivioEserciziPT,
        onSave: (e, linkPrev) {
          setState(() {
            if (editIndex == null) {
              ex.add(e);
            } else {
              ex[editIndex] = e;
            }
            final i = editIndex ?? ex.length - 1;
            if (i > 0 && collegati(ex, i - 1) != linkPrev) collega(ex, i - 1);
          });
          widget.onUpdate();
        },
        onSaveMany: (l) {
          setState(() => ex.addAll(l));
          widget.onUpdate();
        },
      ),
    );
  }

  void _mostraTemplateDialog() {
    int? fLv, fDays;
    bool? fSplit, fMono;
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF1C1C1E),
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (c) => StatefulBuilder(builder: (c, setS) {
        final list = kAllWorkoutTemplates.where((t) =>
            (fLv == null || t['level'] == fLv) &&
            (fDays == null || _templateDays(t).length == fDays) &&
            (fSplit == null || t['split'] == fSplit) &&
            (fMono == null || t['mono'] == fMono)).toList();
        // ripremere il chip scelto toglie il filtro
        Widget chips<T>(List<(T, String)> opts, T? sel, void Function(T?) set) => SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(children: [
                for (final o in opts)
                  Padding(
                    padding: const EdgeInsets.only(right: 6, bottom: 6),
                    child: ChoiceChip(
                      label: Text(o.$2),
                      selected: sel == o.$1,
                      showCheckmark: false,
                      visualDensity: VisualDensity.compact,
                      selectedColor: Colors.amber.withAlpha(50),
                      onSelected: (_) => setS(() => set(sel == o.$1 ? null : o.$1)),
                    ),
                  ),
              ]),
            );
        return SizedBox(
          height: MediaQuery.of(c).size.height * 0.85,
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Text(
                      'Scegli un template',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                        color: Colors.amber,
                      ),
                    ),
                    const Spacer(),
                    IconButton(
                      icon: const Icon(Icons.close, color: Colors.white38),
                      onPressed: () => Navigator.pop(c),
                    ),
                  ],
                ),
                const Text(
                  'Carica una scheda pre-impostata come punto di partenza. '
                  'Puoi modificarla dopo il caricamento.',
                  style: TextStyle(color: Colors.white38, fontSize: 12),
                ),
                const SizedBox(height: 16),
                chips([(0, 'Principiante'), (1, 'Intermedio'), (2, 'Avanzato')], fLv, (v) => fLv = v),
                chips([for (final d in [2, 3, 4, 5]) (d, '$d giorni')], fDays, (v) => fDays = v),
                chips([(false, 'Full body'), (true, 'Split')], fSplit, (v) => fSplit = v),
                chips([(false, 'Multifrequenza'), (true, 'Monofrequenza')], fMono, (v) => fMono = v),
                Expanded(
                  child: list.isEmpty
                      ? const Center(
                          child: Text(
                            'Nessuna scheda con questi filtri',
                            style: TextStyle(color: Colors.white38),
                          ),
                        )
                      : ListView(
                          children: [
                            for (final t in list)
                              ListTile(
                                contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                leading: Container(
                                  width: 44,
                                  height: 44,
                                  decoration: BoxDecoration(
                                    color: Colors.amber.withAlpha(20),
                                    borderRadius: BorderRadius.circular(10),
                                    border: Border.all(color: Colors.amber.withAlpha(60)),
                                  ),
                                  alignment: Alignment.center,
                                  child: Icon(
                                    switch (t['level']) {
                                      0 => Icons.signal_cellular_alt_1_bar_rounded,
                                      1 => Icons.signal_cellular_alt_2_bar_rounded,
                                      2 => Icons.signal_cellular_alt_rounded,
                                      _ => Icons.fitness_center_rounded,
                                    },
                                    color: Colors.amber,
                                  ),
                                ),
                                title: Text(
                                  t['name'] as String,
                                  overflow: TextOverflow.ellipsis,
                                  maxLines: 1,
                                  style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
                                ),
                                subtitle: Text(
                                  [
                                    if ((t['levelName'] as String?)?.isNotEmpty ?? false)
                                      '${t['levelName']} · ${t['mono'] == true ? 'monofrequenza' : 'multifrequenza'}',
                                    t['desc'] as String,
                                  ].join('\n'),
                                  maxLines: 3,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(color: Colors.white38, fontSize: 12),
                                ),
                                trailing: const Icon(Icons.arrow_forward_ios, size: 14, color: Colors.white24),
                                onTap: () {
                                  Navigator.pop(c);
                                  _confermaCaricaTemplate(t);
                                },
                              ),
                          ],
                        ),
                ),
              ],
            ),
          ),
        );
      }),
    );
  }

  void _confermaCaricaTemplate(Map<String, dynamic> template) {
    final days = _templateDays(template).cast<Map>();
    showDialog(
      context: context,
      builder: (c) => AlertDialog(
        backgroundColor: const Color(0xFF1C1C1E),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text(
          'Carica "${template['name']}"?',
          style: const TextStyle(color: Colors.white, fontSize: 16),
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final k in ['desc', 'info'])
                if ((template[k] as String?)?.isNotEmpty ?? false)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Text(
                      template[k] as String,
                      style: const TextStyle(color: Colors.white70, fontSize: 13, height: 1.35),
                    ),
                  ),
              for (final d in days) ...[
                Padding(
                  padding: const EdgeInsets.only(top: 6, bottom: 2),
                  child: Text(
                    '${d['dayName'] ?? ''}',
                    style: const TextStyle(color: Colors.amber, fontWeight: FontWeight.w700, fontSize: 13),
                  ),
                ),
                for (final e in ((d['exercises'] as List?) ?? const []).cast<Map>())
                  Text(
                    '${e['targetSets']}×${{...(e['repsList'] as List? ?? const [])}.join('/')}  ${e['name']}',
                    style: const TextStyle(color: Colors.white54, fontSize: 12),
                  ),
              ],
              const SizedBox(height: 12),
              Text(
                'Verranno aggiunte ${days.length} sessioni alla scheda. '
                'Le sessioni esistenti verranno mantenute.',
                style: const TextStyle(color: Colors.white38, fontSize: 12),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text(
              'ANNULLA',
              style: TextStyle(color: Colors.white38),
            ),
          ),
          ElevatedButton(
            onPressed: () {
              Navigator.pop(c);
              setState(() {
                for (final dayData in days) {
                  widget.client.routine.add(workoutDayFromTemplate(dayData));
                }
              });
              widget.onUpdate();
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(
                    'Template "${template['name']}" caricato! Modifica gli esercizi secondo le esigenze dell\'atleta.',
                  ),
                  backgroundColor: Colors.amber.shade800,
                  duration: const Duration(seconds: 3),
                ),
              );
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.amber,
              foregroundColor: Colors.black,
            ),
            child: const Text('CARICA'),
          ),
        ],
      ),
    );
  }

  void _addSession() {
    String n = "";
    final Set<String> selectedParts = {};
    showDialog(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: const Text("Nome Workout"),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                onChanged: (v) => n = v,
                autofocus: true,
                decoration: const InputDecoration(hintText: "es. Push Day"),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: kBodyPartIcons.entries
                    .map((entry) {
                      final bool sel = selectedParts.contains(entry.key);
                      return GestureDetector(
                        onTap: () => setS(() {
                          if (sel)
                            selectedParts.remove(entry.key);
                          else
                            selectedParts.add(entry.key);
                        }),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: sel
                                ? const Color(0xFF00F2FF).withAlpha(40)
                                : Colors.white10,
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(
                              color: sel
                                  ? const Color(0xFF00F2FF)
                                  : Colors.transparent,
                            ),
                          ),
                          child: Text(
                            kBodyPartNames[entry.key]!,
                            style: TextStyle(
                              color: sel
                                  ? const Color(0xFF00F2FF)
                                  : Colors.white54,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      );
                    })
                    .toList(),
              ),
            ],
          ),
          actions: [
            ElevatedButton(
              onPressed: () {
                if (n.isNotEmpty) {
                  setState(
                    () => widget.client.routine.add(
                      WorkoutDay(
                        dayName: _limitToOneEmoji(n),
                        bodyParts: selectedParts.toList(),
                        exercises: [],
                      ),
                    ),
                  );
                }
                widget.onUpdate();
                Navigator.pop(c);
              },
              child: const Text("OK"),
            ),
          ],
        ),
      ),
    );
  }

  void _changeBodyPartDialog(int dayIdx) {
    final Set<String> selected = Set<String>.from(
      widget.client.routine[dayIdx].bodyParts,
    );
    showDialog(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, setS) => AlertDialog(
          backgroundColor: const Color(0xFF1C1C1E),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          title: const Text(
            'Parti del corpo',
            style: TextStyle(color: Colors.amber, fontSize: 16),
          ),
          content: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: kBodyPartIcons.entries
                .map((entry) {
                  final bool sel = selected.contains(entry.key);
                  return GestureDetector(
                    onTap: () => setS(() {
                      if (sel)
                        selected.remove(entry.key);
                      else
                        selected.add(entry.key);
                    }),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: sel
                            ? const Color(0xFF00F2FF).withAlpha(40)
                            : Colors.white10,
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(
                          color: sel
                              ? const Color(0xFF00F2FF)
                              : Colors.transparent,
                        ),
                      ),
                      child: Text(
                        kBodyPartNames[entry.key]!,
                        style: TextStyle(
                          color: sel ? const Color(0xFF00F2FF) : Colors.white54,
                          fontSize: 13,
                        ),
                      ),
                    ),
                  );
                })
                .toList(),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: const Text('ANNULLA'),
            ),
            ElevatedButton(
              onPressed: () {
                setState(
                  () => widget.client.routine[dayIdx].bodyParts = selected
                      .toList(),
                );
                widget.onUpdate();
                Navigator.pop(c);
              },
              child: const Text('OK'),
            ),
          ],
        ),
      ),
    );
  }

  void _changeMuscleImageDialog(int dayIdx) {
    // null = automatica dagli esercizi (autoMuscleImage)
    final current = widget.client.routine[dayIdx].chosenMuscleImage;
    String? selected =
        current; // fuori dal builder — non si resetta ad ogni rebuild
    showDialog(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, setS) {
          return AlertDialog(
            backgroundColor: const Color(0xFF1C1C1E),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
            ),
            title: const Text(
              'Immagine allenamento',
              style: TextStyle(color: Colors.amber, fontSize: 16),
            ),
            content: SizedBox(
              width: double.maxFinite,
              child: GridView.builder(
                shrinkWrap: true,
                itemCount: kMuscleImages.length + 1, // +1 per "Automatica"
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 3,
                  crossAxisSpacing: 8,
                  mainAxisSpacing: 8,
                  childAspectRatio: 0.75,
                ),
                itemBuilder: (_, i) {
                  if (i == 0) {
                    // Opzione "Automatica": segue gli esercizi
                    final bool sel = selected == null;
                    return GestureDetector(
                      onTap: () => setS(() => selected = null),
                      child: Container(
                        decoration: BoxDecoration(
                          color: sel
                              ? const Color(0xFF00F2FF).withAlpha(40)
                              : Colors.white10,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: sel
                                ? const Color(0xFF00F2FF)
                                : Colors.transparent,
                            width: 2,
                          ),
                        ),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              Icons.auto_awesome_rounded,
                              color: sel
                                  ? const Color(0xFF00F2FF)
                                  : Colors.white38,
                              size: 28,
                            ),
                            const SizedBox(height: 4),
                            Text(
                              'Automatica',
                              style: TextStyle(
                                color: sel
                                    ? const Color(0xFF00F2FF)
                                    : Colors.white38,
                                fontSize: 11,
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  }
                  final img = kMuscleImages[i - 1];
                  final bool sel = selected == img['file'];
                  return GestureDetector(
                    onTap: () => setS(() => selected = img['file']),
                    child: Container(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: sel
                              ? const Color(0xFF00F2FF)
                              : Colors.transparent,
                          width: 2,
                        ),
                      ),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(9),
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            Image.asset(
                              'assets/muscle/${img['file']}',
                              fit: BoxFit.cover,
                            ),
                            // Overlay scuro + label
                            Positioned(
                              bottom: 0,
                              left: 0,
                              right: 0,
                              child: Container(
                                color: Colors.black54,
                                padding: const EdgeInsets.symmetric(
                                  vertical: 4,
                                ),
                                child: Text(
                                  img['label']!,
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    color: sel
                                        ? const Color(0xFF00F2FF)
                                        : Colors.white,
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(c),
                child: const Text('ANNULLA'),
              ),
              ElevatedButton(
                onPressed: () {
                  setState(
                    () => widget.client.routine[dayIdx].muscleImage = selected,
                  );
                  widget.onUpdate();
                  Navigator.pop(c);
                },
                child: const Text('OK'),
              ),
            ],
          );
        },
      ),
    );
  }

  void _importLogDialog() {
    showDialog(
      context: context,
      builder: (c) => AlertDialog(
        backgroundColor: const Color(0xFF1C1C1E),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text(
          "Importa Dati Atleta",
          style: TextStyle(color: Colors.amber, fontSize: 16),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Opzione 1: Apri file .gymlog
            ListTile(
              leading: const Icon(
                Icons.folder_open_rounded,
                color: Colors.greenAccent,
                size: 30,
              ),
              title: const Text(
                "Apri file .gymlog",
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
              subtitle: const Text(
                "L'atleta ti ha inviato un file .gymlog via WhatsApp o Telegram.\nSelezionalo qui.",
                style: TextStyle(fontSize: 11, color: Colors.white54),
              ),
              onTap: () async {
                Navigator.pop(c);
                await _importaFileProgressi();
              },
            ),
            const Divider(color: Colors.white12),
            // Opzione 2: Incolla JSON manuale (fallback)
            ListTile(
              leading: const Icon(
                Icons.content_paste_rounded,
                color: Colors.cyanAccent,
                size: 30,
              ),
              title: const Text(
                "Incolla codice",
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
              subtitle: const Text(
                "Alternativa: incolla il JSON copiato dall'app dell'atleta.",
                style: TextStyle(fontSize: 11, color: Colors.white54),
              ),
              onTap: () {
                Navigator.pop(c);
                _importLogManuale();
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _importaFileProgressi() async {
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.any,
        allowMultiple: false,
        withData: true,
      );
      if (result == null || result.files.isEmpty) return;

      final fileName = result.files.first.name.toLowerCase();
      final fileBytes = result.files.first.bytes;
      final filePath = result.files.first.path;

      // Controllo estensione
      if (!fileName.endsWith('.gymlog')) {
        _mostraErroreImportazione(
          "Il file selezionato non è un file progressi valido.\n\n"
          "Seleziona un file con estensione .gymlog inviato dall'atleta.\n\n"
          "File selezionato: ${result.files.first.name}",
        );
        return;
      }

      String content;
      if (fileBytes != null) {
        content = utf8.decode(fileBytes);
      } else if (filePath != null) {
        content = await File(filePath).readAsString();
      } else {
        throw "Impossibile leggere il file";
      }

      final (newLogs, clientName) = _validaEParseLogs(content);

      setState(() {
        widget.client.performanceLogs
          ..clear()
          ..addAll(newLogs);
      });
      widget.onUpdate();
      saveClientLogs(widget.client);

      if (mounted) {
        final nome = clientName != null ? " di $clientName" : "";
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text("${newLogs.length} sessioni$nome importate!"),
            backgroundColor: Colors.green,
          ),
        );
        _tabController.animateTo(1);
      }
    } catch (e) {
      if (mounted) _mostraErroreImportazione(e.toString());
    }
  }

  void _importLogManuale() {
    String rawData = "";
    showDialog(
      context: context,
      builder: (c) => AlertDialog(
        backgroundColor: const Color(0xFF1C1C1E),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text(
          "Incolla JSON atleta",
          style: TextStyle(color: Colors.amber),
        ),
        content: FutureBuilder<ClipboardData?>(
          future: Clipboard.getData(Clipboard.kTextPlain),
          builder: (ctx, snap) {
            final clipText = snap.data?.text ?? '';
            // Auto-incolla sempre il contenuto degli appunti
            final pasteCtrl = TextEditingController(text: clipText);
            if (rawData.isEmpty && clipText.isNotEmpty) rawData = clipText;
            // Avvisa se il formato non sembra valido
            final bool formatoValido =
                clipText.trimLeft().startsWith('[') ||
                clipText.trimLeft().startsWith('{') ||
                clipText.startsWith("TIPO:PROGRESSI_GYM");
            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (clipText.isNotEmpty && !formatoValido)
                  const Padding(
                    padding: EdgeInsets.only(bottom: 8),
                    child: Text(
                      "Il testo negli appunti non sembra un log valido.",
                      style: TextStyle(color: Colors.orange, fontSize: 12),
                    ),
                  ),
                TextField(
                  controller: pasteCtrl,
                  maxLines: 8,
                  style: const TextStyle(fontSize: 12, color: Colors.white),
                  decoration: const InputDecoration(
                    hintText:
                        "Incolla qui il JSON generato dall'app dell'atleta...",
                    border: OutlineInputBorder(),
                    filled: true,
                    fillColor: Colors.black26,
                  ),
                  onChanged: (v) => rawData = v,
                ),
              ],
            );
          },
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text(
              "ANNULLA",
              style: TextStyle(color: Colors.white54),
            ),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.amber,
              foregroundColor: Colors.black,
            ),
            onPressed: () {
              try {
                final (logs, clientName) = _validaEParseLogs(rawData.trim());
                setState(() {
                  widget.client.performanceLogs
                    ..clear()
                    ..addAll(logs);
                });
                widget.onUpdate();
                saveClientLogs(widget.client);
                Navigator.pop(c);
                final nome = clientName != null ? " di $clientName" : "";
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text("${logs.length} sessioni$nome importate!"),
                    backgroundColor: Colors.green,
                  ),
                );
                _tabController.animateTo(1);
              } catch (e) {
                _mostraErroreImportazione(e.toString());
              }
            },
            child: const Text("IMPORTA"),
          ),
        ],
      ),
    );
  }

  void _condividiSchedaFile() async {
    final routineList = widget.client.routine.map((e) => e.toJson()).toList();
    final sync = await syncConfig();
    final envelope = {
      'clientName': widget.client.name,
      'routine': routineList,
      if (sync != null) 'sync': {'repo': sync.repo, 'token': sync.token, 'id': syncIdFor(widget.client.id)},
    };
    final String jsonScheda = jsonEncode(envelope);
    final String contenutoFile = "TIPO:SCHEDA_GYM\n$jsonScheda";

    if (!kIsWeb && (Platform.isAndroid || Platform.isIOS)) {
      try {
        final tempDir = await getTemporaryDirectory();
        final fileName =
            '${widget.client.name.replaceAll(' ', '_')}_scheda.workout';
        final file = File('${tempDir.path}/$fileName');
        await file.writeAsString(contenutoFile, flush: true);
        await _gymFileChannel.invokeMethod('shareFile', {
          'path': file.path,
          'name': fileName,
        });
      } catch (e) {
        debugPrint("Errore condivisione file: $e");
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text("Errore condivisione. Usa 'Copia codice'."),
            ),
          );
        }
      }
    }
    // Sempre copia anche il JSON negli appunti come fallback web/Apple
    await Clipboard.setData(ClipboardData(text: jsonScheda));
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            "Scheda pronta: il file .workout si apre con GymApp o Gym Logbook. Codice copiato anche negli appunti (in GymApp: Template > Incolla codice).",
          ),
          backgroundColor: Colors.green,
        ),
      );
    }
  }

  void _apriArchivioEserciziPT(
    BuildContext context,
    StateSetter setS,
    Function(ExerciseInfo) onSelect, {
    void Function(List<ExerciseInfo>)? onSelectMany,
  }) {
    final picked = <ExerciseInfo>[];
    String? selectedCategory;
    String? selectedEquipment;
    String searchQuery = '';

    final List<ExerciseInfo> archiveAll = kAllExercises;

    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF1C1C1E),
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (c) => StatefulBuilder(
        builder: (ctx, setA) {
          final cats =
              archiveAll
                  .map((e) => e.category)
                  .toSet()
                  .where((c) => c.isNotEmpty)
                  .toList()
                ..sort();

          List<ExerciseInfo> filtered = selectedCategory != null
              ? archiveAll.where((e) => e.category == selectedCategory).toList()
              : archiveAll;

          if (selectedEquipment != null) {
            filtered = filtered
                .where((e) => exerciseEquipment(e) == selectedEquipment)
                .toList();
          }

          if (searchQuery.trim().length >= 2) {
            filtered = searchExercises(searchQuery, pool: filtered);
          }

          return Container(
            height: MediaQuery.of(ctx).size.height * 0.85,
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 40,
                    height: 4,
                    margin: const EdgeInsets.only(bottom: 12),
                    decoration: BoxDecoration(
                      color: Colors.white24,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                TextField(
                  style: const TextStyle(color: Colors.white),
                  decoration: InputDecoration(
                    hintText: 'Cerca esercizio...',
                    hintStyle: const TextStyle(color: Colors.white38),
                    prefixIcon: const Icon(Icons.search, color: Colors.white38),
                    filled: true,
                    fillColor: Colors.white10,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide.none,
                    ),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                  ),
                  onChanged: (v) => setA(() => searchQuery = v),
                ),
                const SizedBox(height: 10),
                const Text(
                  'GRUPPO MUSCOLARE',
                  style: TextStyle(
                    color: Colors.white38,
                    fontSize: 10,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.5,
                  ),
                ),
                const SizedBox(height: 4),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      _ptArchiveChip(
                        label: 'Tutti',
                        selected: selectedCategory == null,
                        onTap: () => setA(() => selectedCategory = null),
                      ),
                      ...cats.map(
                        (cat) => _ptArchiveChip(
                          label: cat,
                          selected: selectedCategory == cat,
                          onTap: () => setA(() => selectedCategory = cat),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                const Text(
                  'ATTREZZO',
                  style: TextStyle(
                    color: Colors.white38,
                    fontSize: 10,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.5,
                  ),
                ),
                const SizedBox(height: 4),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      _ptArchiveChip(
                        label: 'Corpo libero',
                        selected: selectedEquipment == 'corpo_libero',
                        onTap: () => setA(
                          () => selectedEquipment =
                              selectedEquipment == 'corpo_libero' ? null : 'corpo_libero',
                        ),
                      ),
                      _ptArchiveChip(
                        label: 'Manubri',
                        selected: selectedEquipment == 'manubri',
                        onTap: () => setA(
                          () => selectedEquipment =
                              selectedEquipment == 'manubri' ? null : 'manubri',
                        ),
                      ),
                      _ptArchiveChip(
                        label: 'Bilanciere',
                        selected: selectedEquipment == 'bilanciere',
                        onTap: () => setA(
                          () => selectedEquipment =
                              selectedEquipment == 'bilanciere' ? null : 'bilanciere',
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                Expanded(
                  child: GridView.builder(
                    // colonne secondo la larghezza (2 sul telefono, di più su schermi larghi)
                    gridDelegate:
                        const SliverGridDelegateWithMaxCrossAxisExtent(
                          maxCrossAxisExtent: 200,
                          childAspectRatio: 0.85,
                          mainAxisSpacing: 8,
                          crossAxisSpacing: 8,
                        ),
                    itemCount: filtered.length,
                    itemBuilder: (_, i) {
                      final ex = filtered[i];
                      final isPicked = picked.contains(ex);
                      return GestureDetector(
                        onTap: () {
                          if (onSelectMany != null) {
                            setA(() => isPicked ? picked.remove(ex) : picked.add(ex));
                            return;
                          }
                          Navigator.pop(c);
                          setS(() => onSelect(ex));
                        },
                        child: Container(
                          decoration: BoxDecoration(
                            color: Colors.white.withAlpha(20),
                            borderRadius: BorderRadius.circular(12),
                            border: isPicked
                                ? Border.all(color: Colors.amber, width: 2.5)
                                : null,
                          ),
                          child: Column(
                            children: [
                              Expanded(
                                child: Stack(fit: StackFit.expand, children: [
                                ClipRRect(
                                  borderRadius: const BorderRadius.vertical(
                                    top: Radius.circular(12),
                                  ),
                                  child: ex.gifFilename != null
                                      ? Image.asset(
                                          exerciseAnimationAssetPath(
                                            ex.gifFilename!,
                                          ),
                                          fit: BoxFit.cover,
                                          width: double.infinity,
                                          errorBuilder: (_, __, ___) =>
                                              const Center(
                                                child: Icon(
                                                  Icons.fitness_center,
                                                  color: Colors.white30,
                                                  size: 32,
                                                ),
                                              ),
                                        )
                                      : const Center(
                                          child: Icon(
                                            Icons.fitness_center,
                                            color: Colors.white30,
                                            size: 32,
                                          ),
                                        ),
                                ),
                                // ordine di selezione: gli esercizi entrano nel giorno in questo ordine
                                if (isPicked)
                                  Positioned(
                                    top: 6,
                                    right: 6,
                                    child: CircleAvatar(
                                      radius: 13,
                                      backgroundColor: Colors.amber,
                                      child: Text(
                                        '${picked.indexOf(ex) + 1}',
                                        style: const TextStyle(color: Colors.black, fontWeight: FontWeight.w900, fontSize: 13),
                                      ),
                                    ),
                                  ),
                                ]),
                              ),
                              Padding(
                                padding: const EdgeInsets.all(6),
                                child: Text(
                                  ex.name,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 11,
                                    fontWeight: FontWeight.w500,
                                  ),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  textAlign: TextAlign.center,
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
                if (onSelectMany != null && picked.isNotEmpty)
                  SafeArea(
                    top: false,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: SizedBox(
                        width: double.infinity,
                        child: ElevatedButton(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: Colors.amber,
                            foregroundColor: Colors.black,
                          ),
                          onPressed: () {
                            Navigator.pop(c);
                            onSelectMany(List.of(picked));
                          },
                          child: Text(
                            'Aggiungi ${picked.length}',
                            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _ptArchiveChip({
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        margin: const EdgeInsets.only(right: 8),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: selected ? Colors.amber.withAlpha(40) : Colors.white10,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: selected ? Colors.amber : Colors.white24,
            width: selected ? 1.5 : 1,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: selected ? Colors.amber : Colors.white60,
            fontSize: 12,
            fontWeight: selected ? FontWeight.bold : FontWeight.normal,
          ),
        ),
      ),
    );
  }
}

// ═══ PROGRESSI ATLETA ════════════════════════════════════════════════════════
// Dati: i log .gymlog (una voce per esercizio per allenamento). Metrica: 1RM
// stimato di Epley per sessione; per gli esercizi a corpo libero, reps massime.

Widget _noGifPlaceholder({double size = 70}) => Container(
  width: size,
  height: size,
  color: Colors.white10,
  child: Icon(Icons.fitness_center_rounded, color: Colors.white24, size: size * 0.4),
);

/// Miniatura GIF di un esercizio: stessa logica del costruttore scheda
/// (gifFilename esplicito, altrimenti catalogo per nome, altrimenti placeholder).
Widget _exerciseThumb(String name, String? gifFilename, double size) {
  final slug = gifFilename ?? findAnyExercise(name)?.gifSlug;
  if (slug == null) return _noGifPlaceholder(size: size);
  return Image.asset(
    exerciseAnimationAssetPath(slug),
    width: size,
    height: size,
    fit: BoxFit.cover,
    gaplessPlayback: true,
    errorBuilder: (_, _, _) => _noGifPlaceholder(size: size),
  );
}

double? _logNum(dynamic v) {
  if (v is num) return v.toDouble();
  if (v is String) return double.tryParse(v.trim().replaceAll(',', '.'));
  return null;
}

DateTime? _logDate(dynamic v) {
  if (v is String) return DateTime.tryParse(v.trim());
  if (v is int) return DateTime.fromMillisecondsSinceEpoch(v);
  return null;
}

String _normExName(String s) => s.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

class LoggedSet {
  final double w;
  final int r;
  const LoggedSet(this.w, this.r);

  /// Epley: con 0-1 ripetizioni il peso stesso.
  double get epley => r <= 1 ? w : w * (1 + r / 30);
}

/// Serie di un log; 'w' e 'r' possono essere int, double, stringhe o null.
List<LoggedSet> parseLoggedSets(dynamic series) {
  if (series is! List) return const [];
  return [
    for (final s in series)
      if (s is Map)
        LoggedSet(
          scala.max(0.0, _logNum(s['w']) ?? 0),
          scala.max(0, (_logNum(s['r']) ?? 0).round()),
        ),
  ];
}

/// 1RM stimato di una sessione: massimo sulle serie di (r <= 1 ? w : w·(1 + r/30)).
double estimated1RM(dynamic series) =>
    parseLoggedSets(series).fold(0.0, (m, s) => scala.max(m, s.epley));

class ExerciseSession {
  final DateTime? date;
  final String dayName;
  final List<LoggedSet> sets;

  /// 1RM stimato (kg) oppure reps massime se corpo libero.
  final double value;
  final LoggedSet best;
  const ExerciseSession({
    required this.date,
    required this.dayName,
    required this.sets,
    required this.value,
    required this.best,
  });
}

class ExerciseProgress {
  final String name;
  final bool bodyweight;

  /// In ordine cronologico, dalla più vecchia alla più recente.
  final List<ExerciseSession> sessions;
  const ExerciseProgress(this.name, this.bodyweight, this.sessions);

  String get unit => bodyweight ? 'reps' : 'kg';
  ExerciseSession get last => sessions.last;
  bool get hasTrend => sessions.length >= 2;
  double get delta => last.value - sessions.first.value;
  double get deltaPct {
    final f = sessions.first.value;
    if (f > 0) return delta / f * 100;
    return delta > 0 ? 100 : (delta < 0 ? -100 : 0);
  }

  /// 1 = in miglioramento, -1 = in calo, 0 = stabile (|variazione| < 1%) o sessione unica.
  int get trend => !hasTrend ? 0 : (deltaPct >= 1 ? 1 : (deltaPct <= -1 ? -1 : 0));
  double get record => sessions.fold(0.0, (m, s) => scala.max(m, s.value));
}

/// Raggruppa i log per esercizio e li ordina per miglioramento (variazione %
/// tra prima e ultima sessione, decrescente); gli esercizi con una sola
/// sessione vanno in fondo. I log senza 'date' restano nell'ordine di arrivo
/// (ereditano la data del log precedente).
List<ExerciseProgress> buildExerciseProgress(List<Map<String, dynamic>> logs) {
  DateTime? prev;
  final ordered = <({DateTime key, int idx, Map<String, dynamic> log})>[];
  for (var i = 0; i < logs.length; i++) {
    final d = _logDate(logs[i]['date']);
    if (d != null) prev = d;
    ordered.add((key: d ?? prev ?? DateTime(1970), idx: i, log: logs[i]));
  }
  ordered.sort((a, b) {
    final c = a.key.compareTo(b.key);
    return c != 0 ? c : a.idx.compareTo(b.idx);
  });

  final names = <String, String>{};
  final groups = <String, List<({Map<String, dynamic> log, List<LoggedSet> sets})>>{};
  for (final o in ordered) {
    final rawName = (o.log['exercise'] ?? '').toString().trim();
    final name = rawName.isEmpty ? 'Esercizio senza nome' : rawName;
    final sets = parseLoggedSets(o.log['series']).where((s) => s.w > 0 || s.r > 0).toList();
    if (sets.isEmpty) continue;
    final key = _normExName(name);
    names[key] = name; // nome dell'ultimo log
    (groups[key] ??= []).add((log: o.log, sets: sets));
  }

  final result = <ExerciseProgress>[];
  groups.forEach((key, entries) {
    final bodyweight = entries.every((e) => e.sets.every((s) => s.w <= 0));
    final sessions = [
      for (final e in entries)
        () {
          final best = e.sets.reduce(
            (a, b) => (bodyweight ? b.r > a.r : b.epley > a.epley) ? b : a,
          );
          return ExerciseSession(
            date: _logDate(e.log['date']),
            dayName: (e.log['dayName'] ?? '').toString().trim(),
            sets: e.sets,
            value: bodyweight ? best.r.toDouble() : best.epley,
            best: best,
          );
        }(),
    ];
    result.add(ExerciseProgress(names[key]!, bodyweight, sessions));
  });

  result.sort((a, b) {
    if (a.hasTrend != b.hasTrend) return a.hasTrend ? -1 : 1;
    if (a.hasTrend) {
      final c = b.deltaPct.compareTo(a.deltaPct);
      if (c != 0) return c;
    }
    return a.name.toLowerCase().compareTo(b.name.toLowerCase());
  });
  return result;
}

class ProgressSummary {
  final DateTime? lastDate;
  final String lastDayName;
  final int sessionsLast4Weeks, improving, stable, declining, single;
  const ProgressSummary({
    required this.lastDate,
    required this.lastDayName,
    required this.sessionsLast4Weeks,
    required this.improving,
    required this.stable,
    required this.declining,
    required this.single,
  });
}

ProgressSummary buildProgressSummary(
  List<Map<String, dynamic>> logs,
  List<ExerciseProgress> exercises,
  DateTime now,
) {
  DateTime? lastDate;
  var lastDayName = logs.isEmpty ? '' : (logs.last['dayName'] ?? '').toString().trim();
  final recent = <String>{};
  final from = now.subtract(const Duration(days: 28));
  for (final log in logs) {
    final d = _logDate(log['date']);
    if (d == null) continue;
    final day = (log['dayName'] ?? '').toString().trim();
    if (lastDate == null || !d.isBefore(lastDate)) {
      lastDate = d;
      lastDayName = day;
    }
    if (d.isAfter(from)) {
      final sid = (log['session_id'] ?? '').toString();
      recent.add(sid.isNotEmpty ? sid : '${d.year}-${d.month}-${d.day}|$day');
    }
  }
  final multi = exercises.where((e) => e.hasTrend);
  return ProgressSummary(
    lastDate: lastDate,
    lastDayName: lastDayName,
    sessionsLast4Weeks: recent.length,
    improving: multi.where((e) => e.trend > 0).length,
    stable: multi.where((e) => e.trend == 0).length,
    declining: multi.where((e) => e.trend < 0).length,
    single: exercises.length - multi.length,
  );
}

const _kGiorniIt = ['lun', 'mar', 'mer', 'gio', 'ven', 'sab', 'dom'];
const _kMesiIt = ['gen', 'feb', 'mar', 'apr', 'mag', 'giu', 'lug', 'ago', 'set', 'ott', 'nov', 'dic'];

/// "lun 8 dic" (con l'anno se diverso da quello corrente).
String formatDataIt(DateTime d, {DateTime? now}) {
  final y = (now ?? DateTime.now()).year == d.year ? '' : ' ${d.year}';
  return '${_kGiorniIt[d.weekday - 1]} ${d.day} ${_kMesiIt[d.month - 1]}$y';
}

String _dataBreveIt(DateTime d) => '${d.day} ${_kMesiIt[d.month - 1]}';

String _relativoIt(DateTime d, DateTime now) {
  final days = DateTime(now.year, now.month, now.day)
      .difference(DateTime(d.year, d.month, d.day))
      .inDays;
  if (days < 0) return '';
  if (days == 0) return 'oggi';
  if (days == 1) return 'ieri';
  return '$days giorni fa';
}

/// Numero all'italiana: 82.5 → "82,5", 80.0 → "80".
String fmtNumIt(num v, {int decimals = 1}) {
  var s = v.toStringAsFixed(decimals);
  if (s.contains('.')) s = s.replaceFirst(RegExp(r'\.?0+$'), '');
  if (s == '-0') s = '0';
  return s.replaceAll('.', ',');
}

const _kCard = Color(0xFF1E1E1E);
const _kUp = Colors.greenAccent;
const _kDown = Colors.redAccent;
const _kFlat = Colors.white54;

Color _trendColor(int t) => t > 0 ? _kUp : (t < 0 ? _kDown : _kFlat);
IconData _trendIcon(int t) =>
    t > 0 ? Icons.trending_up_rounded : (t < 0 ? Icons.trending_down_rounded : Icons.trending_flat_rounded);

/// Chip singolo (kg e reps vanno SEMPRE in chip separati).
class _ValueChip extends StatelessWidget {
  final String text;
  final bool accent;
  const _ValueChip(this.text, {this.accent = false});

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
    decoration: BoxDecoration(
      color: accent ? Colors.amber.withAlpha(38) : Colors.white.withAlpha(16),
      borderRadius: BorderRadius.circular(8),
      border: Border.all(color: accent ? Colors.amber.withAlpha(150) : Colors.white12),
    ),
    child: Text(
      text,
      maxLines: 1,
      style: TextStyle(
        color: accent ? Colors.amber : Colors.white,
        fontSize: 14,
        fontWeight: FontWeight.w700,
      ),
    ),
  );
}

List<Widget> _setChips(LoggedSet s, bool bodyweight, {bool accent = false}) => [
  if (!bodyweight) _ValueChip('${fmtNumIt(s.w, decimals: 2)} kg', accent: accent),
  _ValueChip('${s.r} reps', accent: accent),
];

/// Variazione rispetto alla prima sessione, colorata.
Widget _deltaBadge(ExerciseProgress p, {double fontSize = 13}) {
  if (!p.hasTrend) {
    return Text(
      'Una sola sessione',
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(color: Colors.white38, fontSize: fontSize),
    );
  }
  final color = _trendColor(p.trend);
  final sign = p.delta > 0 ? '+' : '';
  final pct = p.deltaPct.round();
  final dec = p.bodyweight ? 0 : 1;
  return Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(_trendIcon(p.trend), color: color, size: fontSize + 5),
      const SizedBox(width: 4),
      Flexible(
        child: Text(
          '$sign${fmtNumIt(p.delta, decimals: dec)} ${p.unit} · ${pct > 0 ? '+' : ''}$pct%',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: color, fontSize: fontSize, fontWeight: FontWeight.w700),
        ),
      ),
    ],
  );
}

/// Asse Y con passo "tondo" (1, 2, 2.5, 5, 10 × 10^n), minimo 1.
({double min, double max, double step}) _niceRange(List<double> values) {
  var lo = values.reduce(scala.min), hi = values.reduce(scala.max);
  if (hi - lo < 1e-9) {
    lo -= 1;
    hi += 1;
  }
  final raw = (hi - lo) / 4;
  final mag = scala.pow(10, (scala.log(raw) / scala.ln10).floor()).toDouble();
  final f = raw / mag;
  final nice = f <= 1 ? 1 : (f <= 2 ? 2 : (f <= 2.5 ? 2.5 : (f <= 5 ? 5 : 10)));
  final step = scala.max(1.0, nice * mag);
  var min = (lo / step).floor() * step;
  var max = (hi / step).ceil() * step;
  if (min == lo && min - step >= 0) min -= step;
  if (max == hi) max += step;
  return (min: scala.max(0.0, min), max: max, step: step);
}

class _Sparkline extends StatelessWidget {
  final List<double> values;
  final Color color;
  const _Sparkline(this.values, this.color);

  @override
  Widget build(BuildContext context) {
    if (values.length < 2) {
      return const Center(child: Icon(Icons.more_horiz_rounded, color: Colors.white24, size: 20));
    }
    final lo = values.reduce(scala.min), hi = values.reduce(scala.max);
    final pad = hi - lo < 1e-9 ? 1.0 : (hi - lo) * 0.15;
    return LineChart(
      LineChartData(
        minX: 0,
        maxX: values.length - 1.0,
        minY: lo - pad,
        maxY: hi + pad,
        lineTouchData: const LineTouchData(enabled: false),
        titlesData: const FlTitlesData(show: false),
        gridData: const FlGridData(show: false),
        borderData: FlBorderData(show: false),
        lineBarsData: [
          LineChartBarData(
            spots: [for (var i = 0; i < values.length; i++) FlSpot(i.toDouble(), values[i])],
            color: color,
            barWidth: 2,
            isStrokeCapRound: true,
            dotData: const FlDotData(show: false),
            belowBarData: BarAreaData(show: hi - lo > 1e-9, color: color.withAlpha(30)),
          ),
        ],
      ),
      duration: Duration.zero,
    );
  }
}

/// Grafico grande: asse X con le date, asse Y con i valori, tooltip al tocco.
class _ProgressChart extends StatelessWidget {
  final ExerciseProgress p;
  const _ProgressChart(this.p);

  @override
  Widget build(BuildContext context) {
    final s = p.sessions;
    final values = [for (final x in s) x.value];
    final r = _niceRange(values);
    final dec = p.bodyweight ? 0 : 1;
    return LayoutBuilder(
      builder: (context, c) {
        final maxLabels = scala.max(2, ((c.maxWidth - 44) / 58).floor());
        final xStep = scala.max(1, (s.length / maxLabels).ceil()).toDouble();
        return LineChart(
          LineChartData(
            minX: 0,
            maxX: s.length - 1.0,
            minY: r.min,
            maxY: r.max,
            gridData: FlGridData(
              drawVerticalLine: false,
              horizontalInterval: r.step,
              getDrawingHorizontalLine: (_) => const FlLine(color: Colors.white10, strokeWidth: 1),
            ),
            borderData: FlBorderData(
              show: true,
              border: const Border(
                left: BorderSide(color: Colors.white24),
                bottom: BorderSide(color: Colors.white24),
              ),
            ),
            titlesData: FlTitlesData(
              topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
              rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
              leftTitles: AxisTitles(
                sideTitles: SideTitles(
                  showTitles: true,
                  reservedSize: 44,
                  interval: r.step,
                  minIncluded: false,
                  maxIncluded: false,
                  getTitlesWidget: (v, meta) => SideTitleWidget(
                    meta: meta,
                    child: Text(
                      fmtNumIt(v),
                      style: const TextStyle(color: Colors.white54, fontSize: 11),
                    ),
                  ),
                ),
              ),
              bottomTitles: AxisTitles(
                sideTitles: SideTitles(
                  showTitles: true,
                  reservedSize: 28,
                  interval: xStep,
                  maxIncluded: false,
                  getTitlesWidget: (v, meta) {
                    final i = v.round();
                    if ((v - i).abs() > 0.01 || i < 0 || i >= s.length) {
                      return const SizedBox.shrink();
                    }
                    final d = s[i].date;
                    return SideTitleWidget(
                      meta: meta,
                      fitInside: SideTitleFitInsideData.fromTitleMeta(meta),
                      child: Text(
                        d != null ? _dataBreveIt(d) : '#${i + 1}',
                        style: const TextStyle(color: Colors.white54, fontSize: 11),
                      ),
                    );
                  },
                ),
              ),
            ),
            lineTouchData: LineTouchData(
              touchTooltipData: LineTouchTooltipData(
                getTooltipColor: (_) => const Color(0xFF2C2C2E),
                tooltipBorderRadius: BorderRadius.circular(10),
                fitInsideHorizontally: true,
                fitInsideVertically: true,
                maxContentWidth: 160,
                getTooltipItems: (spots) => [
                  for (final sp in spots)
                    () {
                      final ses = s[sp.x.round().clamp(0, s.length - 1)];
                      final d = ses.date;
                      return LineTooltipItem(
                        '${d != null ? formatDataIt(d) : 'Sessione ${sp.x.round() + 1}'}\n',
                        const TextStyle(color: Colors.white70, fontSize: 12),
                        children: [
                          TextSpan(
                            text: p.bodyweight
                                ? '${ses.value.round()} reps'
                                : '1RM ${fmtNumIt(ses.value, decimals: dec)} kg',
                            style: const TextStyle(
                              color: Colors.amber,
                              fontSize: 14,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ],
                      );
                    }(),
                ],
              ),
            ),
            lineBarsData: [
              LineChartBarData(
                spots: [for (var i = 0; i < s.length; i++) FlSpot(i.toDouble(), values[i])],
                color: Colors.amber,
                barWidth: 3,
                isStrokeCapRound: true,
                dotData: const FlDotData(show: false),
                belowBarData: BarAreaData(show: true, color: Colors.amber.withAlpha(28)),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// Scheda PROGRESSI della pagina atleta.
class ProgressiTab extends StatelessWidget {
  final List<Map<String, dynamic>> logs;
  final List<WorkoutDay> routine;
  final VoidCallback onImport;
  final DateTime? now;
  const ProgressiTab({
    super.key,
    required this.logs,
    required this.routine,
    required this.onImport,
    this.now,
  });

  static const double _maxContent = 1100;

  @override
  Widget build(BuildContext context) {
    final now = this.now ?? DateTime.now();
    final exercises = buildExerciseProgress(logs);
    final summary = buildProgressSummary(logs, exercises, now);
    final gifs = <String, String>{
      for (final d in routine)
        for (final e in d.exercises)
          if (e.gifFilename != null) _normExName(e.name): e.gifFilename!,
    };

    return LayoutBuilder(
      builder: (context, c) {
        final hPad = scala.max(12.0, (c.maxWidth - _maxContent) / 2);
        final inner = c.maxWidth - 2 * hPad;
        final twoCols = inner >= 640;
        const gap = 12.0;
        final itemW = twoCols ? ((inner - gap) / 2).floorToDouble() : inner;

        return ListView(
          padding: EdgeInsets.fromLTRB(hPad, 15, hPad, 32),
          children: [
            ElevatedButton.icon(
              onPressed: onImport,
              icon: const Icon(Icons.download),
              label: const Text("AGGIORNA STORICO / IMPORTA LOG"),
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.amber,
                foregroundColor: Colors.black,
              ),
            ),
            const SizedBox(height: 16),
            if (logs.isEmpty)
              const Padding(
                padding: EdgeInsets.all(40),
                child: Text(
                  "Nessun dato presente. Clicca su Aggiorna per caricare i log dell'atleta.",
                  textAlign: TextAlign.center,
                ),
              )
            else ...[
              _SummaryCard(summary: summary, now: now, wide: inner >= 600),
              const SizedBox(height: 12),
              _AssessmentCard(exercises: exercises, summary: summary, gifs: gifs, now: now),
              const SizedBox(height: 22),
              const Text(
                'ESERCIZI',
                style: TextStyle(
                  color: Colors.amber,
                  fontWeight: FontWeight.bold,
                  letterSpacing: 1.5,
                ),
              ),
              const SizedBox(height: 2),
              const Text(
                'Dal miglioramento più grande · 1RM stimato rispetto alla prima sessione',
                style: TextStyle(color: Colors.white38, fontSize: 12),
              ),
              const SizedBox(height: 10),
              if (exercises.isEmpty)
                const Padding(
                  padding: EdgeInsets.all(24),
                  child: Text(
                    'Nei log non ci sono serie con peso o ripetizioni.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Colors.white54),
                  ),
                )
              else
                Wrap(
                  spacing: gap,
                  runSpacing: gap,
                  children: [
                    for (final e in exercises)
                      SizedBox(
                        width: itemW,
                        child: _ExerciseProgressCard(
                          progress: e,
                          gifFilename: gifs[_normExName(e.name)],
                          now: now,
                        ),
                      ),
                  ],
                ),
            ],
          ],
        );
      },
    );
  }
}

class _SummaryCard extends StatelessWidget {
  final ProgressSummary summary;
  final DateTime now;
  final bool wide;
  const _SummaryCard({required this.summary, required this.now, required this.wide});

  Widget _label(String t) => Text(
    t,
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
    style: const TextStyle(color: Colors.white54, fontSize: 12),
  );

  Widget _big(String t, {Color color = Colors.white}) => FittedBox(
    fit: BoxFit.scaleDown,
    alignment: Alignment.centerLeft,
    child: Text(
      t,
      maxLines: 1,
      style: TextStyle(color: color, fontSize: 22, fontWeight: FontWeight.bold),
    ),
  );

  Widget _trendItem(int t, int n, String label) => Expanded(
    child: Column(
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(_trendIcon(t), color: _trendColor(t), size: 20),
            const SizedBox(width: 4),
            Text(
              '$n',
              style: TextStyle(color: _trendColor(t), fontSize: 22, fontWeight: FontWeight.bold),
            ),
          ],
        ),
        Text(
          label,
          textAlign: TextAlign.center,
          maxLines: 2,
          style: const TextStyle(color: Colors.white54, fontSize: 12),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final s = summary;
    final d = s.lastDate;
    final rel = d != null ? _relativoIt(d, now) : '';
    final last = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _label('Ultimo allenamento'),
        const SizedBox(height: 4),
        _big(d != null ? formatDataIt(d, now: now) : 'Data non disponibile'),
        Text(
          [if (s.lastDayName.isNotEmpty) s.lastDayName, if (rel.isNotEmpty) rel].join(' · '),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(color: Colors.amber, fontSize: 13, fontWeight: FontWeight.w600),
        ),
      ],
    );
    final month = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _label('Ultime 4 settimane'),
        const SizedBox(height: 4),
        _big('${s.sessionsLast4Weeks}'),
        Text(
          s.sessionsLast4Weeks == 1 ? 'allenamento' : 'allenamenti',
          style: const TextStyle(color: Colors.white54, fontSize: 13),
        ),
      ],
    );
    final trends = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _trendItem(1, s.improving, 'in miglioramento'),
        _trendItem(0, s.stable, 'stabili'),
        _trendItem(-1, s.declining, 'in calo'),
      ],
    );

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(color: _kCard, borderRadius: BorderRadius.circular(16)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Icon(Icons.insights_rounded, color: Colors.amber, size: 18),
              SizedBox(width: 6),
              Text(
                'RIEPILOGO',
                style: TextStyle(color: Colors.amber, fontWeight: FontWeight.bold, letterSpacing: 1.5),
              ),
            ],
          ),
          const SizedBox(height: 14),
          if (wide)
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(flex: 3, child: last),
                Expanded(flex: 2, child: month),
                Expanded(flex: 4, child: trends),
              ],
            )
          else ...[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(flex: 3, child: last),
                const SizedBox(width: 12),
                Expanded(flex: 2, child: month),
              ],
            ),
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 12),
              child: Divider(height: 1, color: Colors.white10),
            ),
            trends,
          ],
          if (s.single > 0) ...[
            const SizedBox(height: 10),
            Text(
              s.single == 1
                  ? '1 esercizio con una sola sessione (senza confronto)'
                  : '${s.single} esercizi con una sola sessione (senza confronto)',
              style: const TextStyle(color: Colors.white38, fontSize: 11),
            ),
          ],
        ],
      ),
    );
  }
}

const _kSigLabel = {
  ExSignal.record: 'Record',
  ExSignal.drop: 'Calo improvviso',
  ExSignal.decline: 'In calo',
  ExSignal.stall: 'Fermo',
  ExSignal.irregular: 'Irregolare',
  ExSignal.outlier: 'Valore anomalo',
};
const _kSigHint = {
  ExSignal.drop: "ultima sessione oltre il 10% sotto la precedente",
  ExSignal.decline: "il meglio delle ultime 3 sessioni è sotto il record precedente",
  ExSignal.stall: "4 sessioni senza superare il record",
  ExSignal.irregular: "sbalzi forti su e giù nelle ultime sessioni",
  ExSignal.outlier: "una sessione fuori scala: controllare il peso inserito",
};

Color _sigColor(ExSignal s) => s == ExSignal.record
    ? _kUp
    : (s == ExSignal.irregular || s == ExSignal.outlier ? Colors.orangeAccent : _kDown);

Widget _sigChip(ExSignal s) => Container(
  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
  decoration: BoxDecoration(
    color: _sigColor(s).withAlpha(30),
    borderRadius: BorderRadius.circular(20),
    border: Border.all(color: _sigColor(s).withAlpha(120)),
  ),
  child: Text(
    _kSigLabel[s]!,
    style: TextStyle(color: _sigColor(s), fontSize: 11, fontWeight: FontWeight.w700),
  ),
);

/// Valutazione generale dell'atleta + esercizi da guardare (calo, fermi, irregolari, valori anomali).
class _AssessmentCard extends StatelessWidget {
  final List<ExerciseProgress> exercises;
  final ProgressSummary summary;
  final Map<String, String> gifs;
  final DateTime now;
  const _AssessmentCard({required this.exercises, required this.summary, required this.gifs, required this.now});

  @override
  Widget build(BuildContext context) {
    final s = summary;
    final withTrend = s.improving + s.stable + s.declining;
    final score = athleteScore(
      improving: s.improving,
      declining: s.declining,
      withTrend: withTrend,
      sessions28: s.sessionsLast4Weeks,
    );
    final (level, color) = score >= 75
        ? ('Ottimo', _kUp)
        : score >= 55
        ? ('Buono', Colors.lightGreenAccent)
        : score >= 35
        ? ('Da seguire', Colors.orangeAccent)
        : ('In difficoltà', _kDown);
    final idle = s.lastDate == null
        ? 0
        : DateTime(now.year, now.month, now.day)
              .difference(DateTime(s.lastDate!.year, s.lastDate!.month, s.lastDate!.day))
              .inDays;
    final flagged = <(ExerciseProgress, List<ExSignal>)>[];
    final records = <String>[];
    for (final e in exercises) {
      final sig = exerciseSignals([for (final x in e.sessions) x.value]);
      if (sig.contains(ExSignal.record)) records.add(e.name);
      final bad = sig.where((x) => x != ExSignal.record).toList();
      if (bad.isNotEmpty) flagged.add((e, bad));
    }
    flagged.sort((a, b) => a.$2.first.index.compareTo(b.$2.first.index));
    const muted = TextStyle(color: Colors.white54, fontSize: 12);

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(color: _kCard, borderRadius: BorderRadius.circular(16)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Icon(Icons.fact_check_rounded, color: Colors.amber, size: 18),
              SizedBox(width: 6),
              Text(
                'VALUTAZIONE',
                style: TextStyle(color: Colors.amber, fontWeight: FontWeight.bold, letterSpacing: 1.5),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Text('$score', style: TextStyle(color: color, fontSize: 34, fontWeight: FontWeight.w900)),
              const Text('/100', style: TextStyle(color: Colors.white38, fontSize: 14)),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(level, style: TextStyle(color: color, fontSize: 17, fontWeight: FontWeight.w800)),
                    Text(
                      '${s.improving} di $withTrend esercizi in crescita · '
                      '${fmtNumIt(s.sessionsLast4Weeks / 4)} allenamenti a settimana',
                      style: muted,
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: score / 100,
              minHeight: 6,
              color: color,
              backgroundColor: Colors.white10,
            ),
          ),
          if (idle >= 10) ...[
            const SizedBox(height: 10),
            Text(
              'Nessun allenamento da $idle giorni',
              style: const TextStyle(color: _kDown, fontSize: 13, fontWeight: FontWeight.w700),
            ),
          ],
          if (records.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(
              'Record nell\'ultima sessione: ${records.join(', ')}',
              style: const TextStyle(color: _kUp, fontSize: 12),
            ),
          ],
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 12),
            child: Divider(height: 1, color: Colors.white10),
          ),
          Text(
            flagged.isEmpty ? 'Nessun esercizio da segnalare' : 'DA GUARDARE (${flagged.length})',
            style: const TextStyle(color: Colors.white70, fontSize: 12, fontWeight: FontWeight.bold, letterSpacing: 1),
          ),
          for (final (e, sig) in flagged)
            InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => ExerciseProgressPage(progress: e, gifFilename: gifs[_normExName(e.name)], now: now),
                ),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Row(
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: _exerciseThumb(e.name, gifs[_normExName(e.name)], 40),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            e.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
                          ),
                          Text(_kSigHint[sig.first]!, maxLines: 2, overflow: TextOverflow.ellipsis, style: muted),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    _sigChip(sig.first),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _ExerciseProgressCard extends StatelessWidget {
  final ExerciseProgress progress;
  final String? gifFilename;
  final DateTime now;
  const _ExerciseProgressCard({required this.progress, required this.gifFilename, required this.now});

  @override
  Widget build(BuildContext context) {
    final p = progress;
    final last = p.last;
    final n = p.sessions.length;
    final sig = exerciseSignals([for (final s in p.sessions) s.value]);
    final sub = [
      if (last.date != null) formatDataIt(last.date!, now: now),
      if (last.dayName.isNotEmpty) last.dayName,
      '$n ${n == 1 ? 'sessione' : 'sessioni'}',
    ].join(' · ');

    return Material(
      color: _kCard,
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => ExerciseProgressPage(progress: p, gifFilename: gifFilename, now: now),
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: _exerciseThumb(p.name, gifFilename, 60),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      p.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      sub,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white38, fontSize: 11),
                    ),
                    const SizedBox(height: 6),
                    Wrap(spacing: 6, runSpacing: 4, children: _setChips(last.best, p.bodyweight)),
                    const SizedBox(height: 6),
                    _deltaBadge(p),
                    if (sig.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Wrap(spacing: 6, runSpacing: 4, children: [for (final x in sig) _sigChip(x)]),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                width: 56,
                height: 36,
                child: _Sparkline([for (final s in p.sessions) s.value], _trendColor(p.trend)),
              ),
              const Icon(Icons.chevron_right_rounded, color: Colors.white24, size: 20),
            ],
          ),
        ),
      ),
    );
  }
}

/// Dettaglio esercizio: grafico grande + storico sessione per sessione.
class ExerciseProgressPage extends StatelessWidget {
  final ExerciseProgress progress;
  final String? gifFilename;
  final DateTime? now;
  const ExerciseProgressPage({super.key, required this.progress, this.gifFilename, this.now});

  @override
  Widget build(BuildContext context) {
    final p = progress;
    final now = this.now ?? DateTime.now();
    final dec = p.bodyweight ? 0 : 1;
    String val(double v) => '${fmtNumIt(v, decimals: dec)} ${p.unit}';

    return Scaffold(
      appBar: AppBar(title: Text(p.name, overflow: TextOverflow.ellipsis)),
      body: LayoutBuilder(
        builder: (context, c) {
          final hPad = scala.max(12.0, (c.maxWidth - 900) / 2);
          final wide = c.maxWidth >= 600;
          return ListView(
            padding: EdgeInsets.fromLTRB(hPad, 16, hPad, 32),
            children: [
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(color: _kCard, borderRadius: BorderRadius.circular(16)),
                child: Row(
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(12),
                      child: _exerciseThumb(p.name, gifFilename, wide ? 96 : 76),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            p.bodyweight ? 'Ripetizioni massime · corpo libero' : '1RM stimato (Epley)',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: Colors.white54, fontSize: 12),
                          ),
                          const SizedBox(height: 2),
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: Alignment.centerLeft,
                            child: Text(
                              val(p.last.value),
                              style: const TextStyle(
                                color: Colors.amber,
                                fontSize: 28,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                          const SizedBox(height: 2),
                          _deltaBadge(p, fontSize: 14),
                          const SizedBox(height: 2),
                          Text(
                            'Record: ${val(p.record)}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: Colors.white38, fontSize: 12),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              Container(
                height: wide ? 320 : 240,
                padding: const EdgeInsets.fromLTRB(6, 18, 18, 8),
                decoration: BoxDecoration(color: _kCard, borderRadius: BorderRadius.circular(16)),
                child: p.hasTrend
                    ? _ProgressChart(p)
                    : const Center(
                        child: Padding(
                          padding: EdgeInsets.all(16),
                          child: Text(
                            'Serve almeno una seconda sessione per vedere l\'andamento.',
                            textAlign: TextAlign.center,
                            style: TextStyle(color: Colors.white54),
                          ),
                        ),
                      ),
              ),
              const SizedBox(height: 22),
              Text(
                'STORICO · ${p.sessions.length} ${p.sessions.length == 1 ? 'SESSIONE' : 'SESSIONI'}',
                style: const TextStyle(color: Colors.amber, fontWeight: FontWeight.bold, letterSpacing: 1.5),
              ),
              const SizedBox(height: 10),
              for (final s in p.sessions.reversed) _sessionCard(s, p, now, val),
            ],
          );
        },
      ),
    );
  }

  Widget _sessionCard(ExerciseSession s, ExerciseProgress p, DateTime now, String Function(double) val) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: _kCard, borderRadius: BorderRadius.circular(14)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.event_rounded, color: Colors.amber, size: 16),
              const SizedBox(width: 6),
              Expanded(
                child: Text.rich(
                  TextSpan(
                    text: s.date != null ? formatDataIt(s.date!, now: now) : 'Data non disponibile',
                    style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.bold),
                    children: [
                      if (s.dayName.isNotEmpty)
                        TextSpan(
                          text: '   ${s.dayName}',
                          style: const TextStyle(color: Colors.white54, fontSize: 13, fontWeight: FontWeight.normal),
                        ),
                    ],
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                p.bodyweight ? val(s.value) : '1RM ${val(s.value)}',
                style: const TextStyle(color: Colors.amber, fontSize: 12, fontWeight: FontWeight.w700),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 18,
            runSpacing: 8,
            children: [
              for (var i = 0; i < s.sets.length; i++)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      width: 30,
                      child: Text(
                        'S${i + 1}',
                        style: const TextStyle(color: Colors.white54, fontSize: 13, fontWeight: FontWeight.bold),
                      ),
                    ),
                    for (final (j, chip) in _setChips(
                      s.sets[i],
                      p.bodyweight,
                      accent: identical(s.sets[i], s.best),
                    ).indexed) ...[
                      if (j > 0) const SizedBox(width: 6),
                      chip,
                    ],
                  ],
                ),
            ],
          ),
        ],
      ),
    );
  }
}

// ── GIF Picker Bottom Sheet ────────────────────────────────────────────────────
class _GifPickerSheet extends StatefulWidget {
  final String initialQuery;
  final String? currentSlug;
  const _GifPickerSheet({required this.initialQuery, this.currentSlug});

  @override
  State<_GifPickerSheet> createState() => _GifPickerSheetState();
}

class _GifPickerSheetState extends State<_GifPickerSheet> {
  late final TextEditingController _searchCtrl;
  List<ExerciseInfo> _results = [];

  @override
  void initState() {
    super.initState();
    _searchCtrl = TextEditingController(text: widget.initialQuery);
    _filter(widget.initialQuery);
  }

  void _filter(String q) {
    setState(() {
      _results = q.trim().length < 2
          ? kGifCatalog.toList()
          : searchExercises(q, pool: kGifCatalog);
    });
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return DraggableScrollableSheet(
      initialChildSize: 0.85,
      maxChildSize: 0.95,
      minChildSize: 0.5,
      expand: false,
      builder: (_, scrollCtrl) => Column(
        children: [
          const SizedBox(height: 12),
          Container(
            width: 36,
            height: 4,
            decoration: BoxDecoration(
              color: Colors.white12,
              borderRadius: BorderRadius.circular(10),
            ),
          ),
          const SizedBox(height: 12),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: TextField(
              controller: _searchCtrl,
              autofocus: true,
              decoration: InputDecoration(
                hintText: 'Cerca GIF esercizio...',
                prefixIcon: const Icon(Icons.search_rounded),
                filled: true,
                fillColor: Colors.white10,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide.none,
                ),
                suffixIcon: _searchCtrl.text.isNotEmpty
                    ? IconButton(
                        icon: const Icon(Icons.clear_rounded),
                        onPressed: () {
                          _searchCtrl.clear();
                          _filter('');
                        },
                      )
                    : null,
              ),
              onChanged: _filter,
            ),
          ),
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(
              '${_results.length} risultati',
              style: const TextStyle(color: Colors.white38, fontSize: 12),
            ),
          ),
          const SizedBox(height: 4),
          Expanded(
            child: GridView.builder(
              controller: scrollCtrl,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 3,
                crossAxisSpacing: 8,
                mainAxisSpacing: 8,
                childAspectRatio: 0.85,
              ),
              itemCount: _results.length,
              itemBuilder: (_, i) {
                final e = _results[i];
                final isSelected = e.gifSlug == widget.currentSlug;
                return GestureDetector(
                  onTap: () => Navigator.pop(context, e.gifSlug),
                  child: Column(
                    children: [
                      Expanded(
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(10),
                          child: Container(
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(10),
                              border: isSelected
                                  ? Border.all(color: Colors.amber, width: 2)
                                  : null,
                            ),
                            child: Image.asset(
                              exerciseAnimationAssetPath(e.gifSlug),
                              fit: BoxFit.cover,
                              width: double.infinity,
                              errorBuilder: (_, __, ___) => Container(
                                color: Colors.white10,
                                child: const Icon(
                                  Icons.fitness_center_rounded,
                                  color: Colors.white24,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        e.name,
                        maxLines: 2,
                        textAlign: TextAlign.center,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: isSelected ? Colors.amber : Colors.white70,
                          fontSize: 9,
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// Editor di un esercizio della scheda del cliente: pannello a tutta altezza con storico del
/// cliente su quell'esercizio (carichi suggeriti per serie), selettori rapidi e effetto sul volume.
class _ExerciseEditor extends StatefulWidget {
  const _ExerciseEditor({
    required this.client,
    required this.dayIdx,
    this.editIndex,
    required this.schemes,
    required this.openArchive,
    required this.onSave,
    required this.onSaveMany,
  });
  final Client client;
  final int dayIdx;
  final int? editIndex;
  final List<Map<String, dynamic>> schemes;
  final void Function(BuildContext, StateSetter, Function(ExerciseInfo), {void Function(List<ExerciseInfo>)? onSelectMany})
      openArchive;

  /// Aggiunge (editIndex null) o sostituisce l'esercizio nel giorno; linkPrev = in superserie col precedente.
  final void Function(ExerciseConfig, bool linkPrev) onSave;
  final void Function(List<ExerciseConfig>) onSaveMany;

  @override
  State<_ExerciseEditor> createState() => _ExerciseEditorState();
}

const kNoteTags = ['RIR 2', 'RIR 1', 'Ultima serie a cedimento', 'Eccentrica 3 s', 'Fermo 1 s', 'Esplosivo in salita'];

String fmtSec(int s) => s < 60 ? '$s s' : '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';

/// Carico per [r] ripetizioni dato il 1RM stimato (Epley inverso), arrotondato a 2,5 kg.
// ponytail: Epley attendibile fino a ~12 reps, oltre il carico è solo indicativo
double kgForReps(double oneRm, int r) => ((r <= 1 ? oneRm : oneRm / (1 + r / 30)) / 2.5).round() * 2.5;

class _ExerciseEditorState extends State<_ExerciseEditor> {
  late final ExerciseConfig? _old =
      widget.editIndex == null ? null : widget.client.routine[widget.dayIdx].exercises[widget.editIndex!];
  late final _name = TextEditingController(text: _old?.name ?? '');
  final _nameFocus = FocusNode();
  late final _note = TextEditingController(text: _old?.notePT ?? '');
  late final _reps = List.generate(
    10,
    (i) => TextEditingController(
      text: '${_old?.isCardio == false ? (i < _old!.repsList.length ? _old.repsList[i] : _old.repsList.last) : 10}',
    ),
  );
  final _repsFocus = List.generate(10, (_) => FocusNode());
  late final _progress = buildExerciseProgress(widget.client.performanceLogs);
  late String? _gif = _old?.gifFilename;
  late bool _cardio = _old?.isCardio ?? false;
  late int _cardioSec = _old?.isCardio == true ? _old!.cardioSeconds : 600;
  late int _sets = _old?.isCardio == false ? _old!.targetSets.clamp(1, 10) : 3;
  late int _rec = _old?.recoveryTime ?? 90;
  late int _pause = _old?.interExercisePause ?? 120;
  List<ExerciseConfig> get _dayEx => widget.client.routine[widget.dayIdx].exercises;
  /// Esercizio prima di questo nel giorno (per un nuovo: l'ultimo).
  ExerciseConfig? get _prev {
    final i = (widget.editIndex ?? _dayEx.length) - 1;
    return i >= 0 && i < _dayEx.length ? _dayEx[i] : null;
  }
  late bool _linkPrev = widget.editIndex != null && collegati(_dayEx, widget.editIndex! - 1);
  // nuovo esercizio in un giorno vuoto: avvicinamento acceso, come il primo esercizio in gym_app
  late bool _warmup = _old?.warmup ?? widget.client.routine[widget.dayIdx].exercises.isEmpty;
  String? _nameError;
  int _added = 0;

  @override
  void dispose() {
    for (final c in [_name, _note, ..._reps]) {
      c.dispose();
    }
    for (final f in [_nameFocus, ..._repsFocus]) {
      f.dispose();
    }
    super.dispose();
  }

  ExerciseInfo? get _info =>
      (_gif != null ? findByGifSlug(_gif!) : null) ?? (_name.text.trim().isEmpty ? null : findAnyExercise(_name.text.trim()));

  ExerciseProgress? get _hist {
    final k = _normExName(_name.text);
    if (k.isEmpty) return null;
    for (final p in _progress) {
      if (_normExName(p.name) == k) return p;
    }
    return null;
  }

  /// Forza attuale: miglior 1RM stimato delle ultime 3 sessioni (una giornata storta non lo abbassa).
  double? get _oneRm {
    final h = _hist;
    if (h == null || h.bodyweight) return null;
    final v = h.sessions.reversed.take(3).fold<double>(0, (m, s) => scala.max(m, s.value));
    return v > 0 ? v : null;
  }

  List<int> get _repsList => [for (var i = 0; i < _sets; i++) int.tryParse(_reps[i].text) ?? 10];

  ExerciseConfig _draft() => ExerciseConfig(
    name: _name.text.trim(),
    targetSets: _cardio ? 1 : _sets,
    repsList: _cardio ? [1] : _repsList,
    recoveryTime: _rec,
    interExercisePause: _pause,
    notePT: _note.text.trim(),
    noteCliente: _old?.noteCliente ?? '',
    supersetGroup: _old?.supersetGroup ?? 0,
    gifFilename: _gif,
    useQuarterStep: _old?.useQuarterStep ?? false,
    cardioSeconds: _cardio ? _cardioSec : 0,
    warmup: !_cardio && _warmup,
  );

  void _save({bool next = false}) {
    if (_name.text.trim().isEmpty) {
      setState(() => _nameError = 'Scrivi o scegli un esercizio');
      _nameFocus.requestFocus();
      return;
    }
    widget.onSave(_draft(), _linkPrev);
    if (!next) {
      Navigator.pop(context);
      return;
    }
    // stessi parametri per il prossimo: cambia solo l'esercizio
    setState(() {
      _added++;
      _name.clear();
      _note.clear();
      _gif = null;
      _linkPrev = false;
      _warmup = false;
      _nameError = null;
    });
    _nameFocus.requestFocus();
  }

  void _setSets(int n) => setState(() {
    n = n.clamp(1, 10);
    for (var i = _sets; i < n; i++) {
      _reps[i].text = _reps[i - 1].text; // la serie aggiunta copia la precedente
    }
    _sets = n;
  });

  void _applyReps(List<int> reps) => setState(() {
    _cardio = false;
    _sets = reps.length.clamp(1, 10);
    for (var i = 0; i < _sets; i++) {
      _reps[i].text = '${reps[i]}';
    }
  });

  /// Aggiunge o toglie un'indicazione dalla nota; [prefix] sostituisce la voce che inizia così.
  void _toggleTag(String t, {String? prefix}) {
    final parts = _note.text.split(' · ').map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
    if (prefix != null) {
      parts.removeWhere((p) => p.startsWith(prefix));
      parts.add(t);
    } else {
      parts.contains(t) ? parts.remove(t) : parts.add(t);
    }
    setState(() => _note.text = parts.join(' · '));
  }

  bool _hasTag(String t) => _note.text.split(' · ').map((s) => s.trim()).contains(t);

  String? _volumeLine() {
    final cat = _cardio ? null : _info?.category;
    if (cat == null || cat == 'cardio' || cat == 'altro' || _name.text.trim().isEmpty) return null;
    final days = widget.client.routine;
    final d = days[widget.dayIdx];
    final ex = [...d.exercises];
    if (widget.editIndex == null) {
      ex.add(_draft());
    } else {
      ex[widget.editIndex!] = _draft();
    }
    final before = setsPerGroup(days)[cat] ?? 0;
    final after = setsPerGroup([
      for (var i = 0; i < days.length; i++) i == widget.dayIdx ? WorkoutDay(dayName: d.dayName, exercises: ex) : days[i],
    ])[cat] ?? 0;
    final name = '${cat[0].toUpperCase()}${cat.substring(1)}';
    return before == after ? '$name nella scheda: $after serie' : '$name nella scheda: $before → $after serie';
  }

  static const _label = TextStyle(color: Colors.white54, fontSize: 11, fontWeight: FontWeight.bold, letterSpacing: 0.5);

  static final _stepStyle = IconButton.styleFrom(
    backgroundColor: Colors.amber.withAlpha(40),
    foregroundColor: Colors.amber,
    disabledBackgroundColor: Colors.white.withAlpha(10),
  );

  Widget _section(String t) => Padding(padding: const EdgeInsets.only(top: 18, bottom: 6), child: Text(t, style: _label));

  Widget _stepRow(String label, String value, VoidCallback? minus, VoidCallback? plus) => Row(
    children: [
      Expanded(child: Text(label, style: const TextStyle(fontSize: 14))),
      IconButton.filled(onPressed: minus, style: _stepStyle, icon: const Icon(Icons.remove_rounded), visualDensity: VisualDensity.compact),
      SizedBox(
        width: 58,
        child: Text(value, textAlign: TextAlign.center, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
      ),
      IconButton.filled(onPressed: plus, style: _stepStyle, icon: const Icon(Icons.add_rounded), visualDensity: VisualDensity.compact),
    ],
  );

  Widget _chip(String label, bool on, VoidCallback onTap) => ChoiceChip(
    label: Text(label, style: TextStyle(fontSize: 12, color: on ? Colors.black : Colors.amber)),
    selected: on,
    showCheckmark: false,
    selectedColor: Colors.amber,
    backgroundColor: Colors.white.withAlpha(10),
    side: BorderSide(color: on ? Colors.amber : Colors.white12),
    visualDensity: VisualDensity.compact,
    onSelected: (_) => onTap(),
  );

  Widget _nameField() => LayoutBuilder(
    builder: (context, box) => RawAutocomplete<ExerciseInfo>(
      textEditingController: _name,
      focusNode: _nameFocus,
      optionsBuilder: (v) => v.text.trim().isEmpty ? const <ExerciseInfo>[] : searchExercises(v.text, limit: 8),
      displayStringForOption: (e) => e.name,
      onSelected: (e) => setState(() {
        _gif = e.gifFilename;
        _nameError = null;
      }),
      fieldViewBuilder: (context, ctrl, focus, _) => TextField(
        controller: ctrl,
        focusNode: focus,
        autofocus: _old == null,
        textCapitalization: TextCapitalization.sentences,
        style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
        decoration: InputDecoration(
          hintText: 'Cerca o scrivi l\'esercizio',
          errorText: _nameError,
          prefixIcon: const Icon(Icons.search_rounded),
          suffixIcon: ctrl.text.isEmpty
              ? null
              : IconButton(
                  tooltip: 'Svuota',
                  icon: const Icon(Icons.close_rounded),
                  onPressed: () => setState(() {
                    ctrl.clear();
                    _gif = null;
                  }),
                ),
          filled: true,
          fillColor: Colors.white.withAlpha(12),
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
        ),
        onChanged: (_) => setState(() => _nameError = null),
      ),
      optionsViewBuilder: (context, onSel, opts) => Align(
        alignment: Alignment.topLeft,
        child: Material(
          elevation: 6,
          color: const Color(0xFF2A2A2E),
          borderRadius: BorderRadius.circular(12),
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: 300, maxWidth: box.maxWidth),
            child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.symmetric(vertical: 4),
              children: [
                for (final e in opts)
                  ListTile(
                    dense: true,
                    leading: ClipRRect(borderRadius: BorderRadius.circular(8), child: _exerciseThumb(e.name, e.gifFilename, 44)),
                    title: Text(e.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: Text(e.primaryMuscle, maxLines: 1, overflow: TextOverflow.ellipsis),
                    onTap: () => onSel(e),
                  ),
              ],
            ),
          ),
        ),
      ),
    ),
  );

  Widget _exerciseRow(ExerciseInfo? info) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () async {
          final picked = await showModalBottomSheet<String>(
            context: context,
            backgroundColor: const Color(0xFF0E0E10),
            isScrollControlled: true,
            shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
            builder: (_) => _GifPickerSheet(initialQuery: _name.text, currentSlug: _gif),
          );
          if (picked != null) setState(() => _gif = picked);
        },
        child: Stack(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: _exerciseThumb(_name.text, _gif, 76),
            ),
            const Positioned(
              right: 4,
              bottom: 4,
              child: CircleAvatar(radius: 11, backgroundColor: Colors.black54, child: Icon(Icons.image_search_rounded, size: 13)),
            ),
          ],
        ),
      ),
      const SizedBox(width: 12),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (info != null) ...[
              Text(
                info.primaryMuscle.toLowerCase().startsWith(info.category)
                    ? info.primaryMuscle
                    : '${info.category[0].toUpperCase()}${info.category.substring(1)} · ${info.primaryMuscle}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.amber, fontSize: 12, fontWeight: FontWeight.w600),
              ),
              if (info.secondaryMuscles.isNotEmpty)
                Text(info.secondaryMuscles, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white38, fontSize: 11)),
            ] else
              const Text('Esercizio fuori catalogo: tocca l\'immagine per sceglierne l\'animazione',
                  style: TextStyle(color: Colors.white38, fontSize: 11)),
            Wrap(
              spacing: 4,
              children: [
                TextButton.icon(
                  style: TextButton.styleFrom(foregroundColor: Colors.amber, visualDensity: VisualDensity.compact, padding: const EdgeInsets.symmetric(horizontal: 6)),
                  icon: const Icon(Icons.library_books_rounded, size: 16),
                  label: const Text('Archivio'),
                  onPressed: () => widget.openArchive(context, setState, (e) {
                    _name.text = e.name;
                    _gif = e.gifFilename;
                    _nameError = null;
                  }),
                ),
                if (widget.editIndex == null)
                  TextButton.icon(
                    style: TextButton.styleFrom(foregroundColor: Colors.amber, visualDensity: VisualDensity.compact, padding: const EdgeInsets.symmetric(horizontal: 6)),
                    icon: const Icon(Icons.playlist_add_rounded, size: 18),
                    label: const Text('Più esercizi'),
                    onPressed: () => widget.openArchive(context, setState, (_) {}, onSelectMany: (list) {
                      final base = _draft();
                      widget.onSaveMany([
                        for (final e in list)
                          ExerciseConfig.fromJson({...base.toJson(), 'name': e.name, 'gifFilename': e.gifFilename, 'warmup': false}),
                      ]);
                      Navigator.pop(context);
                    }),
                  ),
              ],
            ),
          ],
        ),
      ),
    ],
  );

  Widget _historyCard(ExerciseProgress h) {
    final oneRm = _oneRm;
    final trend = !h.hasTrend
        ? null
        : h.trend == 0
            ? ('stabile', Colors.white54)
            : ('${h.trend > 0 ? '+' : '−'}${fmtNumIt(h.deltaPct.abs(), decimals: 0)}%', h.trend > 0 ? _kUp : Colors.redAccent);
    String fmtSet(LoggedSet s) => h.bodyweight || s.w <= 0 ? '${s.r}' : '${fmtNumIt(s.w)}×${s.r}';
    return Container(
      margin: const EdgeInsets.only(top: 14),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
      decoration: BoxDecoration(
        color: Colors.amber.withAlpha(14),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.amber.withAlpha(50)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.history_rounded, size: 15, color: Colors.amber),
              const SizedBox(width: 6),
              Expanded(
                child: Text('STORICO DI ${widget.client.name.toUpperCase()}',
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: _label.copyWith(color: Colors.amber)),
              ),
              if (trend != null) ...[
                if (h.trend != 0) Icon(h.trend > 0 ? Icons.trending_up_rounded : Icons.trending_down_rounded, size: 16, color: trend.$2),
                const SizedBox(width: 4),
                Text(trend.$1, style: TextStyle(color: trend.$2, fontSize: 12, fontWeight: FontWeight.bold)),
              ],
            ],
          ),
          const SizedBox(height: 6),
          for (final s in h.sessions.reversed.take(3))
            Padding(
              padding: const EdgeInsets.only(bottom: 3),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 44,
                    child: Text(s.date == null ? '—' : '${s.date!.day}/${s.date!.month}',
                        style: const TextStyle(color: Colors.white38, fontSize: 12)),
                  ),
                  Expanded(
                    child: Text(s.sets.map(fmtSet).join('   ') + (h.bodyweight ? ' reps' : ''),
                        style: const TextStyle(fontSize: 13, fontFeatures: [FontFeature.tabularFigures()])),
                  ),
                ],
              ),
            ),
          if (oneRm != null)
            Text('1RM stimato ${fmtNumIt(oneRm)} kg · carico suggerito sotto ogni serie',
                style: const TextStyle(color: Colors.white54, fontSize: 11)),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              style: TextButton.styleFrom(foregroundColor: Colors.amber, visualDensity: VisualDensity.compact),
              icon: const Icon(Icons.replay_rounded, size: 16),
              label: const Text('Riprendi l\'ultima'),
              onPressed: () => _applyReps([for (final s in h.last.sets) s.r]),
            ),
          ),
        ],
      ),
    );
  }

  Widget _repsGrid() {
    final oneRm = _oneRm;
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (var i = 0; i < _sets; i++)
          SizedBox(
            width: 54,
            child: Column(
              children: [
                Text('S${i + 1}', style: const TextStyle(color: Colors.white38, fontSize: 10)),
                TextField(
                  controller: _reps[i],
                  focusNode: _repsFocus[i],
                  textAlign: TextAlign.center,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(3)],
                  style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                  decoration: InputDecoration(
                    isDense: true,
                    filled: true,
                    fillColor: Colors.white.withAlpha(12),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide.none),
                  ),
                  onTap: () => _reps[i].selection = TextSelection(baseOffset: 0, extentOffset: _reps[i].text.length),
                  onChanged: (v) {
                    setState(() {});
                    // 4-9 o due cifre: salta alla serie dopo, già selezionata
                    if ((v.length >= 2 || (int.tryParse(v) ?? 0) > 3) && i < _sets - 1) {
                      _repsFocus[i + 1].requestFocus();
                      _reps[i + 1].selection = TextSelection(baseOffset: 0, extentOffset: _reps[i + 1].text.length);
                    }
                  },
                ),
                if (oneRm != null && int.tryParse(_reps[i].text) != null)
                  Text('${fmtNumIt(kgForReps(oneRm, int.parse(_reps[i].text)))} kg',
                      style: const TextStyle(color: Colors.amber, fontSize: 10)),
              ],
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final info = _info;
    final h = _hist;
    final oneRm = _oneRm;
    final reps = _repsList;
    final volume = _volumeLine();
    final minutes = ((_cardio ? _cardioSec : _sets * (40 + _rec)) + _pause) / 60;
    final summary = _cardio
        ? '${fmtSec(_cardioSec)} a tempo · ~${minutes.round()} min'
        : '$_sets serie · ${reps.fold(0, (a, b) => a + b)} reps · ~${minutes.round()} min';
    String schemeLabel(Map<String, dynamic> s) => (s['label'] as String).replaceAll('x', '×');
    List<int> schemeReps(Map<String, dynamic> s) =>
        s['repsList'] as List<int>? ?? List.filled(s['sets'] as int, s['reps'] as int);

    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: FractionallySizedBox(
        heightFactor: 0.94,
        child: Column(
          children: [
            Container(
              margin: const EdgeInsets.only(top: 10),
              width: 40,
              height: 4,
              decoration: BoxDecoration(color: Colors.white24, borderRadius: BorderRadius.circular(2)),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 6, 8, 0),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      widget.editIndex == null
                          ? 'Nuovo esercizio${_added > 0 ? ' · $_added aggiunt${_added == 1 ? 'o' : 'i'}' : ''}'
                          : 'Modifica esercizio',
                      style: const TextStyle(color: Colors.amber, fontSize: 18, fontWeight: FontWeight.bold),
                    ),
                  ),
                  IconButton(tooltip: 'Chiudi', icon: const Icon(Icons.close_rounded), onPressed: () => Navigator.pop(context)),
                ],
              ),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
                keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                children: [
                  _nameField(),
                  const SizedBox(height: 12),
                  _exerciseRow(info),
                  if (h != null) _historyCard(h),
                  const SizedBox(height: 16),
                  SegmentedButton<bool>(
                    showSelectedIcon: false,
                    style: SegmentedButton.styleFrom(
                      selectedBackgroundColor: Colors.amber,
                      selectedForegroundColor: Colors.black,
                      foregroundColor: Colors.white70,
                      side: const BorderSide(color: Colors.white24),
                    ),
                    segments: const [
                      ButtonSegment(value: false, icon: Icon(Icons.repeat_rounded, size: 18), label: Text('Serie × reps')),
                      ButtonSegment(value: true, icon: Icon(Icons.timer_outlined, size: 18), label: Text('A tempo')),
                    ],
                    selected: {_cardio},
                    onSelectionChanged: (s) => setState(() => _cardio = s.first),
                  ),
                  if (_cardio) ...[
                    _section('DURATA'),
                    _stepRow('Durata', fmtSec(_cardioSec), _cardioSec > 60 ? () => setState(() => _cardioSec -= 60) : null,
                        () => setState(() => _cardioSec += 60)),
                    Wrap(spacing: 6, children: [
                      for (final m in const [5, 10, 15, 20, 30])
                        _chip('$m min', _cardioSec == m * 60, () => setState(() => _cardioSec = m * 60)),
                    ]),
                  ] else ...[
                    _section('SCHEMA'),
                    Wrap(spacing: 6, runSpacing: 0, children: [
                      for (final s in widget.schemes)
                        _chip(schemeLabel(s), _listEq(reps, schemeReps(s)), () => _applyReps(schemeReps(s))),
                    ]),
                    const SizedBox(height: 6),
                    _stepRow('Serie', '$_sets', _sets > 1 ? () => _setSets(_sets - 1) : null, _sets < 10 ? () => _setSets(_sets + 1) : null),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        const Expanded(child: Text('Ripetizioni per serie', style: TextStyle(fontSize: 14))),
                        SizedBox(
                          width: 72,
                          child: TextField(
                            textAlign: TextAlign.center,
                            keyboardType: TextInputType.number,
                            inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(3)],
                            decoration: const InputDecoration(hintText: 'tutte', isDense: true),
                            onChanged: (v) {
                              if (int.tryParse(v) == null) return;
                              setState(() {
                                for (final c in _reps) {
                                  c.text = v;
                                }
                              });
                            },
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    _repsGrid(),
                    _section('RECUPERO'),
                    _stepRow('Tra le serie', fmtSec(_rec), _rec > 0 ? () => setState(() => _rec = scala.max(0, _rec - 15)) : null,
                        () => setState(() => _rec += 15)),
                    Wrap(spacing: 6, children: [
                      for (final v in const [60, 90, 120, 180]) _chip(fmtSec(v), _rec == v, () => setState(() => _rec = v)),
                    ]),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      title: const Text('Avvicinamento ai carichi', style: TextStyle(fontSize: 14)),
                      subtitle: const Text('Serie leggere fino al top set, proposte prima dell\'esercizio'),
                      value: _warmup,
                      onChanged: (v) => setState(() => _warmup = v),
                    ),
                  ],
                  _section('NOTE PER L\'ATLETA'),
                  TextField(
                    controller: _note,
                    minLines: 1,
                    maxLines: 3,
                    textCapitalization: TextCapitalization.sentences,
                    decoration: InputDecoration(
                      hintText: 'es. Focus sulla fase eccentrica',
                      isDense: true,
                      filled: true,
                      fillColor: Colors.white.withAlpha(12),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
                    ),
                    onChanged: (_) => setState(() {}),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 2,
                    children: [
                      if (oneRm != null && !_cardio)
                        _chip('Carichi in nota', _note.text.contains('Carichi: '), () {
                          final kg = reps.map((r) => fmtNumIt(kgForReps(oneRm, r))).toList();
                          _toggleTag('Carichi: ${kg.toSet().length == 1 ? kg.first : kg.join('/')} kg', prefix: 'Carichi: ');
                        }),
                      for (final t in kNoteTags) _chip(t, _hasTag(t), () => _toggleTag(t)),
                    ],
                  ),
                  if (_prev case final p?) ...[
                    _section('SUPERSERIE / CIRCUITO'),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      activeThumbColor: Colors.deepPurpleAccent,
                      value: _linkPrev,
                      onChanged: (v) => setState(() => _linkPrev = v),
                      title: Text('In superserie con ${p.name}',
                          maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontSize: 14)),
                      subtitle: Text(
                        p.supersetGroup > 0 && collegati(_dayEx, _dayEx.indexOf(p) - 1)
                            ? 'Si aggiunge al circuito di ${p.name}: di fila, senza riposo tra un esercizio e l\'altro.'
                            : 'Di fila, senza riposo tra i due. È lo stesso «Collega» che trovi tra gli esercizi della scheda.',
                        style: const TextStyle(color: Colors.white38, fontSize: 11),
                      ),
                    ),
                  ],
                  _section('CAMBIO ESERCIZIO'),
                  _stepRow('Pausa dopo l\'esercizio', fmtSec(_pause), _pause > 0 ? () => setState(() => _pause = scala.max(0, _pause - 30)) : null,
                      () => setState(() => _pause += 30)),
                ],
              ),
            ),
            Container(
              padding: EdgeInsets.fromLTRB(16, 10, 16, 12 + MediaQuery.viewPaddingOf(context).bottom),
              decoration: const BoxDecoration(color: Color(0xFF151517), border: Border(top: BorderSide(color: Colors.white10))),
              child: Column(
                children: [
                  Text(summary, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                  if (volume != null)
                    Text(volume, style: const TextStyle(color: Colors.amber, fontSize: 12), textAlign: TextAlign.center),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      if (widget.editIndex == null) ...[
                        Expanded(
                          child: OutlinedButton(
                            style: OutlinedButton.styleFrom(
                              foregroundColor: Colors.amber,
                              side: const BorderSide(color: Colors.amber),
                              padding: const EdgeInsets.symmetric(vertical: 14),
                            ),
                            onPressed: () => _save(next: true),
                            child: const Text('Salva e nuovo', maxLines: 1),
                          ),
                        ),
                        const SizedBox(width: 10),
                      ],
                      Expanded(
                        child: FilledButton(
                          style: FilledButton.styleFrom(
                            backgroundColor: Colors.amber,
                            foregroundColor: Colors.black,
                            padding: const EdgeInsets.symmetric(vertical: 14),
                          ),
                          onPressed: _save,
                          child: const Text('SALVA', style: TextStyle(fontWeight: FontWeight.bold)),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

bool _listEq(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
