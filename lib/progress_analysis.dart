// Stesso file in gym_app (lib/progress_analysis.dart) e app_coach: tenerli identici.
import 'dart:math' as math;

/// Segnali su un esercizio. record = positivo, gli altri sono da guardare.
enum ExSignal { record, drop, decline, stall, irregular, outlier }

/// Sessioni passate dall'ultimo record; basta migliorare in uno dei due valori: [v] premia il peso,
/// [est] (1RM stimato) anche le ripetizioni in più con un peso minore.
int sessionsSinceBest(List<double> v, [List<double>? est]) {
  int since(List<double> l) {
    var b = 0;
    for (var i = 1; i < l.length; i++) {
      if (l[i] > l[b] + 1e-6) b = i;
    }
    return l.length - 1 - b;
  }

  return est == null ? since(v) : math.min(since(v), since(est));
}

/// [v] = valori per sessione in ordine cronologico, [est] = seconda misura delle stesse sessioni:
/// un calo o un fermo vale solo se risulta in entrambe.
/// ponytail: soglie fisse (10% calo, 5% regressione, 4 sessioni ferme), da tarare sui dati reali.
List<ExSignal> exerciseSignals(List<double> v, [List<double>? est]) {
  final n = v.length;
  if (n < 2) return const [];
  final out = <ExSignal>[];
  bool both(bool Function(List<double>) f) => f(v) && (est == null || f(est));
  // record: qualunque miglioramento, anche una sola ripetizione a parità di peso
  if (v.last > v.sublist(0, n - 1).reduce(math.max) + 1e-6) out.add(ExSignal.record);
  if (both((l) => l.last < l[n - 2] * 0.9)) out.add(ExSignal.drop);
  // regressione: il meglio delle ultime 3 sotto il meglio di prima
  final declining = n >= 4 &&
      both((l) => l.sublist(n - 3).reduce(math.max) < l.sublist(0, n - 3).reduce(math.max) * 0.95);
  if (declining) out.add(ExSignal.decline);
  // fermo: 4 sessioni di fila senza un record
  if (!declining && n >= 6 && sessionsSinceBest(v, est) >= 4) out.add(ExSignal.stall);
  // valore anomalo: una sessione lontana >25% da due vicine coerenti (spesso un peso scritto male)
  for (var i = 1; i < n - 1; i++) {
    final a = v[i - 1], b = v[i + 1];
    final mid = (a + b) / 2;
    if (mid > 0 && (a - b).abs() / mid < 0.1 && (v[i] - mid).abs() / mid > 0.25) {
      out.add(ExSignal.outlier);
      break;
    }
  }
  // irregolare: nelle ultime 6 sessioni sbalzi >=8% in entrambe le direzioni, almeno 3
  if (!out.contains(ExSignal.outlier)) {
    final w = v.sublist(math.max(0, n - 6));
    var up = 0, down = 0;
    for (var i = 1; i < w.length; i++) {
      if (w[i - 1] <= 0) continue;
      final c = (w[i] - w[i - 1]) / w[i - 1];
      if (c >= 0.08) up++;
      if (c <= -0.08) down++;
    }
    if (up > 0 && down > 0 && up + down >= 3) out.add(ExSignal.irregular);
  }
  return out;
}

/// Valutazione generale 0-100: 60% andamento (esercizi in crescita meno in calo), 40% frequenza
/// (2 allenamenti a settimana nelle ultime 4 = pieno).
int athleteScore({required int improving, required int declining, required int withTrend, required int sessions28}) {
  final progress = withTrend == 0 ? 0.0 : (improving - declining) / withTrend;
  final freq = math.min(1.0, sessions28 / 8);
  return (100 * (0.6 * (progress + 1) / 2 + 0.4 * freq)).round().clamp(0, 100);
}
