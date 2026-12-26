part of 'bankMessageService.dart';

// Orders paid from a wallet, for example, never show up in the bank's messages.
// If a shop confirms an order and no payment for it is found, a notification asks
// for the amount.

const String _ordersKey = "bankMessagesOrders";
const String _orderNote = "\nAdded after an order message";
const String _orderPrefix = "order:";
const String _addAction = "add";
const String _amountAction = "amount";
const String _orderCategoryAction = "orderCategory";
const String _notPurchaseAction = "notPurchase";

/// The bank's message usually arrives within minutes. Until then don't ask.
const Duration _waitForBank = Duration(minutes: 10);

enum OrderState { asked, paidFromBank, added, notPurchase }

class OrderQuestion {
  OrderQuestion({
    required this.id,
    required this.shop,
    required this.isQuick,
    required this.sender,
    required this.reference,
    required this.date,
    required this.amount,
    this.categoryPk,
    this.state = OrderState.asked,
    this.transactionPk,
  });

  final String id;
  final String? shop;
  final bool isQuick;
  final String sender;
  String? reference;
  final DateTime date;
  double? amount;

  /// If the user chose one before giving the amount
  String? categoryPk;
  OrderState state;
  String? transactionPk;

  Map<String, dynamic> toJson() => {
        "id": id,
        "shop": shop,
        "isQuick": isQuick,
        "sender": sender,
        "reference": reference,
        "date": date.millisecondsSinceEpoch,
        "amount": amount,
        "categoryPk": categoryPk,
        "state": state.name,
        "transactionPk": transactionPk,
      };

  static OrderQuestion fromJson(Map<String, dynamic> json) => OrderQuestion(
        id: json["id"],
        shop: json["shop"],
        isQuick: json["isQuick"],
        sender: json["sender"],
        reference: json["reference"],
        date: DateTime.fromMillisecondsSinceEpoch(json["date"]),
        amount: json["amount"],
        categoryPk: json["categoryPk"],
        state: OrderState.values.byName(json["state"]),
        transactionPk: json["transactionPk"],
      );
}

/// Newest first
List<OrderQuestion> loadOrderQuestions() => [
      for (String order in sharedPreferences.getStringList(_ordersKey) ?? [])
        OrderQuestion.fromJson(json.decode(order))
    ];

Future<void> _saveOrderQuestions(List<OrderQuestion> orders) =>
    sharedPreferences.setStringList(_ordersKey,
        [for (OrderQuestion order in orders.take(300)) json.encode(order)]);

Future<void> _considerOrder(BankMessage message) async {
  if (appStateSettings["bankMessagesOrders"] == false) return;
  // Asking about something from days ago would only be confusing
  if (DateTime.now().difference(message.date) > Duration(hours: 24)) return;
  ShopOrder? order = parseOrderMessage(message);
  if (order == null) return;

  List<OrderQuestion> orders = loadOrderQuestions();
  // Shops write when an order is placed, sent and delivered
  OrderQuestion? known =
      orders.where((earlier) => _isSameOrder(earlier, order)).firstOrNull;
  if (known != null) {
    known.reference ??= order.reference;
    bool learnedAmount = known.amount == null && order.amount != null;
    known.amount ??= order.amount;
    await _saveOrderQuestions(orders);
    if (learnedAmount && known.state == OrderState.asked)
      await _askAboutOrder(known, alert: false);
    return;
  }

  OrderQuestion question = OrderQuestion(
    id: "${message.date.millisecondsSinceEpoch}-"
        "${message.body.hashCode.toUnsigned(32)}",
    shop: order.shop,
    isQuick: order.isQuick,
    sender: order.sender,
    reference: order.reference,
    date: order.date,
    amount: order.amount,
  );
  Transaction? payment = await _findPaymentFor(question, orders);
  if (payment != null) {
    question.state = OrderState.paidFromBank;
    question.transactionPk = payment.transactionPk;
    if (order.shop != null && _payeeFromNote(payment.note) == null)
      await _namePayee(payment, order.shop!);
  }
  await _saveOrderQuestions([question, ...orders]);
  if (payment == null) await _askAboutOrder(question, alert: true);
}

