part of 'bankMessageService.dart';

// Subscriptions found in the bank's messages.
//
// A subscription is Cashew's own: its next payment, not paid yet. The bank's
// message adds the payment itself, so the subscription only moves on to its next
// date. Paying it as well would count it twice.

const String _subscriptionNote = "Subscription from bank messages: ";
const String _autopayNote = "\nAutopay";
const String _subscriptionAction = "subscription:";
const String _handledSubscriptionsKey = "bankMessagesSubscriptions";

/// Since January 2027 banks don't have to send an SMS up to this amount
const double _alwaysMessagedAbove = 500;
const Duration _waitForSubscription = Duration(days: 3);
const int _sameSubscriptionDays = 5;

typedef PriceRise = ({
  Transaction subscription,
  double before,
  double now,
  DateTime date,
  bool isCharged,
});

/// What a message meant for the subscriptions
class _SubscriptionNews {
  bool isSettled = false;
  PriceRise? priceRise;
}

String? _payeeOfSubscription(Transaction subscription) {
  for (String line in subscription.note.split("\n"))
    if (line.startsWith(_subscriptionNote))
      return line.substring(_subscriptionNote.length).trim();
  return null;
}

/// Not paid automatically on its date, because the bank's message will add the
/// payment. Small ones are after a few days, in case the bank sends nothing.
bool waitsForBankMessage(Transaction subscription, {DateTime? now}) =>
    _payeeOfSubscription(subscription) != null &&
    (subscription.amount.abs() > _alwaysMessagedAbove ||
        (now ?? DateTime.now())
            .isBefore(subscription.dateCreated.add(_waitForSubscription)));

/// The user may have entered it before, then only the name can tell
bool _isSubscriptionTo(Transaction subscription, String key) =>
    key != "" &&
    subscriptionKey(
            _payeeOfSubscription(subscription) ?? subscription.name.trim()) ==
        key;

/// Messages are in rupees, so other prices can't be compared
Future<Set<String>> _rupeeAccounts() async => {
      for (TransactionWallet wallet in await database.getAllWallets())
        if (wallet.currency == _rupees) wallet.walletPk
    };

Future<List<Transaction>> _openSubscriptionsTo(String key) async {
  Set<String> rupees = await _rupeeAccounts();
  return [
    for (Transaction subscription in await database.getAllSubscriptions().$2)
      if (!subscription.income &&
          rupees.contains(subscription.walletFk) &&
          _isSubscriptionTo(subscription, key))
        subscription
  ];
}

DateTime _nextDate(Transaction subscription, DateTime from) {
  int length = max(1, subscription.periodLength ?? 1);
  return switch (subscription.reoccurrence) {
    BudgetReoccurence.yearly => addMonths(from, 12 * length),
    BudgetReoccurence.weekly => from.add(Duration(days: 7 * length)),
    BudgetReoccurence.daily => from.add(Duration(days: length)),
    _ => addMonths(from, length),
  };
}

int _periodDays(Transaction subscription) => max(
    1,
    _nextDate(subscription, subscription.dateCreated)
        .difference(subscription.dateCreated)
        .inDays);

bool _couldBePriceOf(Transaction subscription, double amount) =>
    amount <= subscription.amount.abs() * 2.5 &&
    amount >= subscription.amount.abs() * 0.4;

/// Payments to this payee that were added from messages, oldest first
Future<List<Transaction>> _paymentsTo(String key) async => [
      for (Transaction payment in await (database.select(database.transactions)
            ..where((t) =>
                t.note.like(_notePrefix + "%") &
                t.income.equals(false) &
                t.paid.equals(true) &
                t.categoryFk.equals(_notCounted).not())
            ..orderBy([(t) => OrderingTerm.asc(t.dateCreated)]))
          .get())
        if (_payeeFromNote(payment.note) case String payee
            when subscriptionKey(payee) == key)
          payment
    ];

RecurringPayment _recurring(Transaction payment) => RecurringPayment(
      payee: _payeeFromNote(payment.note)!,
      amount: paidAmount(payment),
      date: payment.dateCreated,
      isAutopay: payment.note.contains(_autopayNote),
    );

