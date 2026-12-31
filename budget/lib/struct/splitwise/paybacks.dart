part of 'splitService.dart';

// Money between the user and a friend that shows up in the bank's messages.

const String _payeesKey = "splitwisePayees";
const Duration _paybackWindow = Duration(days: 5);

/// After this long without a bank message, the user is asked
const Duration _waitForPayback = Duration(days: 3);

/// Names and UPI IDs of friends, by what the bank calls them
Map<String, dynamic> _friendPayees() =>
    json.decode(sharedPreferences.getString(_payeesKey) ?? "{}");

Future<void> _rememberPayee(String? payee, int? friendId) async {
  if (payee == null || friendId == null || payeeKey(payee).length < 4) return;
  await sharedPreferences.setString(
      _payeesKey, json.encode(_friendPayees()..[payeeKey(payee)] = friendId));
}

class PaybackGuess {
  const PaybackGuess(this.friendId, this.name, {required this.isCertain});
  final int friendId;
  final String name;

  /// Otherwise the user is asked
  final bool isCertain;
}

/// What the friend owes the user, or the user owes the friend if negative. For
/// friends in Splitwise it says so itself, and only what isn't there yet is
/// added. For all others it is the sum of what was split.
double balanceWith(int friendId, String currency, List<Split> splits) {
  bool isOwn = !isSplitwiseConnected || isOwnFriend(friendId);
  double balance = splitFriends()
          .where((friend) => friend.id == friendId)
          .firstOrNull
          ?.balances[currency] ??
      0;
  for (Split split in splits)
    if ((isOwn || !split.isInSplitwise) &&
        !split.removed &&
        split.currency == currency) balance += split.owedBy(friendId);
  return roundMoney(balance);
}

List<OpenAmount<Split>> openWith(
        int friendId, String currency, List<Split> splits) =>
    ledgerWith(friendId, currency, splits).owedToMe;

FriendLedger<Split> ledgerWith(
        int friendId, String currency, List<Split> splits) =>
    buildLedger([
      for (Split split in splits)
        if (split.currency == currency && toCents(split.owedBy(friendId)) != 0)
          FriendEntry(
            source: split,
            date: split.date,
            amount: split.owedBy(friendId),
            isPayback: split.isPayback,
          )
    ], balanceWith(friendId, currency, splits));

/// Paybacks in Splitwise that no bank payment was found for yet
List<Split> _waitingPaybacks(
        List<Split> splits, double amount, bool isIncome, DateTime date) =>
    splits
        .where((split) =>
            split.isPayback &&
            split.paymentFk == null &&
            split.question != SplitQuestion.answered &&
            split.currency == "inr" &&
            sameMoney(split.cost, amount) &&
            (toCents(split.myPaid) == 0) == isIncome &&
            split.date.difference(date).abs() < _paybackWindow)
        .toList();

/// Whether a payment from a bank message is a friend paying the user back, or
/// the other way around
Future<PaybackGuess?> guessPayback(
    ParsedBankMessage parsed, String? payee) async {
  List<SplitwisePerson> friends = splitFriends();
  if (friends.isEmpty || parsed.isRefund || parsed.isCashWithdrawal)
    return null;
  List<Split> splits = await getAllSplits();
  List<Split> waiting =
      _waitingPaybacks(splits, parsed.amount, parsed.isIncome, parsed.date);
  // How much of the money can be a payback
  double open(SplitwisePerson friend) =>
      balanceWith(friend.id, "inr", splits) * (parsed.isIncome ? 1 : -1);
  bool isWaiting(SplitwisePerson friend) =>
      waiting.any((split) => split.paybackFriend?.id == friend.id);

  if (payee != null) {
    dynamic known = _friendPayees()[payeeKey(payee)];
    // UPI IDs are often a phone number, such as 9876543210@ybl
    String? phone = phoneKey(payee.split("@").first);
    SplitwisePerson? friend = friends
            .where((friend) => friend.id == known)
            .firstOrNull ??
        friends.where((friend) => friend.phones.contains(phone)).firstOrNull;
    if (friend != null) {
      if (isWaiting(friend) || open(friend) + 0.005 >= parsed.amount)
        return PaybackGuess(friend.id, friend.name, isCertain: true);
      return open(friend) > 0.005
          ? PaybackGuess(friend.id, friend.name, isCertain: false)
          : null;
    }

    Map<SplitwisePerson, NameFit> fitting = {
      for (SplitwisePerson friend in friends)
        if (fitOfPerson(payee, friend.name) case NameFit fit
            when fit != NameFit.none &&
                (isWaiting(friend) || open(friend) > 0.005))
          friend: fit
    };
    if (fitting.length == 1) {
      var MapEntry(key: friend, value: fit) = fitting.entries.single;
      return PaybackGuess(friend.id, friend.name,
          // Both sides say the same
          isCertain: fit == NameFit.fullName && isWaiting(friend));
    }
  }

  // Another name, but exactly the amount somebody owes
  if (waiting.length == 1 && waiting.single.paybackFriend != null) {
    SplitShare friend = waiting.single.paybackFriend!;
    return PaybackGuess(friend.id, friend.name, isCertain: false);
  }
  if (!parsed.isIncome) return null;
  List<SplitwisePerson> sameAmount = friends
      .where((friend) =>
          sameMoney(open(friend), parsed.amount) ||
          openWith(friend.id, "inr", splits)
              .any((entry) => sameMoney(entry.open, parsed.amount)))
      .toList();
  return sameAmount.length == 1
      ? PaybackGuess(sameAmount.single.id, sameAmount.single.name,
          isCertain: false)
      : null;
}

