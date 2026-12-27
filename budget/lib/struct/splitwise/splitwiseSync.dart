part of 'splitService.dart';

// Getting changes from Splitwise and sending the user's own.

const String _keyName = "splitwiseKey";
const String _meKey = "splitwiseMe";
const String _friendsKey = "splitwiseFriends";
const String _groupsKey = "splitwiseGroups";

/// Expenses from before are left out, so that past months don't change
const String _sinceKey = "splitwiseConnectedSince";
const String _updatedKey = "splitwiseUpdated";
const String _errorKey = "splitwiseError";
const String _lastSyncKey = "splitwiseLastSync";

/// How far a bank payment and an expense in Splitwise can be apart. People
/// often add an expense a day or two later.
const Duration _expenseWindow = Duration(days: 3);

// Encrypted, and left out of Android's backups in backup_rules.xml
const FlutterSecureStorage _secureStorage = FlutterSecureStorage();

@visibleForTesting
SplitwiseApi Function(String key) makeSplitwiseApi = SplitwiseApi.new;

// ---- The connection ----

SplitwisePerson? splitwiseMe() {
  String? saved = sharedPreferences.getString(_meKey);
  return saved == null ? null : SplitwisePerson.fromJson(json.decode(saved));
}

bool get isSplitwiseConnected => sharedPreferences.containsKey(_meKey);

/// Why the last sync didn't work, null if it did
String? get splitwiseError => sharedPreferences.getString(_errorKey);

DateTime? get lastSplitwiseSync {
  int? time = sharedPreferences.getInt(_lastSyncKey);
  return time == null ? null : DateTime.fromMillisecondsSinceEpoch(time);
}

DateTime? get _connectedSince =>
    DateTime.tryParse(sharedPreferences.getString(_sinceKey) ?? "")?.toLocal();

List<SplitwisePerson> splitwiseFriends() => [
      for (dynamic friend
          in json.decode(sharedPreferences.getString(_friendsKey) ?? "[]"))
        SplitwisePerson.fromJson(friend)
    ];

List<SplitwiseGroup> splitwiseGroups() => [
      for (dynamic group
          in json.decode(sharedPreferences.getString(_groupsKey) ?? "[]"))
        SplitwiseGroup.fromJson(group)
    ];

Future<void> _saveFriends(List<SplitwisePerson> friends) =>
    sharedPreferences.setString(_friendsKey,
        json.encode([for (SplitwisePerson friend in friends) friend.toJson()]));

Future<SplitwiseApi> _requireApi() async {
  String? key;
  if (isSplitwiseConnected) {
    try {
      key = await _secureStorage.read(key: _keyName);
    } on PlatformException catch (e) {
      print("Could not read the Splitwise key: " + e.toString());
    }
  }
  if (key == null)
    throw SplitwiseException("Connect to Splitwise again.", keyRejected: true);
  return makeSplitwiseApi(key);
}

/// Throws a [SplitwiseException] if the key doesn't work
Future<void> connectSplitwise(String key) async {
  key = key.trim();
  SplitwiseApi api = makeSplitwiseApi(key);
  SplitwisePerson me = await api.currentUser();
  DateTime since = (api.serverTime ?? DateTime.now()).toUtc();
  List<SplitwisePerson> friends = await api.friends();
  SplitwisePerson? before = splitwiseMe();
  // After restoring a backup, what happened since then is picked up
  List<Split> known = (await getAllSplits())
      .where((split) =>
          split.isInSplitwise &&
          split.shares.any((share) => share.isMe && share.id == me.id))
      .toList();
  if (known.isNotEmpty)
    since = known
        .map((split) => split.dateCreated)
        .reduce((a, b) => a.isAfter(b) ? a : b)
        .toUtc();
  await _secureStorage.write(key: _keyName, value: key);
  if (before?.id != me.id || !sharedPreferences.containsKey(_sinceKey)) {
    await sharedPreferences.setString(_sinceKey, since.toIso8601String());
    await sharedPreferences.setString(_updatedKey, since.toIso8601String());
  }
  await sharedPreferences.setString(_meKey, json.encode(me.toJson()));
  await _moveToSplitwise(me, friends);
  await setSplitwiseSyncInBackground(true);
  await syncSplitwise();
}

