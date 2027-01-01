import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/pages/monthlySummaryPage.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/defaultPreferences.dart';
import 'package:budget/struct/monthlySummary.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/splitwise/splitMath.dart';
import 'package:budget/struct/splitwise/splitService.dart';
import 'package:budget/struct/splitwise/splitwiseApi.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<String> spend(
  double amount,
  DateTime date, {
  String category = "1",
  String wallet = "0",
  bool income = false,
  bool paid = true,
  TransactionSpecialType? type,
}) async {
  Transaction added = await database
      .into(database.transactions)
      .insertReturning(TransactionsCompanion.insert(
          name: "Payment",
          amount: income ? amount : -amount,
          note: "",
          categoryFk: category,
          walletFk: Value(wallet),
          dateCreated: Value(date),
          income: Value(income),
          paid: Value(paid),
          type: Value(type)));
  return added.transactionPk;
}

final DateTime december = DateTime(2026, 12);

/// Android's side of the notifications
class FakeNotifications {
  Map<int, Map> pending = {};
  Map<int, Map> shown = {};

  Future<dynamic> answer(MethodCall call) async {
    switch (call.method) {
      case "zonedSchedule":
        pending[call.arguments["id"]] = call.arguments;
      case "show":
        shown[call.arguments["id"]] = call.arguments;
      case "cancel":
        int id = call.arguments is Map ? call.arguments["id"] : call.arguments;
        pending.remove(id);
        shown.remove(id);
      case "pendingNotificationRequests":
        return [
          for (Map request in pending.values)
            {
              for (String key in ["id", "title", "body", "payload"])
                key: request[key]
            }
        ];
    }
    return null;
  }