bool _isSameOrder(OrderQuestion earlier, ShopOrder order) {
  if (earlier.shop != order.shop) return false;
  if (order.shop == null && earlier.sender != order.sender) return false;
  if (earlier.reference != null && order.reference != null)
    return earlier.reference == order.reference;
  return order.date.difference(earlier.date).abs() <
      (order.isQuick ? Duration(hours: 2) : Duration(days: 10));
}

/// The shop as the app names it, from the payee or else the title
String? _shopNameOf(Transaction transaction) =>
    findKnownShop(_payeeFromNote(transaction.note) ?? transaction.name)?.name ??
    findKnownShop(transaction.name)?.name;

bool _isFromShop(Transaction transaction, String shop) {
  String wanted = lettersOf(shop);
  return _shopNameOf(transaction) == shop ||
      (wanted.length >= 4 &&
          " ${lettersOf(_payeeFromNote(transaction.note) ?? "")} "
                  "${lettersOf(transaction.name)} "
              .contains(" $wanted "));
}

/// How well a payment fits an order. 0 if it doesn't.
int _fit(Transaction payment, OrderQuestion order) {
  if (payment.income || payment.categoryFk == "0") return 0;
  Duration after = payment.dateCreated.difference(order.date);
  if (after < -(order.isQuick ? Duration(hours: 3) : Duration(days: 10)) ||
      after > (order.isQuick ? Duration(hours: 2) : Duration(days: 1)))
    return 0;
  bool sameAmount = order.amount != null &&
      (paidAmount(payment) - order.amount!).abs() < 0.01;
  // Part may be paid differently, so another amount can still be this order
  if (order.shop != null && _isFromShop(payment, order.shop!))
    return sameAmount ? 4 : 3;
  // The payee can be a payment company nobody has heard of
  if (sameAmount) return 2;
  return (order.shop == null || _payeeFromNote(payment.note) == null) &&
          payment.note.startsWith(_notePrefix) &&
          _shopNameOf(payment) == null &&
          !_mayBeWalletTopUp(payment) &&
          after.abs() < _waitForBank
      ? 1
      : 0;
}

Future<Transaction?> _findPaymentFor(
    OrderQuestion order, List<OrderQuestion> others) async {
  Set<String?> taken = {
    for (OrderQuestion other in others) other.transactionPk
  };
  List<Transaction> payments = await (database.select(database.transactions)
        ..where((t) =>
            t.income.equals(false) &
            t.dateCreated
                .isBiggerOrEqualValue(order.date.subtract(Duration(days: 10))) &
            t.dateCreated
                .isSmallerOrEqualValue(order.date.add(Duration(days: 1))))
        ..orderBy([(t) => OrderingTerm.desc(t.dateCreated)]))
      .get();
  Transaction? best;
  for (Transaction payment in payments) {
    if (taken.contains(payment.transactionPk)) continue;
    if (_fit(payment, order) > (best == null ? 0 : _fit(best, order)))
      best = payment;
  }
  return best;
}

bool _mayBeWalletTopUp(Transaction payment) =>
    lettersOf(_payeeFromNote(payment.note) ?? "")
        .replaceAll(" ", "")
        .contains("amazonpay");

/// Called before a payment from the bank is added. If the user already added it
/// after being asked, the bank's details are put into that transaction and it is
/// returned, so that it isn't counted twice.
Future<Transaction?> _findAddedFromOrder(
    ParsedBankMessage parsed, String? payee, String note) async {
  if (parsed.isIncome || parsed.isCashWithdrawal) return null;
  List<OrderQuestion> orders = loadOrderQuestions();
  String? shop = payee == null ? null : findKnownShop(payee)?.name;
  for (OrderQuestion order in orders) {
    if (order.state != OrderState.added || order.transactionPk == null)
      continue;
    if (parsed.date.isBefore(order.date.subtract(Duration(hours: 3))) ||
        parsed.date.isAfter(order.date.add(Duration(days: 2)))) continue;
    // A payment at another shop that happens to be the same amount
    if (shop != null && order.shop != null && shop != order.shop) continue;
    Transaction? added = await (database.select(database.transactions)
          ..where((t) => t.transactionPk.equals(order.transactionPk!)))
        .getSingleOrNull();
    if (added == null || (paidAmount(added) - parsed.amount).abs() >= 0.01)
      continue;
    await database.createOrUpdateTransaction(added.copyWith(
        note: isSplitPayment(added)
            ? withPaidAmount(note, paidAmount(added))
            : note,
        walletFk: await _accountFor(parsed)));
    order.state = OrderState.paidFromBank;
    await _saveOrderQuestions(orders);
    return added;
  }
  return null;
}