/// What was added stays, and can go on without Splitwise
Future<void> disconnectSplitwise() async {
  await _keepSplitwiseFriends();
  await setSplitwiseSyncInBackground(false);
  await _secureStorage.delete(key: _keyName);
  for (String key in [_meKey, _friendsKey, _groupsKey, _errorKey, _lastSyncKey])
    await sharedPreferences.remove(key);
  splitwiseChanged.value++;
}

// ---- One request at a time ----

Future<void> _network = Future.value();

/// Otherwise an expense could be found in Splitwise while the answer to posting
/// it is still on its way, and be added twice
Future<T> _inNetworkQueue<T>(Future<T> Function() action) {
  Completer<T> completer = Completer();
  _network = _network.then((_) async {
    try {
      completer.complete(await action());
    } catch (e, stackTrace) {
      completer.completeError(e, stackTrace);
    }
  });
  return completer.future;
}

// ---- Getting changes ----

typedef SplitNews = ({
  String title,
  String body,
  String splitPk,

  /// Set if the category can be changed from the notification
  Transaction? spending,
});

Future<bool>? _running;

/// Returns whether it worked. The reason is in [splitwiseError] otherwise.
Future<bool> syncSplitwise({bool notify = true}) =>
    _running ??= _inNetworkQueue(() => _sync(notify: notify))
        .whenComplete(() => _running = null);

Future<bool> _sync({required bool notify}) async {
  await sharedPreferences.reload();
  SplitwisePerson? me = splitwiseMe();
  if (me == null) return false;
  try {
    SplitwiseApi api = await _requireApi();
    DateTime updated = DateTime.parse(
        sharedPreferences.getString(_updatedKey) ??
            DateTime.now().toUtc().toIso8601String());
    // A little overlap, what is known already doesn't change anything
    List<SplitwiseExpense> expenses = await api.expensesUpdatedAfter(
        updated.subtract(Duration(minutes: 2)), me.id);
    var [friends as List<SplitwisePerson>, groups as List<SplitwiseGroup>] =
        await Future.wait([api.friends(), api.groups()]);

    expenses.sort((a, b) => a.updatedAt.compareTo(b.updatedAt));
    List<SplitNews> news = await inMessageQueue(() async {
      List<SplitNews> news = [];
      await database.transaction(() async {
        for (SplitwiseExpense expense in expenses)
          if (await _takeIn(expense, me.id) case SplitNews item) news.add(item);
        news.addAll(await _askAboutPaybacks());
        await _saveFriends(friends);
        await sharedPreferences.setString(_groupsKey,
            json.encode([for (SplitwiseGroup group in groups) group.toJson()]));
        await _reconcile();
      });
      return news;
    });
    if (expenses.isNotEmpty && expenses.last.updatedAt.isAfter(updated))
      await sharedPreferences.setString(
          _updatedKey, expenses.last.updatedAt.toUtc().toIso8601String());
    await sharedPreferences.setInt(
        _lastSyncKey, DateTime.now().millisecondsSinceEpoch);
    await sharedPreferences.remove(_errorKey);
    if (notify) await _notifyNews(news);
    return true;
  } on SplitwiseException catch (e) {
    await sharedPreferences.setString(_errorKey, e.message);
    return false;
  } catch (e, stackTrace) {
    print("Could not sync with Splitwise: $e\n$stackTrace");
    await sharedPreferences.setString(
        _errorKey, "Splitwise's answer could not be used: $e");
    return false;
  } finally {
    splitwiseChanged.value++;
  }
}

/// The user's own expense that was sent, but whose answer never arrived
bool _isSameExpense(Split split, SplitwiseExpense expense, int me) {
  if (split.isInSplitwise || split.firstTried == null || expense.isDeleted)
    return false;
  if (expense.createdBy != me ||
      expense.isPayback != split.isPayback ||
      expense.currency != split.currency ||
      !sameMoney(expense.cost, split.cost) ||
      expense.createdAt
          .isBefore(split.firstTried!.subtract(Duration(minutes: 5))))
    return false;
  return (split.isPayback || expense.description == split.description) &&
      _hasSameShares(split, expense);
}

