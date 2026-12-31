import 'dart:convert';
import 'dart:io';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/bankMessages/bankMessageParser.dart';
import 'package:budget/struct/bankMessages/bankMessageService.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/splitwise/phoneContacts.dart';
import 'package:budget/struct/splitwise/splitMath.dart';
import 'package:budget/struct/splitwise/splitService.dart';
import 'package:budget/struct/splitwise/splitwiseApi.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

const int me = 1, rahul = 2, asha = 3;
const Map<int, String> names = {me: "Dev", rahul: "Rahul Sharma", asha: "Asha"};

/// Splitwise with the parts of its API that the app uses
class FakeSplitwise {
  final List<Map<String, dynamic>> expenses = [];
  final List<String> posted = [];
  int nextId = 100;

  /// What friends owed before the app was connected
  Map<int, double> before = {};
  bool acceptsPaybacks = true;

  /// An error in the answer
  String? refusal;

  /// The expense is saved, but the connection breaks before the answer
  bool loseAnswer = false;

  Map<String, dynamic> person(int id) {
    List<String> parts = names[id]!.split(" ");
    return {
      "id": id,
      "first_name": parts.first,
      "last_name": parts.length > 1 ? parts.last : null,
    };
  }

  double balance(int friend) => expenses
      .where((expense) => expense["deleted_at"] == null)
      .expand((expense) => expense["repayments"] as List)
      .fold(
          before[friend] ?? 0,
          (sum, debt) => debt["from"] == friend && debt["to"] == me
              ? sum + double.parse(debt["amount"])
              : debt["from"] == me && debt["to"] == friend
                  ? sum - double.parse(debt["amount"])
                  : sum);

  Map<String, dynamic> put(
    String description, {
    required Map<int, double> paid,
    required Map<int, double> owed,
    int by = rahul,
    int? id,
    int? group,
    bool payment = false,
    DateTime? date,
    String category = "General",
  }) {
    List<SplitShare> shares = [
      for (int person in {...paid.keys, ...owed.keys})
        SplitShare(
            id: person,
            name: names[person]!,
            isMe: person == me,
            paid: paid[person] ?? 0,
            owed: owed[person] ?? 0)
    ];
    String now = DateTime.now().toUtc().toIso8601String();
    Map<String, dynamic>? old =
        expenses.where((expense) => expense["id"] == id).firstOrNull;
    Map<String, dynamic> expense = {
      "id": id ?? nextId++,
      "group_id": group,
      "description": description,
      "cost": paid.values.fold(0.0, (a, b) => a + b).toStringAsFixed(2),
      "currency_code": "INR",
      "date": (date ?? DateTime.now()).toUtc().toIso8601String(),
      "created_at": old?["created_at"] ?? now,
      "updated_at": now,
      "created_by": old?["created_by"] ?? person(by),
      "updated_by": old == null ? null : person(by),
      "deleted_at": null,
      "payment": payment,
      "category": {"name": category},
      "users": [
        for (SplitShare share in shares)
          {
            "user_id": share.id,
            "user": person(share.id),
            "paid_share": share.paid.toString(),
            "owed_share": share.owed.toString(),
          }
      ],
      "repayments": [
        for (SplitDebt debt in debtsOf(shares))
          {"from": debt.from, "to": debt.to, "amount": debt.amount.toString()}
      ],
    };
    expenses
      ..remove(old)
      ..add(expense);
    return expense;
  }

  void delete(int id, {int by = rahul}) {
    Map<String, dynamic> expense =
        expenses.singleWhere((expense) => expense["id"] == id);
    String now = DateTime.now().toUtc().toIso8601String();
    expense["deleted_at"] = now;
    expense["updated_at"] = now;
    expense["updated_by"] = person(by);
  }