/// Whether the user also pays this payee for other things
bool _hasOtherPayments(Transaction subscription, List<Transaction> payments) {
  int period = _periodDays(subscription);
  return payments.any((payment) {
    if (isSamePrice(paidAmount(payment), subscription.amount.abs()))
      return false;
    int days = daysApart(subscription.dateCreated, payment.dateCreated);
    int off = days % period;
    return min(off, period - off) > _sameSubscriptionDays + days ~/ 60;
  });
}

/// The subscription that a payment of [amount] on [date] is for
Transaction? _pickSubscription(
  List<Transaction> subscriptions,
  double amount,
  DateTime date, {
  required String payee,
  required bool isAutopay,
  required List<Transaction> earlier,
}) {
  List<Transaction> due = subscriptions.where((subscription) {
    int early = subscription.dateCreated.difference(date).inDays;
    return early <= min(20, _periodDays(subscription) ~/ 2);
  }).toList()
    ..sort((a, b) => (a.amount.abs() - amount)
        .abs()
        .compareTo((b.amount.abs() - amount).abs()));
  if (due.isEmpty) return null;
  Transaction closest = due.first;
  if (isSamePrice(closest.amount.abs(), amount)) return closest;
  // Another price has to be on time and can't be for something else
  return _couldBePriceOf(closest, amount) &&
          daysApart(closest.dateCreated, date) <= _sameSubscriptionDays + 1 &&
          (isAutopay ||
              isSubscriptionService(payee) ||
              !isOftenVisited(payee) && !_hasOtherPayments(closest, earlier))
      ? closest
      : null;
}

/// Changes the price, and tells if it went up
Future<void> _moveSubscription(
  Transaction subscription, {
  required String payee,
  required double amount,
  required DateTime date,
  required DateTime nextDate,
  required bool isCharged,
  required List<Transaction> earlier,
  required _SubscriptionNews news,
}) async {
  double before = subscription.amount.abs();
  if (subscription.endDate != null &&
      nextDate.isAfter(subscription.endDate!.add(Duration(days: 1)))) {
    await database.deleteTransaction(subscription.transactionPk);
  } else {
    // A subscription that the user entered is followed from now on
    String note = _payeeOfSubscription(subscription) != null
        ? subscription.note
        : [
            if (subscription.note.trim() != "") subscription.note,
            _subscriptionNote + payee
          ].join("\n");
    subscription = subscription.copyWith(
        amount: -amount, dateCreated: nextDate, note: note);
    await database.createOrUpdateTransaction(subscription);
  }
  if (isPriceRise(before, amount,
      payee: payee, earlier: [for (var t in earlier) paidAmount(t)]))
    news.priceRise = (
      subscription: subscription,
      before: before,
      now: amount,
      date: date,
      isCharged: isCharged,
    );
}

/// A payment was added, so its subscription moves on
Future<void> _settleSubscriptionWith(
    Transaction payment, _SubscriptionNews news) async {
  String? payee = _payeeFromNote(payment.note);
  if (payment.income || payee == null) return;
  String key = subscriptionKey(payee);
  List<Transaction> subscriptions = await _openSubscriptionsTo(key);
  if (subscriptions.isEmpty) return;
  List<Transaction> earlier = [
    for (Transaction other in await _paymentsTo(key))
      if (other.transactionPk != payment.transactionPk &&
          other.dateCreated.isBefore(payment.dateCreated))
        other
  ];
  Transaction? subscription = _pickSubscription(
    subscriptions,
    paidAmount(payment),
    payment.dateCreated,
    payee: payee,
    isAutopay: payment.note.contains(_autopayNote),
    earlier: earlier,
  );
  if (subscription == null) return;
  news.isSettled = true;
  await _moveSubscription(
    subscription,
    payee: payee,
    amount: paidAmount(payment),
    date: payment.dateCreated,
    nextDate: _nextDate(subscription, payment.dateCreated),
    isCharged: true,
    earlier: earlier,
    news: news,
  );
}