/// A split that was only saved in the app, or couldn't be posted, and that
/// somebody then added in Splitwise itself
bool _wasAddedByHand(Split split, SplitwiseExpense expense, int me) =>
    !split.isInSplitwise &&
    !split.isPayback &&
    !expense.isPayback &&
    split.status != SplitStatus.posting &&
    expense.currency == split.currency &&
    expense.date.difference(split.date).abs() < _expenseWindow &&
    (sameMoney(expense.cost, split.cost) && _hasSameShares(split, expense) ||
        _isWhatFriendPaid(split, expense, me));

/// For what a friend paid, only the user's own share is known here
bool _isWhatFriendPaid(Split split, SplitwiseExpense expense, int me) {
  bool isPaid(SplitShare share) => toCents(share.paid) != 0;
  List<SplitShare> payers = split.shares.where(isPaid).toList();
  List<SplitShare> payersThere = expense.shares.where(isPaid).toList();
  return payers.length == 1 &&
      payersThere.length == 1 &&
      payers.single.id != me &&
      payers.single.id == payersThere.single.id &&
      split.shares.length == 2 &&
      expense.shares.any(
          (share) => share.id == me && sameMoney(share.owed, split.myShare));
}

bool _hasSameShares(Split split, SplitwiseExpense expense) {
  Map<int, (int, int)> cents(List<SplitShare> shares) => {
        for (SplitShare share in shares)
          if (toCents(share.owed) != 0 || toCents(share.paid) != 0)
            share.id: (toCents(share.paid), toCents(share.owed))
      };
  return mapEquals(cents(expense.shares), cents(split.shares));
}

Split _withExpense(Split split, SplitwiseExpense expense) => split.copyWith(
      splitwiseId: Value(expense.id),
      // A group that only exists in the app isn't lost by posting
      groupId: Value(expense.groupId ??
          (isOwnGroup(split.groupId) ? split.groupId : null)),
      description: expense.description,
      cost: expense.cost,
      currency: expense.currency,
      isPayback: expense.isPayback,
      status: SplitStatus.posted,
      error: Value(null),
      sharesJson: encodeShares(expense.shares),
      // Splitwise can leave them out for the simplest ones
      debtsJson: encodeDebts(
          expense.debts.isEmpty ? debtsOf(expense.shares) : expense.debts),
    );

String money(double amount, String currency) => currency == "inr"
    ? formatRupees(amount)
    : "${currency.toUpperCase()} ${amount.toStringAsFixed(2)}";

String? groupName(int? groupId) => groupId == null
    ? null
    : splitGroups().where((group) => group.id == groupId).firstOrNull?.name;