/// The bank's message came after the shop's, so there is nothing to ask
Future<void> _settleOrderWith(Transaction payment) async {
  List<OrderQuestion> orders = loadOrderQuestions();
  OrderQuestion? best;
  for (OrderQuestion order in orders) {
    if (order.state != OrderState.asked) continue;
    if (_fit(payment, order) > (best == null ? 0 : _fit(payment, best)))
      best = order;
  }
  if (best == null) return;
  best.state = OrderState.paidFromBank;
  best.transactionPk = payment.transactionPk;
  await _saveOrderQuestions(orders);
  await _hideOrderQuestion(best);
}

// ---- The notification ----

int _orderNotificationId(OrderQuestion order) =>
    100000 + (_orderPrefix + order.id).hashCode % 1000000000;

Future<void> _hideOrderQuestion(OrderQuestion order) async {
  try {
    await flutterLocalNotificationsPlugin.cancel(_orderNotificationId(order));
  } catch (e) {
    print("Could not remove notification: " + e.toString());
  }
}

({String title, String body}) describeOrderQuestion(
    OrderQuestion order, TransactionCategory? category) {
  String label = category == null ? "" : " Category: ${category.name}.";
  if (order.amount != null)
    return (
      title: "Add ${_formatRupees(order.amount!)} from "
          "${order.shop ?? "an online order"}?",
      body: "No bank payment found for this order.$label",
    );
  return (
    title:
        "Bought something ${order.shop == null ? "online" : "from ${order.shop}"}?",
    body: "No bank payment found for this order. Add it so your spending stays "
        "complete.$label",
  );
}

Future<TransactionCategory?> _categoryForOrder(OrderQuestion order) async {
  if (order.categoryPk != null)
    return await database.getCategoryInstanceOrNull(order.categoryPk!);
  if (order.shop == null) return null;
  List<TransactionCategory> categories =
      await database.getAllCategories(includeSubCategories: true);
  Map<String, TransactionCategory> categoriesByPk = {
    for (TransactionCategory category in categories)
      category.categoryPk: category
  };
  CategoryPrediction? prediction = await _predict(
    ParsedBankMessage(
      amount: order.amount ?? 0,
      isIncome: false,
      payee: order.shop,
      reference: null,
      accountEnding: null,
      date: order.date,
    ),
    order.shop,
    findKnownShop(order.shop!),
    null,
    categories,
    categoriesByPk,
  );
  return categoriesByPk[
      prediction?.label.subCategoryPk ?? prediction?.label.categoryPk];
}

Future<void> _askAboutOrder(OrderQuestion order,
    {required bool alert, String? hint}) async {
  var (:title, :body) =
      describeOrderQuestion(order, await _categoryForOrder(order));
  if (hint != null) body = hint;
  try {
    NotificationDetails details = NotificationDetails(
      android: AndroidNotificationDetails(
        "bankMessages",
        "Transactions from bank messages",
        importance: Importance.high,
        priority: Priority.high,
        icon: _notificationIcon,
        styleInformation: BigTextStyleInformation(body),
        onlyAlertOnce: !alert,
        // Tapping it only opens the app, the question stays
        autoCancel: false,
        actions: [
          if (order.amount != null)
            AndroidNotificationAction(_addAction, "Add",
                cancelNotification: false),
          AndroidNotificationAction(
            _amountAction,
            order.amount == null ? "Add amount" : "Change",
            cancelNotification: false,
            inputs: [
              AndroidNotificationActionInput(
                  label: order.amount == null
                      ? "Amount, e.g. 249"
                      : "Amount or category, e.g. 249 snacks")
            ],
          ),
          if (order.amount == null)
            AndroidNotificationAction(
              _orderCategoryAction,
              "Change category",
              cancelNotification: false,
              inputs: [
                AndroidNotificationActionInput(label: "Type a category")
              ],
            ),
          AndroidNotificationAction(_notPurchaseAction, "Not a purchase",
              cancelNotification: false),
        ],
      ),
    );
    String payload = "orderQuestion?transactionPk=$_orderPrefix${order.id}";
    int id = _orderNotificationId(order);
    DateTime time = order.date.add(_waitForBank);
    if (time.isAfter(DateTime.now().add(Duration(seconds: 5))))
      await flutterLocalNotificationsPlugin.zonedSchedule(
        id,
        title,
        body,
        tz.TZDateTime.from(time, tz.UTC),
        details,
        payload: payload,
        uiLocalNotificationDateInterpretation:
            UILocalNotificationDateInterpretation.absoluteTime,
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
      );
    else
      await flutterLocalNotificationsPlugin.show(id, title, body, details,
          payload: payload);
  } catch (e) {
    print("Could not ask about order: " + e.toString());
  }
}

