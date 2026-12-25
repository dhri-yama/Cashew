import 'dart:async';
import 'dart:convert';
import 'dart:ui';

import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/bankMessages/bankMessageParser.dart';
import 'package:budget/struct/bankMessages/categoryPredictor.dart';
import 'package:budget/struct/bankMessages/knownShops.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/notificationsGlobal.dart';
import 'package:budget/struct/settings.dart';
import 'package:drift/drift.dart' hide Column;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Adds transactions from the bank's SMS alerts and labels them.
//
// The payee is kept in the transaction's note. The user's own transactions are
// therefore the memory: when a category is changed, the next payment to that
// payee follows it, and backups carry the memory along.

const MethodChannel _channel =
    MethodChannel("com.budget.tracker_app/bankMessages");

const String _notePrefix = "Bank message: ";
const String _seenKey = "bankMessagesSeen";
const String _automaticKey = "bankMessagesAutomaticLabels";
const String _lastScanKey = "bankMessagesLastScan";
const String needsLabelCategoryName = "Needs label";

class AddedBankTransaction {
  const AddedBankTransaction({
    required this.transaction,
    required this.payee,
    required this.category,
    required this.prediction,
  });
  final Transaction transaction;
  final String? payee;
  final TransactionCategory category;

  /// Null if there was nothing to base a category on
  final CategoryPrediction? prediction;
}

// ---- Receiving messages ----

bool get bankMessagesEnabled =>
    getPlatform(ignoreEmulation: true) == PlatformOS.isAndroid &&
    appStateSettings["bankMessages"] == true;

/// Listen for messages while the app is running, and pick up any that were
/// missed since last time.
Future<void> initBankMessages() async {
  if (!bankMessagesEnabled) return;
  _channel.setMethodCallHandler((call) async {
    if (call.method == "onMessages" && bankMessagesEnabled)
      await addFromBankMessages(_decodeMessages(call.arguments));
  });
  await scanMissedBankMessages();
}

/// Returns whether messages can be read
Future<bool> enableBankMessages() async {
  bool granted =
      await _channel.invokeMethod<bool>("requestPermission") ?? false;
  if (!granted) return false;
  await _channel.invokeMethod("setEnabled", true);
  await sharedPreferences.setInt(
      _lastScanKey, DateTime.now().millisecondsSinceEpoch);
  await updateSettings("bankMessages", true, updateGlobalState: false);
  await initBankMessages();
  return true;
}

Future<void> disableBankMessages() async {
  await _channel.invokeMethod("setEnabled", false);
  await updateSettings("bankMessages", false, updateGlobalState: false);
}

Future<void> scanMissedBankMessages() async {
  if (!bankMessagesEnabled) return;
  int now = DateTime.now().millisecondsSinceEpoch;
  int since = sharedPreferences.getInt(_lastScanKey) ?? now;
  try {
    // Overlap a little, messages that were already added are skipped
    await scanBankMessages(
        DateTime.fromMillisecondsSinceEpoch(since - 10 * 60 * 1000));
    await sharedPreferences.setInt(_lastScanKey, now);
  } on PlatformException catch (e) {
    print("Could not read messages: " + e.toString());
  }
}

/// Returns the number of transactions that were added
Future<int> scanBankMessages(DateTime since, {bool notify = true}) async {
  dynamic messages = await _channel.invokeMethod(
      "readInbox", {"since": since.millisecondsSinceEpoch});
  return (await addFromBankMessages(_decodeMessages(messages), notify: notify))
      .length;
}

List<BankMessage> _decodeMessages(dynamic messages) => [
      for (dynamic message in (messages as List))
        BankMessage(
          sender: message["sender"] ?? "",
          body: message["body"] ?? "",
          date: DateTime.fromMillisecondsSinceEpoch(message["date"]),
        )
    ];

/// Started by BankMessageReceiver.kt when a message arrives while the app is
/// closed. Runs without any UI.
@pragma("vm:entry-point")
Future<void> bankMessagesBackgroundMain() async {
  WidgetsFlutterBinding.ensureInitialized();
  DartPluginRegistrant.ensureInitialized();
  try {
    dynamic messages = await _channel.invokeMethod("takePending");
    sharedPreferences = await SharedPreferences.getInstance();
    appStateSettings = await getUserSettings();
    database = await constructDb("db");
    await addFromBankMessages(_decodeMessages(messages));
    await database.close();
  } catch (e) {
    // The message is still in the inbox, it's added when the app is next opened
    print("Error adding from bank message: " + e.toString());
  } finally {
    await _channel.invokeMethod("backgroundDone");
  }
}

