import 'dart:convert';
import 'package:budget/database/tables.dart';
import 'package:budget/struct/bankMessages/bankMessageParser.dart';
import 'package:budget/struct/bankMessages/bankMessageService.dart';
import 'package:budget/struct/bankMessages/knownShops.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/settings.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

final DateTime now = DateTime.now();
DateTime ago(num minutes) =>
    now.subtract(Duration(seconds: (minutes * 60).round()));

BankMessage otp(DateTime date,
        {String shop = "BLINKIT",
        String amount = "349.00",
        String code = "507357"}) =>
    BankMessage(
      sender: "VM-SBICRD-S",
      body:
          "$code is the OTP for Trxn. of INR $amount at $shop with your credit "
          "card ending 1749. OTP is valid for 10 mins. Do not share it with "
          "anyone - SBI Card",
      date: date,
    );
BankMessage paid(DateTime date,
        {String shop = "BLINKIT", String amount = "349.00"}) =>
    BankMessage(
      sender: "VM-SBICRD-S",
      body: "Rs.$amount spent on your SBI Credit Card ending 1749 at $shop on "
          "24/12/26. Trxn. not done by you? Report at https://sbicard.com/Dispute",
      date: date,
    );
BankMessage from(String sender, String body, DateTime date) =>
    BankMessage(sender: sender, body: body, date: date);

