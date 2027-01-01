import 'package:budget/database/tables.dart';
import 'package:budget/struct/bankMessages/bankMessageParser.dart';
import 'package:budget/struct/bankMessages/bankMessageService.dart';
import 'package:budget/struct/bankMessages/subscriptionFinder.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/settings.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_local_notifications_platform_interface/flutter_local_notifications_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

int _reference = 100000000000;

/// "UPI Mandate: Sent" is how HDFC writes about autopay
BankMessage pay(String payee, double amount, DateTime date,
        {bool autopay = false}) =>
    BankMessage(
      sender: "VM-HDFCBK-S",
      body: "${autopay ? "UPI Mandate: " : ""}"
          "Sent Rs.${amount.toStringAsFixed(2)}\nFrom HDFC Bank A/C *1234\n"
          "To $payee\nOn 24/12/26\nRef ${_reference++}\nNot You? Call 1800",
      date: date,
    );

final DateTime today =
    DateTime(DateTime.now().year, DateTime.now().month, DateTime.now().day, 10);
DateTime monthsAgo(int months, [int days = 0]) =>
    addMonths(today, -months).add(Duration(days: days));

List<FoundSubscription> find(List<(String, double, DateTime)> payments,
        {bool autopay = false}) =>
    findRecurring([
      for (var (payee, amount, date) in payments)
        RecurringPayment(
            payee: payee, amount: amount, date: date, isAutopay: autopay)
    ], today);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  List<Map<String, Object>> inbox = [];
  // Title and the texts of the buttons
  List<(String, String)> shown = [];

  void mock(String channel, Future<Object?>? Function(MethodCall) handler) =>
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(MethodChannel(channel), handler);

  setUp(() async {
    inbox = [];
    shown = [];
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    FlutterLocalNotificationsPlatform.instance =
        AndroidFlutterLocalNotificationsPlugin();
    mock("dexterous.com/flutter/local_notifications", (call) async {
      if (call.method == "show")
        shown.add((
          call.arguments["title"],
          [
            for (var action
                in call.arguments["platformSpecifics"]["actions"] ?? [])
              action["title"]
          ].join(", ")
        ));
      return null;
    });
    mock("com.budget.tracker_app/bankMessages",
        (call) async => call.method == "readInbox" ? inbox : null);
    SharedPreferences.setMockInitialValues({});
    sharedPreferences = await SharedPreferences.getInstance();
    appStateSettings = {"sharedBudgets": false, "selectedWalletPk": "0"};
    database = FinanceDatabase(NativeDatabase.memory());
    await database.into(database.wallets).insert(WalletsCompanion.insert(
        walletPk: Value("0"), name: "Main", currency: Value("inr"), order: 0));
    for (var (pk, name) in [("1", "Entertainment"), ("2", "Bills")])
      await database.into(database.categories).insert(
          CategoriesCompanion.insert(
              categoryPk: Value(pk), name: name, order: int.parse(pk)));
  });
  tearDown(() async {
    debugDefaultTargetPlatformOverride = null;
    await database.close();
  });

  Future<List<Transaction>> open() => database.getAllSubscriptions().$2;
  Future<double> spent() async =>
      (await database.select(database.transactions).get())
          .where((t) => t.paid)
          .fold<double>(0, (sum, t) => sum - t.amount);
  Iterable<(String, String)> news() => shown
      .where((n) => RegExp("subscription|went up|going up").hasMatch(n.$1));

  Future<void> enter(String name, double amount, DateTime due,
          {bool paid = false, String note = ""}) async =>
      await database.createOrUpdateTransaction(
          insert: true,
          Transaction(
            transactionPk: "-1",
            name: name,
            amount: -amount,
            note: note,
            categoryFk: "1",
            walletFk: "0",
            dateCreated: due,
            income: false,
            paid: paid,
            skipPaid: false,
            type: TransactionSpecialType.subscription,
            periodLength: 1,
            reoccurrence: BudgetReoccurence.monthly,
            createdAnotherFutureTransaction: paid,
          ));

  group("finding", () {
    test("a service by its name, also with a price rise and late payments", () {
      FoundSubscription netflix = find([
        ("NETFLIX", 499, monthsAgo(4)),
        ("Netflix India", 499, monthsAgo(3, 2)),
        ("NETFLIX", 649, monthsAgo(2, -1)),
        ("NETFLIX", 649, monthsAgo(1)),
      ]).single;
      expect(netflix.months, 1);
      expect(netflix.isCertain, isTrue);
      expect(netflix.priceBefore, 499);
      expect(describeFoundSubscription(netflix).title, "Netflix, ₹649 a month");
      expect(describeFoundSubscription(netflix).body, contains("was ₹499"));
    });

    test("quarterly and yearly", () {
      expect(
          find([
            ("act@ybl", 3000, monthsAgo(7)),
            ("act@ybl", 3000, monthsAgo(4)),
            ("act@ybl", 3000, monthsAgo(1)),
          ]).single.months,
          3);
      expect(
          find([
            ("Spotify", 1189, monthsAgo(14)),
            ("Spotify", 1189, monthsAgo(2, 4)),
          ]).single.months,
          12);
    });

    test("rent repeats but is only a question", () {
      FoundSubscription rent = find([
        for (int i = 4; i >= 1; i--) ("SURESH KUMAR", 18000, monthsAgo(i))
      ]).single;
      expect(rent.isCertain, isFalse);
      expect(
          find([
            ("SURESH KUMAR", 18000, monthsAgo(2)),
            ("SURESH KUMAR", 18000, monthsAgo(1)),
          ]),
          isEmpty);
    });

    test("autopay among other payments to the same company", () {
      List<RecurringPayment> payments = [
        for (int i = 3; i >= 1; i--)
          RecurringPayment(
              payee: "AMAZON",
              amount: 299,
              date: monthsAgo(i),
              isAutopay: true),
        for (var (amount, days) in [(1200.0, 3), (640.0, 9), (299.0, 15)])
          RecurringPayment(
              payee: "AMAZON", amount: amount, date: monthsAgo(2, days)),
      ];
      FoundSubscription prime = findRecurring(payments, today).single;
      expect((prime.last.amount, prime.isOnlyPayment), (299, false));
      expect(prime.payments, hasLength(3));
    });

    test("two plans at one company", () {
      expect(
          find([
            for (int i = 3; i >= 1; i--) ...[
              ("GOOGLE PLAY", 130, monthsAgo(i)),
              ("GOOGLE PLAY", 149, monthsAgo(i, 12)),
            ]
          ], autopay: true)
              .map((found) => found.last.amount),
          unorderedEquals([130, 149]));
    });

    test("one missing message", () {
      expect(
          find([
            for (int i in [5, 4, 2, 1]) ("NETFLIX", 199, monthsAgo(i))
          ]),
          hasLength(1));
    });

    test("not subscriptions", () {
      for (var payments in [
        // Habits
        [
          for (int i = 9; i >= 0; i--)
            ("tea@ybl", 20.0, today.subtract(Duration(days: i)))
        ],
        [for (int i = 4; i >= 1; i--) ("SWIGGY", 250.0, monthsAgo(i))],
        // Different amounts
        [
          ("friend@ybl", 500.0, monthsAgo(3)),
          ("friend@ybl", 620.0, monthsAgo(2)),
          ("friend@ybl", 900.0, monthsAgo(1)),
        ],
        // Ended
        [for (int i = 9; i >= 4; i--) ("NETFLIX", 199.0, monthsAgo(i))],
        // Money that is saved
        [
          for (int i = 4; i >= 1; i--)
            ("NACH-MUT-GROWW INVEST TECH P Kotak Bank", 5000.0, monthsAgo(i))
        ],
      ]) expect(find(payments), isEmpty, reason: payments.first.$1);
    });

    test("the end of the month", () {
      expect(addMonths(DateTime(2027, 1, 31), 1), DateTime(2027, 2, 28));
      expect(addMonths(DateTime(2026, 11, 30), 3), DateTime(2027, 2, 28));
      expect(addMonths(DateTime(2028, 2, 29), 12), DateTime(2029, 2, 28));
    });
  });

  test("announced payments", () {
    DateTime sent = DateTime(2027, 1, 4, 9);
    // Made up in the style of such messages
    for (var (sender, body, payee, amount, day) in [
      (
        "VM-HDFCBK-S",
        "E-Mandate!\nRs.149.00 will be deducted on 05/01/27\nFor Spotify mandate\nUMN abc12@hdfcbank\nMaintain Balance\n-HDFC Bank",
        "Spotify",
        149.0,
        5
      ),
      (
        "VM-ICICIT-S",
        "Your account will be debited with Rs 649.00 on 06-Jan-27 towards Netflix for AutoPay, RRN 700123456789-ICICI Bank.",
        "Netflix",
        649.0,
        6
      ),
      (
        "AX-SBICRD-S",
        "Rs.1,499.00 will be auto-debited from your SBI Card ending 1234 for AMAZON PRIME on 05 Jan. To cancel visit the website.",
        "AMAZON PRIME",
        1499.0,
        5
      ),
      (
        "VM-AXISBK-S",
        "INR 199 will be debited from A/c no. XX1234 to JioHotstar via UPI AutoPay.",
        "JioHotstar",
        199.0,
        5
      ),
    ]) {
      UpcomingDebit? debit = parseUpcomingDebit(
          BankMessage(sender: sender, body: body, date: sent));
      expect(
          (debit?.payee, debit?.amount, debit?.date.day), (payee, amount, day),
          reason: body);
      expect(
          parseBankMessage(BankMessage(sender: sender, body: body, date: sent)),
          isNull,
          reason: body);
    }
    expect(
        parseUpcomingDebit(pay("NETFLIX", 199, sent, autopay: true)), isNull);
  });

  test("the second Netflix payment adds a subscription, which moves on",
      () async {
    await addFromBankMessages([pay("NETFLIX", 199, monthsAgo(2))]);
    expect(
        news().single, ("Is Netflix a subscription?", "Monthly, Yearly, No"));
    expect(await open(), isEmpty);

    shown.clear();
    await addFromBankMessages([pay("NETFLIX", 199, monthsAgo(1))]);
    expect(news().single,
        ("Netflix added as a subscription", "Not a subscription"));
    Transaction subscription = (await open()).single;
    expect(subscription.amount, -199);
    expect(subscription.dateCreated, addMonths(monthsAgo(1), 1));

    // Goes up
    shown.clear();
    await addFromBankMessages([pay("NETFLIX", 249, today)]);
    expect(news().single.$1, "Netflix went up to ₹249");
    Transaction moved = (await open()).single;
    expect(moved.transactionPk, subscription.transactionPk);
    expect((moved.amount, moved.dateCreated), (-249, addMonths(today, 1)));
    expect(await spent(), 199 + 199 + 249);
  });

  test("the bank's announcement warns before it is charged", () async {
    await addFromBankMessages([
      pay("NETFLIX", 199, monthsAgo(2, 1)),
      pay("NETFLIX", 199, monthsAgo(1, 1)),
    ]);
    shown.clear();
    DateTime due = today.add(Duration(days: 1));
    String two(int number) => "$number".padLeft(2, "0");
    BankMessage announcement = BankMessage(
      sender: "VM-HDFCBK-S",
      body: "E-Mandate!\nRs.249.00 will be deducted on "
          "${two(due.day)}/${two(due.month)}/${due.year}\nFor NETFLIX mandate\n"
          "UMN abc12@hdfcbank\nMaintain Balance",
      date: today,
    );
    await addFromBankMessages([announcement]);
    await addFromBankMessages([announcement]);
    expect(news().single.$1, "Netflix is going up to ₹249");
    expect((await open()).single.dateCreated.day, due.day);

    shown.clear();
    await addFromBankMessages([pay("NETFLIX", 249, due, autopay: true)]);
    expect(news(), isEmpty);
    expect((await open()).single.dateCreated.isAfter(due), isTrue);
  });

  test("a power bill is different every month", () async {
    for (var (months, amount) in [
      (4, 800.0),
      (3, 1100.0),
      (2, 950.0),
      (1, 1400.0)
    ])
      await addFromBankMessages(
          [pay("BESCOM", amount, monthsAgo(months), autopay: true)]);
    expect(await open(), hasLength(1));
    expect(news().where((n) => n.$1.contains("up to")), isEmpty);
  });

  test("answers are remembered", () async {
    Future<Transaction> last() async =>
        (await database.select(database.transactions).get()).last;
    await addFromBankMessages(
        [pay("gym@ybl", 999, monthsAgo(2), autopay: true)]);
    await handleNotificationAction(
        (await last()).transactionPk, "subscription:1", null);
    // Tapped twice
    Transaction payment = (await database.select(database.transactions).get())
        .firstWhere((t) => t.paid);
    await handleNotificationAction(
        payment.transactionPk, "subscription:1", null);
    Transaction subscription = (await open()).single;
    expect(subscription.dateCreated, addMonths(monthsAgo(2), 1));

    await handleNotificationAction(
        subscription.transactionPk, "subscription:no", null);
    expect(await open(), isEmpty);
    shown.clear();
    await addFromBankMessages(
        [pay("gym@ybl", 999, monthsAgo(1), autopay: true)]);
    expect(await open(), isEmpty);
    expect(news(), isEmpty);
  });

  test("other payments to the same company leave it alone", () async {
    await enter("Amazon", 299, today);
    await addFromBankMessages([
      pay("AMAZON", 450, today.subtract(Duration(days: 2))),
    ]);
    expect((await open()).single.amount, -299);
    expect((await open()).single.dateCreated, today);
  });

  test("a subscription the user entered isn't counted twice", () async {
    // The app marked it as paid, then the bank's message arrives
    await enter("Netflix", 199, today.subtract(Duration(days: 1)), paid: true);
    await enter("Netflix", 199, monthsAgo(-1, -1));
    await addFromBankMessages([pay("NETFLIX", 199, today)]);
    expect(await spent(), 199);
    Transaction next = (await open()).single;
    expect(next.dateCreated, monthsAgo(-1, -1));
    expect(next.note, "Subscription from bank messages: NETFLIX");
    // And is followed from now on
    expect(waitsForBankMessage(next), isTrue);
    await addFromBankMessages([pay("NETFLIX", 199, monthsAgo(-1, -1))]);
    expect(await spent(), 398);
    expect(await open(), hasLength(1));
  });

  test("small ones are paid after a few days without a message", () async {
    for (double amount in [199, 649])
      await enter("$amount", amount, today,
          note: "Subscription from bank messages: x");
    var [
      small,
      large
    ] = (await open())..sort((a, b) => b.amount.compareTo(a.amount));
    DateTime later = today.add(Duration(days: 4));
    expect(waitsForBankMessage(small, now: today), isTrue);
    expect(waitsForBankMessage(small, now: later), isFalse);
    expect(waitsForBankMessage(large, now: later), isTrue);
  });

  test("looking through all messages", () async {
    void receive(BankMessage message) => inbox.add({
          "sender": message.sender,
          "body": message.body,
          "date": message.date.millisecondsSinceEpoch,
        });
    for (int i = 5; i >= 1; i--) {
      receive(pay("NETFLIX", i > 2 ? 499 : 649, monthsAgo(i)));
      receive(pay("SURESH KUMAR", 18000, monthsAgo(i, 2)));
      receive(pay("SWIGGY", 300.0 + i, monthsAgo(i, 4)));
    }
    // Added before, and its message deleted since
    await addFromBankMessages(
        [for (int i = 3; i >= 1; i--) pay("Spotify", 119, monthsAgo(i, 1))],
        notify: false);
    expect(await open(), isEmpty);

    List<FoundSubscription> found = await findSubscriptionsInMessages();
    expect(found.map(nameOfFound), ["Netflix", "Spotify", "Suresh Kumar"]);
    await addFoundSubscriptions(found.take(2).toList());
    List<Transaction> added = await open();
    expect(added.map((t) => (t.name, t.amount)),
        [("Netflix", -649), ("Spotify", -119)]);
    expect(added.first.categoryFk, "1");
    expect((await findSubscriptionsInMessages()).map(nameOfFound),
        ["Suresh Kumar"]);
    // The next one isn't an already entered payment in the date range page
    expect(await spent(), 3 * 119);
  });
}