/// The app or the user already marked this subscription as paid
Future<bool> _mergeWithPaidSubscription(ParsedBankMessage parsed, String? payee,
    String note, _SubscriptionNews news) async {
  if (parsed.isIncome || parsed.isCashWithdrawal || payee == null) return false;
  String key = subscriptionKey(payee);
  Duration window = Duration(days: _sameSubscriptionDays);
  List<Transaction> possible = [
    for (Transaction paid in await (database.select(database.transactions)
          ..where((t) =>
              t.type.equals(TransactionSpecialType.subscription.index) &
              t.paid.equals(true) &
              t.income.equals(false) &
              t.note.like(_notePrefix + "%").not() &
              t.dateCreated.isBetweenValues(
                  parsed.date.subtract(window), parsed.date.add(window))))
        .get())
      if (_isSubscriptionTo(paid, key) &&
          !isSplitPayment(paid) &&
          _couldBePriceOf(paid, parsed.amount))
        paid
  ]..sort((a, b) => (a.amount.abs() - parsed.amount)
      .abs()
      .compareTo((b.amount.abs() - parsed.amount).abs()));
  Set<String> rupees = await _rupeeAccounts();
  Transaction? paid =
      possible.where((t) => rupees.contains(t.walletFk)).firstOrNull;
  if (paid == null) return false;
  List<Transaction> earlier = await _paymentsTo(key);
  // Something else that was bought there
  if (!isSamePrice(paid.amount.abs(), parsed.amount) &&
      !note.contains(_autopayNote) &&
      !isSubscriptionService(payee) &&
      (isOftenVisited(payee) || _hasOtherPayments(paid, earlier))) return false;

  String own = paid.note
      .split("\n")
      .where((line) => !line.startsWith(_subscriptionNote))
      .join("\n")
      .trim();
  await database.createOrUpdateTransaction(paid.copyWith(
    amount: -parsed.amount,
    dateCreated: parsed.date,
    note: own == "" ? note : "$note\n$own",
    walletFk: await _accountFor(parsed),
  ));
  Transaction? next = (await _openSubscriptionsTo(key))
      .where((t) => isSamePrice(t.amount.abs(), paid.amount.abs()))
      .firstOrNull;
  if (next != null)
    await _moveSubscription(
      next,
      payee: payee,
      amount: parsed.amount,
      date: parsed.date,
      nextDate: next.dateCreated,
      isCharged: true,
      earlier: earlier,
      news: news,
    );
  return true;
}

/// Banks tell a day before an automatic payment
Future<void> _considerUpcomingDebit(
    BankMessage message, _SubscriptionNews news) async {
  UpcomingDebit? debit = parseUpcomingDebit(message);
  if (debit == null || parseBankMessage(message) != null) return;
  // Read again after it was paid, or an old one
  if (debit.date.isBefore(DateTime.now().subtract(Duration(days: 1)))) return;
  String key = subscriptionKey(debit.payee);
  List<Transaction> earlier = await _paymentsTo(key);
  Transaction? subscription = _pickSubscription(
    await _openSubscriptionsTo(key),
    debit.amount,
    debit.date,
    payee: debit.payee,
    isAutopay: true,
    earlier: earlier,
  );
  if (subscription == null) return;
  await _moveSubscription(
    subscription,
    payee: debit.payee,
    amount: debit.amount,
    date: debit.date,
    nextDate: debit.date,
    isCharged: false,
    earlier: earlier,
    news: news,
  );
}

// ---- Finding new ones ----

/// What was asked or decided: payee, amount and whether it is settled
List<dynamic> _handledSubscriptions() =>
    json.decode(sharedPreferences.getString(_handledSubscriptionsKey) ?? "[]");

bool _wasHandled(String key, double amount,
        {required bool isOnlyPayment, required bool evenIfAsked}) =>
    _handledSubscriptions().any((handled) =>
        handled[0] == key &&
        (isOnlyPayment ||
            (handled[1] - amount).abs() <= (handled[1] as num) * 0.3) &&
        (handled[2] == true || !evenIfAsked));

Future<void> _rememberHandled(String key, double amount,
    {required bool isSettled}) async {
  List<dynamic> handled = [
    ..._handledSubscriptions(),
    [key, amount, isSettled]
  ];
  if (handled.length > 500) handled = handled.sublist(handled.length - 500);
  await sharedPreferences.setString(
      _handledSubscriptionsKey, json.encode(handled));
}

