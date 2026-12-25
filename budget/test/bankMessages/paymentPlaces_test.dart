import 'dart:io';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/bankMessages/bankMessageParser.dart';
import 'package:budget/struct/bankMessages/bankMessageService.dart';
import 'package:budget/struct/bankMessages/categoryPredictor.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/settings.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const Place teaStall = Place(12.97160, 77.59460);
const Place nextToTeaStall = Place(12.97200, 77.59480); // About 50 m
const Place acrossTown = Place(12.93520, 77.62450); // About 5 km
const CategoryLabel tea = CategoryLabel("tea");
const CategoryLabel dining = CategoryLabel("dining");
final DateTime night = DateTime(2026, 12, 1, 23, 40);

LabelledPayment past(int day,
        {CategoryLabel label = tea,
        Place? place = teaStall,
        double amount = 20,
        bool chosenByUser = true,
        String payee = "old@ybl"}) =>
    LabelledPayment(
      payee: payee,
      label: label,
      title: label.categoryPk,
      amount: amount,
      isIncome: false,
      date: night.add(Duration(days: day)),
      place: place,
      chosenByUser: chosenByUser,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  CategoryPrediction? atPlace(List<LabelledPayment> history, Place? place,
          {double amount = 20}) =>
      predictFromPlace(
          amount: amount,
          isIncome: false,
          date: night.add(Duration(days: 5)),
          history: history,
          place: place);

  test("a new payee at a known spot gets that spot's label", () {
    List<LabelledPayment> history = [past(0), past(1)];
    expect(atPlace(history, nextToTeaStall)!.label, tea);
    expect(atPlace(history, acrossTown), isNull);
    expect(atPlace(history, null), isNull);
    expect(atPlace(history, teaStall, amount: 900), isNull);
  });

  test("one labelled payment is enough, one automatic label isn't", () {
    CategoryPrediction? habit(List<LabelledPayment> history) =>
        predictFromHabit(
            amount: 20,
            isIncome: false,
            date: night.add(Duration(days: 5)),
            history: history);
    expect(atPlace([past(0)], teaStall)!.label, tea);
    expect(habit([past(0)])!.label, tea);
    expect(atPlace([past(0, chosenByUser: false)], teaStall), isNull);
    expect(habit([past(0, chosenByUser: false)]), isNull);
  });

  test("a mixed spot such as home gives no guess", () {
    expect(
        atPlace([
          past(0),
          past(1),
          past(2, label: dining),
          past(3, label: dining),
        ], teaStall),
        isNull);
  });

  test("a habit doesn't follow the user across town", () {
    CategoryPrediction? habit(Place? place) => predictFromHabit(
        amount: 20,
        isIncome: false,
        date: night.add(Duration(days: 5)),
        history: [for (int day = 0; day < 4; day++) past(day)],
        place: place);
    expect(habit(null)!.label, tea);
    expect(habit(teaStall)!.label, tea);
    expect(habit(acrossTown), isNull);
  });

  test("one payee with two places is told apart", () {
    CategoryPrediction at(Place place) => predictFromPayee(
        payee: "old@ybl",
        amount: 20,
        isIncome: false,
        date: night.add(Duration(days: 5)),
        place: place,
        history: [past(1), past(1, label: dining, place: acrossTown)])!;
    expect(at(teaStall).label, tea);
    expect(at(acrossTown).label, dining);
  });

  group("when a message arrives", () {
    late Directory folder;
    Map<String, double>? phoneIsAt;
    int lookups = 0;
    int reference = 200000000000;

    setUp(() async {
      folder = await Directory.systemTemp.createTemp("places");
      lookups = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        ..setMockMethodCallHandler(
            const MethodChannel("plugins.flutter.io/path_provider"),
            (call) async => folder.path)
        ..setMockMethodCallHandler(
            const MethodChannel("com.budget.tracker_app/bankMessages"),
            (call) async {
          if (call.method == "findPlace") lookups++;
          return phoneIsAt;
        });
      SharedPreferences.setMockInitialValues({});
      sharedPreferences = await SharedPreferences.getInstance();
      appStateSettings = {
        "sharedBudgets": false,
        "selectedWalletPk": "0",
        "bankMessagesLocation": true,
      };
      database = FinanceDatabase(NativeDatabase.memory());
      await database.into(database.wallets).insert(WalletsCompanion.insert(
          walletPk: Value("0"), name: "Main", order: 0));
      for (var (index, name) in ["Dining", "Tea", "Shopping"].indexed)
        await database.into(database.categories).insert(
            CategoriesCompanion.insert(
                categoryPk: Value("${index + 1}"), name: name, order: index));
    });
    tearDown(() async {
      await database.close();
      await folder.delete(recursive: true);
    });

    Future<AddedBankTransaction> add(String payee, {DateTime? date}) async =>
        (await addFromBankMessages([
          BankMessage(
            sender: "VM-HDFCBK-S",
            body: "Sent Rs.20.00\nFrom HDFC Bank A/C *1234\nTo $payee\n"
                "On 24/12/26\nRef ${reference++}\nNot You? Call 1800",
            date: date ?? DateTime.now(),
          )
        ], notify: false))
            .single;

    test("the place is remembered and used", () async {
      phoneIsAt = {"latitude": 12.9716, "longitude": 77.5946, "accuracy": 15};
      for (int daysAgo in [2, 1]) {
        Transaction transaction = (await add("shop$daysAgo@ybl")).transaction;
        await database.createOrUpdateTransaction(transaction.copyWith(
            categoryFk: "2",
            name: "Tea",
            dateCreated: DateTime.now().subtract(Duration(days: daysAgo))));
      }
      AddedBankTransaction guess = await add("new@ybl");
      expect(guess.category.name, "Tea");
      expect(guess.prediction!.reason, PredictionReason.place);

      await forgetPlaces();
      // Without the place, the time of day is still a hint
      expect((await add("another@ybl")).prediction!.reason,
          PredictionReason.habit);
    });

    test("removing all data leaves nothing learned", () async {
      phoneIsAt = {"latitude": 12.9716, "longitude": 77.5946, "accuracy": 15};
      Transaction tea = (await add("shop@ybl")).transaction;
      await database.createOrUpdateTransaction(
          tea.copyWith(categoryFk: "2", name: "Tea"));
      expect((await add("new@ybl")).category.name, "Tea");

      await stopAndForgetBankMessages();
      await Future.wait(
          [database.deleteEverything(), sharedPreferences.clear()]);
      await sharedPreferences.reload();
      expect(sharedPreferences.getKeys(), isEmpty);
      expect(await database.select(database.transactions).get(), isEmpty);
      expect(await database.getAllWallets(), isEmpty);
      expect(folder.listSync().map((file) => file.path), isEmpty);
    });

    test("no lookup for brands, old messages or when switched off", () async {
      phoneIsAt = null;
      await add("SWIGGY");
      await add("late@ybl",
          date: DateTime.now().subtract(Duration(minutes: 30)));
      appStateSettings["bankMessagesLocation"] = false;
      await add("off@ybl");
      expect(lookups, 0);
      appStateSettings["bankMessagesLocation"] = true;
      expect((await add("unknown@ybl")).prediction, isNull);
      expect(lookups, 1);
    });
  });
}
