part of 'bankMessageService.dart';

// Payments from the notifications of wallet apps. See
// PaymentNotificationListener.kt for how they arrive.

const String _appNotificationsKey = "bankMessagesAppNotifications";
const String _appNote = "\nFrom an app's notification";
const String _bankAndAppNote = "\nFrom the bank and an app's notification";

typedef PaymentApp = ({String package, String name});

Future<List<PaymentApp>> getPaymentApps() async => [
      for (Map app
          in await _channel.invokeListMethod<Map>("notificationApps") ?? [])
        (package: app["package"], name: app["name"])
    ];

Future<Set<String>> getPickedPaymentApps() async =>
    (await _channel.invokeListMethod<String>("pickedNotificationApps") ?? [])
        .toSet();

Future<void> pickPaymentApps(Set<String> packages) =>
    _channel.invokeMethod("pickNotificationApps", packages.toList());

Future<bool> hasNotificationAccess() async =>
    await _channel.invokeMethod<bool>("hasNotificationAccess") ?? false;

Future<void> openNotificationAccess() =>
    _channel.invokeMethod("openNotificationAccess");

/// Notifications can't be read again later, so the last ones are kept for the
/// page that shows how messages are read
Future<void> _rememberAppNotification(BankMessage message) async {
  await sharedPreferences.setStringList(_appNotificationsKey, [
    json.encode({
      "sender": message.sender,
      "body": message.body,
      "date": message.date.millisecondsSinceEpoch,
    }),
    ...(sharedPreferences.getStringList(_appNotificationsKey) ?? []).take(19),
  ]);
}

List<BankMessage> _recentAppNotifications() => [
      for (String saved
          in sharedPreferences.getStringList(_appNotificationsKey) ?? [])
        if (json.decode(saved) case Map message)
          BankMessage(
            sender: message["sender"],
            body: message["body"],
            date: DateTime.fromMillisecondsSinceEpoch(message["date"]),
          )
    ];

/// The bank and an app can both tell about the same payment. The first one is
/// added, and the second one only completes it. Returns whether it did.
Future<bool> _mergeWithOtherSource(BankMessage message,
    ParsedBankMessage parsed, String? payee, String note) async {
  if (parsed.isIncome || parsed.isCashWithdrawal) return false;
  bool fromApp = isFromApp(message);
  List<Transaction> nearby = await (database.select(database.transactions)
        ..where((t) =>
            t.income.equals(false) &
            t.note.like(_notePrefix + "%") &
            t.dateCreated
                .isBiggerOrEqualValue(parsed.date.subtract(_waitForBank)) &
            t.dateCreated.isSmallerOrEqualValue(parsed.date.add(_waitForBank))))
      .get();
  for (Transaction other in nearby) {
    if ((other.amount.abs() - parsed.amount).abs() >= 0.01) continue;
    if (other.note.contains(_orderNote)) continue;
    // Completed already, so this is another payment
    if (other.note.contains(_bankAndAppNote)) continue;
    if (fromApp == other.note.contains(_appNote)) continue;

    String? otherPayee = _payeeFromNote(other.note);
    KnownShop? shop = payee == null ? null : findKnownShop(payee);
    KnownShop? otherShop =
        otherPayee == null ? null : findKnownShop(otherPayee);
    // Two shops, so these are two payments. Amazon only passes the money on.
    bool isAmazon(KnownShop? shop) => shop?.name == "Amazon";
    if (shop?.name != null &&
        otherShop?.name != null &&
        shop!.name != otherShop!.name &&
        !isAmazon(shop) &&
        !isAmazon(otherShop)) continue;

    // Whichever says who was really paid
    bool isBetter = payee != null &&
        !isAmazon(shop) &&
        (otherPayee == null || isAmazon(otherShop));
    String details = (other.note + "\n" + note)
        .split("\n")
        .where((line) => line.startsWith("Ref "))
        .map((line) => "\n" + line)
        .join();
    Transaction merged = other.copyWith(
        note: _notePrefix +
            (otherPayee ?? "unknown payee") +
            details +
            _bankAndAppNote);
    await database.createOrUpdateTransaction(merged);
    if (isBetter) await _namePayee(merged, payee);
    return true;
  }
  return false;
}

String? _shopOfRecentOrder(ParsedBankMessage parsed) => loadOrderQuestions()
    .where((order) =>
        order.state == OrderState.asked &&
        order.shop != null &&
        order.date.difference(parsed.date).abs() < _waitForBank)
    .firstOrNull
    ?.shop;

/// Labels a payment again once it's known who was paid, unless the user already
/// labelled it
Future<void> _namePayee(Transaction transaction, String payee) async {
  List<String> lines = transaction.note.split("\n");
  Transaction named = transaction.copyWith(
      note: [_notePrefix + payee, ...lines.skip(1)].join("\n"));
  bool isAutomatic = _automaticLabels()[transaction.transactionPk] ==
      _labelFingerprint(transaction);
  if (isAutomatic)
    named = named.copyWith(
      name: _readablePayee(payee),
      categoryFk: (await _fallbackCategory(await database.getAllCategories(),
              isIncome: false))
          .categoryPk,
      subCategoryFk: Value(null),
    );
  await database.createOrUpdateTransaction(named);
  if (!isAutomatic) return;
  await _rememberAutomaticLabel(named);
  await labelUnlabelled();
}