bool _isSubscribed(List<Transaction> open, double amount,
        {required bool isOnlyPayment}) =>
    open.any((subscription) =>
        isOnlyPayment ||
        (subscription.amount.abs() - amount).abs() <= amount * 0.3);

Future<void> _lookForSubscription(AddedBankTransaction added) async {
  Transaction payment = added.transaction;
  if (payment.income ||
      isOwnMove(payment) ||
      added.move != null ||
      added.possiblePayback != null ||
      added.split?.isPayback == true) return;
  String? payee = _payeeFromNote(payment.note);
  if (payee == null || payee == "Cash withdrawal") return;
  String key = subscriptionKey(payee);
  RecurringPayment current = _recurring(payment);
  FoundSubscription? found = findRecurring(
          (await _paymentsTo(key)).map(_recurring), payment.dateCreated)
      .where((found) =>
          found.last.date == current.date &&
          found.last.amount == current.amount)
      .firstOrNull;
  if (found == null && !mayBeSubscription(current)) return;
  bool isOnlyPayment = found?.isOnlyPayment ?? false;
  if (_isSubscribed(await _openSubscriptionsTo(key), current.amount,
          isOnlyPayment: isOnlyPayment) ||
      _wasHandled(key, current.amount,
          isOnlyPayment: isOnlyPayment,
          evenIfAsked: found?.isCertain == true)) return;

  await _rememberHandled(key, current.amount,
      isSettled: found?.isCertain == true);
  if (found?.isCertain == true) {
    Transaction subscription =
        await _createSubscription(payment, payee, found!.months);
    await _showSubscriptionNotification(
      subscription.transactionPk,
      title: "${payment.name} added as a subscription",
      body: "${_formatPrice(current.amount, found.months)}, next around "
          "${_shortDate(subscription.dateCreated)}.",
      actions: {"${_subscriptionAction}no": "Not a subscription"},
    );
    return;
  }
  await _showSubscriptionNotification(
    payment.transactionPk,
    title: "Is ${payment.name} a subscription?",
    body: found == null
        ? "${_formatRupees(current.amount)} on ${_shortDate(current.date)}. "
            "How often is it paid?"
        : "You've paid it ${found.payments.length} times, "
            "${_formatPrice(current.amount, found.months)}.",
    actions: {
      if (found == null) ...{
        "${_subscriptionAction}1": "Monthly",
        "${_subscriptionAction}12": "Yearly",
      } else
        "$_subscriptionAction${found.months}": "Yes",
      "${_subscriptionAction}no": "No",
    },
  );
}

Future<Transaction> _createSubscription(
    Transaction payment, String payee, int months) async {
  bool isYearly = months % 12 == 0;
  int? rowId = await database.createOrUpdateTransaction(
    insert: true,
    Transaction(
      transactionPk: "-1",
      name: payment.name,
      amount: -paidAmount(payment),
      note: _subscriptionNote + payee,
      categoryFk: payment.categoryFk,
      subCategoryFk: payment.subCategoryFk,
      walletFk: payment.walletFk,
      dateCreated: addMonths(payment.dateCreated, months),
      income: false,
      paid: false,
      skipPaid: false,
      type: TransactionSpecialType.subscription,
      periodLength: isYearly ? months ~/ 12 : months,
      reoccurrence:
          isYearly ? BudgetReoccurence.yearly : BudgetReoccurence.monthly,
      createdAnotherFutureTransaction: false,
      // It pays itself, so there is nothing to be reminded of
      upcomingTransactionNotification: false,
      methodAdded: MethodAdded.appLink,
    ),
  );
  return await database.getTransactionFromRowId(rowId!);
}