// ---- Adding transactions ----

Future<void> _queue = Future.value();

/// Messages are handled one at a time, so the same one can't be added twice
Future<List<AddedBankTransaction>> addFromBankMessages(
  List<BankMessage> messages, {
  bool notify = true,
}) {
  Completer<List<AddedBankTransaction>> completer = Completer();
  _queue = _queue.then((_) async {
    List<AddedBankTransaction> added = [];
    try {
      // May have been changed by the background process
      await sharedPreferences.reload();
      // Oldest first, so later messages learn from earlier ones
      for (BankMessage message in [...messages]
        ..sort((a, b) => a.date.compareTo(b.date))) {
        AddedBankTransaction? result = await _addFromBankMessage(message);
        if (result == null) continue;
        added.add(result);
        if (notify) await _notify(result);
      }
      completer.complete(added);
    } catch (e, stackTrace) {
      completer.completeError(e, stackTrace);
    }
  });
  return completer.future;
}

Future<AddedBankTransaction?> _addFromBankMessage(BankMessage message) async {
  ParsedBankMessage? parsed = parseBankMessage(message);
  if (parsed == null) return null;
  if (_wasSeen(message, parsed)) return null;

  List<TransactionCategory> categories =
      await database.getAllCategories(includeSubCategories: true);
  Map<String, TransactionCategory> categoriesByPk = {
    for (TransactionCategory category in categories)
      category.categoryPk: category
  };
  String? payee = parsed.isCashWithdrawal ? "Cash withdrawal" : parsed.payee;
  KnownShop? shop = payee == null ? null : findKnownShop(payee);

  CategoryPrediction? prediction =
      await _predict(parsed, payee, shop, categories, categoriesByPk);
  TransactionCategory category = categoriesByPk[prediction?.label.categoryPk] ??
      await _fallbackCategory(categories, isIncome: parsed.isIncome);

  String title =
      prediction?.title ?? shop?.name ?? _readablePayee(payee) ?? "Bank payment";
  int? rowId = await database.createOrUpdateTransaction(
    insert: true,
    Transaction(
      transactionPk: "-1",
      name: title,
      amount: parsed.amount * (parsed.isIncome ? 1 : -1),
      note: _notePrefix +
          (payee ?? "unknown payee") +
          (parsed.reference == null ? "" : "\nRef " + parsed.reference!),
      categoryFk: category.categoryPk,
      subCategoryFk: prediction?.label.subCategoryPk,
      walletFk: await _walletFor(parsed.accountEnding),
      dateCreated: parsed.date,
      income: parsed.isIncome,
      paid: true,
      skipPaid: false,
      methodAdded: MethodAdded.appLink,
    ),
  );
  if (rowId == null) return null;
  Transaction transaction = await database.getTransactionFromRowId(rowId);

  await _markSeen(message, parsed);
  await _rememberAutomaticLabel(transaction);
  return AddedBankTransaction(
    transaction: transaction,
    payee: payee,
    category:
        categoriesByPk[prediction?.label.subCategoryPk] ?? category,
    prediction: prediction,
  );
}

