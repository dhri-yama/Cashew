import 'package:budget/database/tables.dart';
import 'package:budget/struct/bankMessages/bankAccounts.dart';
import 'package:budget/struct/bankMessages/bankMessageParser.dart';
import 'package:budget/struct/bankMessages/bankMessageService.dart';
import 'package:budget/struct/bankMessages/knownShops.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/settings.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

final DateTime noon = DateTime(2026, 12, 20, 12);

BankMessage sms(String sender, String body, [DateTime? date]) =>
    BankMessage(sender: sender, body: body, date: date ?? noon);

BankMessage hdfcDebit(String to, double amount, String ref,
        [DateTime? date, String account = "1234"]) =>
    sms(
        "VM-HDFCBK-S",
        "Sent Rs.$amount\nFrom HDFC Bank A/C *$account\nTo $to\nOn 20/12/26\n"
            "Ref $ref\nNot You? Call 18002586161",
        date);

BankMessage sbiCredit(String from, double amount, String ref,
        [DateTime? date]) =>
    sms(
        "JD-SBIUPI-S",
        "Dear UPI user A/C X5678 credited by $amount on date 20Dec26 trf from "
            "$from Refno $ref. If not u? call 1800111109. -SBI",
        date);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group("card bills", () {
    test("the bank's side", () {
      for (String body in [
        "Rs.4515.00 debited from A/c XX1234 on 20-12-26 towards Credit Card payment. Ref 635412345678",
        "Rs 4515 debited from a/c **1234 on 20-12-26 to CRED Club. UPI Ref 635412345678",
        "Sent Rs.4515.00\nFrom HDFC Bank A/C *1234\nTo cred.club@axisb\nOn 20/12/26\nRef 635412345678",
        "Your A/c XX1234 is debited for Rs 4515 on 20-12-26 for CC BILL PAYMENT. Ref 635412345678",
        "INR 4,515.00 debited from A/c no. XX1234 for payment of HDFC Bank Credit Card XX9876. Ref 635412345678",
        "Rs 4515 debited from A/c XX1234; SBI Cards and Payment Services credited. UPI:635412345678",
      ]) {
        ParsedBankMessage? parsed = parseBankMessage(sms("VM-HDFCBK-S", body));
        expect(parsed?.ownMove, OwnMove.cardBill, reason: body);
        expect(parsed!.isIncome, false, reason: body);
        expect(parsed.account!.name, "HDFC Bank 1234", reason: body);
      }
    });

    test("the card's side", () {
      for (var (sender, body, name) in [
        (
          "VM-HDFCBK-S",
          "DEAR HDFCBANK CARDMEMBER, PAYMENT OF Rs. 4515.00 RECEIVED TOWARDS YOUR CREDIT CARD ENDING WITH 2312 ON 20-12-2026.YOUR AVAILABLE LIMIT IS RS. 52000.00",
          "HDFC Bank card 2312"
        ),
        (
          "AX-AXISBK-S",
          "Payment of INR 200 has been received towards your Axis Bank Credit Card XX6194 on 12-11-26 - Axis Bank",
          "Axis Bank card 6194"
        ),
        (
          "VK-SBICRD-S",
          "Payment of Rs.5000.00 received towards your SBI Credit Card ending 1234 on 24/12/26.",
          "SBI Card 1234"
        ),
      ]) {
        ParsedBankMessage? parsed = parseBankMessage(sms(sender, body));
        expect(parsed?.ownMove, OwnMove.cardBill, reason: body);
        expect(parsed!.isIncome, true, reason: body);
        expect(parsed.account!.name, name, reason: body);
      }
    });

    test("purchases with a card still count", () {
      for (String body in [
        "Rs.240 spent on HDFC Bank Credit Card x9876 at SWIGGY on 20-12-26. To block your credit card call 1800",
        "Spent Rs.240 From HDFC Bank Card x9876 At SWIGGY On 2026-12-20",
        "Rs 240 debited from A/c XX1234 for txn at SWIGGY using Debit Card XX5555. Thank you for using your card",
        "Alert: Txn of Rs.240 on your HDFC Bank Credit Card ending 9876 at SWIGGY. Avl Lmt Rs 5000",
      ]) {
        ParsedBankMessage? parsed = parseBankMessage(sms("VM-HDFCBK-S", body));
        expect(parsed, isNotNull, reason: body);
        expect(parsed!.ownMove, isNull, reason: body);
        expect(parsed.isIncome, false, reason: body);
      }
    });

    test("CRED's own message about a bill is not a second one", () {
      expect(
          parseBankMessage(sms("VM-CREDIN-S",
              "Payment of Rs 4515 credited to your HDFC card XX2312. Ref 635412345678")),
          isNull);
    });
  });

  group("the user's account in a message", () {
    String nameOf(String sender, String body) =>
        parseBankMessage(sms(sender, body))!.account!.name;

    test("is not the one of who was paid", () {
      expect(
          nameOf("VM-HDFCBK-S",
              "Rs 500 sent to A/c XX9999 from your A/c XX1234 on 20-12-26. Ref 635412345678"),
          "HDFC Bank 1234");
      expect(
          nameOf("AX-AXISBK-S",
              "Rs 500 received from A/c XX9999 in your A/c XX1234 on 20-12-26. Ref 635412345678"),
          "Axis Bank 1234");
      expect(
          nameOf("VM-ICICIB-S",
              "ICICI Bank Acct XX123 debited for Rs 240.00 on 24-Dec-26; Axis Bank user credited. UPI:635412345678"),
          "ICICI Bank 123");
    });

    test("fits accounts in the app by number and bank", () {
      BankAccount hdfc = BankAccount(
          bank: "HDFC Bank", type: BankAccountType.account, ending: "1234");
      expect(fitOfName("HDFC Bank 1234", hdfc), AccountFit.sameNumber);
      expect(fitOfName("Salary 001234", hdfc), AccountFit.sameNumber);
      expect(fitOfName("hdfc", hdfc), AccountFit.sameBank);
      expect(fitOfName("HDFC credit card", hdfc), AccountFit.none);
      expect(fitOfName("HDFC Bank 5678", hdfc), AccountFit.none);
      expect(fitOfName("Axis 1234", hdfc), AccountFit.none);
      expect(fitOfName("Main", hdfc), AccountFit.none);
    });
  });

  test("company endings run together with the name", () {
    expect(findKnownShop("RentomojoPvtLtd")?.name, "Rentomojo");
    expect(cleanPayee("RentomojoPvtLtd"), "Rentomojo PvtLtd");
    expect(cleanPayee("SharmaTradersLLP"), "SharmaTraders LLP");
    expect(cleanPayee("BUNDLTECHNOLOGIESPRIVATELIMITED"),
        "BUNDLTECHNOLOGIES PRIVATELIMITED");
    expect(cleanPayee("Fun Unlimited"), "Fun Unlimited");
  });

  group("in the database", () {
    List<BankMessage> inbox = [];

    setUp(() async {
      inbox = [];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
              const MethodChannel("com.budget.tracker_app/bankMessages"),
              (call) async => call.method != "readInbox"
                  ? null
                  : [
                      for (BankMessage message in inbox)
                        if (message.date.millisecondsSinceEpoch >=
                                call.arguments["since"] &&
                            message.date.millisecondsSinceEpoch <
                                (call.arguments["until"] ?? 1 << 50) &&
                            message.body
                                .contains(call.arguments["containing"] ?? ""))
                          {
                            "sender": message.sender,
                            "body": message.body,
                            "date": message.date.millisecondsSinceEpoch,
                            "thread": 7,
                          }
                    ]);
      SharedPreferences.setMockInitialValues({});
      sharedPreferences = await SharedPreferences.getInstance();
      appStateSettings = {"sharedBudgets": false, "selectedWalletPk": "0"};
      database = FinanceDatabase(NativeDatabase.memory());
      await database.into(database.wallets).insert(WalletsCompanion.insert(
          walletPk: Value("0"),
          name: "Main",
          currency: Value("inr"),
          order: 0));
      for (var (pk, name, income) in [
        ("0", "Balance Correction", false),
        ("1", "Dining", false),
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

    Future<AddedBankTransaction> add(BankMessage message) async =>
        (await addFromBankMessages([message], notify: false)).single;
    Future<List<Transaction>> all() => (database.select(database.transactions)
          ..orderBy([(t) => OrderingTerm.asc(t.dateCreated)]))
        .get();
    Future<String> accountOf(Transaction transaction) async =>
        (await database.getAllWallets())
            .firstWhere((wallet) => wallet.walletPk == transaction.walletFk)
            .name;

    test("each bank account and card gets its account", () async {
      for (var (message, name) in [
        (hdfcDebit("SWIGGY", 240, "635400000001"), "HDFC Bank 1234"),
        (hdfcDebit("SWIGGY", 250, "635400000002"), "HDFC Bank 1234"),
        (
          hdfcDebit("SWIGGY", 260, "635400000003", null, "7777"),
          "HDFC Bank 7777"
        ),
        (
          sms("VM-HDFCBK-S",
              "Spent Rs.270 On HDFC Bank Card 9876 At SWIGGY On 2026-12-20"),
          "HDFC Bank card 9876"
        ),
        (sbiCredit("A FRIEND", 280, "635400000004"), "SBI 5678"),
      ]) expect(await accountOf((await add(message)).transaction), name);
      expect(await database.getAllWallets(), hasLength(5));
    });

    test("an account the user made is used, and may be renamed", () async {
      await database.into(database.wallets).insert(WalletsCompanion.insert(
          walletPk: Value("9"),
          name: "My HDFC",
          currency: Value("inr"),
          order: 1));
      expect(
          (await add(hdfcDebit("SWIGGY", 240, "635400000001")))
              .transaction
              .walletFk,
          "9");
      await database
          .update(database.wallets)
          .write(WalletsCompanion(name: Value("Salary")));
      expect(
          (await add(hdfcDebit("SWIGGY", 250, "635400000002")))
              .transaction
              .walletFk,
          "9");
      // A second account at the same bank is another one
      expect(
          await accountOf((await add(
                  hdfcDebit("SWIGGY", 260, "635400000003", null, "7777")))
              .transaction),
          "HDFC Bank 7777");
    });

    test("both sides of a transfer don't count, in either order", () async {
      for (List<BankMessage> messages in [
        [
          hdfcDebit("DHRI KUMAR", 5000, "635400000001"),
          sbiCredit("DHRI KUMAR", 5000, "635400000001",
              noon.add(Duration(minutes: 1))),
        ],
        [
          sbiCredit("DHRI K", 700, "635400000002"),
          hdfcDebit(
              "dhri@oksbi", 700, "635400000002", noon.add(Duration(hours: 2))),
        ],
      ]) {
        AddedBankTransaction first = await add(messages[0]);
        expect(first.move, isNull);
        AddedBankTransaction second = await add(messages[1]);
        expect(second.move, OwnMove.transfer);
        expect(
            second.otherSide?.transactionPk, first.transaction.transactionPk);
      }
      expect((await all()).map((t) => t.categoryFk).toSet(), {"0"});

      // The name is known now, also without the other bank's message
      expect((await add(hdfcDebit("DHRI KUMAR", 900, "635400000003"))).move,
          OwnMove.transfer);
      expect((await add(hdfcDebit("RAVI", 900, "635400000004"))).move, isNull);
    });

    test("similar payments are not a transfer", () async {
      // Two UPI payments with different numbers
      await add(hdfcDebit("RAVI", 500, "635400000001"));
      expect((await add(sbiCredit("ASHA", 500, "635400000002"))).move, isNull);
      // The same account: the payment came back
      await add(hdfcDebit("RAVI", 600, "635400000003"));
      expect(
          (await add(sms("VM-HDFCBK-S",
                  "Rs 600 credited to your A/c XX1234 from RAVI. Ref 635400000003")))
              .move,
          isNull);
    });

    test("a bill that only the card's message tells about", () async {
      AddedBankTransaction paid = await add(sms("VM-HDFCBK-S",
          "Rs 4515 debited from A/c XX1234 on 20-12-26 to BILLDESK. Ref 635400000001"));
      expect(paid.move, isNull);
      AddedBankTransaction receipt = await add(sms(
          "AX-AXISBK-S",
          "Payment of INR 4515 has been received towards your Axis Bank Credit Card XX6194 on 20-12-26 - Axis Bank",
          noon.add(Duration(hours: 5))));
      expect(receipt.move, OwnMove.cardBill);
      expect((await all()).map((t) => (t.name, t.categoryFk)).toSet(),
          {("Credit card bill", "0")});
      expect(describeAdded(receipt).title, "₹4,515 credit card bill paid");
    });

    test("typing transfer in the notification, and changing it back", () async {
      Transaction first =
          (await add(hdfcDebit("DHRI KUMAR", 900, "635400000001"))).transaction;
      await handleNotificationAction(first.transactionPk, "edit", "transfer");
      expect(isOwnMove((await all()).single), true);
      Transaction second =
          (await add(hdfcDebit("DHRI KUMAR", 800, "635400000002"))).transaction;
      expect(isOwnMove(second), true);

      await handleNotificationAction(second.transactionPk, "edit", "Dining");
      second = await database.getTransactionFromPk(second.transactionPk);
      expect((second.name, second.categoryFk), ("Dhri Kumar", "1"));
      expect((await add(hdfcDebit("DHRI KUMAR", 850, "635400000003"))).move,
          isNull);
    });

    test("earlier payments are corrected after showing it", () async {
      DateTime at(int hour) => DateTime(2026, 12, 21, hour);
      inbox = [
        hdfcDebit("SWIGGY", 240, "635400000001", at(1)),
        hdfcDebit("CRED Club", 4515, "635400000002", at(2)),
        hdfcDebit("DHRI KUMAR", 5000, "635400000003", at(3)),
        sbiCredit("DHRI KUMAR", 5000, "635400000003", at(4)),
        hdfcDebit("CRED Club", 99, "635400000004", at(5)),
      ];
      // As an earlier version added them
      for (BankMessage message in inbox) {
        ParsedBankMessage parsed = parseBankMessage(message)!;
        String pk = parsed.amount.toString();
        await database.into(database.transactions).insert(
            TransactionsCompanion.insert(
                transactionPk: Value("$pk${parsed.isIncome}"),
                name: "x",
                amount: parsed.amount * (parsed.isIncome ? 1 : -1),
                note: "Bank message: ${parsed.payee}\nRef ${parsed.reference}",
                categoryFk: parsed.isIncome ? "4" : "1",
                walletFk: Value("0"),
                income: Value(parsed.isIncome),
                dateCreated: Value(message.date)));
      }
      await sharedPreferences.setString("bankMessagesAutomaticLabels",
          '{"4515.0false":"1||x","5000.0false":"1||x","5000.0true":"4||x"}');

      List<PaymentCorrection> found = await findCorrections();
      expect(found.map((c) => c.accountName).toSet(),
          {"HDFC Bank 1234", "SBI 5678"});
      expect(found.map((c) => (c.parsed.amount, c.move, c.labelledByUser)), [
        (99, OwnMove.cardBill, true),
        (5000, OwnMove.transfer, false),
        (5000, OwnMove.transfer, false),
        (4515, OwnMove.cardBill, false),
        (240, null, true),
      ]);
      expect((await all()).map((t) => t.walletFk).toSet(), {"0"});

      await applyCorrections(found,
          uncounted: {
            for (PaymentCorrection c in found)
              if (c.move != null && !c.labelledByUser) c
          },
          moveToAccounts: true);
      List<Transaction> after = await all();
      expect(after.map((t) => t.categoryFk), ["1", "0", "0", "0", "1"]);
      expect(await Future.wait(after.map(accountOf)), [
        "HDFC Bank 1234",
        "HDFC Bank 1234",
        "HDFC Bank 1234",
        "SBI 5678",
        "HDFC Bank 1234",
      ]);
      expect((await findCorrections()).map((c) => c.parsed.amount), [99]);
    });

    test("the message of a transaction", () async {
      inbox = [
        hdfcDebit("SWIGGY", 240, "635400000001"),
        hdfcDebit(
            "SWIGGY", 240, "635400000002", noon.add(Duration(minutes: 2))),
      ];
      for (BankMessage message in inbox) {
        Transaction added = (await add(message)).transaction;
        expect((await findMessageOf(added))?.body, message.body);
        expect((await findMessageOf(added))?.threadId, 7);
        // Also after the user moved it to another day
        expect(
            (await findMessageOf(added.copyWith(
                    dateCreated: noon.subtract(Duration(days: 40)))))
                ?.body,
            message.body);
      }
      List<Transaction> added = await all();
      inbox = [];
      expect(await findMessageOf(added.first), isNull);
    });
  });
}