Future<void> _handleSubscriptionAction(
    String transactionPk, String choice) async {
  int id = _subscriptionNotificationId(transactionPk);
  Transaction transaction;
  try {
    transaction = await database.getTransactionFromPk(transactionPk);
  } catch (e) {
    await _hideNotification(id);
    return; // Deleted in the meantime
  }
  String? payee =
      _payeeOfSubscription(transaction) ?? _payeeFromNote(transaction.note);
  if (payee == null) return await _hideNotification(id);
  String key = subscriptionKey(payee);
  double amount = paidAmount(transaction);
  await _rememberHandled(key, amount, isSettled: true);
  int? months = int.tryParse(choice);
  if (months == null) {
    if (!transaction.paid && _payeeOfSubscription(transaction) != null)
      await database.deleteTransaction(transactionPk);
    return await _hideNotification(id);
  }
  // Tapped twice
  if (_isSubscribed(await _openSubscriptionsTo(key), amount,
      isOnlyPayment: false)) return await _hideNotification(id);
  Transaction subscription =
      await _createSubscription(transaction, payee, months);
  await _showSubscriptionNotification(
    transactionPk,
    title: "${subscription.name} added as a subscription",
    body: "${_formatPrice(amount, months)}, next around "
        "${_shortDate(subscription.dateCreated)}.",
    opens: subscription.transactionPk,
    alert: false,
  );
}

/// What repeats in the messages on this phone and the payments added before,
/// without what is a subscription already. Nothing is added yet.
Future<List<FoundSubscription>> findSubscriptionsInMessages(
    {DateTime? now}) async {
  now ??= DateTime.now();
  // Two payments of a yearly plan
  List<BankMessage> messages =
      await _readInbox(now.subtract(Duration(days: 800)));
  await sharedPreferences.reload();
  Map<String, TransactionCategory> categoriesByPk = {
    for (TransactionCategory category
        in await database.getAllCategories(includeSubCategories: true))
      category.categoryPk: category
  };
  List<LabelledPayment> history = await _loadHistory(categoriesByPk);
  List<Transaction> added = await (database.select(database.transactions)
        ..where((t) =>
            t.note.like(_notePrefix + "%") &
            t.income.equals(false) &
            t.paid.equals(true)))
      .get();
  // Known not to be spending, such as a transfer to the user's own account
  Set<String> notCounted = {
    for (Transaction transaction in added)
      if (isOwnMove(transaction) && _referenceIn(transaction.note) != null)
        _referenceIn(transaction.note)!
  };

  List<RecurringPayment> payments = [];
  Set<String> references = {};
  for (BankMessage message in messages) {
    ParsedBankMessage? parsed = parseBankMessage(message);
    if (parsed == null ||
        parsed.isIncome ||
        parsed.isCashWithdrawal ||
        parsed.ownMove != null ||
        parsed.payee == null ||
        notCounted.contains(parsed.reference) ||
        _isOwnPayee(parsed.payee!, history)) continue;
    // Some banks send two messages about one payment
    if (parsed.reference != null && !references.add(parsed.reference!))
      continue;
    payments.add(RecurringPayment(
      payee: parsed.payee!,
      amount: parsed.amount,
      date: parsed.date,
      isAutopay: saysAutopay(message.body),
    ));
  }
  // Wallet payments, and messages that were deleted since
  Map<int, List<RecurringPayment>> byAmount = {};
  int cents(double amount) => (amount * 100).round();
  for (RecurringPayment payment in payments)
    (byAmount[cents(payment.amount)] ??= []).add(payment);
  for (Transaction transaction in added) {
    if (isOwnMove(transaction) ||
        _payeeFromNote(transaction.note) == null ||
        _payeeFromNote(transaction.note) == "Cash withdrawal" ||
        references.contains(_referenceIn(transaction.note))) continue;
    RecurringPayment payment = _recurring(transaction);
    bool isKnown = (byAmount[cents(payment.amount)] ?? []).any((other) =>
        other.date.difference(payment.date).abs() < Duration(days: 1) &&
        subscriptionKey(other.payee) == subscriptionKey(payment.payee));
    if (!isKnown) payments.add(payment);
  }

  List<FoundSubscription> result = [];
  for (FoundSubscription found in findRecurring(payments, now))
    if (!_isSubscribed(await _openSubscriptionsTo(found.key), found.last.amount,
        isOnlyPayment: found.isOnlyPayment)) result.add(found);
  return result
    ..sort((a, b) => a.isCertain != b.isCertain
        ? (a.isCertain ? -1 : 1)
        : a.nextDate.compareTo(b.nextDate));
}