  /// The time passes
  void deliver() {
    shown.addAll(pending);
    pending.clear();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    sharedPreferences = await SharedPreferences.getInstance();
    appStateSettings = await getDefaultPreferences();
    appStateSettings["selectedWalletPk"] = "0";
    appStateSettings["cachedCurrencyExchange"] = {"inr": 80, "usd": 1};
    database = FinanceDatabase(NativeDatabase.memory());
    for (var (pk, currency) in [("0", "inr"), ("1", "usd")])
      await database.into(database.wallets).insert(WalletsCompanion.insert(
          walletPk: Value(pk),
          name: "Account $pk",
          currency: Value(currency),
          order: int.parse(pk)));
    for (var (pk, name) in [
      ("0", "Balance Correction"),
      ("1", "Dining"),
      ("2", "Travel"),
      ("3", "Needs label"),
    ])
      await database.into(database.categories).insert(
          CategoriesCompanion.insert(
              categoryPk: Value(pk), name: name, order: int.parse(pk)));
  });
  tearDown(() => database.close());

  Future<void> threeUsualMonths() async {
    for (int month in [9, 10, 11]) {
      await spend(3000, DateTime(2026, month, 1, 9));
      await spend(1000, DateTime(2026, month, 30, 23, 59), category: "2");
    }
  }

  Future<void> rahulOwes(double amount) async {
    appStateSettings["friends"] = [
      SplitwisePerson(id: -2, name: "Rahul").toJson(),
      SplitwisePerson(id: -3, name: "Asha").toJson(),
    ];
    await saveSplit(
      transactionPk: await spend(amount * 2, DateTime(2026, 12, 10)),
      groupId: null,
      post: false,
      shares: [
        SplitShare(
            id: -1, name: "You", isMe: true, paid: amount * 2, owed: amount),
        SplitShare(id: -2, name: "Rahul", owed: amount),
      ],
    );
  }

  group("what was spent", () {
    test("only the month's own spending counts", () async {
      await spend(100, DateTime(2026, 12, 1));
      await spend(200, DateTime(2026, 12, 31, 23, 59));
      await spend(1, DateTime(2026, 12, 5), wallet: "1"); // 80 rupees
      await spend(5000, DateTime(2026, 11, 30, 23, 59));
      await spend(5000, DateTime(2027, 1, 1));
      await spend(5000, DateTime(2026, 12, 5), category: "0");
      await spend(5000, DateTime(2026, 12, 5), income: true);
      await spend(5000, DateTime(2026, 12, 5), paid: false);
      await spend(5000, DateTime(2026, 12, 5),
          type: TransactionSpecialType.credit);
      await spend(20, DateTime(2026, 12, 5),
          type: TransactionSpecialType.subscription);
      expect((await getMonthlySummary(december)).spent, 400);
    });

    test("only my share counts, and the rest is owed", () async {
      await rahulOwes(450);
      MonthlySummary summary = await getMonthlySummary(december);
      expect(summary.spent, 450);
      expect(summary.owed.single.friend.name, "Rahul");
      expect(summary.owed.single.amount, 450);
    });
  });

  group("what is usual", () {
    test("is the average of three months", () async {
      await threeUsualMonths();
      await spend(99999, DateTime(2026, 8, 1));
      await spend(5000, DateTime(2026, 12, 4));
      await spend(1000, DateTime(2026, 12, 5), category: "2");
      MonthlySummary summary = await getMonthlySummary(december);
      expect(summary.usual, 4000);
      expect(summary.comparedMonths, 3);
      expect(describeChange(summary), "₹2,000 more than usual");
      expect(summary.rises.map((of) => of.category.name), ["Dining"]);
      expect(summary.rises.single.usual, 3000);
    });

    test("leaves out the month the user started in", () async {
      await spend(300, DateTime(2026, 11, 20));
      await spend(5000, DateTime(2026, 12, 4));
      MonthlySummary summary = await getMonthlySummary(december);
      expect(summary.usual, isNull);
      expect(summary.rises, isEmpty);
      MonthlySummary next = await getMonthlySummary(DateTime(2027, 1));
      expect(next.comparedMonths, 1);
      expect(next.usual, 5000);
    });

    test("small rises and payments without a label aren't named", () async {
      await threeUsualMonths();
      await spend(3100, DateTime(2026, 12, 4));
      await spend(1100, DateTime(2026, 12, 5), category: "2");
      await spend(900, DateTime(2026, 12, 5), category: "3");
      MonthlySummary summary = await getMonthlySummary(december);
      expect(summary.rises, isEmpty);
    });
  });

  test("the text has all three parts", () async {
    await threeUsualMonths();
    await spend(2500, DateTime(2026, 12, 4), category: "2");
    await rahulOwes(3000);
    var (:title, :body) =
        describeMonthlySummary(await getMonthlySummary(december));
    expect(title, "You spent ₹5,500 in December");
    expect(
        body,
        "₹1,500 more than usual.\n"
        "What rose: Travel ₹2,500 (usually ₹1,000).\n"
        "Friends owe you ₹3,000: Rahul ₹3,000.");
  });

  group("notification", () {
    late FakeNotifications android;
    setUp(() {
      android = FakeNotifications();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
              MethodChannel("dexterous.com/flutter/local_notifications"),
              android.answer);
    });

    test("comes on the 1st at 10", () {
      expect(nextMonthlySummary(DateTime(2026, 12, 20)),
          (time: DateTime(2027, 1, 1, 10), month: december));
      expect(nextMonthlySummary(DateTime(2027, 1, 1, 9, 59)),
          (time: DateTime(2027, 1, 1, 10), month: december));
      expect(nextMonthlySummary(DateTime(2027, 1, 1, 10)),
          (time: DateTime(2027, 2, 1, 10), month: DateTime(2027, 1)));
      expect(monthOfPayload(monthlySummaryPayload(december)), december);
      expect(monthOfPayload("openFriends?transactionPk=friends"), isNull);
      expect(monthOfPayload(""), isNull);
    });

    // Only a time in the future can be scheduled
    test("always has the latest amounts", () async {
      await spend(100, DateTime(2098, 12, 1));
      await updateMonthlySummaryNotification(now: DateTime(2098, 12, 20));
      expect(android.pending.values.single["title"], contains("₹100 "));
      await spend(150, DateTime(2098, 12, 21));
      await updateMonthlySummaryNotification(now: DateTime(2098, 12, 21));
      expect(android.pending.values.single["title"], contains("₹250 "));
    });

    test("stays when the next month starts empty", () async {
      await spend(100, DateTime(2098, 12, 1));
      await updateMonthlySummaryNotification(now: DateTime(2098, 12, 20));
      android.deliver();
      await updateMonthlySummaryNotification(now: DateTime(2099, 1, 1, 11));
      expect(android.shown, hasLength(1));
      expect(android.pending, isEmpty);
    });

    test("isn't lost if Android is late", () async {
      await spend(100, DateTime(2098, 12, 1));
      await updateMonthlySummaryNotification(now: DateTime(2098, 12, 20));
      await spend(70, DateTime(2099, 1, 1, 10, 4));
      await updateMonthlySummaryNotification(now: DateTime(2099, 1, 1, 10, 5));
      expect(
          android.shown.values.single["title"], "You spent ₹100 in December");
      expect(
          android.pending.values.single["title"], "You spent ₹70 in January");
    });

    test("can be turned off", () async {
      await spend(100, DateTime(2098, 12, 1));
      await updateMonthlySummaryNotification(now: DateTime(2098, 12, 20));
      expect(android.pending, hasLength(1));
      appStateSettings[monthlySummarySetting] = false;
      await updateMonthlySummaryNotification(now: DateTime(2098, 12, 20));
      expect(android.pending, isEmpty);
    });
  });

  testWidgets("the page shows the same", (tester) async {
    tester.view.physicalSize = Size(360, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      await threeUsualMonths();
      await spend(2500, DateTime(2026, 12, 4), category: "2");
      await rahulOwes(3000);
    });
    await tester.runAsync(() => tester.pumpWidget(MaterialApp(
          theme: ThemeData(extensions: [
            getAppColors(
              brightness: Brightness.light,
              themeData: ThemeData(),
              accentColor: Colors.blue,
            )
          ]),
          home: MonthlySummaryPage(month: december),
        )));
    await tester.runAsync(() => Future.delayed(Duration(milliseconds: 300)));
    await tester.pump(Duration(seconds: 1));
    await tester.pump(Duration(seconds: 1));
    expect(find.text("₹5,500"), findsOneWidget);
    expect(find.text("₹1,500 more than usual"), findsOneWidget);
    expect(find.text("Usually ₹1,000"), findsNWidgets(2));
    expect(find.text("Rahul"), findsOneWidget);
    await tester.runAsync(() async {
      await tester.pumpWidget(SizedBox());
      await Future.delayed(Duration(milliseconds: 100));
    });
  }, timeout: Timeout(Duration(seconds: 30)));
}
