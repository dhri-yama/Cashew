import 'package:budget/database/tables.dart';
import 'package:budget/struct/bankMessages/bankMessageParser.dart';
import 'package:budget/struct/bankMessages/bankMessageService.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/settings.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

final DateTime now = DateTime.now();
DateTime ago(int minutes) => now.subtract(Duration(minutes: minutes));

BankMessage app(String body, DateTime date) => BankMessage(
    sender: "app:in.amazon.mShop.android.shopping", body: body, date: date);

int _reference = 100000000000;
BankMessage bank(String payee, double amount, DateTime date) => BankMessage(
      sender: "VM-HDFCBK-S",
      body: "Sent Rs.${amount.toStringAsFixed(2)}\nFrom HDFC Bank A/C *1234\n"
          "To $payee\nOn 24/12/26\nRef ${_reference++}\nNot You? Call 1800",
      date: date,
    );
BankMessage zeptoOrder(DateTime date) => BankMessage(
    sender: "VM-ZEPTON-S", body: "Your Zepto order is confirmed.", date: date);

BankMessage swiggyOrder(DateTime date) => BankMessage(
    sender: "VM-SWIGGY-S", body: "Your Swiggy order is confirmed.", date: date);

void main() {
  // The wording of Amazon's notifications isn't known yet. The first two are its
  // SMS alerts, the others are made up.
  test("payments", () {
    for (var (body, amount, payee) in [
      (
        "Payment of Rs 85.27 using Apay balance is successful at Uber India. Updated balance is Rs 754.29.",
        85.27,
        "Uber India"
      ),
      (
        "Payment of Rs 241.09 using Apay Balance successful at merchant. Updated Balance: Rs696.15",
        241.09,
        null
      ),
      (
        "Payment successful\n₹249 paid to Zepto using Amazon Pay balance",
        249.0,
        "Zepto"
      ),
      ("Paid ₹1,249.50 to Zepto", 1249.5, "Zepto"),
      (
        "Amazon Pay\nYour payment of ₹249.00 to Zepto was successful.",
        249.0,
        "Zepto"
      ),
      ("Payment of ₹249 successful", 249.0, null),
      ("Updated balance ₹500\n₹249 paid at Blinkit", 249.0, "Blinkit"),
      ("You paid ₹249 to Zepto. ₹5 cashback credited.", 249.0, "Zepto"),
    ]) {
      ParsedBankMessage? parsed = parseBankMessage(app(body, now));
      expect(parsed, isNotNull, reason: body);
      expect((parsed!.amount, parsed.payee), (amount, payee), reason: body);
      expect(parsed.isIncome, isFalse);
    }
  });

  test("refunds to the wallet", () {
    for (var (body, payee) in [
      ("Refund of ₹249 credited to your Amazon Pay balance", null),
      ("Refund received\n₹249 from Zepto credited to your wallet", "Zepto"),
    ]) {
      ParsedBankMessage parsed = parseBankMessage(app(body, now))!;
      expect((parsed.amount, parsed.payee), (249.0, payee), reason: body);
      expect((parsed.isRefund, parsed.isIncome), (true, true), reason: body);
    }
  });

  test("not payments", () {
    for (String body in [
      "₹500 added to your Amazon Pay balance",
      "Refund of ₹249 credited to your bank account",
      "Refund of ₹249 will be added to your Amazon Pay balance",
      "You received ₹249 from Rahul",
      "Rahul paid you ₹249",
      "Payment of ₹249 to Zepto failed",
      "Your electricity bill of ₹900 is due. Pay now",
      "Zepto has requested ₹249",
      "Get ₹50 back when you pay with Amazon Pay",
      "Flat 20% off, paid with Amazon Pay above ₹500",
      "Your package was delivered",
    ]) expect(parseBankMessage(app(body, now)), isNull, reason: body);
  });

  group("adding", () {
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      sharedPreferences = await SharedPreferences.getInstance();
      appStateSettings = {"sharedBudgets": false, "selectedWalletPk": "0"};
      database = FinanceDatabase(NativeDatabase.memory());
      await database.into(database.wallets).insert(WalletsCompanion.insert(
          walletPk: Value("0"),
          name: "Main",
          currency: Value("inr"),
          order: 0));
      for (var (pk, name) in [("1", "Dining"), ("2", "Groceries")])
        await database.into(database.categories).insert(
            CategoriesCompanion.insert(
                categoryPk: Value(pk), name: name, order: int.parse(pk)));
    });
    tearDown(() => database.close());

    Future<List<Transaction>> all() => (database.select(database.transactions)
          ..orderBy([(t) => OrderingTerm.asc(t.dateCreated)]))
        .get();
    bool isAsking() =>
        loadOrderQuestions().any((order) => order.state == OrderState.asked);

    test("a wallet payment answers the question about the order", () async {
      for (List<BankMessage> messages in [
        [zeptoOrder(ago(40)), app("₹249 paid to Zepto", ago(39))],
        [app("₹99 paid to Zepto", ago(5)), zeptoOrder(ago(4))],
      ]) {
        await addFromBankMessages(messages);
        expect(isAsking(), isFalse);
        await sharedPreferences.remove("bankMessagesOrders");
      }
      expect([for (var t in await all()) (t.amount, t.categoryFk)],
          [(-249, "2"), (-99, "2")]);
    });

    test("the order says which shop it was", () async {
      await addFromBankMessages(
          [zeptoOrder(ago(40)), app("Payment of ₹249 successful", ago(39))]);
      expect(isAsking(), isFalse);
      expect((await all()).single.name, "Zepto");
      await sharedPreferences.remove("bankMessagesOrders");

      await addFromBankMessages(
          [app("Payment of ₹99 successful", ago(5)), swiggyOrder(ago(4))]);
      expect(isAsking(), isFalse);
      Transaction second = (await all()).last;
      expect((second.name, second.categoryFk), ("Swiggy", "1"));
    });

    test("the bank and the app write about the same payment", () async {
      await addFromBankMessages(
          [bank("ZEPTO", 249, ago(40)), app("₹249 paid to Zepto", ago(39))]);
      await addFromBankMessages(
          [app("₹99 paid to Zepto", ago(20)), bank("ZEPTO", 99, ago(18))]);
      expect([for (var t in await all()) t.amount], [-249, -99]);
      // Paid again within minutes
      await addFromBankMessages(
          [bank("ZEPTO", 99, ago(17)), app("₹99 paid to Zepto", ago(16))]);
      expect((await all()).length, 3);
    });

    test("money added to the wallet for a payment counts once", () async {
      await addFromBankMessages([
        bank("AMAZON PAY", 249, ago(40)),
        app("₹249 paid to Zepto", ago(39)),
      ]);
      Transaction only = (await all()).single;
      expect((only.name, only.categoryFk), ("Zepto", "2"));
    });

    test("two shops with the same price are two payments", () async {
      await addFromBankMessages(
          [bank("SWIGGY", 249, ago(40)), app("₹249 paid to Zepto", ago(39))]);
      expect((await all()).length, 2);
    });

    test("a question that was answered isn't added again", () async {
      await addFromBankMessages([zeptoOrder(ago(40))]);
      await handleNotificationAction(
          "order:${loadOrderQuestions().single.id}", "amount", "249");
      await addFromBankMessages([app("₹249 paid to Zepto", ago(38))]);
      expect((await all()).length, 1);
    });
  });
}
