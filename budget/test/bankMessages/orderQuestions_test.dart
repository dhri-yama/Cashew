import 'package:budget/database/tables.dart';
import 'package:budget/struct/bankMessages/bankMessageParser.dart';
import 'package:budget/struct/bankMessages/bankMessageService.dart';
import 'package:budget/struct/bankMessages/knownShops.dart';
import 'package:budget/struct/bankMessages/orderMessageParser.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/settings.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

final DateTime now = DateTime.now();
DateTime ago(int minutes) => now.subtract(Duration(minutes: minutes));

ShopOrder? parse(String body, {String sender = "VM-ZEPTON-S"}) =>
    parseOrderMessage(BankMessage(sender: sender, body: body, date: now));

int _reference = 100000000000;
BankMessage bank(String payee, double amount, DateTime date) => BankMessage(
      sender: "VM-HDFCBK-S",
      body: "Sent Rs.${amount.toStringAsFixed(2)}\nFrom HDFC Bank A/C *1234\n"
          "To $payee\nOn 24/12/26\nRef ${_reference++}\nNot You? Call 1800",
      date: date,
    );
BankMessage shop(String body, DateTime date, {String sender = "VM-ZEPTON-S"}) =>
    BankMessage(sender: sender, body: body, date: date);

void main() {
  test("order confirmations from any shop", () {
    // Made up in the style of such messages
    for (var (sender, body, name, type, amount) in [
      (
        "JK-ZEPTON-S",
        "Your Zepto order is confirmed and will reach you in 9 minutes.",
        "Zepto",
        ShopType.groceries,
        null
      ),
      (
        "VM-BLNKIT-S",
        "Your order from Blinkit is out for delivery. Track: https://blinkit.com/order/x1",
        "Blinkit",
        ShopType.groceries,
        null
      ),
      (
        "AD-SWIGGY-T",
        "Yay! Your Instamart order #182736451 has been delivered.",
        "Swiggy Instamart",
        ShopType.groceries,
        null
      ),
      (
        "VK-MYNTRA-S",
        "Order placed: Your order 1234567-890 with Myntra for Rs. 1,499.00 is confirmed.",
        "Myntra",
        ShopType.shopping,
        1499.0
      ),
      (
        "AX-LFSTYL-S",
        "Thank you for shopping at Lifestyle. Bill amount Rs 2,340.50. You saved Rs 200.",
        "Lifestyle",
        null,
        2340.5
      ),
      (
        "VM-GRNBSK-S",
        "Thank you for ordering from Green Basket. Total Rs.310.",
        "Green Basket",
        null,
        310.0
      ),
      (
        "VM-QXZVTR-S",
        "Hi, your order has been placed successfully.",
        null,
        null,
        null
      ),
    ]) {
      ShopOrder? order = parse(body, sender: sender);
      expect(order, isNotNull, reason: body);
      expect((order!.shop, order.type, order.amount), (name, type, amount),
          reason: body);
    }
  });

  test("not orders", () {
    for (var (sender, body) in [
      // The only real one I found
      (
        "JK-ZEPTON-S",
        "Your payment for Zepto order 991FDMLNJ18785 was not completed. Any amount if debited will get refunded within 2-3 days. Please try placing the order again."
      ),
      ("VM-ZEPTON-S", "482913 is your OTP to confirm your Zepto order."),
      (
        "VM-ZEPTON-S",
        "Share OTP 4821 with the delivery partner to receive your order."
      ),
      ("VM-ZEPTON-S", "Flat 50% off on your next Zepto order. Order now!"),
      (
        "VM-ZEPTON-S",
        "Get Rs 100 off, delivered in 10 minutes. Order on Zepto"
      ),
      ("VM-ZEPTON-P", "Your Zepto order is confirmed."),
      ("+919876543210", "Your Zepto order is confirmed."),
      ("VM-ZEPTON-S", "Your Zepto order has been cancelled."),
      (
        "VM-AMAZON-S",
        "Refund for your Amazon order has been processed successfully."
      ),
      (
        "VM-DLHVRY-S",
        "Your package is out for delivery and will arrive today. Delhivery"
      ),
      (
        "VM-ZERODH-S",
        "Your order for 10 shares of INFY has been placed successfully."
      ),
      ("VM-HDFCBK-S", "Your cheque book order has been dispatched."),
      ("VM-JIOPAY-S", "Your recharge of Rs 299 was successful."),
      ("AD-IRCTCT-S", "Your train has arrived at New Delhi."),
    ])
      expect(
          parseOrderMessage(BankMessage(sender: sender, body: body, date: now)),
          isNull,
          reason: body);
  });

  test("typed amounts", () {
    expect(parseTypedPurchase("249"), (amount: 249.0, category: null));
    expect(parseTypedPurchase("₹1,249.50"), (amount: 1249.5, category: null));
    expect(parseTypedPurchase("Rs. 249 for snacks"),
        (amount: 249.0, category: "snacks"));
    expect(parseTypedPurchase("snacks"), (amount: null, category: "snacks"));
    expect(parseTypedPurchase(" "), (amount: null, category: null));
  });

  group("questions", () {
    const String confirmed = "Your Zepto order is confirmed.";
    const String onTheWay = "Your Zepto order is on its way.";
    const String delivered = "Your Zepto order has been delivered.";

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
      for (var (pk, name) in [
        ("1", "Dining"),
        ("2", "Groceries"),
        ("3", "Tea")
      ])
        await database.into(database.categories).insert(
            CategoriesCompanion.insert(
                categoryPk: Value(pk), name: name, order: int.parse(pk)));
    });
    tearDown(() => database.close());

    Future<List<Transaction>> all() => (database.select(database.transactions)
          ..orderBy([(t) => OrderingTerm.asc(t.dateCreated)]))
        .get();
    List<OrderQuestion> asked() => loadOrderQuestions()
        .where((order) => order.state == OrderState.asked)
        .toList();
    Future<void> answer(String action, [String? input]) =>
        handleNotificationAction("order:${asked().first.id}", action, input);

    test("several messages about one order ask once", () async {
      await addFromBankMessages([
        shop(confirmed, ago(40)),
        shop(onTheWay, ago(35)),
        shop(delivered, ago(28)),
      ]);
      expect(loadOrderQuestions().length, 1);
      expect(asked().length, 1);
      expect(describeOrderQuestion(asked().single, null).title,
          "Bought something from Zepto?");
      expect(await all(), isEmpty);
    });

    test("an order paid through the bank asks nothing", () async {
      // Before the shop's message, and after it
      await addFromBankMessages(
          [bank("ZEPTO MARKETPLACE", 249, ago(41)), shop(confirmed, ago(40))]);
      expect(asked(), isEmpty);
      await addFromBankMessages([
        shop("Your Blinkit order is confirmed.", ago(20)),
        bank("BLINKIT", 90, ago(18)),
      ]);
      expect(asked(), isEmpty);
      expect((await all()).length, 2);
    });

    test("a wallet top-up is not the payment for the order", () async {
      await addFromBankMessages(
          [bank("AMAZON PAY", 500, ago(42)), shop(confirmed, ago(40))]);
      expect(asked().length, 1);
    });

    test("the amount is added with the category", () async {
      await addFromBankMessages([shop(confirmed, ago(40))]);
      await answer("amount", "249");
      Transaction added = (await all()).single;
      expect(added.amount, -249);
      expect(added.name, "Zepto");
      expect(added.categoryFk, "2");
      expect(asked(), isEmpty);
      // Delivered later
      await addFromBankMessages([shop(delivered, ago(20))]);
      expect(asked(), isEmpty);
    });

    test("another category, before or with the amount", () async {
      await addFromBankMessages([shop(confirmed, ago(40))]);
      await answer("orderCategory", "tea");
      expect(await all(), isEmpty);
      await answer("amount", "20");
      expect((await all()).single.categoryFk, "3");

      await addFromBankMessages(
          [shop("Your Blinkit order is confirmed.", ago(30))]);
      await answer("amount", "300 dining");
      expect((await all()).last.categoryFk, "1");
    });

    test("an amount in the message only needs one tap", () async {
      await addFromBankMessages(
          [shop("Your Zepto order of Rs 249 is confirmed.", ago(40))]);
      expect(describeOrderQuestion(asked().single, null).title,
          "Add ₹249 from Zepto?");
      await answer("add");
      expect((await all()).single.amount, -249);
    });

    test("nothing is added without an amount", () async {
      await addFromBankMessages([shop(confirmed, ago(40))]);
      await answer("amount", "yes");
      await answer("add");
      expect(await all(), isEmpty);
      expect(asked().length, 1);
      await answer("notPurchase");
      expect(asked(), isEmpty);
      await addFromBankMessages([shop(delivered, ago(30))]);
      expect(asked(), isEmpty);
      expect(await all(), isEmpty);
    });

    test("a late message from the bank isn't a second payment", () async {
      await addFromBankMessages([shop(confirmed, ago(40))]);
      await answer("amount", "249");
      BankMessage late = bank("ZEPTO MARKETPLACE", 249, ago(10));
      await addFromBankMessages([late]);
      await addFromBankMessages([late]);
      Transaction only = (await all()).single;
      expect(only.note, contains("Ref "));
      // The next one is a new payment
      await addFromBankMessages([bank("ZEPTO MARKETPLACE", 249, ago(5))]);
      expect((await all()).length, 2);
    });

    test("old messages and the switch", () async {
      await addFromBankMessages([shop(confirmed, ago(60 * 30))]);
      appStateSettings["bankMessagesOrders"] = false;
      await addFromBankMessages([shop(confirmed, ago(10))]);
      expect(loadOrderQuestions(), isEmpty);
    });
  });
}
