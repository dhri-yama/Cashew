import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:ui';

import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addWalletPage.dart'
    show initializeBalanceCorrectionCategory;
import 'package:budget/struct/bankMessages/appPaymentParser.dart';
import 'package:budget/struct/bankMessages/bankAccounts.dart';
import 'package:budget/struct/bankMessages/bankMessageParser.dart';
import 'package:budget/struct/bankMessages/categoryPredictor.dart';
import 'package:budget/struct/bankMessages/knownShops.dart';
import 'package:budget/struct/bankMessages/orderMessageParser.dart';
import 'package:budget/struct/bankMessages/rideParser.dart';
import 'package:budget/struct/bankMessages/shopModel.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/languageMap.dart';
import 'package:budget/struct/notificationsGlobal.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/splitwise/splitService.dart';
import 'package:intl/intl.dart' show NumberFormat;
import 'package:drift/drift.dart' hide Column;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/timezone.dart' as tz;

part 'appPayments.dart';
part 'orderQuestions.dart';
part 'ownMoney.dart';
part 'rides.dart';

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
const String _notificationIcon = "notification_icon_android2";
const String _appPortName = "bankMessagesApp";
const String _categoryAction = "category:";
const String _editAction = "edit";
const String _paybackAction = "payback:";
const String _noPaybackAction = "noPayback";
const String splitAction = "split";
const String _rupees = "inr";
const String needsLabelCategoryName = "Needs label";

class AddedBankTransaction {
  const AddedBankTransaction({
    required this.transaction,
    required this.payee,
    required this.category,
    required this.prediction,
    this.move,
    this.otherSide,
    this.split,
    this.possiblePayback,
  });
  final Transaction transaction;
  final String? payee;
  final TransactionCategory category;

  /// Null if there was nothing to base a category on
  final CategoryPrediction? prediction;

  /// Set if the money stays with the user
  final OwnMove? move;

  /// The payment that was added before for the same move
  final Transaction? otherSide;

  /// Set if it belongs to an expense or payback with friends
  final Split? split;

  /// Set if the user has to say whether it is a payback
  final PaybackGuess? possiblePayback;
}

// ---- Receiving messages ----

bool get bankMessagesEnabled =>
    getPlatform(ignoreEmulation: true) == PlatformOS.isAndroid &&
    appStateSettings["bankMessages"] == true;

/// Listen for messages while the app is running, and pick up any that were
/// missed since last time.
Future<void> initBankMessages() async {
  if (!bankMessagesEnabled) return;
  await turnOffIfNotActive();
  if (!bankMessagesEnabled) return;
  _channel.setMethodCallHandler((call) async {
    if (call.method == "onMessages" && bankMessagesEnabled)
      await addFromBankMessages(_decodeMessages(call.arguments));
    if (call.method == "syncSplitwise") await syncSplitwise();
  });
  _listenForNotificationActions();
  await correctAccountCurrency();
  await addRefundCategoryOnce();
  await labelUnlabelled();
  await scanMissedBankMessages();
}

/// A restored backup brings the settings along, but not the permissions or what
/// Android was told. Otherwise the switches would be on while nothing happens.
Future<void> turnOffIfNotActive() async {
  Map active = await _channel.invokeMethod<Map>("activeFeatures") ?? {};
  if (active["messages"] != true)
    await updateSettings("bankMessages", false, updateGlobalState: false);
  if (active["location"] != true &&
      appStateSettings["bankMessagesLocation"] == true)
    await updateSettings("bankMessagesLocation", false,
        updateGlobalState: false);
}

Future<bool> requestBankMessagesPermission() async =>
    await _channel.invokeMethod<bool>("requestPermission") ?? false;