Future<CategoryPrediction?> _predict(
  ParsedBankMessage parsed,
  String? payee,
  KnownShop? shop,
  List<TransactionCategory> categories,
  Map<String, TransactionCategory> categoriesByPk,
) async {
  List<LabelledPayment> history = await _loadHistory(categoriesByPk);
  CategoryLabel labelFor(TransactionCategory category) =>
      category.mainCategoryPk == null
          ? CategoryLabel(category.categoryPk)
          : CategoryLabel(category.mainCategoryPk!, category.categoryPk);

  if (payee != null) {
    CategoryPrediction? fromPayee = predictFromPayee(
      payee: payee,
      amount: parsed.amount,
      isIncome: parsed.isIncome,
      date: parsed.date,
      history: history,
    );
    if (fromPayee != null) return fromPayee;

    // Titles the user already uses in the app, such as "Gym"
    String searchIn = " ${payeeKey(payee.split("@").first)} "
        "${(shop?.name ?? "").toLowerCase()} ";
    for (TransactionAssociatedTitle saved
        in await database.getAllAssociatedTitles()) {
      TransactionCategory? category = categoriesByPk[saved.categoryFk];
      String title = payeeKey(saved.title);
      if (category == null ||
          category.income != parsed.isIncome ||
          category.name == needsLabelCategoryName ||
          title.length < 3 ||
          !searchIn.contains(" $title ")) continue;
      return CategoryPrediction(
        label: labelFor(category),
        reason: PredictionReason.savedTitle,
        confidence: 0.8,
        title: saved.title,
      );
    }
  }

  if (shop != null && !parsed.isIncome) {
    List<TransactionCategory> options = categories
        .where((category) =>
            !category.income && category.name != needsLabelCategoryName)
        .toList();
    int? index = findCategoryForShop(
        shop.type, options.map((category) => category.name).toList());
    if (index != null)
      return CategoryPrediction(
        label: labelFor(options[index]),
        reason: PredictionReason.knownShop,
        confidence: 0.8,
        title: shop.name,
      );
  }

  if (parsed.isCashWithdrawal) return null;
  return predictFromHabit(
    amount: parsed.amount,
    isIncome: parsed.isIncome,
    date: parsed.date,
    history: history,
  );
}

Future<List<LabelledPayment>> _loadHistory(
    Map<String, TransactionCategory> categoriesByPk) async {
  List<Transaction> past = await (database.select(database.transactions)
        ..where((t) => t.note.like(_notePrefix + "%"))
        ..orderBy([(t) => OrderingTerm.desc(t.dateCreated)])
        ..limit(2000))
      .get();
  Map<String, dynamic> automatic = _automaticLabels();
  return [
    for (Transaction transaction in past)
      if (categoriesByPk[transaction.categoryFk] != null &&
          categoriesByPk[transaction.categoryFk]!.name !=
              needsLabelCategoryName)
        LabelledPayment(
          payee: _payeeFromNote(transaction.note),
          label:
              CategoryLabel(transaction.categoryFk, transaction.subCategoryFk),
          title: transaction.name,
          amount: transaction.amount.abs(),
          isIncome: transaction.income,
          date: transaction.dateCreated,
          chosenByUser: automatic[transaction.transactionPk] !=
              _labelFingerprint(transaction),
        )
  ];
}

String? _payeeFromNote(String note) {
  String payee = note.split("\n").first.substring(_notePrefix.length).trim();
  return payee == "unknown payee" ? null : payee;
}

String? _readablePayee(String? payee) {
  if (payee == null) return null;
  if (payee.contains("@")) return payee;
  return payee.toLowerCase().capitalizeFirstofEach;
}

Future<TransactionCategory> _fallbackCategory(
    List<TransactionCategory> categories,
    {required bool isIncome}) async {
  if (isIncome) {
    TransactionCategory? income = categories
        .where((category) => category.income && category.mainCategoryPk == null)
        .firstOrNull;
    if (income != null) return income;
  }
  TransactionCategory? existing = categories
      .where((category) => category.name == needsLabelCategoryName)
      .firstOrNull;
  if (existing != null) return existing;
  await database.createOrUpdateCategory(
    insert: true,
    TransactionCategory(
      categoryPk: "-1",
      name: needsLabelCategoryName,
      colour: "0xFF9E9E9E",
      emojiIconName: "❓",
      dateCreated: DateTime.now(),
      dateTimeModified: null,
      order: await database.getAmountOfCategories(),
      income: false,
    ),
  );
  return (await database.getAllCategories())
      .firstWhere((category) => category.name == needsLabelCategoryName);
}

/// An account whose name contains the last digits, otherwise the selected one
Future<String> _walletFor(String? accountEnding) async {
  if (accountEnding != null) {
    for (TransactionWallet wallet in await database.getAllWallets()) {
      if (RegExp(r"(?<!\d)" + accountEnding + r"(?!\d)").hasMatch(wallet.name))
        return wallet.walletPk;
    }
  }
  return appStateSettings["selectedWalletPk"] ?? "0";
}

