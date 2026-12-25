import 'dart:math';

// Decides which category a bank transaction belongs to, from what the user
// labelled before. Pure Dart, no Flutter or database dependencies.

class CategoryLabel {
  const CategoryLabel(this.categoryPk, [this.subCategoryPk]);
  final String categoryPk;
  final String? subCategoryPk;

  @override
  bool operator ==(Object other) =>
      other is CategoryLabel &&
      other.categoryPk == categoryPk &&
      other.subCategoryPk == subCategoryPk;

  @override
  int get hashCode => Object.hash(categoryPk, subCategoryPk);
}

/// A transaction that is already saved, with the label it has now
class LabelledPayment {
  const LabelledPayment({
    required this.payee,
    required this.label,
    required this.title,
    required this.amount,
    required this.isIncome,
    required this.date,
    this.chosenByUser = true,
  });

  final String? payee;
  final CategoryLabel label;
  final String title;
  final double amount;
  final bool isIncome;
  final DateTime date;

  /// False if this label was picked automatically and never changed. These count
  /// for less, otherwise a wrong guess would keep confirming itself.
  final bool chosenByUser;
}

enum PredictionReason { payeeHistory, savedTitle, knownShop, habit }

class CategoryPrediction {
  const CategoryPrediction({
    required this.label,
    required this.reason,
    required this.confidence,
    this.title,
  });
  final CategoryLabel label;
  final PredictionReason reason;

  /// 0 to 1
  final double confidence;
  final String? title;
}

const double _userWeight = 3;
const double _automaticWeight = 0.25;

/// UPI IDs and names in a form that is the same every time
String payeeKey(String payee) {
  String key = payee.toLowerCase().trim();
  if (key.contains("@")) return key;
  return key.replaceAll(RegExp(r"[^\p{L}\p{N}]+", unicode: true), " ").trim();
}

double hoursApart(DateTime a, DateTime b) {
  double difference =
      ((a.hour * 60 + a.minute) - (b.hour * 60 + b.minute)).abs() / 60;
  return min(difference, 24 - difference);
}

double _amountRatio(double a, double b) =>
    a <= 0 || b <= 0 ? double.infinity : max(a, b) / min(a, b);

/// What the user calls payments to this same payee. If one shop has several
/// labels, the one used at this time of day and for this amount wins.
CategoryPrediction? predictFromPayee({
  required String payee,
  required double amount,
  required bool isIncome,
  required DateTime date,
  required List<LabelledPayment> history,
}) {
  String key = payeeKey(payee);
  if (key.isEmpty) return null;

  Map<LabelledPayment, double> weights = {};
  for (LabelledPayment past in history) {
    if (past.payee == null || past.isIncome != isIncome) continue;
    if (payeeKey(past.payee!) != key) continue;

    double days = max(0, date.difference(past.date).inHours / 24);
    double recency = pow(0.5, days / 90).toDouble();
    double time = exp(-pow(hoursApart(date, past.date) / 2, 2));
    double size =
        exp(-pow(log(_amountRatio(amount, past.amount)) / 0.5, 2));
    weights[past] = recency *
        (0.35 + 0.65 * time) *
        (0.4 + 0.6 * size) *
        (past.chosenByUser ? _userWeight : _automaticWeight);
  }
  return _heaviest(weights, PredictionReason.payeeHistory);
}

/// For a payee that was never seen: a small, regular purchase at a regular time
/// (tea at midnight) is recognised even if the money goes to another UPI ID.
CategoryPrediction? predictFromHabit({
  required double amount,
  required bool isIncome,
  required DateTime date,
  required List<LabelledPayment> history,
}) {
  if (isIncome) return null;
  Map<LabelledPayment, double> weights = {};
  Map<CategoryLabel, Set<String>> days = {};
  for (LabelledPayment past in history) {
    if (past.isIncome || date.difference(past.date).inDays.abs() > 60) continue;
    if (hoursApart(date, past.date) > 1.5) continue;
    if (_amountRatio(amount, past.amount) > 1.4) continue;
    weights[past] = 1;
    // Payments just after midnight belong to the evening before
    DateTime day = past.date.subtract(const Duration(hours: 5));
    days
        .putIfAbsent(past.label, () => {})
        .add("${day.year}-${day.month}-${day.day}");
  }
  CategoryPrediction? prediction =
      _heaviest(weights, PredictionReason.habit);
  if (prediction == null || prediction.confidence < 0.7) return null;
  if (days[prediction.label]!.length < 4) return null;
  return prediction;
}

CategoryPrediction? _heaviest(
    Map<LabelledPayment, double> weights, PredictionReason reason) {
  if (weights.isEmpty) return null;
  double total = 0;
  Map<CategoryLabel, double> perLabel = {};
  weights.forEach((past, weight) {
    total += weight;
    perLabel[past.label] = (perLabel[past.label] ?? 0) + weight;
  });
  MapEntry<CategoryLabel, double> best =
      perLabel.entries.reduce((a, b) => b.value > a.value ? b : a);

  Map<String, double> perTitle = {};
  weights.forEach((past, weight) {
    if (past.label == best.key && past.title.trim() != "")
      perTitle[past.title.trim()] =
          (perTitle[past.title.trim()] ?? 0) + weight;
  });
  return CategoryPrediction(
    label: best.key,
    reason: reason,
    confidence: total == 0 ? 0 : best.value / total,
    title: perTitle.isEmpty
        ? null
        : perTitle.entries.reduce((a, b) => b.value > a.value ? b : a).key,
  );
}