/// Returns whether messages can be read
Future<bool> enableBankMessages() async {
  if (!await requestBankMessagesPermission()) return false;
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

/// For removing all data. What is kept outside the database and the settings has
/// to go too, and Android must not hand over any more messages.
Future<void> stopAndForgetBankMessages() async {
  if (getPlatform(ignoreEmulation: true) == PlatformOS.isAndroid) {
    await disableBankMessages();
    await disablePaymentPlaces();
    await setReadNotifications(false);
  }
  // Whatever is being added right now finishes first
  await _queue;
  try {
    await forgetPlaces();
  } catch (e) {
    print("Could not remove places: " + e.toString());
  }
  try {
    // They could otherwise still change labels from the notification
    await flutterLocalNotificationsPlugin.cancelAll();
  } catch (e) {
    print("Could not remove notifications: " + e.toString());
  }
}

/// "always", "whileOpen" or "none". Only "always" works while the app is closed.
Future<String> getLocationAccess() async =>
    await _channel.invokeMethod<String>("locationAccess") ?? "none";

/// Returns the access that Android gave
Future<String> enablePaymentPlaces() async {
  String access =
      await _channel.invokeMethod<String>("requestLocation") ?? "none";
  if (access == "none") return access;
  await _channel.invokeMethod("setUseLocation", true);
  await updateSettings("bankMessagesLocation", true, updateGlobalState: false);
  return access;
}

Future<void> disablePaymentPlaces() async {
  await _channel.invokeMethod("setUseLocation", false);
  await updateSettings("bankMessagesLocation", false, updateGlobalState: false);
}

/// Without this, Android may refuse to look up the location in the background
Future<bool> isBatteryUnrestricted() async =>
    await _channel.invokeMethod<bool>("isBatteryUnrestricted") ?? true;

Future<void> requestBatteryUnrestricted() =>
    _channel.invokeMethod("requestBatteryUnrestricted");

Future<void> scanMissedBankMessages() async {
  if (!bankMessagesEnabled) return;
  int now = DateTime.now().millisecondsSinceEpoch;
  // Overlap a little, messages that were already added are skipped
  DateTime since = DateTime.fromMillisecondsSinceEpoch(
          sharedPreferences.getInt(_lastScanKey) ?? now)
      .subtract(Duration(minutes: 10));
  // Android 17 can hide messages with a one-time password for three hours
  DateTime hidden = DateTime.now().subtract(Duration(hours: 4));
  try {
    await addFromBankMessages([
      for (BankMessage message
          in await _readInbox(since.isBefore(hidden) ? since : hidden))
        if (!message.date.isBefore(since) ||
            parsePaymentAttempt(message) != null)
          message
    ]);
    await sharedPreferences.setInt(_lastScanKey, now);
  } on PlatformException catch (e) {
    print("Could not read messages: " + e.toString());
  }
}

/// Oldest first. [until] itself is not included.
Future<List<BankMessage>> _readInbox(DateTime since,
        {DateTime? until, String? containing}) async =>
    _decodeMessages(await _channel.invokeMethod("readInbox", {
      "since": since.millisecondsSinceEpoch,
      if (until != null) "until": until.millisecondsSinceEpoch,
      if (containing != null) "containing": containing,
    }));

enum FoundPaymentStatus {
  isNew,
  added,

  /// The user entered something for the same amount around the same day
  maybeEntered,
}

typedef FoundPayment = ({
  BankMessage message,
  ParsedBankMessage parsed,
  FoundPaymentStatus status,
});

/// The payments in messages from the first up to and including the last day,
/// newest first. Nothing is added yet.
Future<List<FoundPayment>> findPaymentsBetween(
    DateTime firstDay, DateTime lastDay) async {
  DateTime start = DateTime(firstDay.year, firstDay.month, firstDay.day);
  DateTime end = DateTime(lastDay.year, lastDay.month, lastDay.day + 1);
  List<BankMessage> messages = await _readInbox(start, until: end);

  await sharedPreferences.reload();
  List<Transaction> existing = await (database.select(database.transactions)
        ..where((t) => t.dateCreated.isBetweenValues(
            start.subtract(Duration(days: 2)), end.add(Duration(days: 2)))))
      .get();
  Set<String> addedReferences = {};
  List<Transaction> addedWithoutReference = [];
  List<Transaction> entered = [];
  for (Transaction transaction in existing) {
    if (!transaction.note.startsWith(_notePrefix))
      entered.add(transaction);
    else if (RegExp(r"\nRef (\S+)").firstMatch(transaction.note)
        case Match match)
      addedReferences.add("${match.group(1)}:${transaction.income}");
    else
      addedWithoutReference.add(transaction);
  }

  List<FoundPayment> found = [];
  Set<String> inRange = {};
  for (BankMessage message in messages) {
    ParsedBankMessage? parsed = parseBankMessage(message);
    if (parsed == null) continue;
    String reference = "${parsed.reference}:${parsed.isIncome}";
    // Some banks send two messages about one payment
    if (parsed.reference != null && !inRange.add(reference)) continue;

    FoundPaymentStatus status = FoundPaymentStatus.isNew;
    // The notes also tell after a backup was restored on another phone
    bool wasAdded = _wasSeen(message, parsed) ||
        addedReferences.contains(reference) ||
        parsed.reference == null &&
            addedWithoutReference.any((transaction) =>
                transaction.income == parsed.isIncome &&
                (paidAmount(transaction) - parsed.amount).abs() < 0.005 &&
                transaction.dateCreated.difference(parsed.date).abs() <
                    Duration(minutes: 5));
    if (wasAdded) {
      status = FoundPaymentStatus.added;
    } else {
      int match = entered.indexWhere((transaction) =>
          transaction.income == parsed.isIncome &&
          (paidAmount(transaction) - parsed.amount).abs() < 0.005 &&
          transaction.dateCreated.difference(parsed.date).abs() <
              Duration(hours: 36));
      if (match != -1) {
        status = FoundPaymentStatus.maybeEntered;
        // One entry can only stand for one payment
        entered.removeAt(match);
      }
    }
    found.add((message: message, parsed: parsed, status: status));
  }
  return found.reversed.toList();
}

/// How recent messages would be read, newest first, without adding anything.
/// Messages that mention an amount but were skipped have no result.
Future<List<(BankMessage, ParsedBankMessage?)>> previewBankMessages(
    DateTime since) async {
  return [
    for (BankMessage message in [
      ...await _readInbox(since),
      ..._recentAppNotifications(),
      // Shows whether rides are recognised
      for (dynamic notice in await _rideNotifications())
        BankMessage(
          sender: "app:" + notice["app"],
          body: notice["body"],
          date: DateTime.fromMillisecondsSinceEpoch(notice["first"]),
        ),
    ]..sort((a, b) => b.date.compareTo(a.date)))
      if (rideAppOf(message) == null && parseBankMessage(message) != null)
        (message, parseBankMessage(message))
      else if (isFromApp(message) ||
          isKnownBank(message.sender) && mentionsAmount(message.body) ||
          parseRideMessage(message) != null)
        (message, null)
  ];
}

List<BankMessage> _decodeMessages(dynamic messages) => [
      for (dynamic message in (messages as List))
        BankMessage(
          sender: message["sender"] ?? "",
          body: message["body"] ?? "",
          date: DateTime.fromMillisecondsSinceEpoch(message["date"]),
          threadId: message["thread"],
        )
    ];

/// Started by BankMessageJob in BankMessages.kt when a message arrives while the
/// app is closed. Runs without any UI.
@pragma("vm:entry-point")
Future<void> bankMessagesBackgroundMain() async {
  WidgetsFlutterBinding.ensureInitialized();
  DartPluginRegistrant.ensureInitialized();
  bool success = false;
  try {
    dynamic messages = await _channel.invokeMethod("takePending");
    await _withoutApp(() async {
      // Keeps the notification buttons working after an app update
      await flutterLocalNotificationsPlugin.initialize(
        InitializationSettings(
            android: AndroidInitializationSettings(_notificationIcon)),
        onDidReceiveBackgroundNotificationResponse: onBackgroundNotification,
      );
      if (messages is List && messages.isNotEmpty)
        await addFromBankMessages(_decodeMessages(messages));
      if (await _channel.invokeMethod("shouldSyncSplitwise") == true)
        await syncSplitwise();
    });
    success = true;
  } catch (e) {
    print("Error adding from bank message: " + e.toString());
  } finally {
    // Android tries again later if it failed
    await _channel.invokeMethod("backgroundDone", success);
  }
}

/// Loads what is needed to change transactions while the app isn't running
Future<void> _withoutApp(Future<void> Function() action) async {
  sharedPreferences = await SharedPreferences.getInstance();
  await sharedPreferences.reload();
  appStateSettings = await getUserSettings();
  database = await constructDb("db");
  try {
    await action();
  } finally {
    await database.close();
  }
}

// ---- Adding transactions ----

Future<void> _queue = Future.value();

/// Messages are handled one at a time, so the same one can't be added twice,
/// unless the user asked for it with [evenIfAdded].
Future<List<AddedBankTransaction>> addFromBankMessages(
  List<BankMessage> messages, {
  bool notify = true,
  bool evenIfAdded = false,
}) {
  return inMessageQueue(() async {
    List<AddedBankTransaction> added = [];
    // May have been changed by the background process
    await sharedPreferences.reload();
    // Oldest first, so later messages learn from earlier ones
    for (BankMessage message in [...messages]
      ..sort((a, b) => a.date.compareTo(b.date))) {
      if (isFromApp(message)) await _rememberAppNotification(message);
      AddedBankTransaction? result =
          await _addFromBankMessage(message, evenIfAdded: evenIfAdded);
      if (result == null) {
        // An older period being added shouldn't ask anything
        if (notify && parseBankMessage(message) == null) {
          await _rememberRide(message);
          await _considerOrder(message);
        }
        continue;
      }
      added.add(result);
      if (notify) await _notify(result);
    }
    return added;
  });
}

/// Runs when no message is being handled, and holds back new ones until then
Future<T> inMessageQueue<T>(Future<T> Function() action) {
  Completer<T> completer = Completer();
  _queue = _queue.then((_) async {
    try {
      completer.complete(await action());
    } catch (e, stackTrace) {
      completer.completeError(e, stackTrace);
    }
  });
  return completer.future;
}

Future<AddedBankTransaction?> _addFromBankMessage(BankMessage message,
    {required bool evenIfAdded}) async {
  ParsedBankMessage? parsed = parseBankMessage(message);
  if (parsed == null) return null;
  if (!evenIfAdded && _wasSeen(message, parsed)) return null;

  List<TransactionCategory> categories =
      await database.getAllCategories(includeSubCategories: true);
  Map<String, TransactionCategory> categoriesByPk = {
    for (TransactionCategory category in categories)
      category.categoryPk: category
  };
  String? payee = parsed.isCashWithdrawal
      ? "Cash withdrawal"
      : parsed.payee ??
          // Wallets don't always say who was paid, but the shop just wrote
          (isFromApp(message) ? _shopOfRecentOrder(parsed) : null);
  KnownShop? shop = payee == null ? null : findKnownShop(payee);
  String note = _notePrefix +
      (payee ?? "unknown payee") +
      (parsed.reference == null ? "" : "\nRef " + parsed.reference!) +
      (parsed.account == null ? "" : _accountLine + parsed.account!.name);
  if (isFromApp(message)) note += _appNote;
  // Shops send money to a card too, to give it back
  OwnMove? move = parsed.isIncome && shop?.name != null ? null : parsed.ownMove;
  Transaction? otherSide;
  if (move == null) {
    otherSide = await _findOtherSide(parsed, payee);
    if (otherSide != null ||
        payee != null &&
            !parsed.isRefund &&
            _isOwnPayee(payee, await _loadHistory(categoriesByPk)))
      move = OwnMove.transfer;
  } else if (move == OwnMove.cardBill && parsed.isIncome) {
    otherSide = await _findBillPayment(parsed);
  }
  if (move != null)
    return await _addOwnMove(message, parsed, payee, note, move, otherSide);

  if (await _mergeWithOtherSource(message, parsed, payee, note) ||
      await _findAddedFromOrder(parsed, payee, note) != null) {
    await _markSeen(message, parsed);
    return null;
  }

  // A brand is recognised by its name, and is often paid online from anywhere
  Place? place = parsed.isIncome || shop?.name != null
      ? null
      : await _findPlace(message.date);

  Ride? ride = parsed.isIncome || parsed.isCashWithdrawal || shop != null
      ? null
      : await _findRideFor(
          amount: parsed.amount, date: parsed.date, account: parsed.account);
  if (ride?.isCertain == false) ride = null;
  bool isAfterTrip = !parsed.isIncome &&
      !parsed.isCashWithdrawal &&
      shop == null &&
      payee != null &&
      ride == null &&
      await _isAfterTrip(
          amount: parsed.amount,
          date: parsed.date,
          account: parsed.account,
          place: place);

  CategoryPrediction? prediction = await _predict(
      parsed, payee, shop, place, categories, categoriesByPk,
      ride: ride, isAfterTrip: isAfterTrip);
  if (prediction?.reason == PredictionReason.ride)
    note += _rideLine + (ride?.service ?? "after moving");
  TransactionCategory category = categoriesByPk[prediction?.label.categoryPk] ??
      await _fallbackCategory(categories, isIncome: parsed.isIncome);

  String title = prediction?.title ??
      shop?.name ??
      _readablePayee(payee) ??
      "Bank payment";
  int? rowId = await database.createOrUpdateTransaction(
    insert: true,
    Transaction(
      transactionPk: "-1",
      name: title,
      amount: parsed.amount * (parsed.isIncome ? 1 : -1),
      note: note,
      categoryFk: category.categoryPk,
      subCategoryFk: prediction?.label.subCategoryPk,
      walletFk: await _accountFor(parsed),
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
  if (place != null) await _rememberPlace(transaction, place);
  await _settleOrderWith(transaction);

  Split? split = await linkExpectedPayment(transaction);
  PaybackGuess? payback = split != null || shop?.name != null
      ? null
      : await guessPayback(parsed, payee);
  if (payback?.isCertain == true)
    split = await linkPayback(transaction, payback!.friendId);
  if (split != null)
    transaction =
        await database.getTransactionFromPk(transaction.transactionPk);
  return AddedBankTransaction(
    transaction: transaction,
    payee: payee,
    split: split,
    possiblePayback: split == null ? payback : null,
    category: categoriesByPk[prediction?.label.subCategoryPk] ?? category,
    prediction: prediction,
  );
}

Future<AddedBankTransaction?> _addOwnMove(
  BankMessage message,
  ParsedBankMessage parsed,
  String? payee,
  String note,
  OwnMove move,
  Transaction? otherSide,
) async {
  TransactionCategory category = await initializeBalanceCorrectionCategory();
  int? rowId = await database.createOrUpdateTransaction(
    insert: true,
    Transaction(
      transactionPk: "-1",
      name: _titleOf(move),
      amount: parsed.amount * (parsed.isIncome ? 1 : -1),
      note: note,
      categoryFk: category.categoryPk,
      walletFk: await _accountFor(parsed),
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
  await _settleOrderWith(transaction);

  if (otherSide != null) {
    // Only what the bank's number proves, not what merely fits
    if (move == OwnMove.transfer &&
        parsed.reference != null &&
        parsed.reference == _referenceIn(otherSide.note)) {
      await _rememberOwnPayee(payee);
      await _rememberOwnPayee(_payeeFromNote(otherSide.note));
    }
    // A label that the user chose stays
    if (!isOwnMove(otherSide) && _hasAutomaticLabel(otherSide))
      otherSide = await _markAsOwnMove(otherSide, move);
  }
  return AddedBankTransaction(
    transaction: transaction,
    payee: payee,
    category: category,
    prediction: null,
    move: move,
    otherSide: otherSide,
  );
}

/// Payments that nobody labelled yet may be recognised by a newer version, or
/// from what the user labelled since
Future<void> labelUnlabelled() async {
  List<TransactionCategory> categories =
      await database.getAllCategories(includeSubCategories: true);
  TransactionCategory? unlabelled = categories
      .where((category) => category.name == needsLabelCategoryName)
      .firstOrNull;
  if (unlabelled == null) return;
  Map<String, TransactionCategory> categoriesByPk = {
    for (TransactionCategory category in categories)
      category.categoryPk: category
  };
  List<Transaction> waiting = await (database.select(database.transactions)
        ..where((t) =>
            t.categoryFk.equals(unlabelled.categoryPk) &
            t.note.like(_notePrefix + "%")))
      .get();
  for (Transaction transaction in waiting) {
    String? payee = _payeeFromNote(transaction.note);
    if (payee == null) continue;
    KnownShop? shop = findKnownShop(payee);
    CategoryPrediction? prediction = await _predict(
      ParsedBankMessage(
        amount: transaction.amount.abs(),
        isIncome: transaction.income,
        payee: payee,
        reference: null,
        accountEnding: null,
        date: transaction.dateCreated,
      ),
      payee,
      shop,
      null,
      categories,
      categoriesByPk,
    );
    // The time and amount alone were not enough before either
    if (prediction == null ||
        prediction.reason == PredictionReason.habit ||
        prediction.reason == PredictionReason.place) continue;
    bool hasOwnTitle = _automaticLabels()[transaction.transactionPk] !=
        _labelFingerprint(transaction);
    Transaction labelled = transaction.copyWith(
      name: hasOwnTitle ? null : prediction.title ?? _readablePayee(payee),
      categoryFk: prediction.label.categoryPk,
      subCategoryFk: Value(prediction.label.subCategoryPk),
    );
    await database.createOrUpdateTransaction(labelled);
    await _rememberAutomaticLabel(labelled);
  }
}

/// So that a refund can also be entered by hand. Not added again if the user
/// deletes it, unless a refund arrives.
Future<void> addRefundCategoryOnce() async {
  const String key = "bankMessagesRefundCategoryAdded";
  if (sharedPreferences.getBool(key) == true) return;
  await _refundCategory(await database.getAllCategories());
  await sharedPreferences.setBool(key, true);
}

Future<TransactionCategory> _refundCategory(
        List<TransactionCategory> categories) async =>
    categories
        .where((category) =>
            category.income && category.name.toLowerCase().contains("refund"))
        .firstOrNull ??
    await _createCategory("Refund", emoji: "↩️", income: true);

/// Banks don't always say so, but shops only send money to give it back
bool _isRefund(ParsedBankMessage parsed, KnownShop? shop) =>
    parsed.isRefund ||
    parsed.isIncome &&
        shop?.name != null &&
        shop!.type != ShopType.investments &&
        shop.type != ShopType.bills &&
        shop.type != ShopType.cash;

Future<CategoryPrediction?> _predict(
  ParsedBankMessage parsed,
  String? payee,
  KnownShop? shop,
  Place? place,
  List<TransactionCategory> categories,
  Map<String, TransactionCategory> categoriesByPk, {
  Ride? ride,
  bool isAfterTrip = false,
}) async {
  List<LabelledPayment> history = await _loadHistory(categoriesByPk);
  CategoryLabel labelFor(TransactionCategory category) =>
      category.mainCategoryPk == null
          ? CategoryLabel(category.categoryPk)
          : CategoryLabel(category.mainCategoryPk!, category.categoryPk);

  if (_isRefund(parsed, shop)) {
    TransactionCategory category = await _refundCategory(categories);
    categoriesByPk[category.categoryPk] = category;
    String? from = shop?.name ?? _readablePayee(payee);
    // The user may want refunds from this shop somewhere else
    CategoryPrediction? chosen = payee == null
        ? null
        : predictFromPayee(
            payee: payee,
            amount: parsed.amount,
            isIncome: true,
            date: parsed.date,
            history: history.where((past) => past.chosenByUser).toList(),
          );
    return chosen ??
        CategoryPrediction(
          label: labelFor(category),
          reason: PredictionReason.refund,
          confidence: 0.9,
          title: from == null ? "Refund" : "$from refund",
        );
  }

  if (payee != null) {
    CategoryPrediction? fromPayee = predictFromPayee(
      payee: payee,
      amount: parsed.amount,
      isIncome: parsed.isIncome,
      date: parsed.date,
      history: history,
      place: place,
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

  Future<TransactionCategory> categoryFor(ShopType type) async {
    TransactionCategory category = await _categoryForType(type, categories);
    return categoriesByPk[category.categoryPk] = category;
  }

  // Banks write the same for a purchase at Amazon and for money added to the
  // Amazon Pay wallet, which may have been spent on groceries. So ask.
  if (payee != null &&
      !parsed.isIncome &&
      lettersOf(payee).replaceAll(" ", "").contains("amazonpay")) return null;

  if (shop != null && !parsed.isIncome) {
    return CategoryPrediction(
      label: labelFor(await categoryFor(shop.type)),
      reason: PredictionReason.knownShop,
      confidence: 0.8,
      title: shop.name,
    );
  }

  Future<CategoryPrediction> forRide() async => CategoryPrediction(
        label: labelFor(await categoryFor(ShopType.transit)),
        reason: PredictionReason.ride,
        confidence: 0.8,
        title: "${ride?.service ?? "Cab"} ride",
      );
  // Otherwise it can also be a shop on the way, if its name says so
  if (ride?.fare != null) return await forRide();

  if (payee != null && shop == null && !parsed.isIncome) {
    if (await _guessFromName(payee) case (ShopType type, double confidence))
      return CategoryPrediction(
        label: labelFor(await categoryFor(type)),
        reason: PredictionReason.shopName,
        confidence: confidence,
      );
  }

  if (ride != null) return await forRide();

  return predictFromPlace(
        amount: parsed.amount,
        isIncome: parsed.isIncome,
        date: parsed.date,
        history: history,
        place: place,
      ) ??
      (isAfterTrip ? await forRide() : null) ??
      predictFromHabit(
        amount: parsed.amount,
        isIncome: parsed.isIncome,
        date: parsed.date,
        history: history,
        place: place,
      );
}

Future<(ShopType, double)?> _guessFromName(String payee) async {
  try {
    return (await ShopModel.load()).guess(cleanPayee(payee));
  } catch (e) {
    print("Could not use the shop model: " + e.toString());
    return null;
  }
}

// What Splitwise calls its categories
const Map<ShopType, String> _splitwiseCategories = {
  ShopType.dining: r"dining|restaurant|liquor|food and drink",
  ShopType.groceries: r"grocer|household supplies|cleaning",
  ShopType.entertainment: r"games|movies|music|sports|entertainment",
  ShopType.bills:
      r"rent|mortgage|electricity|heat|gas$|water|trash|tv/phone|internet|utilities|services|maintenance",
  ShopType.transit: r"taxi|bus/train|car|parking|gas/fuel|bicycle",
  ShopType.travel: r"hotel|plane|transportation",
  ShopType.shopping: r"clothing|electronics|furniture|gifts",
  ShopType.health: r"medical",
  ShopType.education: r"education",
};

/// The category for an expense that a friend paid, from its description
Future<TransactionCategory> guessCategory(
  String description, {
  required double amount,
  required DateTime date,
  String? splitwiseCategory,
}) async {
  List<TransactionCategory> categories =
      await database.getAllCategories(includeSubCategories: true);
  Map<String, TransactionCategory> categoriesByPk = {
    for (TransactionCategory category in categories)
      category.categoryPk: category
  };
  CategoryPrediction? prediction = await _predict(
    ParsedBankMessage(
      amount: amount,
      isIncome: false,
      payee: description,
      reference: null,
      accountEnding: null,
      date: date,
    ),
    description,
    findKnownShop(description),
    null,
    categories,
    categoriesByPk,
  );
  TransactionCategory? guess = categoriesByPk[
      prediction?.label.subCategoryPk ?? prediction?.label.categoryPk];
  bool isKnown = [
    PredictionReason.payeeHistory,
    PredictionReason.savedTitle,
    PredictionReason.knownShop
  ].contains(prediction?.reason);
  if (guess != null && isKnown) return guess;
  for (MapEntry<ShopType, String> entry in _splitwiseCategories.entries) {
    if (splitwiseCategory == null ||
        !RegExp(r"\b(?:" + entry.value + ")", caseSensitive: false)
            .hasMatch(splitwiseCategory)) continue;
    return await _categoryForType(entry.key, categories);
  }
  // Habits are about the user's own payments
  if (guess != null && prediction!.reason == PredictionReason.shopName)
    return guess;
  return await _fallbackCategory(categories, isIncome: false);
}

Future<TransactionCategory> fallbackCategory({required bool isIncome}) async =>
    await _fallbackCategory(
        await database.getAllCategories(includeSubCategories: true),
        isIncome: isIncome);

/// The app starts without a category for health, for example. Created when
/// needed, because a habit would be a worse guess than what the shop sells.
Future<TransactionCategory> _categoryForType(
    ShopType type, List<TransactionCategory> categories) async {
  List<TransactionCategory> options = categories
      .where((category) =>
          !category.income && category.name != needsLabelCategoryName)
      .toList();
  int? index = findCategoryForShop(
      type, options.map((category) => category.name).toList());
  if (index != null) return options[index];
  var (name, emoji) = categoryForNewType[type]!;
  return await _createCategory(name, emoji: emoji, income: false);
}

Future<List<LabelledPayment>> _loadHistory(
    Map<String, TransactionCategory> categoriesByPk) async {
  List<Transaction> past = await (database.select(database.transactions)
        ..where((t) => t.note.like(_notePrefix + "%"))
        ..orderBy([(t) => OrderingTerm.desc(t.dateCreated)])
        ..limit(2000))
      .get();
  Map<String, dynamic> automatic = _automaticLabels();
  Map<String, dynamic> places = await _loadPlaces();
  return [
    for (Transaction transaction in past)
      if (categoriesByPk[transaction.categoryFk] != null &&
          !isOwnMove(transaction) &&
          // The next ride has another driver
          !_isForRide(transaction) &&
          categoriesByPk[transaction.categoryFk]!.name !=
              needsLabelCategoryName)
        LabelledPayment(
          payee: _payeeFromNote(transaction.note),
          label:
              CategoryLabel(transaction.categoryFk, transaction.subCategoryFk),
          title: transaction.name,
          amount: paidAmount(transaction),
          isIncome: transaction.income,
          date: transaction.dateCreated,
          chosenByUser: automatic[transaction.transactionPk] !=
              _labelFingerprint(transaction),
          place: _decodePlace(places[transaction.transactionPk]),
        )
  ];
}

String? _payeeFromNote(String note) {
  String payee = note.split("\n").first;
  if (!payee.startsWith(_notePrefix)) return null;
  payee = payee.substring(_notePrefix.length).trim();
  return payee == "unknown payee" ? null : payee;
}

/// Who a transaction from a message was to or from, as the bank wrote it
String? payeeOf(Transaction transaction) => _payeeFromNote(transaction.note);
String? nameOfPayee(Transaction transaction) =>
    _readablePayee(payeeOf(transaction));

// ---- Payments that are shared with friends ----

final RegExp _paidInFull =
    RegExp(r"\n?^Paid in full: ([\d.]+)$", multiLine: true);

/// What left the bank or arrived there. The transaction's own amount can be
/// just the user's share of it, then the note has the rest.
double paidAmount(Transaction transaction) =>
    double.tryParse(_paidInFull.firstMatch(transaction.note)?.group(1) ?? "") ??
    transaction.amount.abs();

bool isSplitPayment(Transaction transaction) =>
    _paidInFull.hasMatch(transaction.note);

/// The note of a payment that is shared, or not any more if [amount] is null
String withPaidAmount(String note, double? amount) {
  String without = note.replaceFirst(_paidInFull, "");
  if (amount == null) return without;
  return (without == "" ? "" : without + "\n") +
      "Paid in full: ${amount.toStringAsFixed(2)}";
}

String? _readablePayee(String? payee) {
  if (payee == null) return null;
  if (payee.contains("@")) return payee;
  return cleanPayee(payee).toLowerCase().capitalizeFirstofEach;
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

/// The selected account, if it is in rupees
Future<String> _selectedRupeeAccount() async {
  List<TransactionWallet> rupees = await _rupeeWallets();
  String? selected = appStateSettings["selectedWalletPk"];
  return (rupees.where((wallet) => wallet.walletPk == selected).firstOrNull ??
          rupees.first)
      .walletPk;
}

Future<List<TransactionWallet>> _rupeeWallets() async {
  Future<List<TransactionWallet>> find() async =>
      (await database.getAllWallets())
          .where((wallet) => wallet.currency == _rupees)
          .toList();
  await correctAccountCurrency(evenIfEmpty: true);
  List<TransactionWallet> rupees = await find();
  if (rupees.isNotEmpty) return rupees;
  // The selected account is really used in another currency
  await database.createOrUpdateWallet(
    insert: true,
    TransactionWallet(
      walletPk: "-1",
      name: "Bank (rupees)",
      dateCreated: DateTime.now(),
      order: (await database.getAllWallets()).length,
      currency: _rupees,
      dateTimeModified: null,
      decimals: 2,
    ),
  );
  return await find();
}

/// Messages are only read if the amount is in rupees, but the app gives the
/// first account the currency of the phone's region, often dollars. If there
/// is no account in rupees and the selected one only has payments from bank
/// messages, it is changed to rupees. The amounts stay as they are.
Future<void> correctAccountCurrency({bool evenIfEmpty = false}) async {
  List<TransactionWallet> wallets = await database.getAllWallets();
  if (wallets.any((wallet) => wallet.currency == _rupees)) return;
  TransactionWallet? selected = wallets
      .where((wallet) =>
          wallet.walletPk == (appStateSettings["selectedWalletPk"] ?? "0"))
      .firstOrNull;
  if (selected == null) return;
  List<Transaction> inAccount = await (database.select(database.transactions)
        ..where((t) => t.walletFk.equals(selected.walletPk)))
      .get();
  if (inAccount.isEmpty && !evenIfEmpty) return;
  if (inAccount.any((t) => !t.note.startsWith(_notePrefix))) return;
  await database
      .createOrUpdateWallet(selected.copyWith(currency: Value(_rupees)));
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
    ...seen.take(4999),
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

// ---- Where payments were made ----

/// Kept in a file of its own, which backup_rules.xml and
/// data_extraction_rules.xml leave out of Android's backups. It is not part of
/// the app's database, so exports and Drive backups don't have it either.
Future<File> _placesFile() async =>
    File((await getApplicationSupportDirectory()).path +
        "/bank_message_places.json");

Future<Map<String, dynamic>> _loadPlaces() async {
  try {
    File file = await _placesFile();
    if (await file.exists()) return json.decode(await file.readAsString());
  } catch (e) {
    print("Could not read places: " + e.toString());
  }
  return {};
}

Future<void> _rememberPlace(Transaction transaction, Place place) async {
  try {
    List<MapEntry<String, dynamic>> places = [
      ...(await _loadPlaces()).entries,
      MapEntry(transaction.transactionPk, [place.latitude, place.longitude]),
    ];
    if (places.length > 2000) places = places.sublist(places.length - 2000);
    // Replaced in one step, so that an interruption can't leave half a file
    File file = await _placesFile();
    File next = File(file.path + ".new");
    await next.writeAsString(json.encode(Map.fromEntries(places)), flush: true);
    await next.rename(file.path);
  } catch (e) {
    print("Could not save place: " + e.toString());
  }
}

Future<void> forgetPlaces() async {
  if (getPlatform(ignoreEmulation: true) == PlatformOS.isAndroid)
    await _channel.invokeMethod("forgetLocations");
  File file = await _placesFile();
  if (await file.exists()) await file.delete();
}

Place? _decodePlace(dynamic place) => place is List && place.length == 2
    ? Place((place[0] as num).toDouble(), (place[1] as num).toDouble())
    : null;

/// Where the phone is, if the message came just now. For older messages the
/// user may have moved on.
Future<Place?> _findPlace(DateTime messageDate) async {
  if (appStateSettings["bankMessagesLocation"] != true) return null;
  if (DateTime.now().difference(messageDate).abs() > Duration(minutes: 3))
    return null;
  try {
    dynamic found = await _channel
        .invokeMethod("findPlace")
        .timeout(Duration(seconds: 20), onTimeout: () => null);
    return found == null ? null : Place(found["latitude"], found["longitude"]);
  } catch (e) {
    print("Could not find place: " + e.toString());
    return null;
  }
}

// ---- Notification ----

String formatRupees(double value) => _formatRupees(value);

// Grouped like on the app's other pages
String _formatRupees(double value) =>
    "₹" +
    NumberFormat(value == value.roundToDouble() ? "#,##0" : "#,##0.00", "en")
        .format(value);

/// Null if there is nothing to say about a message that no payment was read from
String? describeSkippedMessage(BankMessage message) {
  RideNotice? ride = isFromApp(message)
      ? parseRideNotification(
          app: message.sender.substring("app:".length),
          body: message.body,
          isOngoing: false,
          isGone: false,
          first: message.date,
          last: message.date,
        )
      : parseRideMessage(message);
  if (ride != null)
    return "${ride.service} ride"
        "${ride.fare == null ? "" : ", ${_formatRupees(ride.fare!)}"}";
  PaymentAttempt? attempt = parsePaymentAttempt(message);
  if (attempt == null) return null;
  String? shop = attempt.payee == null
      ? null
      : findKnownShop(attempt.payee!)?.name ?? _readablePayee(attempt.payee);
  return "OTP for ${_formatRupees(attempt.amount)}"
      "${shop == null ? "" : " to $shop"}, ${attempt.account.name}";
}

String describeParsedBankMessage(ParsedBankMessage parsed) {
  if (parsed.ownMove == OwnMove.cardBill)
    return _formatRupees(parsed.amount) + " credit card bill, not counted";
  if (parsed.ownMove == OwnMove.transfer)
    return _formatRupees(parsed.amount) + " between your accounts, not counted";
  return describePayment(parsed);
}

String describePayment(ParsedBankMessage parsed) {
  if (parsed.isCashWithdrawal)
    return _formatRupees(parsed.amount) + " cash withdrawal";
  if (parsed.isRefund)
    return _formatRupees(parsed.amount) +
        " refund" +
        (parsed.payee == null ? "" : " from ${_readablePayee(parsed.payee)}");
  return "${_formatRupees(parsed.amount)} ${parsed.isIncome ? "from" : "to"} "
      "${_readablePayee(parsed.payee) ?? "an unnamed payee"}";
}

({String title, String body}) describeAdded(AddedBankTransaction added) {
  if (added.move != null)
    return _describeOwnMove(added.transaction, added.move!);
  Transaction transaction = added.transaction;
  String amount = _formatRupees(transaction.amount.abs());
  String payee = _readablePayee(added.payee) ?? "an unnamed payee";
  String direction = transaction.income ? "from" : "to";
  CategoryPrediction? prediction = added.prediction;

  if (prediction == null && !transaction.income)
    return (
      title: "What was $amount for?",
      body:
          "Paid to $payee. Pick a category below, and $globalAppName will use it "
          "next time.",
    );

  String label = added.category.name;
  if (transaction.name.toLowerCase() != label.toLowerCase() &&
      transaction.name != _readablePayee(added.payee))
    label = "${transaction.name} ($label)";
  String reason = switch (prediction?.reason) {
    PredictionReason.payeeHistory => "Labelled like your earlier payments.",
    PredictionReason.refund => "Looks like a refund.",
    PredictionReason.savedTitle => "Matches a title you use.",
    PredictionReason.knownShop => "Recognised the shop.",
    PredictionReason.shopName => "A guess from the shop's name.",
    PredictionReason.ride =>
      "A guess: you came from somewhere else just before, and this is someone new.",
    PredictionReason.place => "A guess: you've paid for this here before.",
    PredictionReason.habit =>
      "A guess: you paid about this much for this around this time before.",
    null => "",
  };
  return (
    title: "$amount added as $label",
    body: ["$amount $direction $payee.", reason]
        .where((part) => part != "")
        .join(" "),
  );
}

Future<void> _notify(AddedBankTransaction added) async {
  if (added.split != null)
    return added.split!.isPayback
        ? await notifyPayback(added.split!)
        : await notifyExpectedPayment(added.split!);
  if (added.possiblePayback case PaybackGuess friend)
    return await _askAboutPayback(added, friend);
  Transaction? otherSide = added.otherSide;
  // The notification about the other side is corrected instead of adding one
  if (otherSide != null) {
    if (isOwnMove(otherSide))
      await _showNotification(
          otherSide, _describeOwnMove(otherSide, added.move!),
          alert: false);
    return;
  }
  await _showNotification(added.transaction, describeAdded(added), alert: true);
}

Future<void> _showNotification(
    Transaction transaction, ({String title, String body}) text,
    {required bool alert}) async {
  bool canSplit = splitFriends().isNotEmpty &&
      !transaction.income &&
      !isOwnMove(transaction);
  if (canSplit) canSplit = await getSplitOf(transaction.transactionPk) == null;
  try {
    await flutterLocalNotificationsPlugin.show(
      // Kept clear of the ids that reminders and upcoming transactions use
      100000 + transaction.transactionPk.hashCode % 1000000000,
      text.title,
      text.body,
      NotificationDetails(
        android: AndroidNotificationDetails(
          "bankMessages",
          "Transactions from bank messages",
          importance: Importance.high,
          priority: Priority.high,
          icon: _notificationIcon,
          styleInformation: BigTextStyleInformation(text.body),
          onlyAlertOnce: !alert,
          actions: [
            // Android shows at most three
            for (TransactionCategory category in await suggestCategories(
                transaction,
                limit: canSplit ? 1 : 2))
              AndroidNotificationAction(
                _categoryAction + category.categoryPk,
                category.name,
                cancelNotification: false,
              ),
            AndroidNotificationAction(
              _editAction,
              "Edit",
              cancelNotification: false,
              inputs: [
                AndroidNotificationActionInput(
                    label: "Type a category or \"transfer\"")
              ],
            ),
            if (canSplit)
              AndroidNotificationAction(splitAction, "Split",
                  showsUserInterface: true),
          ],
        ),
      ),
      payload: "openTransaction?transactionPk=" + transaction.transactionPk,
    );
  } catch (e) {
    print("Could not notify: " + e.toString());
  }
}

Future<void> showTransactionNotification(
        Transaction transaction, ({String title, String body}) text,
        {required bool alert}) =>
    _showNotification(transaction, text, alert: alert);

/// [actions] has the text of the buttons by what they do
Future<void> showSplitNotification(
  String id, {
  required String title,
  required String body,
  required String payload,
  Map<String, String> actions = const {},
  bool alert = true,
}) async {
  try {
    await flutterLocalNotificationsPlugin.show(
      100000 + id.hashCode % 1000000000,
      title,
      body,
      NotificationDetails(
        android: AndroidNotificationDetails(
          "splitwise",
          "Splits and paybacks",
          importance: Importance.high,
          priority: Priority.high,
          icon: _notificationIcon,
          styleInformation: BigTextStyleInformation(body),
          onlyAlertOnce: !alert,
          actions: [
            for (var MapEntry(key: action, value: label) in actions.entries)
              AndroidNotificationAction(action, label,
                  cancelNotification: false),
          ],
        ),
      ),
      payload: payload,
    );
  } catch (e) {
    print("Could not notify: " + e.toString());
  }
}

Future<void> _askAboutPayback(
        AddedBankTransaction added, PaybackGuess friend) =>
    showSplitNotification(
      added.transaction.transactionPk,
      title: added.transaction.income
          ? "Is this ${friend.name} paying you back?"
          : "Is this you paying ${friend.name} back?",
      body: "${_formatRupees(added.transaction.amount.abs())} "
          "${added.transaction.income ? "from" : "to"} "
          "${_readablePayee(added.payee) ?? "an unnamed payee"}. A payback "
          "doesn't count as ${added.transaction.income ? "income" : "spending"}.",
      payload:
          "openTransaction?transactionPk=${added.transaction.transactionPk}",
      actions: {
        "$_paybackAction${friend.friendId}": "Yes",
        _noPaybackAction: "No",
      },
    );

Future<void> setSplitwiseSyncInBackground(bool enabled) async {
  if (getPlatform(ignoreEmulation: true) != PlatformOS.isAndroid) return;
  await _channel.invokeMethod("setSyncSplitwise", enabled);
}

/// Returns whether the Splitwise app is on this phone
Future<bool> openSplitwiseApp() async {
  if (getPlatform(ignoreEmulation: true) != PlatformOS.isAndroid) return false;
  return await _channel.invokeMethod<bool>("openSplitwise") == true;
}

/// Other categories this transaction could have: first the ones used for
/// similar amounts at similar times, then the ones used most.
Future<List<TransactionCategory>> suggestCategories(Transaction transaction,
    {required int limit}) async {
  List<TransactionCategory> categories =
      await database.getAllCategories(includeSubCategories: true);
  Map<String, TransactionCategory> categoriesByPk = {
    for (TransactionCategory category in categories)
      category.categoryPk: category
  };
  Map<String, double> scores = {};
  Place? place = _decodePlace((await _loadPlaces())[transaction.transactionPk]);
  for (LabelledPayment past in await _loadHistory(categoriesByPk)) {
    if (past.isIncome != transaction.income) continue;
    String pk = past.label.subCategoryPk ?? past.label.categoryPk;
    scores[pk] = (scores[pk] ?? 0) +
        similarity(past,
            amount: transaction.amount.abs(),
            date: transaction.dateCreated,
            place: place);
  }
  List<TransactionCategory> options = categories
      .where((category) =>
          category.income == transaction.income &&
          category.categoryPk != "0" &&
          category.name != needsLabelCategoryName &&
          category.categoryPk !=
              (transaction.subCategoryFk ?? transaction.categoryFk) &&
          (category.mainCategoryPk == null ||
              scores.containsKey(category.categoryPk)))
      .toList();
  Map<String, int> position = {
    for (var (index, category) in options.indexed) category.categoryPk: index
  };
  if (await _mayBeForRide(transaction)) {
    int? transit = findCategoryForShop(
        ShopType.transit, options.map((category) => category.name).toList());
    if (transit != null) scores[options[transit].categoryPk] = double.infinity;
  }
  options.sort((a, b) {
    int byScore =
        (scores[b.categoryPk] ?? 0).compareTo(scores[a.categoryPk] ?? 0);
    return byScore != 0
        ? byScore
        : position[a.categoryPk]!.compareTo(position[b.categoryPk]!);
  });
  return options.take(limit).toList();
}

// ---- Changing the label from the notification ----

/// Notification buttons always arrive in a separate isolate, even while the app
/// is open. If it is, the app makes the change so that its screens update.
@pragma("vm:entry-point")
Future<void> onBackgroundNotification(NotificationResponse response) async {
  String? transactionPk =
      Uri.tryParse(response.payload ?? "")?.queryParameters["transactionPk"];
  String? action = response.actionId;
  if (transactionPk == null || action == null) return;
  WidgetsFlutterBinding.ensureInitialized();
  DartPluginRegistrant.ensureInitialized();

  SendPort? app = IsolateNameServer.lookupPortByName(_appPortName);
  if (app != null) {
    ReceivePort reply = ReceivePort();
    app.send([transactionPk, action, response.input, reply.sendPort]);
    // The name stays registered after the app is closed, then nobody replies
    bool received = await reply.first
        .then((_) => true)
        .timeout(Duration(seconds: 2), onTimeout: () => false);
    reply.close();
    if (received) return;
  }
  try {
    await _withoutApp(
        () => handleNotificationAction(transactionPk, action, response.input));
  } catch (e) {
    print("Could not change label: " + e.toString());
  }
}

ReceivePort? _actionPort;
void _listenForNotificationActions() {
  _actionPort?.close();
  _actionPort = ReceivePort()
    ..listen((message) {
      var [transactionPk, action, input, reply] = message as List;
      (reply as SendPort).send(true);
      handleNotificationAction(transactionPk, action, input);
    });
  IsolateNameServer.removePortNameMapping(_appPortName);
  IsolateNameServer.registerPortWithName(_actionPort!.sendPort, _appPortName);
}

Future<void> handleNotificationAction(
    String transactionPk, String action, String? input) async {
  if (transactionPk.startsWith(_orderPrefix))
    return await _handleOrderAction(
        transactionPk.substring(_orderPrefix.length), action, input);
  if (transactionPk.startsWith(splitPrefix))
    return await handleSplitAction(
        transactionPk.substring(splitPrefix.length), action);
  if (action.startsWith(_paybackAction))
    return await confirmPayback(
        transactionPk, int.parse(action.substring(_paybackAction.length)));

  Transaction transaction;
  try {
    transaction = await database.getTransactionFromPk(transactionPk);
  } catch (e) {
    return; // Deleted in the meantime
  }

  if (action == _editAction && _saysOwnTransfer(input ?? "")) {
    Transaction changed = await markAsOwnTransfer(transaction);
    await _showNotification(
        changed, _describeOwnMove(changed, OwnMove.transfer),
        alert: false);
    return;
  }

  if (action == _noPaybackAction) {
    TransactionCategory category =
        await database.getCategoryInstance(transaction.categoryFk);
    await _showNotification(
        transaction,
        (
          title: "${_formatRupees(transaction.amount.abs())} added as "
              "${category.name}",
          body: "Not a payback.",
        ),
        alert: false);
    return;
  }

  TransactionCategory? category;
  bool isNew = false;
  if (action.startsWith(_categoryAction)) {
    category = await database
        .getCategoryInstanceOrNull(action.substring(_categoryAction.length));
  } else if (action == _editAction && (input ?? "").trim() != "") {
    (category, isNew) =
        await _findOrCreateCategory(input!.trim(), income: transaction.income);
  }
  if (category == null) {
    // Shown again, otherwise Android keeps the text field in a loading state
    await _showNotification(transaction,
        (title: "Nothing changed", body: "Tap Edit to type a category."),
        alert: false);
    return;
  }

  // Corrects a wrong guess, so the next payment shouldn't follow it either
  if (isOwnMove(transaction))
    await _forgetOwnPayee(_payeeFromNote(transaction.note));
  Transaction changed = await relabelTransaction(transaction, category);
  await _showNotification(
    changed,
    (
      title: "${_formatRupees(changed.amount.abs())} is now ${category.name}",
      body: [
        if (isNew) "Created the category ${category.name}.",
        "$globalAppName will use it for the next payment to "
            "${_readablePayee(_payeeFromNote(changed.note)) ?? "this payee"}.",
      ].join(" "),
    ),
    alert: false,
  );
}

Future<Transaction> relabelTransaction(
    Transaction transaction, TransactionCategory category) async {
  TransactionCategory? previous = await database.getCategoryInstanceOrNull(
      transaction.subCategoryFk ?? transaction.categoryFk);
  // A UPI ID says nothing, so the label is used as the title too
  bool titleFollowsLabel =
      transaction.name.contains("@") || transaction.name == previous?.name;
  String? payee = _payeeFromNote(transaction.note);
  await database.createOrUpdateTransaction(transaction.copyWith(
    name: isOwnMove(transaction)
        ? _readablePayee(payee) ?? category.name
        : titleFollowsLabel
            ? category.name
            : transaction.name,
    categoryFk: category.mainCategoryPk ?? category.categoryPk,
    subCategoryFk:
        Value(category.mainCategoryPk == null ? null : category.categoryPk),
  ));
  return await database.getTransactionFromPk(transaction.transactionPk);
}

/// The category the user typed, allowing for small typing mistakes. Creates it
/// if there is none like it.
Future<(TransactionCategory, bool isNew)> _findOrCreateCategory(String typed,
    {required bool income}) async {
  List<TransactionCategory> categories =
      (await database.getAllCategories(includeSubCategories: true))
          .where((category) =>
              category.income == income &&
              category.categoryPk != "0" &&
              category.name != needsLabelCategoryName)
          .toList();
  int? index = findTypedCategory(
      typed, categories.map((category) => category.name).toList());
  if (index != null) return (categories[index], false);

  String name = typed.length > 50 ? typed.substring(0, 50) : typed;
  name = name[0].toUpperCase() + name.substring(1);
  return (await _createCategory(name, emoji: "🏷️", income: income), true);
}

Future<TransactionCategory> _createCategory(String name,
    {required String emoji, required bool income}) async {
  int rowId = await database.createOrUpdateCategory(
    insert: true,
    TransactionCategory(
      categoryPk: "-1",
      name: name,
      colour: "0xFF78909C",
      emojiIconName: emoji,
      dateCreated: DateTime.now(),
      dateTimeModified: null,
      order: await database.getAmountOfCategories(),
      income: income,
    ),
  );
  return await (database.select(database.categories)
        ..where((category) => category.rowId.equals(rowId)))
      .getSingle();
}