  Future<http.Response> answer(http.Request request) async {
    if (request.headers["Authorization"] != "Bearer key")
      return http.Response('{"error": "Invalid API Request"}', 401);
    String path = request.url.path.replaceFirst("/api/v3.0/", "");
    Object reply;
    switch (path.split("/").first) {
      case "get_current_user":
        reply = {"user": person(me)};
      case "get_friends":
        reply = {
          "friends": [
            for (int id in [rahul, asha])
              {
                ...person(id),
                "balance": [
                  if (toCents(balance(id)) != 0)
                    {
                      "currency_code": "INR",
                      "amount": balance(id).toStringAsFixed(2)
                    }
                ],
              }
          ]
        };
      case "get_groups":
        reply = {
          "groups": [
            {"id": 0, "name": "Non-group expenses", "members": []},
            {
              "id": 7,
              "name": "Goa trip",
              "simplify_by_default": false,
              "members": [for (int id in names.keys) person(id)],
              "original_debts": [
                {
                  "from": asha,
                  "to": rahul,
                  "amount": "50.0",
                  "currency_code": "INR"
                }
              ],
            }
          ]
        };
      case "get_expenses":
        DateTime since =
            DateTime.parse(request.url.queryParameters["updated_after"]!);
        int offset = int.parse(request.url.queryParameters["offset"]!);
        reply = {
          "expenses": [
            for (Map<String, dynamic> expense in expenses)
              if (DateTime.parse(expense["updated_at"]).isAfter(since)) expense
          ].skip(offset).take(100).toList()
        };
      case "create_expense" || "update_expense":
        posted.add(path);
        if (refusal != null)
          return http.Response(
              json.encode({
                "expenses": [],
                "errors": {
                  "base": [refusal]
                }
              }),
              200);
        Map body = json.decode(request.body);
        Map<int, double> paid = {}, owed = {};
        for (int i = 0; body.containsKey("users__${i}__user_id"); i++) {
          int id = body["users__${i}__user_id"];
          paid[id] = double.parse(body["users__${i}__paid_share"]);
          owed[id] = double.parse(body["users__${i}__owed_share"]);
        }
        Map<String, dynamic> expense = put(body["description"],
            paid: paid,
            owed: owed,
            by: me,
            id: int.tryParse(path.split("/").last),
            group: body["group_id"] == 0 ? null : body["group_id"],
            payment: body["payment"] == true && acceptsPaybacks,
            date: DateTime.parse(body["date"]));
        if (loseAnswer) throw http.ClientException("Connection closed");
        reply = {
          "expenses": [expense],
          "errors": {}
        };
      case "delete_expense":
        delete(int.parse(path.split("/").last), by: me);
        reply = {"success": true};
      default:
        return http.Response("{}", 404);
    }
    return http.Response(json.encode(reply), 200,
        headers: {"content-type": "application/json; charset=utf-8"});
  }
}

late FakeSplitwise splitwise;
int _reference = 200000000000;

BankMessage paid(String payee, double amount, [DateTime? date]) => BankMessage(
      sender: "VM-HDFCBK-S",
      body: "Sent Rs.${amount.toStringAsFixed(2)}\nFrom HDFC Bank A/C *1234\n"
          "To $payee\nOn 24/12/26\nRef ${_reference++}\nNot You? Call 1800",
      date: date ?? DateTime.now(),
    );

BankMessage received(String payer, double amount) => BankMessage(
      sender: "VM-HDFCBK-S",
      body: "Credit Alert!\nRs.${amount.toStringAsFixed(2)} credited to HDFC "
          "Bank A/c XX1234 on 24-12-26 from VPA $payer "
          "(UPI ${_reference++})",
      date: DateTime.now(),
    );

Future<AddedBankTransaction> add(BankMessage message) async =>
    (await addFromBankMessages([message], notify: false)).single;

Future<Transaction> reload(Transaction transaction) =>
    database.getTransactionFromPk(transaction.transactionPk);

Future<List<Transaction>> all() => database.select(database.transactions).get();

/// What the app shows as spent and earned
Future<double> counted({bool income = false}) async => (await all())
    .where((t) => t.categoryFk != "0" && t.income == income)
    .fold<double>(0, (sum, t) => sum + t.amount.abs());

Future<double> balanceOf(String wallet) async {
  Set<String> pks = {
    for (TransactionWallet w in await database.getAllWallets())
      if (w.name == wallet) w.walletPk
  };
  return roundMoney((await all())
      .where((t) => pks.contains(t.walletFk))
      .fold<double>(0, (sum, t) => sum + t.amount));
}

/// Everything outside of the Splitwise account
Future<double> balanceOfBank() async {
  double sum = 0;
  for (TransactionWallet w in await database.getAllWallets())
    if (w.name != "Splitwise") sum += await balanceOf(w.name);
  return roundMoney(sum);
}

Future<Split> split(Transaction payment, Map<int, double> owed,
        {bool post = false, int? group}) =>
    saveSplit(
      transactionPk: payment.transactionPk,
      groupId: group,
      post: post,
      shares: [
        for (var MapEntry(key: id, value: share) in owed.entries)
          SplitShare(
              id: id,
              name: names[id]!,
              isMe: id == me,
              paid: id == me ? paidAmount(payment) : 0,
              owed: share)
      ],
    );