/// Turns a payment into a payback. It no longer counts, and the friend's
/// balance goes down. Runs inside the message queue.
Future<Split> linkPayback(Transaction payment, int friendId) async {
  SplitwisePerson me = splitMe();
  String name = splitFriends()
          .where((friend) => friend.id == friendId)
          .firstOrNull
          ?.name ??
      "A friend";
  double amount = payment.amount.abs();
  Split? split;
  await database.transaction(() async {
    split = _waitingPaybacks(
            await getAllSplits(), amount, payment.income, payment.dateCreated)
        .where((split) => split.paybackFriend?.id == friendId)
        .firstOrNull;
    List<SplitShare> shares = [
      SplitShare(
        id: me.id,
        name: me.name,
        isMe: true,
        paid: payment.income ? 0 : amount,
        owed: payment.income ? amount : 0,
      ),
      SplitShare(
        id: friendId,
        name: name,
        paid: payment.income ? amount : 0,
        owed: payment.income ? 0 : amount,
      ),
    ];
    split ??= Split(
      splitPk: uuid.v4(),
      description: "Payment",
      cost: amount,
      currency: (await database.getWalletInstance(payment.walletFk)).currency ??
          "inr",
      date: payment.dateCreated,
      isPayback: true,
      status: SplitStatus.notPosted,
      sharesJson: encodeShares(shares),
      debtsJson: encodeDebts(debtsOf(shares)),
      removed: false,
      dateCreated: DateTime.now(),
    );
    split = await _saveAligned(split!.copyWith(
      paymentFk: Value(payment.transactionPk),
      question: Value(null),
    ));
    await _reconcile();
  });
  await _rememberPayee(payeeOf(payment), friendId);
  splitwiseChanged.value++;
  return split!;
}

/// The user said that a payment is a payback
Future<void> confirmPayback(String transactionPk, int friendId) async {
  Split? split = await inMessageQueue(() async {
    Transaction? payment = await _transaction(transactionPk);
    if (payment == null || await getSplitOf(transactionPk) != null) return null;
    return await linkPayback(payment, friendId);
  });
  if (split != null) await notifyPayback(split);
}

Future<void> notifyPayback(Split split) async {
  if (split.paymentFk == null) return;
  bool isIncome = toCents(split.myPaid) == 0;
  await showSplitNotification(
    split.paymentFk!,
    title: "${paybackTitle(split)}: ${money(split.cost, split.currency)}",
    body: (isIncome ? "Not counted as income." : "Not counted as spending.") +
        (split.isInSplitwise
            ? " It's already in Splitwise."
            : isSplitwiseConnected
                ? " Not in Splitwise yet."
                : ""),
    payload: "openSplit?transactionPk=$splitPrefix${split.splitPk}",
    actions: {
      if (isSplitwiseConnected && !split.isInSplitwise)
        "post": "Record in Splitwise"
    },
  );
}

/// Before a payment from the bank is added as a normal one: Splitwise may have
/// said earlier that the user paid for it
Future<Split?> linkExpectedPayment(Transaction payment) async {
  if (payment.income) return null;
  DateTime date = payment.dateCreated;
  List<Split> expected = (await getAllSplits())
      .where((split) =>
          !split.isPayback &&
          !split.removed &&
          split.paymentFk == null &&
          split.question == null &&
          split.currency == "inr" &&
          sameMoney(split.myPaid, payment.amount.abs()) &&
          split.date.difference(date).abs() < _expenseWindow)
      .toList();
  if (expected.length != 1) return null;
  Split split = expected.single;
  await database.transaction(() async {
    await _saveAligned(split.copyWith(paymentFk: Value(payment.transactionPk)));
    await _reconcile();
  });
  return await getSplit(split.splitPk);
}

Future<void> notifyExpectedPayment(Split split) => showSplitNotification(
      split.splitPk,
      title: "Only ${money(split.myShare, split.currency)} of "
          "${split.description} is yours",
      body: "Your payment of ${money(split.myPaid, split.currency)} was split "
          "in Splitwise.",
      payload: "openSplit?transactionPk=$splitPrefix${split.splitPk}",
    );

/// The same payback, added from the bank's message or by hand before it was in
/// Splitwise
Future<Split?> _knownPayback(SplitwiseExpense expense) async {
  Split split = _newSplit(expense);
  return (await getAllSplits())
      .where((other) =>
          other.isPayback &&
          !other.isInSplitwise &&
          other.paybackFriend?.id == split.paybackFriend?.id &&
          other.currency == expense.currency &&
          sameMoney(other.cost, expense.cost) &&
          (toCents(other.myPaid) == 0) == (toCents(split.myPaid) == 0) &&
          other.date.difference(expense.date).abs() < _paybackWindow)
      .firstOrNull;
}

