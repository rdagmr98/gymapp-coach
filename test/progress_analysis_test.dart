import 'package:flutter_test/flutter_test.dart';
import 'package:app_pt/progress_analysis.dart';

void main() {
  test('segnali esercizio', () {
    expect(exerciseSignals([100]), isEmpty);
    expect(exerciseSignals([100, 102, 105]), [ExSignal.record]);
    expect(exerciseSignals([100, 102, 90]), [ExSignal.drop]);
    expect(exerciseSignals([100, 110, 104, 103, 102]), [ExSignal.decline]);
    expect(exerciseSignals([100, 110, 108, 109, 110, 109]), [ExSignal.stall]);
    // una ripetizione in più a parità di peso è un record, non un fermo
    expect(exerciseSignals([100, 110, 110, 110, 110, 110.3]), [ExSignal.record]);
    // meno peso ma molte più ripetizioni: il 1RM stimato sale, quindi non è fermo né in calo
    expect(exerciseSignals([100, 110, 109, 102, 102, 102], [130, 140, 139, 139, 141, 145]), isEmpty);
    expect(sessionsSinceBest([100, 110, 108, 109, 110, 109]), 4);
    expect(exerciseSignals([100, 102, 150, 104, 106]), [ExSignal.outlier]);
    expect(exerciseSignals([100, 110, 99, 111, 100, 112]), contains(ExSignal.irregular));
  });

  test('valutazione atleta', () {
    expect(athleteScore(improving: 5, declining: 0, withTrend: 5, sessions28: 8), 100);
    expect(athleteScore(improving: 0, declining: 0, withTrend: 0, sessions28: 0), 30);
    expect(athleteScore(improving: 0, declining: 4, withTrend: 4, sessions28: 0), 0);
  });
}
