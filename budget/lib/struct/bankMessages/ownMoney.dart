part of 'bankMessageService.dart';

// The user's own accounts, and money that only moves between them.
//
// Card bills and transfers get Cashew's "Balance correction" category, which
// changes the account's balance but doesn't count as spending or income.

const String _notCounted = "0";
const String _accountsKey = "bankMessagesAccounts";
const String _ownPayeesKey = "bankMessagesOwnPayees";
const String _accountLine = "\nA/c ";
const String _transferTitle = "Transfer between my accounts";
const String _cardBillTitle = "Credit card bill";

String _titleOf(OwnMove move) =>
    move == OwnMove.cardBill ? _cardBillTitle : _transferTitle;

// ---- Accounts ----

Map<String, dynamic> _knownAccounts() =>
    json.decode(sharedPreferences.getString(_accountsKey) ?? "{}");

String _accountKey(BankAccount account) =>
    "${account.bank}|${account.type.name}|${account.ending ?? ""}";

Future<void> _rememberAccount(BankAccount account, String walletPk) async {
  Map<String, dynamic> known = _knownAccounts();
  if (known[_accountKey(account)] == walletPk) return;
  known[_accountKey(account)] = walletPk;
  await sharedPreferences.setString(_accountsKey, json.encode(known));
}

/// The account in the app for a bank account or card, null if it has none yet.
/// Remembered, so that the user can call it whatever they like.
TransactionWallet? _findAccount(
    BankAccount account, List<TransactionWallet> wallets) {
  Map<String, dynamic> known = _knownAccounts();
  TransactionWallet? byPk(dynamic pk) =>
      wallets.where((wallet) => wallet.walletPk == pk).firstOrNull;

  Set<String> taken = {};
  for (MapEntry<String, dynamic> entry in known.entries) {
    var [bank, type, ending] = entry.key.split("|");
    if (ending != "") taken.add(entry.value);
    if (bank != account.bank || type != account.type.name) continue;
    if (ending == (account.ending ?? "") ||
        ending != "" &&
            account.ending != null &&
            sameEnding(ending, account.ending!)) {
      TransactionWallet? wallet = byPk(entry.value);
      if (wallet != null) return wallet;
    }
  }

  // The card's number is not the account's, so any account at the bank will do
  BankAccount wanted = account.type == BankAccountType.debitCard
      ? BankAccount(bank: account.bank, type: BankAccountType.account)
      : account;
  if (wanted.ending != null) {
    for (AccountFit fit in [AccountFit.sameNumber, AccountFit.sameBank])
      for (TransactionWallet wallet in wallets)
        if (fitOfName(wallet.name, wanted) == fit &&
            (fit == AccountFit.sameNumber || !taken.contains(wallet.walletPk)))
          return wallet;
    return null;
  }
  for (MapEntry<String, dynamic> entry in known.entries) {
    var [bank, type, _] = entry.key.split("|");
    if (bank != wanted.bank || type != wanted.type.name) continue;
    TransactionWallet? wallet = byPk(entry.value);
    if (wallet != null) return wallet;
  }
  return wallets
      .where((wallet) => fitOfName(wallet.name, wanted) == AccountFit.sameBank)
      .firstOrNull;
}

/// The account in the app that a payment belongs to. Created for a bank account
/// or card that wasn't seen before.
Future<String> _accountFor(ParsedBankMessage parsed) async {
  BankAccount? account = parsed.account;
  // Wallet apps are not a bank account
  if (account == null) return await _selectedRupeeAccount();
  // Otherwise the app's totals would stay in the currency of the phone's region
  await correctAccountCurrency(evenIfEmpty: true);
  List<TransactionWallet> wallets = (await database.getAllWallets())
      .where((wallet) => wallet.currency == _rupees)
      .toList();
  TransactionWallet? wallet = _findAccount(account, wallets);
  BankAccount named = account.type == BankAccountType.debitCard
      ? BankAccount(bank: account.bank, type: BankAccountType.account)
      : account;
  if (wallet == null) {
    int rowId = await database.createOrUpdateWallet(
      insert: true,
      TransactionWallet(
        walletPk: "-1",
        name: named.name,
        dateCreated: DateTime.now(),
        order: (await database.getAllWallets()).length,
        currency: _rupees,
        dateTimeModified: null,
        decimals: 2,
      ),
    );
    wallet = await database.getWalletFromRowId(rowId);
  } else if (named.ending != null &&
      wallet.name == BankAccount(bank: named.bank, type: named.type).name) {
    // Created from a message that didn't have the number
    await database.createOrUpdateWallet(wallet.copyWith(name: named.name));
  }
  await _rememberAccount(account, wallet.walletPk);
  if (parsed.debitCard != null)
    await _rememberAccount(
        BankAccount(
            bank: account.bank,
            type: BankAccountType.debitCard,
            ending: parsed.debitCard),
        wallet.walletPk);
  return wallet.walletPk;
}