Future<SplitNews?> _takeInPayback(
    SplitwiseExpense expense, SplitShare mine, bool byMe) async {
  Split split = _newSplit(expense);
  int? friendId = split.paybackFriend?.id;
  bool isIncome = toCents(mine.paid) == 0;

  List<Transaction> possible = await _findPayments(
      expense.cost, expense.currency, expense.date,
      window: _paybackWindow, income: isIncome);
  // The amount alone could be a coincidence
  List<Transaction> fromFriend = possible.where((payment) {
    String? payee = payeeOf(payment);
    return payee != null &&
        (_friendPayees()[payeeKey(payee)] == friendId ||
            fitOfPerson(payee, split.paybackFriend?.name ?? "") !=
                NameFit.none);
  }).toList();
  if (fromFriend.length == 1) {
    split = split.copyWith(paymentFk: Value(fromFriend.single.transactionPk));
    await _rememberPayee(payeeOf(fromFriend.single), friendId);
  } else if (possible.isNotEmpty)
    split = split.copyWith(question: Value(SplitQuestion.howPaidBack));
  split = (await _saveAligned(split))!;
  if (split.question != null) return _paybackQuestion(split);
  if (byMe) return null;
  return (
    title: "${paybackTitle(split)}: ${money(split.cost, split.currency)}",
    body: "Recorded in Splitwise" +
        (groupName(split.groupId) == null
            ? "."
            : ", in ${groupName(split.groupId)}."),
    splitPk: split.splitPk,
    spending: null,
  );
}

SplitNews _paybackQuestion(Split split) => (
      title: toCents(split.myPaid) > 0
          ? "How did you pay ${_namesOf([split.paybackFriend!])} back?"
          : "How did ${_namesOf([split.paybackFriend!])} pay you back?",
      body: "Splitwise has a payback of ${money(split.cost, split.currency)}, "
          "but no bank payment was matched to it. Tap to choose one, or to say "
          "it was cash.",
      splitPk: split.splitPk,
      spending: null,
    );

/// Those that no bank message came for
Future<List<SplitNews>> _askAboutPaybacks() async {
  List<SplitNews> questions = [];
  for (Split split in await getAllSplits()) {
    if (!split.isPayback ||
        split.paymentFk != null ||
        split.question != null ||
        split.removed ||
        split.paybackFriend == null ||
        DateTime.now().difference(split.dateCreated) < _waitForPayback)
      continue;
    split = split.copyWith(question: Value(SplitQuestion.howPaidBack));
    await _save(split);
    questions.add(_paybackQuestion(split));
  }
  return questions;
}

/// It was something else after all
Future<void> undoPayback(Split split) => inMessageQueue(() async {
      await database.transaction(() async {
        Transaction? payment = await _transaction(split.paymentFk);
        String? payee = payment == null ? null : payeeOf(payment);
        if (payee != null)
          await sharedPreferences.setString(_payeesKey,
              json.encode(_friendPayees()..remove(payeeKey(payee))));
        if (split.isInSplitwise && payment != null) {
          // Splitwise's payback stays, but this wasn't the money for it
          TransactionCategory category =
              await fallbackCategory(isIncome: payment.income);
          await database.createOrUpdateTransaction(payment.copyWith(
            name: nameOfPayee(payment) ?? category.name,
            categoryFk: category.categoryPk,
          ));
          await _saveAligned(split.copyWith(
            paymentFk: Value(null),
            question: Value(SplitQuestion.howPaidBack),
          ));
        } else
          await _undo(split);
        await _reconcile();
      });
      splitwiseChanged.value++;
    });

/// Money that didn't go through a bank account in the app, such as cash
Future<void> recordPayback(
    {required SplitwisePerson friend,
    required double amount,
    required String currency,
    required bool byFriend}) async {
  SplitwisePerson me = splitMe();
  // Friends who aren't linked can't be posted
  bool post = isSplitwiseConnected && !isOwnFriend(friend.id);
  List<SplitShare> shares = [
    SplitShare(
      id: me.id,
      name: me.name,
      isMe: true,
      paid: byFriend ? 0 : amount,
      owed: byFriend ? amount : 0,
    ),
    SplitShare(
      id: friend.id,
      name: friend.name,
      paid: byFriend ? amount : 0,
      owed: byFriend ? 0 : amount,
    ),
  ];
  String splitPk = uuid.v4();
  await inMessageQueue(() => database.transaction(() async {
        await _saveAligned(Split(
          splitPk: splitPk,
          description: "Payment",
          cost: amount,
          currency: currency,
          date: DateTime.now(),
          isPayback: true,
          status: post ? SplitStatus.posting : SplitStatus.notPosted,
          sharesJson: encodeShares(shares),
          debtsJson: encodeDebts(debtsOf(shares)),
          question: SplitQuestion.answered,
          removed: false,
          dateCreated: DateTime.now(),
        ));
        await _reconcile();
      }));
  if (post) await postSplit(splitPk);
}
