import 'dart:async';
import 'dart:math';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/bankMessages/bankMessageService.dart'
    show needsLabelCategoryName;
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/notificationsGlobal.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/splitwise/splitMath.dart';
import 'package:budget/struct/splitwise/splitService.dart';
import 'package:budget/struct/splitwise/splitwiseApi.dart';
import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:timezone/timezone.dart' as tz;

// What was spent in a month, what rose compared to the months before, and which
// friends still owe the user.
//
// A scheduled notification has a fixed text. Spending only changes while this
// app runs, with its screens or for a bank message, so the text is written again
// after every change. It is then right when Android shows it, without having to
// start the app for it.

const String monthlySummarySetting = "notificationsMonthlySummary";
const String _payload = "monthlySummary";

// Reminders use 0 to 14, upcoming transactions start at 101
const int _notificationId = 90;
const int _hour = 10;

/// How many months before it a month is compared to
const int _monthsToCompare = 3;

class CategorySpending {
  const CategorySpending(this.category, this.spent, this.usual);
  final TransactionCategory category;
  final double spent;

  /// Null if there is nothing to compare to
  final double? usual;
}

class MonthlySummary {
  const MonthlySummary({
    required this.month,
    required this.currency,
    required this.spent,
    required this.usual,
    required this.comparedMonths,
    required this.categories,
    required this.owed,
  });

  /// The first day of it
  final DateTime month;
  final String currency;
  final double spent;

  /// The average of [comparedMonths] earlier months, null without any
  final double? usual;
  final int comparedMonths;

  /// The ones with the most spending first
  final List<CategorySpending> categories;

  /// What friends owe the user now, whenever it was paid. Highest first.
  final List<({SplitwisePerson friend, double amount, String currency})> owed;

  bool get isEmpty => toCents(spent) == 0 && owed.isEmpty;

  /// Categories that went up by enough to matter, the largest rise first
  List<CategorySpending> get rises {
    if (usual == null) return [];
    double rise(CategorySpending of) => of.spent - of.usual!;
    return categories
        .where((of) =>
            // Says nothing about what the money was for
            of.category.name != needsLabelCategoryName &&
            rise(of) > of.usual! * 0.2 &&
            rise(of) > usual! * 0.03)
        .toList()
      ..sort((a, b) => rise(b).compareTo(rise(a)));
  }
}

DateTime monthOf(DateTime date) => DateTime(date.year, date.month);

Future<MonthlySummary> getMonthlySummary(DateTime month) async {
  month = monthOf(month);
  DateTime monthsBefore(int months) =>
      DateTime(month.year, month.month - months);

  List<TransactionWallet> wallets = await database.getAllWallets();
  AllWallets allWallets = AllWallets(
    list: wallets,
    indexedByPk: {
      for (TransactionWallet wallet in wallets) wallet.walletPk: wallet
    },
  );

  // The same that counts as an expense elsewhere: no loans, and no balance
  // corrections, which card bills, own transfers and friends' shares are
  Expression<bool> isSpending($TransactionsTable t) =>
      t.income.equals(false) &
      t.paid.equals(true) &
      t.categoryFk.equals("0").not() &
      t.objectiveLoanFk.isNull() &
      (t.type.isNull() |
          t.type.isNotInValues(
              [TransactionSpecialType.credit, TransactionSpecialType.debt]));

  List<Transaction> transactions = await (database.select(database.transactions)
        ..where((t) =>
            isSpending(t) &
            t.dateCreated.isBiggerOrEqualValue(monthsBefore(_monthsToCompare)) &
            t.dateCreated.isSmallerThanValue(monthsBefore(-1))))
      .get();
  Transaction? first = await (database.select(database.transactions)
        ..where(isSpending)
        ..orderBy([(t) => OrderingTerm.asc(t.dateCreated)])
        ..limit(1))
      .getSingleOrNull();

  Map<DateTime, Map<String, double>> spentIn = {};
  for (Transaction transaction in transactions) {
    Map<String, double> of =
        spentIn.putIfAbsent(monthOf(transaction.dateCreated), () => {});
    of[transaction.categoryFk] = (of[transaction.categoryFk] ?? 0) -
        transaction.amount *
            amountRatioToPrimaryCurrencyGivenPk(
                allWallets, transaction.walletFk);
  }

  // The month the user started in is mostly incomplete, and would make
  // everything after it look like a rise
  bool isComplete(DateTime earlier) =>
      spentIn.containsKey(earlier) &&
      first!.dateCreated.isBefore(DateTime(earlier.year, earlier.month, 4));
  List<Map<String, double>> earlier = [
    for (int i = 1; i <= _monthsToCompare; i++)
      if (isComplete(monthsBefore(i))) spentIn[monthsBefore(i)]!
  ];
  double? usualOf(String categoryPk) => earlier.isEmpty
      ? null
      : earlier.fold<double>(0, (sum, of) => sum + (of[categoryPk] ?? 0)) /
          earlier.length;

  Map<String, double> spent = spentIn[month] ?? {};
  Set<String> used = {...spent.keys, for (var of in earlier) ...of.keys};
  List<CategorySpending> categories = [
    for (TransactionCategory category in await database.getAllCategories())
      if (used.contains(category.categoryPk))
        CategorySpending(category, spent[category.categoryPk] ?? 0,
            usualOf(category.categoryPk))
  ]..sort((a, b) => b.spent.compareTo(a.spent));

  List<Split> splits = await getAllSplits();
  return MonthlySummary(
    month: month,
    currency: allWallets
            .indexedByPk[appStateSettings["selectedWalletPk"]]?.currency ??
        "inr",
    spent: spent.values.fold(0, (sum, amount) => sum + amount),
    usual: earlier.isEmpty
        ? null
        : used.fold<double>(0, (sum, pk) => sum + usualOf(pk)!),
    comparedMonths: earlier.length,
    categories: categories,
    owed: _owedByFriends(splits),
  );
}