// ---- Own names ----

/// Names and UPI IDs that are the user's own, with when that became known
Map<String, dynamic> _ownPayees() =>
    json.decode(sharedPreferences.getString(_ownPayeesKey) ?? "{}");

Future<void> _rememberOwnPayee(String? payee) async {
  if (payee == null || payeeKey(payee).length < 4) return;
  if (findKnownShop(payee)?.name != null || isCardBillPayee(payee)) return;
  Map<String, dynamic> own = _ownPayees();
  own[payeeKey(payee)] = DateTime.now().millisecondsSinceEpoch;
  await sharedPreferences.setString(_ownPayeesKey, json.encode(own));
}

Future<void> _forgetOwnPayee(String? payee) async {
  if (payee == null) return;
  await sharedPreferences.setString(
      _ownPayeesKey, json.encode(_ownPayees()..remove(payeeKey(payee))));
}

bool _isOwnPayee(String payee, List<LabelledPayment> history) {
  dynamic since = _ownPayees()[payeeKey(payee)];
  if (since == null) return false;
  // The user has given a payment to this payee another category since
  return !history.any((past) =>
      past.chosenByUser &&
      past.payee != null &&
      payeeKey(past.payee!) == payeeKey(payee) &&
      past.date.millisecondsSinceEpoch > since);
}

// ---- Finding the other side ----

String? _referenceIn(String note) =>
    RegExp(r"\nRef (\S+)").firstMatch(note)?.group(1);

String? _accountIn(String note) =>
    RegExp(r"\nA/c (.+)").firstMatch(note)?.group(1);

/// One side of a payment, from a message or from a transaction added before
class _Side {
  _Side({
    required this.amount,
    required this.isIncome,
    required this.date,
    required this.payee,
    required this.reference,
    required this.account,
    this.isRefund = false,
    this.isCash = false,
  });

  factory _Side.of(ParsedBankMessage parsed, String? payee) => _Side(
        amount: parsed.amount,
        isIncome: parsed.isIncome,
        date: parsed.date,
        payee: payee,
        reference: parsed.reference,
        account: parsed.account?.name,
        isRefund: parsed.isRefund,
        isCash: parsed.isCashWithdrawal,
      );

  final double amount;
  final bool isIncome;
  final DateTime date;
  final String? payee;
  final String? reference;
  final String? account;
  final bool isRefund;
  final bool isCash;

  late final bool isShop =
      isCash || payee != null && findKnownShop(payee!)?.name != null;
}

/// Whether money left one of the user's accounts and arrived in another. Being
/// certain needs the same reference number, otherwise the amount, the time and
/// two different accounts have to fit.
bool _isTransfer(_Side a, _Side b) {
  if (a.isIncome == b.isIncome || a.isRefund || b.isRefund) return false;
  if ((a.amount - b.amount).abs() >= 0.005) return false;
  // The same account means that the payment came back
  if (a.account != null && a.account == b.account) return false;
  if (a.reference != null && a.reference == b.reference)
    return a.date.difference(b.date).abs() < Duration(days: 4);
  // Both sides of a UPI payment have the same number of 12 digits
  bool isUpi(_Side side) => RegExp(r"^\d{12}$").hasMatch(side.reference ?? "");
  return !(isUpi(a) && isUpi(b)) &&
      a.account != null &&
      b.account != null &&
      !a.isShop &&
      !b.isShop &&
      a.date.difference(b.date).abs() < Duration(minutes: 10);
}