Future<void> addFoundSubscriptions(List<FoundSubscription> chosen) =>
    inMessageQueue(() async {
      for (FoundSubscription found in chosen) {
        String payee = found.last.payee;
        // With the title and category that its payments have
        Transaction? payment = (await _paymentsTo(found.key))
            .where((t) => isSamePrice(paidAmount(t), found.last.amount))
            .lastOrNull;
        TransactionCategory? category = payment != null
            ? null
            : await guessCategory(payee,
                amount: found.last.amount, date: found.last.date);
        await _createSubscription(
          Transaction(
            transactionPk: "-1",
            name: payment?.name ?? nameOfFound(found),
            amount: -found.last.amount,
            note: "",
            categoryFk: payment?.categoryFk ??
                category?.mainCategoryPk ??
                category!.categoryPk,
            subCategoryFk: payment != null
                ? payment.subCategoryFk
                : category!.mainCategoryPk == null
                    ? null
                    : category.categoryPk,
            walletFk: payment?.walletFk ?? await _selectedRupeeAccount(),
            dateCreated: found.last.date,
            income: false,
            paid: true,
            skipPaid: false,
          ),
          payee,
          found.months,
        );
        await _rememberHandled(found.key, found.last.amount, isSettled: true);
      }
    });

// ---- Texts and notifications ----

String nameOfFound(FoundSubscription found) =>
    findKnownShop(found.last.payee)?.name ??
    _readablePayee(found.last.payee) ??
    found.last.payee;

const List<String> _monthNames = [
  "Jan", "Feb", "Mar", "Apr", "May", "Jun", //
  "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"
];

/// DateFormat isn't set up while the app is closed
String _shortDate(DateTime date) => "${date.day} ${_monthNames[date.month - 1]}"
    "${date.year == DateTime.now().year ? "" : " ${date.year}"}";

String _formatPrice(double amount, int months) =>
    _formatRupees(amount) +
    switch (months) {
      1 => " a month",
      12 => " a year",
      _ => " every $months months",
    };

({String title, String body}) describeFoundSubscription(
    FoundSubscription found) {
  double? before = found.priceBefore;
  return (
    title:
        "${nameOfFound(found)}, ${_formatPrice(found.last.amount, found.months)}",
    body: [
      "Paid ${found.payments.length} times",
      "next around ${_shortDate(found.nextDate)}",
      if (before != null) "was ${_formatRupees(before)}",
    ].join(", "),
  );
}

({String title, String body}) describePriceRise(PriceRise rise) {
  Transaction subscription = rise.subscription;
  double perYear = (rise.now - rise.before) *
      (365 / _periodDays(subscription)).roundToDouble();
  return (
    title: rise.isCharged
        ? "${subscription.name} went up to ${_formatRupees(rise.now)}"
        : "${subscription.name} is going up to ${_formatRupees(rise.now)}",
    body: "It was ${_formatRupees(rise.before)}. "
        "${rise.isCharged ? "Charged on" : "It will be charged on"} "
        "${_shortDate(rise.date)}. That's ${_formatRupees(perYear)} more a year.",
  );
}

Future<void> _notifyPriceRise(_SubscriptionNews news) async {
  PriceRise? rise = news.priceRise;
  if (rise == null) return;
  var (:title, :body) = describePriceRise(rise);
  await _showSubscriptionNotification(rise.subscription.transactionPk,
      title: title, body: body);
}

int _subscriptionNotificationId(String transactionPk) =>
    100000 + "subscription $transactionPk".hashCode % 1000000000;

Future<void> _hideNotification(int id) async {
  try {
    await flutterLocalNotificationsPlugin.cancel(id);
  } catch (e) {
    print("Could not remove notification: " + e.toString());
  }
}

/// [actions] has the text of the buttons by what they do
Future<void> _showSubscriptionNotification(
  String transactionPk, {
  required String title,
  required String body,
  Map<String, String> actions = const {},
  String? opens,
  bool alert = true,
}) async {
  try {
    await flutterLocalNotificationsPlugin.show(
      _subscriptionNotificationId(transactionPk),
      title,
      body,
      NotificationDetails(
        android: AndroidNotificationDetails(
          "subscriptions",
          "Subscriptions from bank messages",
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
      payload: "openTransaction?transactionPk=" + (opens ?? transactionPk),
    );
  } catch (e) {
    print("Could not notify: " + e.toString());
  }
}