/// Applies one expense from Splitwise. Returns what the user should know.
Future<SplitNews?> _takeIn(SplitwiseExpense expense, int me) async {
  SplitShare? mine =
      expense.shares.where((share) => share.id == me).firstOrNull;
  bool involvesMe =
      mine != null && (toCents(mine.paid) != 0 || toCents(mine.owed) != 0);
  bool byMe = (expense.updatedBy ?? expense.createdBy) == me;
  Split? split = await (database.select(database.splits)
        ..where((s) => s.splitwiseId.equals(expense.id)))
      .getSingleOrNull();

  if (split == null) {
    if (expense.isDeleted || !involvesMe) return null;
    split = (await getAllSplits())
        .where((split) =>
            _isSameExpense(split, expense, me) ||
            _wasAddedByHand(split, expense, me))
        .firstOrNull;
    if (split != null) {
      await _saveAligned(_withExpense(split, expense));
      return null;
    }
    if (expense.isPayback) {
      Split? known = await _knownPayback(expense);
      if (known != null) {
        await _saveAligned(_withExpense(known, expense));
        return null;
      }
    }
    if (expense.createdAt.isBefore(_connectedSince!.toUtc())) return null;
    return expense.isPayback
        ? await _takeInPayback(expense, mine, byMe)
        : await _takeInExpense(expense, mine, byMe);
  }

  if (expense.isDeleted || !involvesMe) {
    if (split.removed) {
      await _undo(split);
      return null;
    }
    // The money still arrived in the bank, so only the entry is gone
    if (split.isPayback && split.paymentFk != null) {
      await _saveAligned(split.copyWith(
        splitwiseId: Value(null),
        status: SplitStatus.notPosted,
        firstTried: Value(null),
      ));
      return null;
    }
    await _undo(split);
    return byMe
        ? null
        : (
            title: "${split.description} was removed from Splitwise",
            body: split.paymentFk == null
                ? "Your share no longer counts as spending."
                : "Your payment counts in full again.",
            splitPk: split.splitPk,
            spending: null,
          );
  }

  // The user's change wasn't sent yet, so it is newer than this
  if (split.status != SplitStatus.posted && split.status != SplitStatus.posting)
    return null;
  Split updated = _withExpense(split, expense);
  if (updated == split) return null;
  double shareBefore = split.myShare;
  Transaction? spending = await _transaction(split.spendingFk);
  if (spending != null &&
      spending.name == split.description &&
      split.description != updated.description)
    await database.createOrUpdateTransaction(
        spending.copyWith(name: updated.description));
  await _saveAligned(updated);
  if (byMe || split.removed || sameMoney(shareBefore, updated.myShare))
    return null;
  return (
    title: "${updated.description} changed in Splitwise",
    body: "Your share is now ${money(updated.myShare, updated.currency)} "
        "instead of ${money(shareBefore, updated.currency)}.",
    splitPk: updated.splitPk,
    spending: null,
  );
}

/// Saves it first, because [_align] only writes what it changed itself
Future<Split?> _saveAligned(Split split) async {
  await _save(split);
  return await _align(split);
}

Split _newSplit(SplitwiseExpense expense) => _withExpense(
      Split(
        splitPk: uuid.v4(),
        description: "",
        cost: 0,
        currency: "",
        date: expense.date,
        isPayback: false,
        status: SplitStatus.posted,
        sharesJson: "[]",
        debtsJson: "[]",
        removed: false,
        dateCreated: DateTime.now(),
      ),
      expense,
    );

Future<SplitNews?> _takeInExpense(
    SplitwiseExpense expense, SplitShare mine, bool byMe) async {
  Split split = _newSplit(expense);
  if (toCents(mine.paid) > 0) {
    List<Transaction> possible =
        await _findPayments(mine.paid, expense.currency, expense.date);
    if (possible.length == 1)
      split = split.copyWith(paymentFk: Value(possible.single.transactionPk));
    else if (possible.length > 1)
      split = split.copyWith(question: Value(SplitQuestion.whichPayment));
  }
  if (split.paymentFk == null &&
      split.question == null &&
      toCents(mine.owed) > 0) {
    // With what Splitwise says it was for
    var (categoryPk, subCategoryPk) = await _labelFor(split, expense.category);
    split = split.copyWith(
      spendingFk: Value(await _setLeg(null, (
        amount: -mine.owed,
        walletPk: (await _splitwiseWallet(expense.currency)).walletPk,
        title: expense.description,
        categoryFk: categoryPk,
        subCategoryFk: subCategoryPk,
        date: expense.date,
        pairedWith: null,
      ))),
    );
  }
  split = (await _saveAligned(split))!;

  String share = money(mine.owed, expense.currency);
  String? group = groupName(expense.groupId);
  String where = group == null ? "" : " in $group";
  if (split.question == SplitQuestion.whichPayment)
    return (
      title: "Which payment was ${expense.description}?",
      body: "Splitwise says you paid ${money(mine.paid, expense.currency)}"
          "$where, and more than one payment fits. Tap to choose.",
      splitPk: split.splitPk,
      spending: null,
    );
  if (split.paymentFk != null)
    return (
      title: "Only $share of ${expense.description} is yours",
      body: "Your payment of ${money(mine.paid, expense.currency)} was split "
          "in Splitwise$where.",
      splitPk: split.splitPk,
      spending: null,
    );
  if (byMe) return null;
  List<SplitShare> payers =
      expense.shares.where((share) => toCents(share.paid) > 0).toList();
  return (
    title: "Your share of ${expense.description}: $share",
    body: "${_namesOf(payers)} paid "
        "${money(expense.cost, expense.currency)}$where.",
    splitPk: split.splitPk,
    spending: await _transaction(split.spendingFk),
  );
}