Future<void> _handleOrderAction(String id, String action, String? input) async {
  await sharedPreferences.reload();
  List<OrderQuestion> orders = loadOrderQuestions();
  OrderQuestion? order = orders.where((order) => order.id == id).firstOrNull;
  if (order == null) return;
  if (order.state != OrderState.asked) {
    // Added or paid in the meantime
    await _hideOrderQuestion(order);
    return;
  }

  if (action == _notPurchaseAction) {
    order.state = OrderState.notPurchase;
    await _saveOrderQuestions(orders);
    await _hideOrderQuestion(order);
    return;
  }

  var (:amount, :category) = action == _amountAction
      ? parseTypedPurchase(input ?? "")
      : (
          amount: null,
          category: action == _orderCategoryAction ? input?.trim() : null
        );
  if (category != null && category != "") {
    order.categoryPk =
        (await _findOrCreateCategory(category, income: false)).$1.categoryPk;
  }
  bool changed = amount != null || (category ?? "") != "";
  order.amount = amount ?? order.amount;
  await _saveOrderQuestions(orders);
  if (order.amount == null || !(action == _addAction || amount != null)) {
    // Shown again, otherwise Android keeps the text field in a loading state
    await _askAboutOrder(order,
        alert: false,
        hint: changed
            ? null
            : "Tap ${order.amount == null ? "Add amount" : "Change"} and type a number, such as 249.");
    return;
  }

  AddedBankTransaction added = await _addOrder(order);
  order.state = OrderState.added;
  order.transactionPk = added.transaction.transactionPk;
  await _saveOrderQuestions(orders);
  await _hideOrderQuestion(order);
  // With buttons to change the category
  await _showNotification(
    added.transaction,
    (
      title: "${_formatRupees(order.amount!)} added as ${added.category.name}",
      body: "${order.shop ?? "Online order"}. Not from your bank's messages.",
    ),
    alert: false,
  );
}

Future<AddedBankTransaction> _addOrder(OrderQuestion order) async {
  TransactionCategory category = await _categoryForOrder(order) ??
      await _fallbackCategory(await database.getAllCategories(),
          isIncome: false);
  int? rowId = await database.createOrUpdateTransaction(
    insert: true,
    Transaction(
      transactionPk: "-1",
      name: order.shop ?? "Online order",
      amount: -order.amount!,
      // Like a bank message, so that a changed label is remembered for the shop
      note: _notePrefix + (order.shop ?? "unknown payee") + _orderNote,
      categoryFk: category.mainCategoryPk ?? category.categoryPk,
      subCategoryFk:
          category.mainCategoryPk == null ? null : category.categoryPk,
      walletFk: await _selectedRupeeAccount(),
      dateCreated: order.date,
      income: false,
      paid: true,
      skipPaid: false,
      methodAdded: MethodAdded.appLink,
    ),
  );
  Transaction transaction = await database.getTransactionFromRowId(rowId!);
  if (order.categoryPk == null) await _rememberAutomaticLabel(transaction);
  return AddedBankTransaction(
    transaction: transaction,
    payee: order.shop,
    category: category,
    prediction: null,
  );
}
