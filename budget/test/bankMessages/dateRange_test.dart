import 'package:budget/database/tables.dart';
import 'package:budget/struct/bankMessages/bankMessageService.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/settings.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  List<Map<String, Object>> inbox = [];

  void receive(String payee, double amount, DateTime date, int reference) =>
      inbox.add({
        "sender": "VM-HDFCBK-S",
        "body": "Sent Rs.$amount\nFrom HDFC Bank A/C *1234\nTo $payee\n"
            "On 24/12/26\nRef ${400000000000 + reference}\nNot You? Call 1800",
        "date": date.millisecondsSinceEpoch,
      });

  setUp(() async {
    inbox = [];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel("com.budget.tracker_app/bankMessages"),
            (call) async => call.method != "readInbox"
                ? null
                : [
                    for (Map<String, Object> message in inbox)
                      if ((message["date"] as int) >= call.arguments["since"] &&
                          (message["date"] as int) < call.arguments["until"])
                        message
                  ]);
    SharedPreferences.setMockInitialValues({});
    sharedPreferences = await SharedPreferences.getInstance();
    appStateSettings = {"sharedBudgets": false, "selectedWalletPk": "0"};
    database = FinanceDatabase(NativeDatabase.memory());
    await database.into(database.wallets).insert(
        WalletsCompanion.insert(walletPk: Value("0"), name: "Main", order: 0));
    await database.into(database.categories).insert(CategoriesCompanion.insert(
        categoryPk: Value("1"), name: "Dining", order: 0));
  });
  tearDown(() => database.close());

  Future<List<FoundPayment>> find() =>
      findPaymentsBetween(DateTime(2026, 11, 1), DateTime(2026, 11, 30));

  test("only the chosen days, with the first and last included", () async {
    receive("before@ybl", 1, DateTime(2026, 10, 31, 23, 59), 1);
    receive("first@ybl", 2, DateTime(2026, 11, 1), 2);
    receive("last@ybl", 3, DateTime(2026, 11, 30, 23, 59), 3);
    receive("after@ybl", 4, DateTime(2026, 12, 1), 4);
    expect((await find()).map((payment) => payment.parsed.payee),
        ["last@ybl", "first@ybl"]);
  });

  test("added with the date of the message, and only once", () async {
    receive("SWIGGY", 240, DateTime(2026, 11, 5, 20), 1);
    receive("SWIGGY", 240, DateTime(2026, 11, 5, 20, 1), 1);
    List<FoundPayment> found = await find();
    expect(found.single.status, FoundPaymentStatus.isNew);
    AddedBankTransaction added = (await addFromBankMessages(
            [found.single.message],
            notify: false, evenIfAdded: true))
        .single;
    expect(added.transaction.dateCreated, DateTime(2026, 11, 5, 20));
    expect(added.category.name, "Dining");
    expect((await find()).single.status, FoundPaymentStatus.added);

    // Also after reinstalling and restoring a backup
    await sharedPreferences.clear();
    expect((await find()).single.status, FoundPaymentStatus.added);
  });

  test("a message without a reference is recognised after a restore", () async {
    inbox.add({
      "sender": "VM-HDFCBK-S",
      "body": "Sent Rs.75.00 From HDFC Bank A/C *1234 To shop@ybl On 05/11/26",
      "date": DateTime(2026, 11, 5, 20).millisecondsSinceEpoch,
    });
    FoundPayment payment = (await find()).single;
    expect(payment.parsed.reference, isNull);
    await addFromBankMessages([payment.message], notify: false);
    await sharedPreferences.clear();
    expect((await find()).single.status, FoundPaymentStatus.added);
  });

  test("one entered by hand is pointed out once", () async {
    AddedBankTransaction example = await () async {
      receive("example@ybl", 90, DateTime(2026, 11, 20, 12), 9);
      return (await addFromBankMessages([(await find()).single.message],
              notify: false))
          .single;
    }();
    await database.createOrUpdateTransaction(example.transaction
        .copyWith(note: "", dateCreated: DateTime(2026, 11, 10)));
    inbox.clear();
    receive("cafe1@ybl", 90, DateTime(2026, 11, 10, 18), 10);
    receive("cafe2@ybl", 90, DateTime(2026, 11, 10, 19), 11);
    receive("cafe3@ybl", 90, DateTime(2026, 11, 15, 19), 12);
    expect((await find()).reversed.map((payment) => payment.status), [
      FoundPaymentStatus.maybeEntered,
      FoundPaymentStatus.isNew,
      FoundPaymentStatus.isNew,
    ]);
  });

  test("a busy month is added in reasonable time", () async {
    for (int i = 0; i < 300; i++)
      receive("shop${i % 40}@ybl", 10.0 + i,
          DateTime(2026, 11, 1 + i % 30, 10, i % 60), i);
    List<FoundPayment> found = await find();
    Stopwatch watch = Stopwatch()..start();
    expect(
        await addFromBankMessages(
            [for (FoundPayment payment in found) payment.message],
            notify: false, evenIfAdded: true),
        hasLength(300));
    print("300 added in ${watch.elapsedMilliseconds} ms");
  });
}