/// Payments that an expense in Splitwise can be about
Future<List<Transaction>> _findPayments(
    double amount, String currency, DateTime date,
    {Duration window = _expenseWindow, bool income = false}) async {
  Map<String, TransactionWallet> wallets = {
    for (TransactionWallet wallet in await database.getAllWallets())
      wallet.walletPk: wallet
  };
  String? splitwisePk = (await _findSplitwiseWallet(currency))?.walletPk;
  Set<String?> taken = {
    for (Split split in await getAllSplits()) ...[
      split.paymentFk,
      split.spendingFk
    ]
  };
  // Dates picked by hand have no useful time
  DateTime day = DateTime(date.year, date.month, date.day);
  List<Transaction> possible = (await (database.select(database.transactions)
            ..where((t) =>
                t.income.equals(income) &
                t.paid.equals(true) &
                t.type.isNull() &
                t.categoryFk.equals(_notCounted).not() &
                t.dateCreated.isBetweenValues(
                    day.subtract(window), day.add(window + Duration(days: 1)))))
          .get())
      .where((t) =>
          sameMoney(paidAmount(t), amount) &&
          wallets[t.walletFk]?.currency == currency &&
          t.walletFk != splitwisePk &&
          !taken.contains(t.transactionPk))
      .toList();
  List<Transaction> sameDay = possible
      .where((t) =>
          t.dateCreated.isAfter(day.subtract(Duration(hours: 6))) &&
          t.dateCreated.isBefore(day.add(Duration(hours: 30))))
      .toList();
  return sameDay.length == 1 ? sameDay : possible;
}

/// For the page where the user answers which payment it was
Future<List<Transaction>> findPaymentsForSplit(Split split) => _findPayments(
      split.isPayback ? split.cost : split.myPaid,
      split.currency,
      split.date,
      window: Duration(days: 15),
      income: split.isPayback && toCents(split.myPaid) == 0,
    );

/// The user's answer. Null if none of them, for example because it was cash.
Future<void> answerWhichPayment(Split split, Transaction? payment) =>
    inMessageQueue(() => database.transaction(() async {
          Split? current = await getSplit(split.splitPk);
          if (current == null) return;
          await _saveAligned(current.copyWith(
            paymentFk: Value(payment?.transactionPk),
            question: Value(SplitQuestion.answered),
          ));
          if (payment != null && current.isPayback)
            await _rememberPayee(payeeOf(payment), current.paybackFriend?.id);
          await _reconcile();
        }));

// ---- Sending ----