/// A payment that was added before and turns out to be the other side
Future<Transaction?> _findOtherSide(
    ParsedBankMessage parsed, String? payee) async {
  _Side side = _Side.of(parsed, payee);
  List<Transaction> nearby = await (database.select(database.transactions)
        ..where((t) =>
            t.income.equals(!parsed.isIncome) &
            t.note.like(_notePrefix + "%") &
            t.dateCreated.isBetweenValues(
                parsed.date.subtract(Duration(days: 4)),
                parsed.date.add(Duration(days: 4)))))
      .get();
  Transaction? possible;
  for (Transaction other in nearby) {
    String? otherPayee = _payeeFromNote(other.note);
    _Side otherSide = _Side(
      amount: other.amount.abs(),
      isIncome: other.income,
      date: other.dateCreated,
      payee: otherPayee,
      reference: _referenceIn(other.note),
      account: _accountIn(other.note),
      isCash: otherPayee == "Cash withdrawal",
      isRefund: other.name.toLowerCase().contains("refund"),
    );
    if (!_isTransfer(side, otherSide)) continue;
    if (side.reference != null && side.reference == otherSide.reference)
      return other;
    // Already has its other side
    if (other.categoryFk != _notCounted) possible ??= other;
  }
  return possible;
}

/// The bank's payment for a card bill, if only the card's message says that it
/// was one: "Rs 4515 debited for BILLDESK"
Future<Transaction?> _findBillPayment(ParsedBankMessage receipt) async {
  List<Transaction> sameAmount = (await (database.select(database.transactions)
            ..where((t) =>
                t.income.equals(false) &
                t.note.like(_notePrefix + "%") &
                t.dateCreated.isBetweenValues(
                    receipt.date.subtract(Duration(days: 3)),
                    receipt.date.add(Duration(hours: 1)))))
          .get())
      .where((t) => (t.amount.abs() - receipt.amount).abs() < 0.005)
      .toList();
  if (sameAmount.any((t) => t.categoryFk == _notCounted)) return null;
  List<Transaction> possible = sameAmount.where((t) {
    String? payee = _payeeFromNote(t.note);
    return payee != "Cash withdrawal" &&
        (payee == null || findKnownShop(payee)?.name == null) &&
        !(_accountIn(t.note) ?? "")
            .contains(RegExp("card", caseSensitive: false));
  }).toList();
  return possible.length == 1 ? possible.single : null;
}

// ---- Not counting ----

bool _hasAutomaticLabel(Transaction transaction) =>
    _automaticLabels()[transaction.transactionPk] ==
    _labelFingerprint(transaction);

Future<Transaction> _markAsOwnMove(
    Transaction transaction, OwnMove move) async {
  await initializeBalanceCorrectionCategory();
  Transaction changed = transaction.copyWith(
    name: _titleOf(move),
    categoryFk: _notCounted,
    subCategoryFk: Value(null),
  );
  await database.createOrUpdateTransaction(changed);
  await _rememberAutomaticLabel(changed);
  return await database.getTransactionFromPk(transaction.transactionPk);
}

/// Chosen by the user, so later payments to this payee follow it
Future<Transaction> markAsOwnTransfer(Transaction transaction) async {
  await _rememberOwnPayee(_payeeFromNote(transaction.note));
  return await _markAsOwnMove(transaction, OwnMove.transfer);
}

bool isOwnMove(Transaction transaction) =>
    transaction.categoryFk == _notCounted;

/// What the user can type in the notification instead of a category
bool _saysOwnTransfer(String typed) => RegExp(
      r"^\s*(?:(?:self|own|my|bank|internal)[ -]?)?(?:transfer|account|a/?c)s?\s*$|^\s*self\s*$",
      caseSensitive: false,
    ).hasMatch(typed);

({String title, String body}) _describeOwnMove(
    Transaction transaction, OwnMove move) {
  String amount = _formatRupees(transaction.amount.abs());
  return move == OwnMove.cardBill
      ? (
          title: "$amount credit card bill paid",
          body: "Not counted as spending. Tap Edit if that's wrong.",
        )
      : (
          title: "$amount moved between your accounts",
          body: "Not counted as spending or income. Tap Edit if that's wrong.",
        );
}

// ---- Correcting what was added before ----

