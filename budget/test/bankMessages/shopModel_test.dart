import 'dart:convert';
import 'dart:io';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/bankMessages/bankMessageParser.dart';
import 'package:budget/struct/bankMessages/bankMessageService.dart';
import 'package:budget/struct/bankMessages/categoryPredictor.dart';
import 'package:budget/struct/bankMessages/knownBrands.dart';
import 'package:budget/struct/bankMessages/knownShops.dart';
import 'package:budget/struct/bankMessages/shopModel.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/settings.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test("gives the same answers as where it was trained", () async {
    ShopModel model = await ShopModel.load();
    List expected = json.decode(
        await File("test/bankMessages/data/shop_model_expected.json")
            .readAsString());
    expect(expected.length, greaterThan(100));
    for (var [name, label, confidence] in expected) {
      var (type, actual) = model.classify(name);
      expect(type?.name ?? "other", label, reason: name);
      expect(actual, closeTo(confidence, 0.001), reason: name);
    }
  });

  test("no guess for people and codes", () async {
    ShopModel model = await ShopModel.load();
    for (String payee in ["SURESH KUMAR", "paytmqr2810@paytm", "Q12345@ybl"])
      expect(model.guess(payee), isNull, reason: payee);
  });

  test("recognises most of the names it wasn't made from", () async {
    ShopModel model = await ShopModel.load();
    int shops = 0, right = 0, wrong = 0, others = 0, falselyGuessed = 0;
    List<String> lines =
        await File("tools/shop_model/names_test.csv").readAsLines();
    for (String line in lines.skip(1)) {
      List<String> cells = line.split(",");
      String type = cells[cells.length - 2];
      String payee = cells
          .sublist(0, cells.length - 2)
          .join(",")
          .replaceAll(RegExp(r'^"|"$'), "");
      String? guess =
          (findKnownShop(payee)?.type ?? model.guess(payee)?.$1)?.name;
      if (type == "other") {
        others++;
        if (guess != null) falselyGuessed++;
        continue;
      }
      shops++;
      // A tea shop also sells snacks
      const Set<String> food = {"tea", "dining"};
      if (guess == type || food.containsAll([guess, type]))
        right++;
      else if (guess != null) wrong++;
    }
    print("$right right and $wrong wrong of $shops shops, "
        "$falselyGuessed guesses for $others others");
    expect(right / shops, greaterThan(0.9));
    expect(wrong / shops, lessThan(0.03));
    expect(falselyGuessed / others, lessThan(0.05));
  });

  test("brand texts are unique and usable", () {
    Set<String> texts = {};
    for (Map<String, String> brands in knownBrands.values)
      for (String text in brands.values.expand((keys) => keys.split("|"))) {
        expect(texts.add(text.trim()), isTrue, reason: text);
        expect(text, matches(RegExp(r"^ ?[a-z]+( [a-z]+)* ?$")));
      }
  });

  test("recognises brands with a common name only as a whole", () {
    String? nameOf(String payee) => findKnownShop(payee)?.name;
    expect(nameOf("WOODLAND"), "Woodland");
    expect(nameOf("WOODLAND NOIDA"), "Woodland");
    expect(nameOf("ZARA INDIA PVT LTD"), "Zara");
    expect(nameOf("VANS STORE 1204 NEW DELHI"), "Vans");
    expect(nameOf("LIC"), "LIC");
    for (String payee in ["WOODLAND HEIGHTS", "MOHAN MORE", "MAX MATHEW"])
      expect(findKnownShop(payee), isNull, reason: payee);
  });

  test("recognises what small shops write, also misspelt", () {
    for (var (payee, type) in [
      ("SAI XEROX", ShopType.shopping),
      ("BALAJI GERNAL STORE", ShopType.groceries),
      ("GUPTA PAN CENTER", ShopType.groceries),
      ("KISAN SEWA KENDRA", ShopType.transit),
      ("GANESH NASHTA CENTRE", ShopType.dining),
      ("HDFC ERGO GENERAL INS", ShopType.bills),
      ("ST MARYS HIGH SCHOOL", ShopType.education),
      ("UDEMY", ShopType.education),
      ("LOOKS SALON AND ACADEMY", ShopType.beauty),
    ]) expect(findKnownShop(payee)?.type, type, reason: payee);
  });

  test("a name takes little time", () async {
    ShopModel model = await ShopModel.load();
    Stopwatch watch = Stopwatch()..start();
    for (int i = 0; i < 1000; i++) {
      findKnownShop("SRI KRISHNA TIFFINS $i");
      model.classify("SRI KRISHNA TIFFINS $i");
    }
    print("${watch.elapsedMicroseconds / 1000} µs per name");
    expect(watch.elapsedMilliseconds, lessThan(1000));
  });

  test("the user's label comes first, then the name, then habits", () async {
    SharedPreferences.setMockInitialValues({});
    sharedPreferences = await SharedPreferences.getInstance();
    appStateSettings = {"sharedBudgets": false, "selectedWalletPk": "0"};
    database = FinanceDatabase(NativeDatabase.memory());
    await database.into(database.wallets).insert(
        WalletsCompanion.insert(walletPk: Value("0"), name: "Main", order: 0));
    for (var (index, name) in ["Dining", "Shopping", "Beauty"].indexed)
      await database.into(database.categories).insert(
          CategoriesCompanion.insert(
              categoryPk: Value("$index"), name: name, order: index));
    int reference = 300000000000;
    Future<AddedBankTransaction> pay(String payee, int day) async =>
        (await addFromBankMessages([
          BankMessage(
            sender: "VM-HDFCBK-S",
            body: "Sent Rs.80.00\nFrom HDFC Bank A/C *1234\nTo $payee\n"
                "On 24/12/26\nRef ${reference++}\nNot You? Call 1800",
            date: DateTime(2026, 12, day, 20),
          )
        ], notify: false))
            .single;

    AddedBankTransaction first = await pay("SRI KRISHNA TIFFINS", 1);
    expect(first.category.name, "Dining");
    expect(first.prediction!.reason, PredictionReason.shopName);
    expect(first.transaction.name, "Sri Krishna Tiffins");

    await database
        .createOrUpdateTransaction(first.transaction.copyWith(categoryFk: "1"));
    AddedBankTransaction second = await pay("SRI KRISHNA TIFFINS", 2);
    expect(second.category.name, "Shopping");
    expect(second.prediction!.reason, PredictionReason.payeeHistory);

    // Created once, instead of falling back to a habit at this time
    for (int day in [3, 4]) {
      AddedBankTransaction medicine = await pay("CITY DIAGNOSTICS $day", day);
      expect(medicine.category.name, "Health");
      expect(medicine.transaction.categoryFk, medicine.category.categoryPk);
    }
    expect(
        (await database.getAllCategories())
            .where((category) => category.name == "Health")
            .length,
        1);

    expect((await pay("LOOKS SALON", 3)).category.name, "Beauty");
    expect((await pay("SURESH KUMAR", 4)).prediction!.reason,
        PredictionReason.habit);
    await database.close();
  });
}
