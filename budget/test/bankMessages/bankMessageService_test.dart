import 'package:budget/database/tables.dart';
import 'package:budget/struct/bankMessages/bankMessageParser.dart';
import 'package:budget/struct/bankMessages/bankMessageService.dart';
import 'package:budget/struct/bankMessages/knownShops.dart';
import 'package:budget/struct/bankMessages/categoryPredictor.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/settings.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

int _reference = 100000000000;

BankMessage pay(String payee, double amount, DateTime date) => BankMessage(
      sender: "VM-HDFCBK-S",
      body: "Sent Rs.${amount.toStringAsFixed(2)}\nFrom HDFC Bank A/C *1234\n"
          "To $payee\nOn 24/12/26\nRef ${_reference++}\nNot You? Call 1800",
      date: date,
    );

Future<AddedBankTransaction> add(BankMessage message) async =>
    (await addFromBankMessages([message], notify: false)).single;

/// What the user does when changing the category (and title) in the app
Future<void> relabel(AddedBankTransaction added, String category,
        {String? title}) async =>
    await database.createOrUpdateTransaction(added.transaction
        .copyWith(categoryFk: category, name: title ?? added.transaction.name));

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    sharedPreferences = await SharedPreferences.getInstance();
    appStateSettings = {"sharedBudgets": false, "selectedWalletPk": "0"};
    database = FinanceDatabase(NativeDatabase.memory());
    for (String pk in ["0", "1"])
      await database.into(database.wallets).insert(WalletsCompanion.insert(
          walletPk: Value(pk),
          name: pk == "0" ? "Main" : "Salary 5678",
          currency: Value("inr"),
          order: int.parse(pk)));
    for (var (pk, name, income) in [
      ("1", "Dining", false),
      ("2", "Groceries", false),
      ("3", "Tea", false),
      ("4", "Income", true),
    ])
      await database.into(database.categories).insert(
          CategoriesCompanion.insert(
              categoryPk: Value(pk),
              name: name,
              order: int.parse(pk),
              income: Value(income)));
  });
  tearDown(() => database.close());

  final DateTime night = DateTime(2026, 12, 1, 23, 40);

  test("known shops are labelled without any history", () async {
    AddedBankTransaction swiggy = await add(pay("SWIGGY", 240, night));
    expect(swiggy.category.name, "Dining");
    expect(swiggy.transaction.name, "Swiggy");
    expect(swiggy.transaction.amount, -240);
    expect(swiggy.transaction.dateCreated, night);
    expect(describeAdded(swiggy).title, "₹240 added as Dining");
    expect((await add(pay("SWIGGY INSTAMART", 90, night))).category.name,
        "Groceries");
    expect(
        (await add(pay("zeptonow@ybl", 90, night))).category.name, "Groceries");
    expect((await add(pay("STEAM GAMES", 90, night))).category.name,
        "Entertainment");
    // "Steam" is not tea
    expect(findKnownShop("Steam Traders"), isNull);
  });

  test("Domino's is recognised however the bank writes it", () async {
    for (String payee in [
      "Dominos Pizza",
      "DOMINO'S PIZZA",
      "JUBILANT FOODWORKS LTD",
      "dominospizza@ybl",
    ]) {
      AddedBankTransaction added = await add(pay(payee, 450, night));
      expect(added.category.name, "Dining", reason: payee);
      expect(added.transaction.name, "Domino's", reason: payee);
    }
  });

  test("quick commerce is recognised", () {
    const Map<String, (ShopType, String?)> payees = {
      "BLINKIT": (ShopType.groceries, "Blinkit"),
      "Blink Commerce Pvt Ltd": (ShopType.groceries, "Blinkit"),
      "Bistro by Blinkit": (ShopType.dining, null),
      "ZEPTO MARKETPLACE": (ShopType.groceries, "Zepto"),
      "Kiranakart Technologies": (ShopType.groceries, "Zepto"),
      "Zepto Cafe": (ShopType.dining, "Zepto Cafe"),
      "Swiggy Instamart": (ShopType.groceries, "Swiggy Instamart"),
      "SWIGGY": (ShopType.dining, "Swiggy"),
      "BBNOW": (ShopType.groceries, "BigBasket"),
      "Innovative Retail Concepts": (ShopType.groceries, "BigBasket"),
      "Flipkart Minutes": (ShopType.groceries, "Flipkart Minutes"),
      "FLIPKART": (ShopType.shopping, "Flipkart"),
      "Amazon Now": (ShopType.groceries, "Amazon Now"),
      "AMAZON PAY": (ShopType.shopping, "Amazon"),
      "licious@ybl": (ShopType.groceries, "Licious"),
      "TATA 1MG": (ShopType.health, "Tata 1mg"),
      "Jiomart": (ShopType.groceries, "JioMart"),
    };
    payees.forEach((payee, expected) {
      KnownShop? shop = findKnownShop(payee);
      expect((shop?.type, shop?.name), expected, reason: payee);
    });
    expect(findKnownShop("Delicious Corner"), isNull);
  });

  test("names that the bank cut off are recognised", () {
    const Map<String, String?> payees = {
      "MAKEMYTR9875011": "MakeMyTrip",
      "MAKEMYTRIP INDIA PVT LTD": "MakeMyTrip",
      "MAKEMYTRI": "MakeMyTrip",
      "BOOKMYSH": "BookMyShow",
      // Too short, or a different name
      "MAKEM": null,
      "Reliance": null,
      "Forever 21": null,
      "MAKHAN SINGH": null,
      "SURESH KUMAR": null,
    };
    payees.forEach((payee, name) =>
        expect(findKnownShop(payee)?.name, name, reason: payee));
    expect(findKnownShop("MAKEMYTR9875011")!.type, ShopType.travel);
  });

  test("real payees that were missed", () async {
    const Map<String, (ShopType?, String?)> payees = {
      // From Dhri's phone
      "NACH-MUT-GROWW INVEST TECH P Kotak Bank.": (
        ShopType.investments,
        "Groww"
      ),
      "Google": (ShopType.entertainment, "Google"),
      "HENNESNMAURITZ": (ShopType.shopping, "H&M"),
      "Cash withdrawal": (ShopType.cash, null),
      // The same kinds
      "NACH-MUT-HDFC AMC LTD Kotak Bank": (ShopType.investments, null),
      "NACH-MUT-UNKNOWN NAME": (ShopType.investments, null),
      "ACH D- Indian Clearing Corp-YAU8IM34JQUQ": (
        ShopType.investments,
        "Indian Clearing Corporation"
      ),
      "ZERODHA BROKING LTD": (ShopType.investments, "Zerodha"),
      "SBI MUTUAL FUND": (ShopType.investments, null),
      "ACH-DR-LIC OF INDIA-LICPREM0098123": (ShopType.bills, "LIC"),
      "ACH D- BAJAJFINANCE LTD-P400PHT8812345": (
        ShopType.bills,
        "Bajaj Finance"
      ),
      "SBI Life Insurance": (ShopType.bills, "SBI Life"),
      "GOOGLE INDIA PVT LTD": (ShopType.entertainment, "Google"),
      "GOOGLE PLAY": (ShopType.entertainment, "Google Play"),
      "APPLE.COM/BILL": (ShopType.entertainment, "Apple"),
      "H&M": (ShopType.shopping, "H&M"),
      "HENNES & MAURITZ RETAIL P": (ShopType.shopping, "H&M"),
      "PAYU*SWIGGY": (ShopType.dining, "Swiggy"),
      "WWW MAKEMYTRIP COM": (ShopType.travel, "MakeMyTrip"),
      // Not these
      "H M PATEL": (null, null),
      "NACH CHAUDHARY": (null, null),
      "GOOGLY SPORTS": (null, null),
    };
    payees.forEach((payee, expected) {
      KnownShop? shop = findKnownShop(payee);
      expect((shop?.type, shop?.name), expected, reason: payee);
    });
  });

  test("investments and cash get a category of their own", () async {
    AddedBankTransaction groww =
        await add(pay("NACH-MUT-GROWW INVEST TECH P Kotak Bank", 5000, night));
    expect(groww.category.name, "Investments");
    expect(groww.transaction.name, "Groww");
    AddedBankTransaction cash = await add(BankMessage(
      sender: "VM-HDFCBK-S",
      body: "Rs.2000 withdrawn from HDFC Bank Card x1234 at MG ROAD ATM on "
          "2026-12-24. Avl bal Rs.5000",
      date: night,
    ));
    expect(cash.category.name, "Cash");
    expect(cash.transaction.name, "Cash Withdrawal");
  });

  test("refunds get their own category", () async {
    BankMessage credit(String text, int ref) => BankMessage(
        sender: "VM-HDFCBK-S",
        body: "$text. UPI Ref 4335123400$ref",
        date: night);
    await add(pay("SWIGGY", 240, night));
    AddedBankTransaction refund = await add(
        credit("Refund of Rs.240 credited to A/c XX1234 from SWIGGY", 11));
    expect(refund.category.name, "Refund");
    expect(refund.category.income, isTrue);
    expect(refund.transaction.name, "Swiggy refund");
    expect(refund.transaction.amount, 240);
    // A shop that sends money, although the bank doesn't say "refund"
    AddedBankTransaction credited =
        await add(credit("Rs.900 credited to A/c XX1234 from MYNTRA", 12));
    expect(credited.category.categoryPk, refund.category.categoryPk);
    AddedBankTransaction friend =
        await add(credit("Rs.900 credited to A/c XX1234 from RAHUL K", 13));
    expect(friend.category.name, isNot("Refund"));
  });

  test("the refund category is added once", () async {
    Future<int> count() async => (await database.getAllCategories())
        .where((category) => category.name == "Refund")
        .length;
    await addRefundCategoryOnce();
    await addRefundCategoryOnce();
    expect(await count(), 1);
    await (database.delete(database.categories)
          ..where((t) => t.name.equals("Refund")))
        .go();
    await addRefundCategoryOnce();
    expect(await count(), 0);
  });

  test("payments that an older version didn't recognise are labelled",
      () async {
    AddedBankTransaction old = await add(pay("QXZ VBR", 700, night));
    AddedBankTransaction unknown = await add(pay("SURESH KUMAR", 90, night));
    expect(old.category.name, needsLabelCategoryName);
    await database.createOrUpdateTransaction(
        old.transaction.copyWith(note: "Bank message: HENNESNMAURITZ"));
    await labelUnlabelled();
    Transaction labelled =
        await database.getTransactionFromPk(old.transaction.transactionPk);
    expect(labelled.name, "H&M");
    expect((await database.getCategoryInstance(labelled.categoryFk)).name,
        "Shopping");
    expect(labelled.amount, -700);
    expect(
        (await database.getTransactionFromPk(unknown.transaction.transactionPk))
            .categoryFk,
        unknown.transaction.categoryFk);
  });

  test("a label is remembered although the bank changes the number", () async {
    await relabel(await add(pay("ZXQVBR9875011", 700, night)), "2");
    AddedBankTransaction next = await add(pay("ZXQVBR1234567", 90, night));
    expect(next.prediction?.reason, PredictionReason.payeeHistory);
    expect(next.category.name, "Groceries");
  });

  /// As versions without an account for each bank did
  Future<Transaction> addToMain(BankMessage message) async {
    Transaction added = (await add(message)).transaction;
    await database.createOrUpdateTransaction(added.copyWith(walletFk: "0"));
    return await database.getTransactionFromPk(added.transactionPk);
  }

  Future<List<String?>> currencies() async =>
      [for (var wallet in await database.getAllWallets()) wallet.currency];
  Future<void> setCurrency(String currency) => database
      .update(database.wallets)
      .write(WalletsCompanion(currency: Value(currency)));

  test("payments are in rupees although the app started in dollars", () async {
    await setCurrency("usd");
    AddedBankTransaction added = await add(pay("SWIGGY", 240, night));
    expect(added.transaction.amount, -240);
    // The selected account and the new one for the bank
    expect(await currencies(), ["inr", "usd", "inr"]);
  });

  test("payments that were already added in dollars are corrected", () async {
    await addToMain(pay("SWIGGY", 240, night));
    await setCurrency("usd");
    await correctAccountCurrency();
    expect(await currencies(), ["inr", "usd", "usd"]);
    expect((await database.select(database.transactions).get()).single.amount,
        -240);
  });

  test("an account really used in dollars is left alone", () async {
    Transaction own = await addToMain(pay("SWIGGY", 240, night));
    await database
        .createOrUpdateTransaction(own.copyWith(note: "Lunch in New York"));
    await setCurrency("usd");
    await correctAccountCurrency();
    expect(await currencies(), ["usd", "usd", "usd"]);
    AddedBankTransaction added = await add(pay("ZOMATO", 90, night));
    expect(await currencies(), ["usd", "usd", "usd", "inr"]);
    expect(added.transaction.walletFk,
        (await database.getAllWallets()).last.walletPk);
    await add(pay("ZOMATO", 95, night));
    expect((await currencies()).length, 4);
  });

  test("a top-up of Amazon Pay isn't taken for shopping", () async {
    for (String payee in ["AMAZON PAY", "Amazon Pay India", "amazonpay@apl"])
      expect((await add(pay(payee, 500, night))).category.name,
          needsLabelCategoryName);
    expect(findKnownShop("AMAZON")?.type, ShopType.shopping);
  });

  test("a payee is remembered after one label", () async {
    AddedBankTransaction first = await add(pay("paytmqr2810@paytm", 20, night));
    expect(first.category.name, needsLabelCategoryName);
    expect(describeAdded(first).title, "What was ₹20 for?");
    await relabel(first, "3", title: "Night tea");

    AddedBankTransaction next =
        await add(pay("paytmqr2810@paytm", 25, night.add(Duration(days: 1))));
    expect(next.category.name, "Tea");
    expect(next.transaction.name, "Night tea");
    expect(next.prediction!.reason, PredictionReason.payeeHistory);
  });

  test("a correction beats earlier automatic labels", () async {
    for (int day = 0; day < 6; day++)
      await add(pay("SWIGGY", 200, night.add(Duration(days: day))));
    await relabel(
        await add(pay("SWIGGY", 200, night.add(Duration(days: 7)))), "2");
    expect(
        (await add(pay("SWIGGY", 200, night.add(Duration(days: 8)))))
            .category
            .name,
        "Groceries");
  });

  test("one shop can mean different things by time and amount", () async {
    for (int day = 0; day < 3; day++) {
      DateTime date = night.add(Duration(days: day));
      await relabel(await add(pay("RAMESH STORE", 20, date)), "3",
          title: "Tea");
      await relabel(
          await add(pay("RAMESH STORE", 600, date.copyWith(hour: 10))), "2",
          title: "Vegetables");
    }
    // Ten past midnight is close to 23:40, although the hour is 0
    AddedBankTransaction tea =
        await add(pay("RAMESH STORE", 20, DateTime(2026, 12, 6, 0, 10)));
    expect(tea.transaction.name, "Tea");
    AddedBankTransaction vegetables =
        await add(pay("RAMESH STORE", 450, DateTime(2026, 12, 6, 11)));
    expect(vegetables.transaction.name, "Vegetables");
    expect(vegetables.category.name, "Groceries");
  });

  test("a habit is recognised at a new UPI ID, but only at its time", () async {
    for (int day = 0; day < 4; day++)
      await relabel(
          await add(pay("shop$day@ybl", 20, night.add(Duration(days: day)))),
          "3",
          title: "Tea");
    AddedBankTransaction guess =
        await add(pay("newshop@ybl", 20, night.add(Duration(days: 5))));
    expect(guess.category.name, "Tea");
    expect(guess.prediction!.reason, PredictionReason.habit);
    expect(
        (await add(pay("other@ybl", 20, DateTime(2026, 12, 7, 15)))).prediction,
        isNull);
    expect(
        (await add(pay("other2@ybl", 900, night.add(Duration(days: 6)))))
            .prediction,
        isNull);
  });

  test("the same message is only added once", () async {
    BankMessage message = pay("SWIGGY", 240, night);
    expect(await addFromBankMessages([message, message], notify: false),
        hasLength(1));
    AddedBankTransaction other = await add(pay("ZOMATO", 10, night));
    // Not even after it was deleted
    await database.deleteTransaction(other.transaction.transactionPk);
    expect(await addFromBankMessages([message], notify: false), isEmpty);

    // Two card payments without a reference can have the same text
    BankMessage card(DateTime date) => BankMessage(
        sender: "HDFCBK",
        body: "Spent Rs.20 On HDFC Bank Card 5678 At CAFE X On 2026-12-01",
        date: date);
    List<AddedBankTransaction> added = await addFromBankMessages([
      card(night),
      card(night.add(Duration(seconds: 20))),
      card(night.add(Duration(hours: 1))),
    ], notify: false);
    expect(added, hasLength(2));
    // The account whose name has the card's last digits
    expect(added.first.transaction.walletFk, "1");
  });

  test("money in is income", () async {
    AddedBankTransaction salary = await add(BankMessage(
        sender: "JD-SBIINB-S",
        body: "Dear SBI User, your A/c X1234-credited by Rs.500 on 24Dec26 "
            "transfer from RAHUL K Ref No 433512345678 -SBI",
        date: night));
    expect(salary.transaction.income, true);
    expect(salary.transaction.amount, 500);
    expect(salary.category.name, "Income");
  });

  test("the label can be changed from the notification", () async {
    Future<Transaction> latest(AddedBankTransaction added) =>
        database.getTransactionFromPk(added.transaction.transactionPk);
    AddedBankTransaction added = await add(pay("qr99@ybl", 20, night));
    String pk = added.transaction.transactionPk;

    // A button
    await handleNotificationAction(pk, "category:2", null);
    expect((await latest(added)).categoryFk, "2");
    expect((await latest(added)).name, "Groceries");

    // Typed, with a typing mistake
    await handleNotificationAction(pk, "edit", " dinning");
    expect((await latest(added)).categoryFk, "1");
    expect((await latest(added)).name, "Dining");

    // A category that doesn't exist yet
    await handleNotificationAction(pk, "edit", "night snacks");
    AddedBankTransaction next =
        await add(pay("qr99@ybl", 20, night.add(Duration(days: 1))));
    expect(next.category.name, "Night snacks");

    // Nothing typed, or already deleted
    await handleNotificationAction(pk, "edit", "");
    expect((await latest(added)).categoryFk, next.category.categoryPk);
    await database.deleteTransaction(pk);
    await handleNotificationAction(pk, "edit", "tea");
  });

  test("buttons offer what is usual for the time and amount", () async {
    for (int day = 0; day < 3; day++) {
      await relabel(
          await add(pay("a$day@ybl", 20, night.add(Duration(days: day)))), "3");
      await relabel(
          await add(pay("b$day@ybl", 900,
              night.add(Duration(days: day)).copyWith(hour: 11))),
          "2");
    }
    AddedBankTransaction added =
        await add(pay("ZOMATO", 22, night.add(Duration(days: 4))));
    expect(
        (await suggestCategories(added.transaction, limit: 2))
            .map((category) => category.name),
        ["Tea", "Groceries"]);
  });

  test("typed categories", () {
    List<String> names = ["Dining", "Bills & Fees", "Tea", "Transit"];
    expect(findTypedCategory("TEA", names), 2);
    expect(findTypedCategory("bill", names), 1);
    expect(findTypedCategory("transt", names), 3);
    expect(findTypedCategory("team", names), isNull);
    expect(findTypedCategory("gym", names), isNull);
  });
}