// ---- Remembering what was added ----

String _seenIdentity(BankMessage message, ParsedBankMessage parsed) =>
    parsed.reference != null
        ? "ref:${parsed.reference}:${parsed.isIncome}"
        : "body:${message.body.replaceAll(RegExp(r"\s+"), " ").trim()}";

bool _wasSeen(BankMessage message, ParsedBankMessage parsed) {
  String identity = _seenIdentity(message, parsed);
  for (String entry in sharedPreferences.getStringList(_seenKey) ?? []) {
    int split = entry.indexOf("|");
    if (entry.substring(split + 1) != identity) continue;
    if (parsed.reference != null) return true;
    // Without a reference, two teas can have the very same text. The time
    // differs slightly between a message as it arrives and in the inbox.
    int time = int.parse(entry.substring(0, split));
    if ((message.date.millisecondsSinceEpoch - time).abs() < 5 * 60 * 1000)
      return true;
  }
  return false;
}

Future<void> _markSeen(BankMessage message, ParsedBankMessage parsed) async {
  List<String> seen = sharedPreferences.getStringList(_seenKey) ?? [];
  await sharedPreferences.setStringList(_seenKey, [
    "${message.date.millisecondsSinceEpoch}|${_seenIdentity(message, parsed)}",
    ...seen.take(1999),
  ]);
}

Map<String, dynamic> _automaticLabels() =>
    json.decode(sharedPreferences.getString(_automaticKey) ?? "{}");

String _labelFingerprint(Transaction transaction) =>
    "${transaction.categoryFk}|${transaction.subCategoryFk ?? ""}|${transaction.name}";

Future<void> _rememberAutomaticLabel(Transaction transaction) async {
  List<MapEntry<String, dynamic>> labels = [
    ..._automaticLabels().entries,
    MapEntry(transaction.transactionPk, _labelFingerprint(transaction)),
  ];
  if (labels.length > 2000) labels = labels.sublist(labels.length - 2000);
  await sharedPreferences.setString(
      _automaticKey, json.encode(Map.fromEntries(labels)));
}

// ---- Notification ----

({String title, String body}) describeAdded(AddedBankTransaction added) {
  Transaction transaction = added.transaction;
  double value = transaction.amount.abs();
  String amount =
      "₹" + value.toStringAsFixed(value == value.roundToDouble() ? 0 : 2);
  String payee = _readablePayee(added.payee) ?? "an unnamed payee";
  String direction = transaction.income ? "from" : "to";
  CategoryPrediction? prediction = added.prediction;

  if (prediction == null && !transaction.income)
    return (
      title: "What was $amount for?",
      body: "Paid to $payee. Tap to pick a category, and Cashew will use it "
          "next time.",
    );

  String label = added.category.name;
  if (transaction.name.toLowerCase() != label.toLowerCase() &&
      transaction.name != _readablePayee(added.payee))
    label = "${transaction.name} ($label)";
  String reason = switch (prediction?.reason) {
    PredictionReason.payeeHistory => "Labelled like your earlier payments.",
    PredictionReason.savedTitle => "Matches a title you use.",
    PredictionReason.knownShop => "Recognised the shop.",
    PredictionReason.habit =>
      "A guess: you often pay about this much for this at this time.",
    null => "",
  };
  return (
    title: "$amount added as $label",
    body: ["$amount $direction $payee.", reason, "Tap to change."]
        .where((part) => part != "")
        .join(" "),
  );
}

Future<void> _notify(AddedBankTransaction added) async {
  ({String title, String body}) text = describeAdded(added);
  try {
    await flutterLocalNotificationsPlugin.show(
      // Kept clear of the ids that reminders and upcoming transactions use
      100000 + added.transaction.transactionPk.hashCode % 1000000000,
      text.title,
      text.body,
      NotificationDetails(
        android: AndroidNotificationDetails(
          "bankMessages",
          "Transactions from bank messages",
          importance: Importance.high,
          priority: Priority.high,
          icon: "notification_icon_android2",
          styleInformation: BigTextStyleInformation(text.body),
        ),
      ),
      payload:
          "openTransaction?transactionPk=" + added.transaction.transactionPk,
    );
  } catch (e) {
    print("Could not notify: " + e.toString());
  }
}