List<({SplitwisePerson friend, double amount, String currency})> _owedByFriends(
    List<Split> splits) {
  List<SplitwisePerson> friends = splitFriends();
  Set<String> currencies = {
    for (SplitwisePerson friend in friends) ...friend.balances.keys,
    for (Split split in splits) split.currency,
  };
  return [
    for (SplitwisePerson friend in friends)
      for (String currency in currencies)
        if (balanceWith(friend.id, currency, splits) case double amount
            when toCents(amount) > 0)
          (friend: friend, amount: amount, currency: currency)
  ]..sort((a, b) => b.amount.compareTo(a.amount));
}

// ---- Describing it ----

/// Without paise, which only distract in totals of a month
String wholeMoney(double amount, String currency) =>
    money(amount.roundToDouble(), currency);

/// Null if there is nothing to compare to
String? describeChange(MonthlySummary summary) {
  double? usual = summary.usual;
  if (usual == null) return null;
  double change = summary.spent - usual;
  if (change.abs() <= usual.abs() * 0.05) return "About the same as usual";
  return "${wholeMoney(change.abs(), summary.currency)} "
      "${change > 0 ? "more" : "less"} than usual";
}

/// "₹500", or "₹500 and USD 20.00"
String describeOwed(MonthlySummary summary) {
  Map<String, double> totals = {};
  for (var (friend: _, :amount, :currency) in summary.owed)
    totals[currency] = (totals[currency] ?? 0) + amount;
  return [
    for (var MapEntry(key: currency, value: total) in totals.entries)
      money(roundMoney(total), currency)
  ].join(" and ");
}

String _firstFew(List<String> all) {
  const int limit = 3;
  return all.take(limit).join(", ") +
      (all.length > limit ? " and ${all.length - limit} more" : "");
}

({String title, String body}) describeMonthlySummary(MonthlySummary summary) {
  String amount(double value) => wholeMoney(value, summary.currency);
  List<CategorySpending> rises = summary.rises;
  return (
    title: "You spent ${amount(summary.spent)} in "
        "${DateFormat.MMMM().format(summary.month)}",
    body: [
      "${describeChange(summary) ?? "No full month before it to compare with"}.",
      if (rises.isNotEmpty)
        "What rose: " +
            _firstFew([
              for (CategorySpending of in rises)
                "${of.category.name} ${amount(of.spent)} "
                    "(usually ${amount(max(0, of.usual!))})"
            ]) +
            ".",
      if (summary.owed.isNotEmpty)
        "Friends owe you ${describeOwed(summary)}: " +
            _firstFew([
              for (var (:friend, :amount, :currency) in summary.owed)
                "${friend.name} ${money(amount, currency)}"
            ]) +
            ".",
    ].join("\n"),
  );
}

