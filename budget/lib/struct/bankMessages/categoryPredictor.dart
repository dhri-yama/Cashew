import 'dart:math';

import 'package:budget/struct/bankMessages/knownShops.dart' show cleanPayee;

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

class Place {
  const Place(this.latitude, this.longitude);
  final double latitude;
  final double longitude;

  double metersTo(Place other) {
    const double metersPerDegree = 111320;
    double north = (latitude - other.latitude) * metersPerDegree;
    double east = (longitude - other.longitude) *
        metersPerDegree *
        cos(latitude * pi / 180);
    return sqrt(north * north + east * east);
  }
}

/// Phones are off by tens of meters, so this can't tell neighbours apart
const double _samePlaceMeters = 100;
const double _elsewhereMeters = 400;

/// Null if either place isn't known
bool? _isNear(Place? a, Place? b) =>
    a == null || b == null ? null : a.metersTo(b) <= _samePlaceMeters;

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
    this.place,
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

  /// Where the payment was made, if known
  final Place? place;
}

enum PredictionReason {
  payeeHistory,
  refund,
  savedTitle,
  knownShop,
  shopName,
  ride,
  place,
  habit
}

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
  key = cleanPayee(key)
      .replaceAll(RegExp(r"[^\p{L}\p{N}]+", unicode: true), " ")
      .trim();
  // Some banks add a number that differs each time: "MAKEMYTR9875011"
  String withoutNumber = key.replaceAll(RegExp(r"\d{4,}"), " ").trim();
  return RegExp(r"\p{L}{4}", unicode: true).hasMatch(withoutNumber)
      ? withoutNumber.replaceAll(RegExp(r"\s+"), " ")
      : key;
}

double hoursApart(DateTime a, DateTime b) {
  double difference =
      ((a.hour * 60 + a.minute) - (b.hour * 60 + b.minute)).abs() / 60;
  return min(difference, 24 - difference);
}

double _amountRatio(double a, double b) =>
    a <= 0 || b <= 0 ? double.infinity : max(a, b) / min(a, b);

/// How alike two payments are in time of day, amount and, if known, place
double similarity(LabelledPayment past,
    {required double amount, required DateTime date, Place? place}) {
  double time = exp(-pow(hoursApart(date, past.date) / 2, 2));
  double size = exp(-pow(log(_amountRatio(amount, past.amount)) / 0.5, 2));
  double where = _isNear(past.place, place) == false ? 0.4 : 1;
  return (0.35 + 0.65 * time) * (0.4 + 0.6 * size) * where;
}

/// What the user calls payments to this same payee. If one shop has several
/// labels, the one used at this time of day and for this amount wins.
CategoryPrediction? predictFromPayee({
  required String payee,
  required double amount,
  required bool isIncome,
  required DateTime date,
  required List<LabelledPayment> history,
  Place? place,
}) {
  String key = payeeKey(payee);
  if (key.isEmpty) return null;

  Map<LabelledPayment, double> weights = {};
  for (LabelledPayment past in history) {
    if (past.payee == null || past.isIncome != isIncome) continue;
    if (payeeKey(past.payee!) != key) continue;

    weights[past] = _weight(past, amount: amount, date: date, place: place);
  }
  return _heaviest(weights, PredictionReason.payeeHistory);
}

double _weight(LabelledPayment past,
    {required double amount, required DateTime date, Place? place}) {
  double days = max(0, date.difference(past.date).inHours / 24);
  double recency = pow(0.5, days / 90).toDouble();
  return recency *
      similarity(past, amount: amount, date: date, place: place) *
      (past.chosenByUser ? _userWeight : _automaticWeight);
}

/// For a payee that was never seen, at a spot where the user paid before: the
/// same tea stall with a new QR code. A spot with mixed labels, such as home or
/// a mall, gives no guess.
CategoryPrediction? predictFromPlace({
  required double amount,
  required bool isIncome,
  required DateTime date,
  required List<LabelledPayment> history,
  required Place? place,
}) {
  if (isIncome || place == null) return null;
  Map<LabelledPayment, double> weights = {};
  for (LabelledPayment past in history) {
    if (past.isIncome || _isNear(past.place, place) != true) continue;
    if (_amountRatio(amount, past.amount) > 2.5) continue;
    weights[past] = _weight(past, amount: amount, date: date, place: place);
  }
  CategoryPrediction? prediction = _heaviest(weights, PredictionReason.place);
  if (prediction == null || prediction.confidence < 0.7) return null;
  if (!_isEstablished(prediction.label, weights.keys, automaticDays: 2))
    return null;
  return prediction;
}

/// One payment that the user labelled is enough. Labels that were only ever
/// automatic need several days, otherwise one wrong guess leads to the next.
bool _isEstablished(CategoryLabel label, Iterable<LabelledPayment> payments,
        {required int automaticDays}) =>
    payments.any((past) => past.label == label && past.chosenByUser) ||
    _daysWith(label, payments) >= automaticDays;

/// Payments just after midnight belong to the evening before
int _daysWith(CategoryLabel label, Iterable<LabelledPayment> payments) => {
      for (LabelledPayment past in payments)
        if (past.label == label)
          past.date
              .subtract(const Duration(hours: 5))
              .toString()
              .split(" ")
              .first
    }.length;

/// For a payee that was never seen: a small, regular purchase at a regular time
/// (tea at midnight) is recognised even if the money goes to another UPI ID.
CategoryPrediction? predictFromHabit({
  required double amount,
  required bool isIncome,
  required DateTime date,
  required List<LabelledPayment> history,
  Place? place,
}) {
  if (isIncome) return null;
  Map<LabelledPayment, double> weights = {};
  for (LabelledPayment past in history) {
    if (past.isIncome || date.difference(past.date).inDays.abs() > 60) continue;
    if (hoursApart(date, past.date) > 1.5) continue;
    if (_amountRatio(amount, past.amount) > 1.4) continue;
    // The usual tea break doesn't happen across town
    if (place != null &&
        past.place != null &&
        place.metersTo(past.place!) > _elsewhereMeters) continue;
    weights[past] = _weight(past, amount: amount, date: date, place: place);
  }
  CategoryPrediction? prediction = _heaviest(weights, PredictionReason.habit);
  if (prediction == null || prediction.confidence < 0.7) return null;
  if (!_isEstablished(prediction.label, weights.keys, automaticDays: 4))
    return null;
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
      perTitle[past.title.trim()] = (perTitle[past.title.trim()] ?? 0) + weight;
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

/// The index in [names] that the user meant, or null if none is close
int? findTypedCategory(String typed, List<String> names) {
  String wanted = payeeKey(typed);
  if (wanted.isEmpty) return null;
  List<String> keys = names.map(payeeKey).toList();
  int index = keys.indexOf(wanted);
  // "bill" for "Bills & Fees"
  if (index == -1 && wanted.length >= 3)
    index = keys.indexWhere((key) => key.startsWith(wanted));
  if (index == -1 && wanted.length >= 5)
    index = keys.indexWhere(
        (key) => _editDistance(key, wanted) <= (wanted.length >= 8 ? 2 : 1));
  return index == -1 ? null : index;
}

int _editDistance(String a, String b) {
  List<int> previous = List.generate(b.length + 1, (i) => i);
  for (int i = 1; i <= a.length; i++) {
    List<int> current = [i];
    for (int j = 1; j <= b.length; j++)
      current.add([
        previous[j] + 1,
        current[j - 1] + 1,
        previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1),
      ].reduce(min));
    previous = current;
  }
  return previous.last;
}
