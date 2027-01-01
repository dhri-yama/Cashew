import 'dart:math';

import 'package:budget/struct/bankMessages/categoryPredictor.dart';
import 'package:budget/struct/bankMessages/knownShops.dart';

// Finds payments that repeat every month, quarter, half year or year.
// Pure Dart, no Flutter or database dependencies.

class RecurringPayment {
  const RecurringPayment({
    required this.payee,
    required this.amount,
    required this.date,
    this.isAutopay = false,
  });
  final String payee;
  final double amount;
  final DateTime date;

  /// The bank wrote that it was charged automatically
  final bool isAutopay;
}

class FoundSubscription {
  const FoundSubscription({
    required this.payments,
    required this.months,
    required this.isCertain,
    required this.isOnlyPayment,
  });

  /// Oldest first
  final List<RecurringPayment> payments;

  /// How many months are between two payments
  final int months;

  /// Otherwise the user should be asked. Rent repeats too.
  final bool isCertain;

  /// Whether nothing else is paid to this payee. Amazon is paid for Prime and
  /// for shopping, for example.
  final bool isOnlyPayment;

  RecurringPayment get last => payments.last;
  String get key => subscriptionKey(last.payee);
  DateTime get nextDate => addMonths(last.date, months);

  /// What it cost before the price last went up, if it did
  double? get priceBefore {
    List<double> amounts = [for (var payment in payments) payment.amount];
    for (int i = amounts.length - 1; i > 0; i--)
      if (!isSamePrice(amounts[i], amounts[i - 1]))
        return isPriceRise(amounts[i - 1], amounts[i],
                payee: last.payee, earlier: amounts.sublist(0, i))
            ? amounts[i - 1]
            : null;
    return null;
  }
}

final RegExp _autopay = RegExp(
  r"\bauto[ \-]?(?:pay|debit(?:ed)?)\b|\be-?mandate\b|\b(?:upi|si)[ \-]?mandate\b|"
  r"\bmandate\b|\bstanding instructions?\b|\brecurring\b|\bsubscription\b",
  caseSensitive: false,
);

/// Whether the text says that a payment was charged without the user doing it
bool saysAutopay(String body) => _autopay.hasMatch(body);

// Only those that sell nothing but subscriptions
final RegExp _services = RegExp(
  r"\b(?:netflix|spotify|youtube|you tube|(?:jio ?)?hotstar|jio ?star|sony ?liv|zee ?5|prime video|"
  r"amazon prime|google one|google youtube|icloud|open ?ai|chatgpt|anthropic|claude|cursor|github|notion|"
  r"canva|adobe|linkedin|audible|kindle|dropbox|figma|crunchyroll|discord|nordvpn|"
  r"sun ?nxt|fancode|jio ?saavn|saavn|midjourney|perplexity|grammarly|duolingo|"
  r"coursera|patreon|microsoft 365|office 365)\b",
  caseSensitive: false,
);

bool isSubscriptionService(String payee) =>
    _services.hasMatch(payee.replaceAll(RegExp(r"[^A-Za-z0-9]+"), " ")) ||
    _services.hasMatch(findKnownShop(payee)?.name ?? "");

/// The same for every way a bank writes a payee
String subscriptionKey(String payee) =>
    findKnownShop(payee)?.name?.toLowerCase() ?? payeeKey(payee);

/// Foreign prices differ a little every month
bool isSamePrice(double a, double b) =>
    (a - b).abs() < 0.005 || max(a, b) <= min(a, b) * 1.02;

/// [earlier] are the amounts paid before, oldest first. If those were always
/// different, like a power bill, a higher one is nothing special.
bool isPriceRise(double before, double now,
    {required String payee, required List<double> earlier}) {
  if (now <= before || isSamePrice(before, now)) return false;
  List<double> recent = earlier.sublist(max(0, earlier.length - 4));
  int changes = 0;
  for (int i = 1; i < recent.length; i++)
    if (!isSamePrice(recent[i - 1], recent[i])) changes++;
  if (recent.length > 2) return changes <= 1;
  if (changes > 0) return false;
  return recent.length == 2 ||
      isSubscriptionService(payee) ||
      findKnownShop(payee)?.type != ShopType.bills;
}

/// The 31st becomes the last day of a shorter month
DateTime addMonths(DateTime date, int months) {
  int lastDay = DateTime(date.year, date.month + months + 1, 0).day;
  return DateTime(date.year, date.month + months, min(date.day, lastDay),
      date.hour, date.minute);
}

/// How many days a payment can be off, by the months in between. Payments move
/// with weekends, and some plans have 28 days.
const Map<int, int> _tolerance = {1: 5, 3: 9, 6: 12, 12: 15};
int toleranceFor(int months) => _tolerance[months] ?? 5;