/// A change to a transaction that an earlier version added differently
class PaymentCorrection {
  const PaymentCorrection({
    required this.transaction,
    required this.parsed,
    required this.move,
    required this.accountName,
    required this.labelledByUser,
  });
  final Transaction transaction;
  final ParsedBankMessage parsed;

  /// Set if it shouldn't count as spending or income
  final OwnMove? move;

  /// Set if it belongs in another account
  final String? accountName;
  final bool labelledByUser;
}

/// Reads the messages of all payments again. Nothing is changed yet.
Future<List<PaymentCorrection>> findCorrections() async {
  await sharedPreferences.reload();
  List<Transaction> added = await (database.select(database.transactions)
        ..where((t) => t.note.like(_notePrefix + "%"))
        ..orderBy([(t) => OrderingTerm.asc(t.dateCreated)]))
      .get();
  if (added.isEmpty) return [];
  List<BankMessage> messages =
      await _readInbox(added.first.dateCreated.subtract(Duration(days: 4)));

  Map<String, List<Transaction>> byReference = {};
  Map<int, List<Transaction>> withoutReference = {};
  int cents(double amount) => (amount.abs() * 100).round();
  for (Transaction transaction in added) {
    String? reference = _referenceIn(transaction.note);
    if (reference != null)
      (byReference["$reference:${transaction.income}"] ??= []).add(transaction);
    else
      (withoutReference[cents(transaction.amount)] ??= []).add(transaction);
  }

  List<(ParsedBankMessage, _Side, Transaction?)> payments = [];
  Set<String> matched = {};
  for (BankMessage message in messages) {
    ParsedBankMessage? parsed = parseBankMessage(message);
    if (parsed == null) continue;
    Transaction? transaction = parsed.reference != null
        ? byReference["${parsed.reference}:${parsed.isIncome}"]?.firstOrNull
        : (withoutReference[cents(parsed.amount)] ?? [])
            .where((t) =>
                t.income == parsed.isIncome &&
                !matched.contains(t.transactionPk) &&
                t.dateCreated.difference(parsed.date).abs() <
                    Duration(minutes: 5))
            .firstOrNull;
    if (transaction != null && !matched.add(transaction.transactionPk))
      transaction = null;
    payments.add((parsed, _Side.of(parsed, parsed.payee), transaction));
  }

  Map<int, List<_Side>> sidesByAmount = {};
  for (var (_, side, _) in payments)
    (sidesByAmount[cents(side.amount)] ??= []).add(side);
  // Bank payments that the card's message says were for its bill
  bool paidBill(ParsedBankMessage parsed, _Side side) {
    if (side.isIncome || side.isShop || parsed.account?.isCard != false)
      return false;
    bool near(DateTime receipt, DateTime payment) =>
        payment.isAfter(receipt.subtract(Duration(days: 3))) &&
        payment.isBefore(receipt.add(Duration(hours: 1)));
    List<_Side> sameAmount = sidesByAmount[cents(side.amount)]!;
    return payments.any((other) =>
        other.$1.ownMove == OwnMove.cardBill &&
        other.$1.isIncome &&
        (other.$2.amount - side.amount).abs() < 0.005 &&
        near(other.$2.date, side.date) &&
        sameAmount
                .where((payment) =>
                    !payment.isIncome &&
                    !payment.isShop &&
                    near(other.$2.date, payment.date))
                .length ==
            1);
  }

  Map<String, TransactionCategory> categoriesByPk = {
    for (TransactionCategory category
        in await database.getAllCategories(includeSubCategories: true))
      category.categoryPk: category
  };
  List<LabelledPayment> history = await _loadHistory(categoriesByPk);
  List<TransactionWallet> wallets = await database.getAllWallets();
  Set<dynamic> bankWallets = _knownAccounts().values.toSet();

  List<PaymentCorrection> corrections = [];
  for (var (parsed, side, transaction) in payments) {
    if (transaction == null) continue;
    OwnMove? move;
    if (transaction.categoryFk != _notCounted) {
      List<_Side> sameAmount = sidesByAmount[cents(side.amount)]!;
      move = (parsed.isIncome && side.isShop ? null : parsed.ownMove) ??
          (sameAmount.any((other) => _isTransfer(side, other)) ||
                  side.payee != null && _isOwnPayee(side.payee!, history)
              ? OwnMove.transfer
              : paidBill(parsed, side)
                  ? OwnMove.cardBill
                  : null);
    }
    BankAccount? account = parsed.account;
    String? accountName;
    // Payments already in a bank's account stay where the user has them
    if (account != null && !bankWallets.contains(transaction.walletFk)) {
      TransactionWallet? wallet = _findAccount(account, wallets);
      if (wallet?.walletPk != transaction.walletFk)
        accountName = wallet?.name ??
            BankAccount(
              bank: account.bank,
              type: account.isCard
                  ? BankAccountType.creditCard
                  : BankAccountType.account,
              ending: account.type == BankAccountType.debitCard
                  ? null
                  : account.ending,
            ).name;
    }
    if (move == null && accountName == null) continue;
    corrections.add(PaymentCorrection(
      transaction: transaction,
      parsed: parsed,
      move: move,
      accountName: accountName,
      labelledByUser: !_hasAutomaticLabel(transaction),
    ));
  }
  return corrections.reversed.toList();
}