/// Sends a split or payback to Splitwise, or tries again. How it went is saved
/// in the split. Returns whether it worked.
Future<bool> postSplit(String splitPk) => _inNetworkQueue(() async {
      SplitwisePerson? me = splitwiseMe();
      Split? split = await getSplit(splitPk);
      if (split == null || split.removed) return false;
      DateTime? firstTried = split.firstTried;
      Future<void> change(Split Function(Split) edit) =>
          inMessageQueue(() => database.transaction(() async {
                Split? current = await getSplit(splitPk);
                if (current != null) await _saveAligned(edit(current));
              }));

      await change((split) => split.copyWith(
            status: SplitStatus.posting,
            error: Value(null),
            firstTried: Value(firstTried ?? DateTime.now()),
          ));
      try {
        if (me == null)
          throw SplitwiseException("Connect to Splitwise first.",
              keyRejected: true);
        for (SplitShare share in split.shares)
          if (!share.isMe && share.id < 0)
            throw SplitwiseException(
                "Link ${share.name} to a friend in Splitwise first.");
        int? groupId = isOwnGroup(split.groupId) ? null : split.groupId;
        SplitwiseApi api = await _requireApi();
        SplitwiseExpense? posted;
        if (!split.isInSplitwise && firstTried != null) {
          // The first try may have arrived, only its answer didn't
          Set<int?> known = {
            for (Split split in await getAllSplits()) split.splitwiseId
          };
          posted = (await api.expensesUpdatedAfter(
                  firstTried.subtract(Duration(minutes: 5)), me.id))
              .where((expense) =>
                  !known.contains(expense.id) &&
                  _isSameExpense(split, expense, me.id))
              .firstOrNull;
        }
        posted ??= split.isInSplitwise
            ? await api.updateExpense(
                split.splitwiseId!,
                description: split.description,
                cost: split.cost,
                currency: split.currency,
                date: split.date,
                groupId: groupId,
                shares: split.shares,
                me: me.id,
              )
            : await api.createExpense(
                description: split.isPayback ? "Payment" : split.description,
                cost: split.cost,
                currency: split.currency,
                date: split.date,
                groupId: groupId,
                shares: split.shares,
                isPayback: split.isPayback,
                me: me.id,
              );
        if (split.isPayback && !posted.isPayback) {
          // It would look like something that was bought
          await api.deleteExpense(posted.id);
          throw SplitwiseException(
              "Splitwise only takes paybacks in its own app. Record it there "
              "and it will be matched to this one.");
        }
        await change((split) => _withExpense(split, posted!));
        try {
          await _saveFriends(await api.friends());
          await inMessageQueue(() => database.transaction(_reconcile));
        } catch (e) {
          // The next sync does it
          print("Could not update balances: " + e.toString());
        }
        return true;
      } catch (e) {
        await change((split) => split.copyWith(
              status: SplitStatus.failed,
              error: Value(e is SplitwiseException
                  ? e.message
                  : "Something went wrong: $e"),
            ));
        await _notifyFailed(splitPk);
        return false;
      } finally {
        splitwiseChanged.value++;
      }
    });

// ---- Notifications ----

Future<void> _notifyNews(List<SplitNews> news) async {
  // After a trip there can be dozens
  if (news.length > 4) {
    await showSplitNotification(
      "splitwiseNews",
      title: "${news.length} changes from Splitwise",
      body: news.take(5).map((item) => item.title).join("\n"),
      payload: "openFriends",
    );
    return;
  }
  for (SplitNews item in news) {
    if (item.spending != null)
      await showTransactionNotification(
          item.spending!, (title: item.title, body: item.body),
          alert: true);
    else
      await showSplitNotification(
        item.splitPk,
        title: item.title,
        body: item.body,
        payload: "openSplit?transactionPk=$splitPrefix${item.splitPk}",
      );
  }
}

Future<void> _notifyFailed(String splitPk) async {
  Split? split = await getSplit(splitPk);
  if (split == null) return;
  await showSplitNotification(
    splitPk,
    title: "${split.isPayback ? paybackTitle(split) : split.description} "
        "wasn't posted to Splitwise",
    body: split.error ?? "",
    payload: "openSplit?transactionPk=$splitPrefix$splitPk",
    actions: {"retry": "Retry"},
  );
}

/// From a button in a notification
Future<void> handleSplitAction(String splitPk, String action) async {
  if (action == "retry" || action == "post") {
    if (await postSplit(splitPk)) {
      Split? split = await getSplit(splitPk);
      await showSplitNotification(
        splitPk,
        title: "Posted to Splitwise",
        body: split == null
            ? ""
            : split.isPayback
                ? paybackTitle(split)
                : split.description,
        payload: "openSplit?transactionPk=$splitPrefix$splitPk",
        alert: false,
      );
    }
  }
}

/// For removing all data
Future<void> forgetSplitwise() async {
  _transactionChanges?.cancel();
  _alignTimer?.cancel();
  await _network;
  try {
    await setSplitwiseSyncInBackground(false);
    await _secureStorage.delete(key: _keyName);
  } catch (e) {
    print("Could not remove the Splitwise key: " + e.toString());
  }
}