int daysApart(DateTime a, DateTime b) =>
    (a.difference(b).inHours.abs() / 24).round();

// A repeated visit to these is a habit, unless the bank calls it autopay
const Set<ShopType> _visited = {
  ShopType.tea,
  ShopType.dining,
  ShopType.groceries,
  ShopType.shopping,
  ShopType.transit,
  ShopType.travel,
};

/// Whether another amount there is probably not the subscription's new price
bool isOftenVisited(String payee) =>
    _visited.contains(findKnownShop(payee)?.type);

/// Money that isn't spent
bool _isSaving(String payee) => const {ShopType.investments, ShopType.cash}
    .contains(findKnownShop(payee)?.type);

/// Whether a first payment is worth asking about
bool mayBeSubscription(RecurringPayment payment) =>
    !_isSaving(payment.payee) &&
    (payment.isAutopay || isSubscriptionService(payment.payee));

/// Leaves out what seems to have ended before [now]
List<FoundSubscription> findRecurring(
    Iterable<RecurringPayment> payments, DateTime now) {
  Map<String, List<RecurringPayment>> byPayee = {};
  for (RecurringPayment payment in payments) {
    if (_isSaving(payment.payee)) continue;
    String key = subscriptionKey(payment.payee);
    if (key != "") (byPayee[key] ??= []).add(payment);
  }
  return [
    for (List<RecurringPayment> group in byPayee.values)
      for (FoundSubscription found
          in _findInGroup(group..sort((a, b) => a.date.compareTo(b.date))))
        if (now.isBefore(found.nextDate
            .add(Duration(days: toleranceFor(found.months) + 10))))
          found
  ];
}

List<FoundSubscription> _findInGroup(List<RecurringPayment> group) {
  FoundSubscription? whole = _asSubscription(group, isOnlyPayment: true);
  if (whole != null) return [whole];

  List<FoundSubscription> found = [];
  List<RecurringPayment> rest = group;
  List<RecurringPayment> autopay = group.where((p) => p.isAutopay).toList();
  if (autopay.length < group.length) {
    FoundSubscription? charged = _asSubscription(autopay, isOnlyPayment: false);
    if (charged != null) {
      found.add(charged);
      rest = group.where((p) => !p.isAutopay).toList();
    }
  }
  // Several plans at one company, or a plan among other payments
  List<RecurringPayment> byAmount = [...rest]
    ..sort((a, b) => a.amount.compareTo(b.amount));
  List<List<RecurringPayment>> samePrice = [];
  for (RecurringPayment payment in byAmount)
    if (samePrice.isNotEmpty &&
        isSamePrice(samePrice.last.first.amount, payment.amount))
      samePrice.last.add(payment);
    else
      samePrice.add([payment]);
  for (List<RecurringPayment> payments in samePrice) {
    FoundSubscription? plan = _asSubscription(
        payments..sort((a, b) => a.date.compareTo(b.date)),
        isOnlyPayment: false);
    if (plan != null) found.add(plan);
  }
  return found;
}

FoundSubscription? _asSubscription(List<RecurringPayment> payments,
    {required bool isOnlyPayment}) {
  if (payments.length < 2) return null;
  bool isCertain = payments.any((p) => p.isAutopay) ||
      isSubscriptionService(payments.last.payee);
  if (!isCertain) {
    if (payments.length < 3 || isOftenVisited(payments.last.payee)) return null;
    int changes = 0;
    for (int i = 1; i < payments.length; i++) {
      double a = payments[i - 1].amount, b = payments[i].amount;
      if (isSamePrice(a, b)) continue;
      changes++;
      if (max(a, b) > min(a, b) * 2) return null;
    }
    // Three different amounts are no fixed price
    if (changes > (payments.length - 1) ~/ 3) return null;
  }
  for (int months in _tolerance.keys) {
    int fits = 0, skipped = 0;
    bool isRegular = true;
    for (int i = 1; i < payments.length && isRegular; i++) {
      DateTime from = payments[i - 1].date, to = payments[i].date;
      if (daysApart(addMonths(from, months), to) <= toleranceFor(months))
        fits++;
      // One message can be missing
      else if (months == 1 &&
          daysApart(addMonths(from, 2), to) <= toleranceFor(months))
        skipped++;
      else
        isRegular = false;
    }
    if (isRegular && (skipped == 0 || fits >= 2 * skipped))
      return FoundSubscription(
        payments: payments,
        months: months,
        isCertain: isCertain,
        isOnlyPayment: isOnlyPayment,
      );
  }
  return null;
}