// ---- Notification ----

/// When the next summary is shown, and the month it is about
({DateTime time, DateTime month}) nextMonthlySummary(DateTime now) {
  DateTime time = DateTime(now.year, now.month, 1, _hour);
  if (!time.isAfter(now)) time = DateTime(now.year, now.month + 1, 1, _hour);
  return (time: time, month: DateTime(time.year, time.month - 1));
}

// Not with DateFormat, which doesn't know other languages in the background
String monthlySummaryPayload(DateTime month) =>
    "$_payload?month=${month.year}-${month.month.toString().padLeft(2, "0")}";

/// The month that a tapped notification is about, null if it is another one
DateTime? monthOfPayload(String? payload) {
  Uri? uri = Uri.tryParse(payload ?? "");
  if (uri == null || uri.path != _payload) return null;
  return DateTime.tryParse("${uri.queryParameters["month"]}-01");
}

Future<void> _updating = Future.value();

/// Writes the text of the next summary again. Works without the app's screens.
Future<void> updateMonthlySummaryNotification({DateTime? now}) {
  if (defaultTargetPlatform != TargetPlatform.android || kIsWeb)
    return Future.value();
  return _updating = _updating.then((_) async {
    try {
      await _update(now ?? DateTime.now());
    } catch (e) {
      print("Could not prepare the monthly summary: " + e.toString());
    }
  });
}

bool get _isOn => appStateSettings[monthlySummarySetting] != false;

Future<void> _update(DateTime now) async {
  if (!_isOn) return await cancelMonthlySummaryNotification();
  var (:time, :month) = nextMonthlySummary(now);

  PendingNotificationRequest? pending =
      (await flutterLocalNotificationsPlugin.pendingNotificationRequests())
          .where((request) => request.id == _notificationId)
          .firstOrNull;
  // Android can be a while late. The next one would then take its place.
  DateTime? overdue = monthOfPayload(pending?.payload);
  if (overdue != null && overdue.isBefore(month)) {
    await flutterLocalNotificationsPlugin.cancel(_notificationId);
    pending = null;
    MonthlySummary summary = await getMonthlySummary(overdue);
    if (!summary.isEmpty) {
      var (:title, :body) = describeMonthlySummary(summary);
      await flutterLocalNotificationsPlugin.show(
          _notificationId, title, body, _details(body),
          payload: monthlySummaryPayload(overdue));
    }
  }

  MonthlySummary summary = await getMonthlySummary(month);
  // May have been turned off in the meantime
  if (!_isOn) return await cancelMonthlySummaryNotification();
  if (summary.isEmpty) {
    // Cancelling also takes away last month's summary if it is still shown
    if (pending != null)
      await flutterLocalNotificationsPlugin.cancel(_notificationId);
    return;
  }
  var (:title, :body) = describeMonthlySummary(summary);
  await flutterLocalNotificationsPlugin.zonedSchedule(
    _notificationId,
    title,
    body,
    tz.TZDateTime.from(time, tz.UTC),
    _details(body),
    payload: monthlySummaryPayload(month),
    uiLocalNotificationDateInterpretation:
        UILocalNotificationDateInterpretation.absoluteTime,
    androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
  );
}

NotificationDetails _details(String body) => NotificationDetails(
      android: AndroidNotificationDetails(
        "monthlySummary",
        "Monthly summary",
        importance: Importance.high,
        priority: Priority.high,
        icon: "notification_icon_android2",
        styleInformation: BigTextStyleInformation(body),
      ),
    );

Future<void> cancelMonthlySummaryNotification() =>
    flutterLocalNotificationsPlugin.cancel(_notificationId);

StreamSubscription? _changes;
Timer? _updateTimer;

void _changed() {
  _updateTimer?.cancel();
  _updateTimer = Timer(Duration(seconds: 2), updateMonthlySummaryNotification);
}

/// Called when the app starts
Future<void> initMonthlySummary() async {
  _changes?.cancel();
  _changes = database
      .tableUpdates(TableUpdateQuery.onAllTables([
        database.transactions,
        database.categories,
        database.wallets,
        database.splits,
      ]))
      .listen((_) => _changed());
  splitwiseChanged
    ..removeListener(_changed)
    ..addListener(_changed);
  await updateMonthlySummaryNotification();
}