Future<void> sync() async {
  expect(await syncSplitwise(notify: false), isTrue, reason: splitwiseError);
  // The account always has what Splitwise says
  double expected = splitwise.balance(rahul) + splitwise.balance(asha);
  for (Split split in await getAllSplits())
    if (!split.isInSplitwise) expected += split.myPaid - split.myShare;
  expect(await balanceOf("Splitwise") + await balanceOf("Owed by friends"),
      closeTo(expected, 0.005));
}

Future<Split> only() async => (await getAllSplits()).single;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    sharedPreferences = await SharedPreferences.getInstance();
    appStateSettings = {"sharedBudgets": false, "selectedWalletPk": "0"};
    database = FinanceDatabase(NativeDatabase.memory());
    await database.into(database.wallets).insert(WalletsCompanion.insert(
        walletPk: Value("0"),
        name: "HDFC 1234",
        currency: Value("inr"),
        order: 0));
    for (var (pk, name, income) in [
      ("1", "Dining", false),
      ("2", "Groceries", false),
      ("4", "Income", true),
    ])
      await database.into(database.categories).insert(
          CategoriesCompanion.insert(
              categoryPk: Value(pk),
              name: name,
              order: int.parse(pk),
              income: Value(income)));
    splitwise = FakeSplitwise();
    makeSplitwiseApi =
        (key) => SplitwiseApi(key, client: MockClient(splitwise.answer));
  });
  tearDown(() => database.close());

  test("an update of the app keeps the data", () async {
    Directory directory = await Directory.systemTemp.createTemp();
    File file = File("${directory.path}/db.sqlite");
    FinanceDatabase old = FinanceDatabase(NativeDatabase(file));
    await old.into(old.wallets).insert(
        WalletsCompanion.insert(walletPk: Value("9"), name: "Axis", order: 0));
    await old.customStatement("DROP TABLE splits");
    await old.customStatement("PRAGMA user_version = 46");
    await old.close();
    FinanceDatabase updated = FinanceDatabase(NativeDatabase(file));
    expect((await updated.getAllWallets()).single.name, "Axis");
    expect(await updated.select(updated.splits).get(), isEmpty);
    await updated.close();
    await directory.delete(recursive: true);
  });

  group("math", () {
    test("shares always add up", () {
      expect(splitEqually(100, 3).fold<double>(0, (a, b) => a + b),
          closeTo(100, 0.0001));
      expect(splitByParts(900, [2, 1]), [600, 300]);
      expect(splitEqually(0.01, 3).fold<double>(0, (a, b) => a + b),
          closeTo(0.01, 0.0001));
    });

    test("the usual people come first", () {
      DateTime night = DateTime(2026, 12, 4, 23);
      Company company(Set<int> ids, String at, int daysAgo) => Company(
          friendIds: ids,
          groupId: null,
          description: at,
          date: night.subtract(Duration(days: daysAgo)));
      List<Company> usual = usualCompany([
        company({asha}, "Zepto", 1),
        company({asha}, "Zepto", 2),
        company({rahul}, "Tea stall", 7),
      ], description: "Tea stall", date: night);
      expect(usual.first.friendIds, {rahul});
      expect(usual.length, 2);
    });
  });

  group("connecting", () {
    test("a wrong key is refused", () async {
      await expectLater(
          connectSplitwise("wrong"),
          throwsA(isA<SplitwiseException>()
              .having((e) => e.keyRejected, "keyRejected", isTrue)));
      expect(isSplitwiseConnected, isFalse);
    });

    test("old expenses are not added, only the balance", () async {
      splitwise.before = {rahul: 500, asha: -120};
      await connectSplitwise(" key ");
      expect(splitwiseError, isNull);
      expect(splitwiseMe()!.name, "Dev");
      expect(splitwiseFriends().map((friend) => friend.name),
          ["Rahul Sharma", "Asha"]);
      expect(await balanceOf("Splitwise"), 380);
      expect(await counted(), 0);
      expect(await counted(income: true), 0);
    });

    test("groups come with members and debts", () async {
      await connectSplitwise("key");
      SplitwiseGroup group = splitwiseGroups().single;
      expect(group.name, "Goa trip");
      expect(group.members.length, 3);
      expect(group.debts.single.$1.amount, 50);
      expect(groupName(7), "Goa trip");
    });
  });

  group("splitting a payment", () {
    late Transaction payment;
    setUp(() async {
      await connectSplitwise("key");
      payment = (await add(paid("SWIGGY", 900))).transaction;
    });

    test("only my share counts", () async {
      Split saved = await split(payment, {me: 300, rahul: 300, asha: 300});
      expect(await counted(), 300);
      expect(await balanceOfBank(), -900);
      expect(await balanceOf("Splitwise"), 600);
      expect((await reload(payment)).categoryFk, "1");
      expect(paidAmount(await reload(payment)), 900);
      expect(saved.status, SplitStatus.notPosted);
      expect(splitwise.expenses, isEmpty);
      expect(openWith(rahul, "inr", await getAllSplits()).single.open, 300);
      await sync();
    });

    test("a payment only for others doesn't count", () async {
      await split(payment, {me: 0, rahul: 900});
      expect(await counted(), 0);
      expect(await balanceOfBank(), -900);
      expect(await balanceOf("Splitwise"), 900);
    });

    test("posting sends everyone's share", () async {
      Split saved =
          await split(payment, {me: 300, rahul: 600}, post: true, group: 7);
      expect(saved.status, SplitStatus.posting);
      await sync(); // waits for it
      Split posted = await only();
      expect(posted.status, SplitStatus.posted);
      expect(posted.isInSplitwise, isTrue);
      expect(splitwise.expenses.single["group_id"], 7);
      expect(splitwise.balance(rahul), 600);
      expect(await counted(), 300);
      await sync();
      expect((await getAllSplits()).length, 1);
    });

    test("a refused post can be tried again", () async {
      splitwise.refusal = "Daily limit reached";
      Split saved = await split(payment, {me: 300, rahul: 600});
      expect(await postSplit(saved.splitPk), isFalse);
      Split failed = await only();
      expect(failed.status, SplitStatus.failed);
      expect(failed.error, "Daily limit reached");
      expect(await counted(), 300);
      splitwise.refusal = null;
      expect(await postSplit(saved.splitPk), isTrue);
      expect((await only()).status, SplitStatus.posted);
      expect(splitwise.expenses.length, 1);
      await sync();
    });

    test("a retry doesn't post twice", () async {
      splitwise.loseAnswer = true;
      Split saved = await split(payment, {me: 300, rahul: 600});
      expect(await postSplit(saved.splitPk), isFalse);
      splitwise.loseAnswer = false;
      expect(await postSplit(saved.splitPk), isTrue);
      expect(splitwise.expenses.length, 1);
      expect(splitwise.posted.length, 1);
      await sync();
      expect((await getAllSplits()).length, 1);
    });

    test("a saved split that is added in Splitwise by hand is the same one",
        () async {
      await split(payment, {me: 300, rahul: 600});
      splitwise.put("Dinner",
          paid: {me: 900}, owed: {me: 300, rahul: 600}, by: rahul);
      await sync();
      expect((await only()).isInSplitwise, isTrue);
      expect(await counted(), 300);
    });

    test("changing the split", () async {
      Split saved = await split(payment, {me: 300, rahul: 600});
      await postSplit(saved.splitPk);
      await split(await reload(payment), {me: 450, rahul: 450}, post: true);
      await sync();
      expect(splitwise.expenses.length, 1);
      expect(splitwise.balance(rahul), 450);
      expect(await counted(), 450);
      expect(await balanceOfBank(), -900);
    });

    test("removing the split", () async {
      Split saved = await split(payment, {me: 300, rahul: 600});
      await postSplit(saved.splitPk);
      await removeSplit(await only());
      expect(await getAllSplits(), isEmpty);
      expect((await reload(payment)).amount, -900);
      expect((await reload(payment)).note.contains("Paid in full"), isFalse);
      expect(await counted(), 900);
      expect(splitwise.balance(rahul), 0);
      expect(await balanceOf("Splitwise"), 0);
    });

    test("deleting the payment removes its split", () async {
      await split(payment, {me: 300, rahul: 600});
      await database.deleteTransaction(payment.transactionPk);
      await alignAllSplits();
      expect(await getAllSplits(), isEmpty);
      expect(await balanceOf("Splitwise"), 0);
      expect(await counted(), 0);
    });

    test("deleting a posted payment doesn't bring it back", () async {
      Split saved = await split(payment, {me: 300, rahul: 600});
      await postSplit(saved.splitPk);
      await database.deleteTransaction(payment.transactionPk);
      await alignAllSplits();
      await sync();
      expect((await only()).removed, isTrue);
      expect(await counted(), 0);
    });

    test("a page with the old amount doesn't undo it", () async {
      await split(payment, {me: 300, rahul: 600});
      await database.createOrUpdateTransaction(payment);
      await alignAllSplits();
      expect(await counted(), 300);
      expect(await balanceOfBank(), -900);
    });

    test("the label of the payment can still be changed", () async {
      await split(payment, {me: 300, rahul: 600});
      await database.createOrUpdateTransaction(
          (await reload(payment)).copyWith(categoryFk: "2"));
      await alignAllSplits();
      expect((await reload(payment)).categoryFk, "2");
      expect((await reload(payment)).amount, -300);
    });
  });

  group("from Splitwise", () {
    setUp(() => connectSplitwise("key"));

    test("my share of what a friend paid is spending", () async {
      splitwise.put("Pizza",
          paid: {rahul: 600},
          owed: {me: 200, rahul: 200, asha: 200},
          group: 7,
          category: "Dining out");
      await sync();
      Split split = await only();
      expect(split.groupId, 7);
      expect(split.myShare, 200);
      expect(await counted(), 200);
      expect(await balanceOf("Splitwise"), -200);
      expect(await balanceOfBank(), 0);
      Transaction spending =
          await database.getTransactionFromPk(split.spendingFk!);
      expect(spending.name, "Pizza");
      expect((await database.getCategoryInstance(spending.categoryFk)).name,
          "Dining");
      await sync();
      expect((await getAllSplits()).length, 1);
    });

    test("expenses without me are ignored", () async {
      splitwise.put("Taxi", paid: {rahul: 100}, owed: {asha: 100}, group: 7);
      await sync();
      expect(await getAllSplits(), isEmpty);
    });

    test("a changed share is updated", () async {
      int id = splitwise
          .put("Pizza", paid: {rahul: 600}, owed: {me: 200, rahul: 400})["id"];
      await sync();
      splitwise.put("Pizza",
          paid: {rahul: 600}, owed: {me: 300, rahul: 300}, id: id);
      await sync();
      expect(await counted(), 300);
      splitwise.delete(id);
      await sync();
      expect(await counted(), 0);
      expect(await getAllSplits(), isEmpty);
    });

    test("a payment that is split there counts only my share", () async {
      Transaction payment = (await add(paid("SWIGGY", 900))).transaction;
      splitwise.put("Dinner",
          paid: {me: 900}, owed: {me: 300, rahul: 600}, by: rahul);
      await sync();
      expect((await only()).paymentFk, payment.transactionPk);
      expect(await counted(), 300);
      expect(await balanceOfBank(), -900);
    });

    test("the bank's message can come after the split", () async {
      splitwise.put("Dinner",
          paid: {me: 900}, owed: {me: 300, rahul: 600}, by: rahul);
      await sync();
      expect(await counted(), 300);
      AddedBankTransaction added = await add(paid("SWIGGY", 900));
      expect(added.split, isNotNull);
      expect(await counted(), 300);
      expect(await balanceOfBank(), -900);
      await sync();
    });

    test("it asks if two payments fit", () async {
      Transaction first = (await add(paid("SWIGGY", 900))).transaction;
      await add(paid("ZOMATO", 900));
      splitwise.put("Dinner",
          paid: {me: 900}, owed: {me: 300, rahul: 600}, by: rahul);
      await sync();
      Split split = await only();
      expect(split.question, SplitQuestion.whichPayment);
      expect(await counted(), 1800);
      expect((await findPaymentsForSplit(split)).length, 2);
      await answerWhichPayment(split, await reload(first));
      expect(await counted(), 1200);
      expect(await balanceOfBank(), -1800);
      await sync();
    });
  });

  group("paybacks", () {
    setUp(() async {
      await connectSplitwise("key");
      Transaction payment = (await add(paid("SWIGGY", 900))).transaction;
      Split saved = await split(payment, {me: 300, rahul: 300, asha: 300});
      await postSplit(saved.splitPk);
      await sync();
    });

    Future<Split> payback() async =>
        (await getAllSplits()).singleWhere((split) => split.isPayback);

    test("cleared in Splitwise clears here", () async {
      splitwise.put("Payment",
          paid: {rahul: 300}, owed: {me: 300}, payment: true);
      await sync();
      expect(await balanceOf("Splitwise"), 300);
      List<Split> splits = await getAllSplits();
      expect(openWith(rahul, "inr", splits).single.open, 0);
      expect(openWith(asha, "inr", splits).single.open, 300);
      expect(await counted(income: true), 0);
      expect(await counted(), 300);
    });

    test("money from a friend is asked about, not taken for income", () async {
      AddedBankTransaction added = await add(received("rahul@okhdfc", 300));
      expect(added.possiblePayback?.name, "Rahul Sharma");
      await confirmPayback(added.transaction.transactionPk, rahul);
      expect(await counted(income: true), 0);
      expect(await balanceOfBank(), -600);
      expect(await balanceOf("Splitwise"), 300);
      // Recorded in Splitwise with the button
      expect(await postSplit((await payback()).splitPk), isTrue);
      await sync();
      expect(splitwise.balance(rahul), 0);
      expect(splitwise.expenses.last["payment"], isTrue);
    });

    test("a friend who paid back before is known", () async {
      AddedBankTransaction first = await add(received("rsh99@okaxis", 100));
      await confirmPayback(first.transaction.transactionPk, rahul);
      AddedBankTransaction second = await add(received("rsh99@okaxis", 150));
      expect(second.split?.isPayback, isTrue);
      expect(await counted(income: true), 0);
    });

    test("bank first, then Splitwise is one payback", () async {
      AddedBankTransaction added = await add(received("rahul@okhdfc", 300));
      await confirmPayback(added.transaction.transactionPk, rahul);
      splitwise.put("Payment",
          paid: {rahul: 300}, owed: {me: 300}, payment: true);
      await sync();
      expect((await payback()).isInSplitwise, isTrue);
      expect(await balanceOf("Splitwise"), 300);
    });

    test("Splitwise first, then the bank is one payback", () async {
      splitwise.put("Payment",
          paid: {rahul: 300}, owed: {me: 300}, payment: true);
      await sync();
      AddedBankTransaction added =
          await add(received("rahulsharma@okhdfc", 300));
      if (added.split == null)
        await confirmPayback(added.transaction.transactionPk, rahul);
      expect((await payback()).paymentFk, added.transaction.transactionPk);
      expect(await counted(income: true), 0);
      expect(await balanceOfBank(), -600);
      await sync();
    });

    test("unrelated income stays income", () async {
      AddedBankTransaction added = await add(received("acmecorp@icici", 45000));
      expect(added.split, isNull);
      expect(added.possiblePayback, isNull);
      expect(await counted(income: true), 45000);
    });

    test("not a payback after all", () async {
      AddedBankTransaction added = await add(received("rahul@okhdfc", 300));
      await confirmPayback(added.transaction.transactionPk, rahul);
      await undoPayback(await payback());
      expect(await counted(income: true), 300);
      expect(await balanceOf("Splitwise"), 600);
    });

    test("cash is recorded in Splitwise", () async {
      await recordPayback(
          friend: splitwiseFriends().first,
          amount: 300,
          currency: "inr",
          byFriend: true);
      expect((await payback()).status, SplitStatus.posted);
      expect(splitwise.balance(rahul), 0);
      await sync();
    });

    test("if Splitwise doesn't take paybacks, nothing wrong stays there",
        () async {
      splitwise.acceptsPaybacks = false;
      await recordPayback(
          friend: splitwiseFriends().first,
          amount: 300,
          currency: "inr",
          byFriend: true);
      expect((await payback()).status, SplitStatus.failed);
      expect(splitwise.balance(rahul), 300);
      await sync();
    });
  });

  group("without Splitwise", () {
    late SplitwisePerson friend, other;
    late Transaction payment;

    Future<Split> splitWith(
            Transaction payment, Map<SplitwisePerson, double> owed,
            {double mine = 0, int? group}) =>
        saveSplit(
          transactionPk: payment.transactionPk,
          groupId: group,
          post: false,
          shares: [
            SplitShare(
                id: splitMe().id,
                name: splitMe().name,
                isMe: true,
                paid: paidAmount(payment),
                owed: mine),
            for (var MapEntry(key: person, value: share) in owed.entries)
              SplitShare(id: person.id, name: person.name, owed: share)
          ],
        );
    Future<double> owes(int id) async =>
        balanceWith(id, "inr", await getAllSplits());
    Future<double> wallet() => balanceOf("Owed by friends");

    setUp(() async {
      friend = await addFriend("  Rahul  Sharma ");
      other = await addFriend("Asha");
      payment = (await add(paid("SWIGGY", 900))).transaction;
    });

    test("friends have their own ids and names", () async {
      expect(friend.name, "Rahul Sharma");
      expect({friend.id, other.id, splitMe().id}.length, 3);
      expect(friend.id, lessThan(0));
      await expectLater(addFriend("asha"), throwsA(isA<FriendProblem>()));
      await expectLater(addFriend(" "), throwsA(isA<FriendProblem>()));
      expect(splitFriends().length, 2);
    });

    test("friends survive a restart and are part of the settings", () async {
      Map saved = json.decode(sharedPreferences.getString("userSettings")!);
      appStateSettings = Map<String, dynamic>.from(saved);
      expect(splitFriends().map((friend) => friend.name),
          ["Rahul Sharma", "Asha"]);
    });

    test("only my share counts, and friends owe theirs", () async {
      await splitWith(payment, {friend: 300, other: 300}, mine: 300);
      expect(await counted(), 300);
      expect(await balanceOf("HDFC 1234"), -900);
      expect(await wallet(), 600);
      expect(await owes(friend.id), 300);
      expect(openWith(friend.id, "inr", await getAllSplits()).single.open, 300);
      expect(splitwise.posted, isEmpty);
    });

    test("UPI money from a friend is a payback, not income", () async {
      await splitWith(payment, {friend: 300, other: 300}, mine: 300);
      AddedBankTransaction added = await add(received("rahul@okhdfc", 300));
      expect(added.possiblePayback?.friendId, friend.id);
      await confirmPayback(added.transaction.transactionPk, friend.id);
      expect(await counted(income: true), 0);
      expect(await owes(friend.id), 0);
      expect(await owes(other.id), 300);
      expect(await wallet(), 300);
      // The same UPI ID is known next time
      await splitWith(
          (await add(paid("SWIGGY", 400))).transaction, {friend: 200},
          mine: 200);
      expect(
          (await add(received("rahul@okhdfc", 200))).split?.isPayback, isTrue);
      expect(await owes(friend.id), 0);
    });

    test("contacts are found by name and number, without friends", () async {
      List<PhoneContact> contacts = contactsFromRows([
        ["1", "Neha Verma", "+91 98765 43210"],
        ["1", "Neha Verma", "098765 43210"],
        ["2", "Asha", "9000000001"],
        ["3", "Sneha", "9000000002"],
        ["4", "+919000000003", "9000000003"],
        ["5", "Office", "1800"],
      ]);
      expect(contacts.map((contact) => contact.name),
          ["Asha", "Neha Verma", "Office", "Sneha"]);
      expect(contacts[1].numbers, ["9876543210"]);
      List<String> find(String search) => [
            for (PhoneContact contact
                in findContacts(contacts, splitFriends(), search))
              contact.name
          ];
      // Asha is a friend already
      expect(find(""), ["Neha Verma", "Office", "Sneha"]);
      expect(find("neha"), ["Neha Verma", "Sneha"]);
      expect(find("98765 4"), ["Neha Verma"]);
      await addFriend("Neha", phones: contacts[1].numbers);
      expect(find("neha"), ["Sneha"]);
    });

    test("two contacts with the same name are two friends", () async {
      SplitwisePerson second = await addFriend("Asha", phones: ["9000000001"]);
      expect(second.name, "Asha (0001)");
      expect(splitFriends().length, 3);
    });

    test("money from a contact's phone number is their payback", () async {
      SplitwisePerson neha =
          await addFriend("Neha Flatmate", phones: ["9876543210"]);
      await renameFriend(neha.id, "Neha");
      expect(splitFriends().last.phones, ["9876543210"]);
      await splitWith(payment, {neha: 450}, mine: 450);
      AddedBankTransaction added = await add(received("9876543210@ybl", 450));
      expect(added.split?.paybackFriend?.id, neha.id);
      expect(await counted(income: true), 0);
      expect(await owes(neha.id), 0);
    });

    test("cash and undoing", () async {
      await splitWith(payment, {friend: 600}, mine: 300);
      await recordPayback(
          friend: friend, amount: 200, currency: "inr", byFriend: true);
      expect(await owes(friend.id), 400);
      expect(await wallet(), 400);
      Split cash = (await getAllSplits()).singleWhere((s) => s.isPayback);
      expect(cash.status, SplitStatus.notPosted);
      await removeSplit(cash);
      await removeSplit(await only());
      expect(await counted(), 900);
      expect(await wallet(), 0);
    });

    test("what a friend paid for me is spending and lowers their debt",
        () async {
      await splitWith(payment, {friend: 300, other: 300}, mine: 300);
      await addPaidByFriend(friend: friend, amount: 120, description: "Tea");
      expect(await counted(), 420);
      expect(await owes(friend.id), 180);
      expect(await wallet(), 480);
    });

    test("groups", () async {
      int goa = await saveGroup(name: "Goa trip", members: [friend, other]);
      await splitWith(payment, {friend: 300, other: 300},
          mine: 300, group: goa);
      expect(groupName(goa), "Goa trip");
      Future<Map<int, double>> debts() async => {
            for (var (debt, _)
                in debtsInGroup(splitGroups().single, await getAllSplits()))
              debt.from: debt.amount
          };
      expect(await debts(), {friend.id: 300, other.id: 300});
      await recordPayback(
          friend: friend, amount: 300, currency: "inr", byFriend: true);
      expect(await debts(), {other.id: 300});
      await saveGroup(id: goa, name: "Goa", members: [friend]);
      expect(splitGroups().single.members.length, 2);
      await expectLater(removeFriend(other.id), throwsA(isA<FriendProblem>()));
      await removeGroup(goa);
      expect(splitGroups(), isEmpty);
      expect(await owes(other.id), 300);
    });

    test("renaming a friend changes what was split", () async {
      await splitWith(payment, {friend: 600}, mine: 300);
      await renameFriend(friend.id, "Rohit Sharma");
      expect((await only()).shares.last.name, "Rohit Sharma");
      expect(await owes(friend.id), 600);
    });

    test("friends are found again without the settings", () async {
      await splitWith(payment, {friend: 600}, mine: 300);
      appStateSettings.remove("friends");
      await initSplits();
      expect(splitFriends().single.id, friend.id);
      expect((await addFriend("New")).id, lessThan(friend.id));
    });

    test("the text for Splitwise has everything to type", () async {
      int goa = await saveGroup(name: "Goa trip", members: [friend]);
      Split saved =
          await splitWith(payment, {friend: 600}, mine: 300, group: goa);
      String text = describeForSplitwise(saved);
      for (String part in [
        saved.description,
        "Paid by Me",
        "Group: Goa trip",
        "Me: ",
        "Rahul Sharma: ",
        "600"
      ]) expect(text, contains(part));
    });

    group("and later with it", () {
      Future<void> check() async {
        await sync();
      }

      setUp(() async {
        await splitWith(payment, {friend: 300, other: 300}, mine: 300);
        await recordPayback(
            friend: friend, amount: 100, currency: "inr", byFriend: true);
      });

      test("splits that weren't added there can be posted", () async {
        await connectSplitwise("key");
        // Both have the same names there
        expect(ownFriends(), isEmpty);
        expect(await owes(rahul), 200);
        for (Split split in await getAllSplits())
          expect(await postSplit(split.splitPk), isTrue);
        expect(splitwise.balance(rahul), 200);
        expect(await owes(rahul), 200);
        expect(await counted(), 300);
        await check();
      });

      test("what was also added there by hand counts once", () async {
        splitwise.put(payment.name,
            by: me, paid: {me: 900}, owed: {me: 300, rahul: 300, asha: 300});
        splitwise.put("Payment",
            paid: {rahul: 100}, owed: {me: 100}, payment: true);
        await connectSplitwise("key");
        List<Split> splits = await getAllSplits();
        expect(splits.length, 2);
        expect(splits.every((split) => split.isInSplitwise), isTrue);
        expect(await owes(rahul), 200);
        expect(await counted(), 300);
        await check();
      });

      test("what a friend paid is found with the friend's full amount",
          () async {
        await addPaidByFriend(friend: other, amount: 50, description: "Tea");
        splitwise
            .put("Chai", by: asha, paid: {asha: 100}, owed: {me: 50, asha: 50});
        await connectSplitwise("key");
        expect(
            (await getAllSplits()).where((s) => s.description == "Chai").length,
            1);
        expect(await counted(), 350);
        expect(await owes(asha), 250);
        await check();
      });

      test("a friend with another name has to be linked", () async {
        await renameFriend(friend.id, "Rahul office");
        splitwise.put(payment.name,
            by: me, paid: {me: 900}, owed: {me: 300, rahul: 300, asha: 300});
        await connectSplitwise("key");
        expect(friendsToLink().single.id, friend.id);
        Split own = (await getAllSplits()).firstWhere((s) => !s.isPayback);
        expect(await postSplit(own.splitPk), isFalse);
        expect((await getSplit(own.splitPk))!.error, contains("Rahul office"));
        await linkFriend(friend.id, splitwiseFriends().first);
        expect(friendsToLink(), isEmpty);
        expect((await getSplit(own.splitPk))!.isInSplitwise, isTrue);
        expect(await owes(rahul), 200);
        await check();
      });

      test("without it again, friends still owe the same", () async {
        splitwise.before = {asha: 40};
        await connectSplitwise("key");
        for (Split split in await getAllSplits())
          await postSplit(split.splitPk);
        double before = await balanceOf("Owed by friends");
        await disconnectSplitwise();
        expect(await owes(rahul), 200);
        expect(await owes(asha), 340);
        await recordPayback(
            friend: splitFriends().firstWhere((friend) => friend.id == asha),
            amount: 340,
            currency: "inr",
            byFriend: true);
        expect(await owes(asha), 0);
        expect(await wallet(), before - 340);
        // And connected once more
        await connectSplitwise("key");
        expect(ownFriends(), isEmpty);
        expect(await owes(asha), 0);
      });
    });
  });
}