void main() {
  test("payments in one-time passwords", () {
    for (var (sender, body, amount, payee, account) in [
      (
        "VM-SBICRD-S",
        otp(now, shop: "Confirmtkt", amount: "835.00").body,
        835.0,
        "Confirmtkt",
        "SBI Card 1749"
      ),
      (
        "JD-SBIOTP-S",
        "OTP for transaction of Rs. 1,499.00 at FLIPKART with SBI Card ending 5521 is 662190. Do not share OTP with anyone. -SBI Card",
        1499.0,
        "FLIPKART",
        "SBI Card 5521"
      ),
      (
        "AX-HDFCBK-T",
        "482913 is the OTP for txn of INR 4,500.00 at FLIPKART on HDFC Bank card ending 4321. Valid for 10 mins. Do not share.",
        4500.0,
        "FLIPKART",
        "HDFC Bank card 4321"
      ),
      (
        "VK-AXISBK-T",
        "OTP for transaction of INR 4500 on Axis Bank card ending 4321 is 778812. Never share your OTP.",
        4500.0,
        null,
        "Axis Bank card 4321"
      ),
      (
        "VM-ICICIB-S",
        "482913 is OTP for INR 1,299.00 at FLIPKART on your ICICI Bank Credit Card XX7781. OTPs are SECRET. DO NOT share OTP with anyone.",
        1299.0,
        "FLIPKART",
        "ICICI Bank card 7781"
      ),
      (
        "VM-KOTAKB-S",
        "119043 is your OTP to pay Rs.2,400.00 to SWIGGY. Do not share. -Kotak Bank",
        2400.0,
        "SWIGGY",
        "Kotak Bank"
      ),
      (
        "AX-SBIINB-T",
        "Use OTP 482913 to approve card transaction of Rs 499 at Flipkart. Do not disclose OTP to anyone. -SBI",
        499.0,
        "Flipkart",
        "SBI"
      ),
    ]) {
      BankMessage message = from(sender, body, now);
      expect(parseBankMessage(message), isNull, reason: body);
      PaymentAttempt? attempt = parsePaymentAttempt(message);
      expect(attempt, isNotNull, reason: body);
      expect((
        attempt!.amount,
        attempt.payee,
        attempt.account.name
      ), (
        amount,
        payee,
        account
      ), reason: body);
    }
  });

  test("the user's own message about a Blinkit order", () {
    // The code and the card's digits are made up
    BankMessage message = from(
        "VM-SBICRD-S",
        "507357  is the OTP for Trxn. of INR 222.00 at BLINK COMM with your credit card ending 1749. OTP is valid for 8 mins. Do not share it with anyone - SBI Card",
        now);
    expect(describeSkippedMessage(message),
        "OTP for ₹222 to Blinkit, SBI Card 1749");
    expect(hideOneTimePassword(message.body), startsWith("••••••  is the OTP"));
    expect(findKnownShop("BLINK COMM")?.type, ShopType.groceries);
  });

  test("other messages with or without a password", () {
    for (var (sender, body) in [
      (
        "VM-HDFCBK-S",
        "Your OTP for HDFC NetBanking login is 771204. Never share your OTP."
      ),
      (
        "VM-HDFCBK-S",
        "Use OTP 482913 to authorise Rs.2,000 transfer from A/c XX1234. Never share your OTP. -HDFC Bank"
      ),
      (
        "VM-HDFCBK-S",
        "482913 is the OTP to add beneficiary A/c XX1234 with limit Rs.50,000."
      ),
      ("VM-SBICRD-S", paid(now).body),
      (
        "VM-SBICRD-S",
        "Trxn of Rs.349 at BLINKIT on card 1749 declined. Do not share OTP for any reason."
      ),
      (
        "VM-HDFCBK-S",
        "482913 is the OTP for txn of USD 20.00 at OPENAI on HDFC Bank card ending 4321."
      ),
      (
        "VM-HDFCBK-S",
        "482913 is the OTP for payment of Rs 5,000 to CRED on HDFC Bank card 4321."
      ),
      ("+919876543210", otp(now).body),
      ("VM-ZEPTON-S", "4821 is the OTP for your payment of Rs 200 at Zepto."),
    ])
      expect(parsePaymentAttempt(from(sender, body, now)), isNull,
          reason: body);
  });

  test("the password is hidden, the rest stays", () {
    expect(hideOneTimePassword(otp(now).body),
        otp(now).body.replaceFirst("507357", "••••••"));
    for (var (body, hidden) in [
      (
        "Use OTP 4829 for Rs 4500 on card 4321",
        "Use OTP •••••• for Rs 4500 on card 4321"
      ),
      (
        "OTP-482913: for INR 1250 on 24-12-2026",
        "OTP-••••••: for INR 1250 on 24-12-2026"
      ),
      ("OTP is 482 913. A/c XX1234", "OTP is ••••••. A/c XX1234"),
    ]) expect(hideOneTimePassword(body), hidden);
    expect(hideOneTimePassword(paid(now).body), paid(now).body);
  });

  group("questions", () {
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

    Future<List<Transaction>> all() =>
        database.select(database.transactions).get();
    List<OrderQuestion> asked() => loadOrderQuestions()
        .where((order) => order.state == OrderState.asked)
        .toList();
    Future<void> answer(String action, [String? input]) =>
        handleNotificationAction("order:${asked().first.id}", action, input);

    test("asked and added to the card", () async {
      await addFromBankMessages([otp(ago(40))]);
      expect(await all(), isEmpty);
      var text = describeOrderQuestion(asked().single, null);
      expect(text.title, "Add ₹349 from Blinkit?");
      expect(text.body, contains("SBI Card 1749"));
      await answer("add");
      Transaction added = (await all()).single;
      expect(
          (added.amount, added.name, added.categoryFk), (-349, "Blinkit", "2"));
      expect((await database.getWalletInstance(added.walletFk)).name,
          "SBI Card 1749");
      // The bank writes after all, and the inbox is read again
      await addFromBankMessages([otp(ago(40)), paid(ago(5))]);
      expect((await all()).length, 1);
      expect(asked(), isEmpty);
    });

    test("nothing to ask if the bank tells", () async {
      await addFromBankMessages([otp(ago(40)), paid(ago(39))]);
      expect(asked(), isEmpty);
      expect((await all()).length, 1);
      await addFromBankMessages([otp(ago(40)), paid(ago(39))]);
      expect(asked(), isEmpty);
      // Held back by Android, so the payment was read first
      await addFromBankMessages([paid(ago(20), amount: "90")]);
      await addFromBankMessages([otp(ago(21), amount: "90")]);
      expect(asked(), isEmpty);
      expect((await all()).length, 2);
    });

    test("another payment doesn't answer it", () async {
      await addFromBankMessages([
        otp(ago(40)),
        paid(ago(39), amount: "90"),
        paid(ago(38), shop: "SWIGGY")
      ]);
      expect(asked().length, 1);
    });

    test("sent again", () async {
      await addFromBankMessages([
        otp(ago(40)),
        otp(ago(38), code: "111222"),
        otp(ago(36), code: "4821")
      ]);
      expect(loadOrderQuestions().length, 1);
      await answer("notPurchase");
      await addFromBankMessages([otp(ago(40)), otp(ago(38), code: "111222")]);
      expect(asked(), isEmpty);
      // A new try
      await addFromBankMessages([otp(ago(20))]);
      expect(asked().length, 1);
    });

    test("declined, then paid", () async {
      BankMessage declined = from(
          "VM-SBICRD-S",
          "Trxn of Rs.349.00 at BLINKIT on SBI Card 1749 declined due to insufficient limit.",
          ago(39));
      await addFromBankMessages([otp(ago(40)), declined]);
      expect(asked(), isEmpty);
      await addFromBankMessages([otp(ago(38.5)), declined]);
      expect(asked().length, 1);
    });

    test("one question with the shop's message", () async {
      BankMessage order(DateTime date) =>
          from("VM-BLNKIT-S", "Your Blinkit order is confirmed.", date);
      await addFromBankMessages([otp(ago(40)), order(ago(39))]);
      expect(loadOrderQuestions().length, 1);
      await answer("add");
      await addFromBankMessages([order(ago(30))]);
      expect(asked(), isEmpty);

      await addFromBankMessages(
          [from("VM-ZEPTON-S", "Your Zepto order is confirmed.", ago(20))]);
      await addFromBankMessages([otp(ago(19), shop: "ZEPTO", amount: "90")]);
      expect(asked().single.amount, 90);
      await answer("add");
      expect((await all()).length, 2);
    });

    test("the password isn't stored", () async {
      await addFromBankMessages([otp(ago(40))]);
      await answer("add");
      expect(
          json.encode({
            for (String key in sharedPreferences.getKeys())
              key: sharedPreferences.get(key).toString()
          }),
          isNot(contains("507357")));
      expect((await all()).single.note, isNot(contains("507357")));
    });

    test("a card bill that was paid with an OTP", () async {
      await addFromBankMessages([
        from(
            "VM-HDFCBK-S",
            "482913 is the OTP for payment of Rs 5,000 to BILLDESK on HDFC Bank card 4321.",
            ago(40)),
        from(
            "VM-HDFCBK-S",
            "Rs.5000.00 debited from HDFC Bank A/c 1234 towards credit card payment on 24-12-26. Ref 433512345678",
            ago(39)),
      ]);
      expect((await all()).single.categoryFk, "0");
      expect(asked(), isEmpty);
    });

    test("the switch", () async {
      appStateSettings["bankMessagesOrders"] = false;
      await addFromBankMessages([otp(ago(40))]);
      expect(loadOrderQuestions(), isEmpty);
    });
  });
}