/// [uncounted] are the ones that shouldn't count as spending or income any more
Future<void> applyCorrections(
  List<PaymentCorrection> corrections, {
  required Set<PaymentCorrection> uncounted,
  required bool moveToAccounts,
}) {
  Completer<void> completer = Completer();
  // Not while a message is being handled
  _queue = _queue.then((_) async {
    try {
      // In one step: all or nothing, and the app's screens update only once
      await database.transaction(() async {
        // Oldest first, so the accounts are created in the order of use
        for (PaymentCorrection correction in corrections.reversed) {
          Transaction transaction = await database
              .getTransactionFromPk(correction.transaction.transactionPk);
          if (moveToAccounts && correction.accountName != null) {
            transaction = transaction.copyWith(
              walletFk: await _accountFor(correction.parsed),
              note: _accountIn(transaction.note) != null
                  ? null
                  : transaction.note +
                      _accountLine +
                      correction.parsed.account!.name,
            );
            await database.createOrUpdateTransaction(transaction);
          }
          if (correction.move != null && uncounted.contains(correction))
            await _markAsOwnMove(transaction, correction.move!);
        }
      });
      completer.complete();
    } catch (e, stackTrace) {
      completer.completeError(e, stackTrace);
    }
  });
  return completer.future;
}

// ---- The message of a transaction ----

bool isFromMessage(Transaction transaction) =>
    transaction.note.startsWith(_notePrefix);

/// The message that a transaction was added from. Null if it was deleted.
Future<BankMessage?> findMessageOf(Transaction transaction) async {
  String? reference = _referenceIn(transaction.note);
  bool fits(BankMessage message) {
    if (transaction.note.contains(_orderNote))
      return parseOrderMessage(message) != null;
    ParsedBankMessage? parsed = parseBankMessage(message);
    if (parsed == null || parsed.isIncome != transaction.income) return false;
    if (reference != null && parsed.reference != null)
      return parsed.reference == reference;
    // The user may have changed the amount, but then only the time is left
    return (parsed.amount - transaction.amount.abs()).abs() < 0.005;
  }

  BankMessage? closest(Iterable<BankMessage> messages) {
    List<BankMessage> fitting = messages.where(fits).toList();
    Duration away(BankMessage message) =>
        message.date.difference(transaction.dateCreated).abs();
    fitting.sort((a, b) => away(a).compareTo(away(b)));
    return fitting.firstOrNull;
  }

  DateTime date = transaction.dateCreated;
  List<BankMessage> notifications = _recentAppNotifications()
      .where((message) =>
          message.date.difference(date).abs() < Duration(minutes: 10))
      .toList();
  return closest(await _readInbox(date.subtract(Duration(minutes: 10)),
          until: date.add(Duration(minutes: 10)))) ??
      closest(notifications) ??
      // The user may have changed the date
      (reference == null
          ? null
          : closest(await _readInbox(DateTime(2000), containing: reference)));
}

/// Opens the conversation in the phone's messaging app. Returns whether there
/// was an app to open it.
Future<bool> openConversation(BankMessage message) async =>
    await _channel.invokeMethod<bool>("openConversation", {
      "thread": message.threadId,
      "sender": message.sender,
    }) ??
    false;
