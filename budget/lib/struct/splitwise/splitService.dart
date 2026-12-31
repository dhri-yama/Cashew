import 'dart:async';
import 'dart:convert';

import 'package:budget/database/tables.dart';
import 'package:budget/pages/addWalletPage.dart'
    show initializeBalanceCorrectionCategory;
import 'package:budget/struct/bankMessages/bankMessageParser.dart';
import 'package:budget/struct/bankMessages/bankMessageService.dart';
import 'package:budget/struct/bankMessages/categoryPredictor.dart'
    show payeeKey;
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/languageMap.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/splitwise/phoneContacts.dart';
import 'package:budget/struct/splitwise/splitMath.dart';
import 'package:budget/struct/splitwise/splitwiseApi.dart';
import 'package:drift/drift.dart' hide Column;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:intl/intl.dart' show DateFormat;

part 'ownFriends.dart';
part 'splitwiseSync.dart';
part 'paybacks.dart';

// Expenses shared with friends.
//
// Only the user's own share counts as spending. The rest moves to an account
// named "Splitwise", so its balance is what friends owe the user minus what the
// user owes them. An expense changes up to four transactions:
//
//   payment    what left the bank, reduced to the user's share
//   others     the rest of what left the bank, not counted
//   splitwise  the same amount arriving in the Splitwise account, not counted
//   spending   the user's share if a friend paid, from the Splitwise account
//
// A payback only has the money in the bank and in the Splitwise account, and
// neither counts. "Not counted" is Cashew's balance correction category, like
// for transfers between the user's own accounts.

const String _notCounted = "0";
const String splitPrefix = "split:";
const String _walletsKey = "splitwiseWallets";
const String _walletName = "Splitwise";

/// For the same account if Splitwise isn't connected
const String _ownWalletName = "Owed by friends";
const String _openingTitle = "Balance before Kishmish";

/// Goes up when something changed that isn't in the database
final ValueNotifier<int> splitwiseChanged = ValueNotifier(0);

// ---- Reading splits ----

extension SplitParts on Split {
  List<SplitShare> get shares => decodeShares(sharesJson);
  List<SplitDebt> get debts => decodeDebts(debtsJson);

  SplitShare? get mine => shares.where((share) => share.isMe).firstOrNull;
  double get myPaid => mine?.paid ?? 0;
  double get myShare => mine?.owed ?? 0;
  bool get isInSplitwise => splitwiseId != null;

  /// Positive if this friend has to give it to the user
  double owedBy(int friendId) {
    int? me = mine?.id;
    double sum = 0;
    for (SplitDebt debt in debts) {
      if (debt.from == friendId && debt.to == me) sum += debt.amount;
      if (debt.to == friendId && debt.from == me) sum -= debt.amount;
    }
    return roundMoney(sum);
  }

  /// Who gave the money of a payback, or who got it
  SplitShare? get paybackFriend =>
      isPayback ? shares.where((share) => !share.isMe).firstOrNull : null;
}

Future<List<Split>> getAllSplits() => (database.select(database.splits)
      ..orderBy([(s) => OrderingTerm.desc(s.date)]))
    .get();

Stream<List<Split>> watchAllSplits() => (database.select(database.splits)
      ..orderBy([(s) => OrderingTerm.desc(s.date)]))
    .watch();

Future<Split?> getSplit(String splitPk) =>
    (database.select(database.splits)..where((s) => s.splitPk.equals(splitPk)))
        .getSingleOrNull();

Expression<bool> _belongsTo($SplitsTable s, String transactionPk) =>
    s.paymentFk.equals(transactionPk) |
    s.othersFk.equals(transactionPk) |
    s.splitwiseFk.equals(transactionPk) |
    s.spendingFk.equals(transactionPk);

/// The split that a transaction is a part of
Stream<Split?> watchSplitOf(String transactionPk) =>
    (database.select(database.splits)
          ..where((s) => _belongsTo(s, transactionPk))
          ..limit(1))
        .watchSingleOrNull();

Future<Split?> getSplitOf(String transactionPk) =>
    (database.select(database.splits)
          ..where((s) => _belongsTo(s, transactionPk))
          ..limit(1))
        .getSingleOrNull();

Future<void> _save(Split split) =>
    database.into(database.splits).insertOnConflictUpdate(split);

Future<Transaction?> _transaction(String? pk) async => pk == null
    ? null
    : await (database.select(database.transactions)
          ..where((t) => t.transactionPk.equals(pk)))
        .getSingleOrNull();

// ---- The Splitwise account ----

Map<String, dynamic> _knownWallets() =>
    json.decode(sharedPreferences.getString(_walletsKey) ?? "{}");

/// One for each currency, because every account has just one
Future<TransactionWallet?> _findSplitwiseWallet(String currency) async {
  List<TransactionWallet> wallets = (await database.getAllWallets())
      .where((wallet) => wallet.currency == currency)
      .toList();
  // The user can rename it. After restoring a backup only the name is left.
  dynamic known = _knownWallets()[currency];
  return wallets.where((wallet) => wallet.walletPk == known).firstOrNull ??
      wallets
          .where((wallet) => [_walletName, _ownWalletName].any((name) =>
              wallet.name == name ||
              wallet.name == "$name ${currency.toUpperCase()}"))
          .firstOrNull;
}

Future<TransactionWallet> _splitwiseWallet(String currency) async {
  TransactionWallet? wallet = await _findSplitwiseWallet(currency);
  if (wallet == null) {
    String name = isSplitwiseConnected ? _walletName : _ownWalletName;
    List<TransactionWallet> wallets = await database.getAllWallets();
    int rowId = await database.createOrUpdateWallet(
      insert: true,
      TransactionWallet(
        walletPk: "-1",
        name: wallets.any((wallet) => wallet.name == name)
            ? "$name ${currency.toUpperCase()}"
            : name,
        colour: "0xFF1CC29F",
        dateCreated: DateTime.now(),
        order: wallets.length,
        currency: currency,
        dateTimeModified: null,
        decimals: 2,
      ),
    );
    wallet = await database.getWalletFromRowId(rowId);
  }
  Map<String, dynamic> known = _knownWallets();
  if (known[currency] != wallet.walletPk) {
    known[currency] = wallet.walletPk;
    await sharedPreferences.setString(_walletsKey, json.encode(known));
  }
  return wallet;
}

// ---- What a split changes in the accounts ----

typedef _Leg = ({
  double amount,
  String walletPk,
  String title,
  String categoryFk,
  String? subCategoryFk,
  DateTime date,
  String? pairedWith,
});

/// Without listing it as recently deleted, where it could be restored alone
Future<void> _deleteLeg(String transactionPk) async {
  await database.into(database.deleteLogs).insert(DeleteLogsCompanion.insert(
      type: DeleteLogType.Transaction,
      entryPk: transactionPk,
      dateTimeModified: Value(DateTime.now())));
  await (database.delete(database.transactions)
        ..where((t) => t.transactionPk.equals(transactionPk)))
      .go();
}

/// Creates, changes or removes one transaction of a split. Returns its key.
Future<String?> _setLeg(String? pk, _Leg? leg, {bool keepLabel = false}) async {
  Transaction? existing = await _transaction(pk);
  if (leg == null || toCents(leg.amount) == 0) {
    if (existing != null) await _deleteLeg(existing.transactionPk);
    return null;
  }
  if (existing != null) {
    Transaction changed = existing.copyWith(
      amount: leg.amount,
      income: leg.amount > 0,
      walletFk: leg.walletPk,
      // The user may have given it another name or category
      name: keepLabel ? null : leg.title,
      categoryFk: keepLabel ? null : leg.categoryFk,
      subCategoryFk: keepLabel ? Value.absent() : Value(leg.subCategoryFk),
      dateCreated: _sameMinute(existing.dateCreated, leg.date) || keepLabel
          ? null
          : leg.date,
      pairedTransactionFk: Value(leg.pairedWith),
    );
    if (changed != existing) await database.createOrUpdateTransaction(changed);
    return existing.transactionPk;
  }
  if (leg.categoryFk == _notCounted)
    await initializeBalanceCorrectionCategory();
  int? rowId = await database.createOrUpdateTransaction(
    insert: true,
    Transaction(
      transactionPk: "-1",
      pairedTransactionFk: leg.pairedWith,
      name: leg.title,
      amount: leg.amount,
      note: "",
      categoryFk: leg.categoryFk,
      subCategoryFk: leg.subCategoryFk,
      walletFk: leg.walletPk,
      dateCreated: leg.date,
      income: leg.amount > 0,
      paid: true,
      skipPaid: false,
      methodAdded: MethodAdded.appLink,
    ),
  );
  return (await database.getTransactionFromRowId(rowId!)).transactionPk;
}

// Balance corrections get fixed seconds, see createOrUpdateTransaction
bool _sameMinute(DateTime a, DateTime b) =>
    a.copyWith(second: 0, millisecond: 0, microsecond: 0) ==
    b.copyWith(second: 0, millisecond: 0, microsecond: 0);

String _namesOf(Iterable<SplitShare> people) {
  List<String> names = [
    for (SplitShare person in people) person.name.split(" ").first
  ];
  if (names.length > 3) return "${names.length} friends";
  if (names.length < 2) return names.firstOrNull ?? "friends";
  return names.take(names.length - 1).join(", ") + " and " + names.last;
}

String paybackTitle(Split payback) {
  String friend = payback.paybackFriend == null
      ? "A friend"
      : _namesOf([payback.paybackFriend!]);
  return payback.myPaid > 0 ? "Paid $friend back" : "$friend paid you back";
}

/// What left the bank for a split payment. A page that was open while it was
/// split can save it without that note.
double _fromBank(Split split, Transaction payment) =>
    isSplitPayment(payment) ? paidAmount(payment) : split.myPaid;

/// Makes the transactions fit the split. Changes nothing if they do already, so
/// this can run after anything the user does to them.
Future<Split?> _align(Split split) async {
  Transaction? payment = await _transaction(split.paymentFk);
  Transaction? spending = await _transaction(split.spendingFk);

  // Deleted by the user, together with what belongs to it. In Splitwise it
  // stays, but it shouldn't come back here.
  if (!split.isPayback &&
      !split.removed &&
      (split.paymentFk != null && payment == null ||
          split.spendingFk != null && spending == null)) {
    for (String? pk in [
      split.paymentFk,
      split.othersFk,
      split.splitwiseFk,
      split.spendingFk
    ]) await _setLeg(pk, null);
    if (!split.isInSplitwise) {
      await (database.delete(database.splits)
            ..where((s) => s.splitPk.equals(split.splitPk)))
          .go();
      return null;
    }
    split = split.copyWith(
      removed: true,
      paymentFk: Value(null),
      othersFk: Value(null),
      splitwiseFk: Value(null),
      spendingFk: Value(null),
      question: Value(null),
    );
    await _save(split);
    return split;
  }
  if (split.removed) return split;

  String splitwisePk = (await _splitwiseWallet(split.currency)).walletPk;
  double paid = split.myPaid, share = split.myShare;
  Split aligned;

  if (split.isPayback) {
    String title = paybackTitle(split);
    if (payment != null) {
      Transaction changed = payment.copyWith(
        name: title,
        categoryFk: _notCounted,
        subCategoryFk: Value(null),
      );
      if (changed != payment) {
        await initializeBalanceCorrectionCategory();
        await database.createOrUpdateTransaction(changed);
      }
    }
    aligned = split.copyWith(
      paymentFk: Value(payment?.transactionPk),
      splitwiseFk: Value(await _setLeg(split.splitwiseFk, (
        amount: roundMoney(paid - share),
        walletPk: splitwisePk,
        title: title,
        categoryFk: _notCounted,
        subCategoryFk: null,
        date: payment?.dateCreated ?? split.date,
        pairedWith: payment?.transactionPk,
      ))),
    );
  } else {
    double fromBank = payment == null ? 0 : _fromBank(split, payment);
    double ownFromBank = fromBank < share ? fromBank : share;
    // Until it's known which payment it was, that one still counts in full
    bool isAsking = split.question == SplitQuestion.whichPayment;
    double own = isAsking ? 0 : roundMoney(share - ownFromBank);

    if (payment != null) {
      Transaction changed = payment.copyWith(
        amount: -ownFromBank,
        income: false,
        note: withPaidAmount(payment.note, fromBank),
      );
      if (changed != payment) await database.createOrUpdateTransaction(changed);
    }
    String title = "Friends' share of ${split.description}";
    String? othersPk = await _setLeg(
        split.othersFk,
        payment == null
            ? null
            : (
                amount: -roundMoney(fromBank - ownFromBank),
                walletPk: payment.walletFk,
                title: title,
                categoryFk: _notCounted,
                subCategoryFk: null,
                date: payment.dateCreated,
                pairedWith: null,
              ));
    String? splitwiseFk = await _setLeg(split.splitwiseFk, (
      amount: roundMoney(isAsking ? paid - share : paid - ownFromBank),
      walletPk: splitwisePk,
      title: title,
      categoryFk: _notCounted,
      subCategoryFk: null,
      date: payment?.dateCreated ?? split.date,
      pairedWith: othersPk,
    ));
    _Leg? spendingLeg;
    if (toCents(own) > 0) {
      (String, String?) label = payment != null
          ? (payment.categoryFk, payment.subCategoryFk)
          : spending != null
              ? (spending.categoryFk, spending.subCategoryFk)
              : await _labelFor(split, null);
      spendingLeg = (
        amount: -own,
        walletPk: splitwisePk,
        title: split.description,
        categoryFk: label.$1,
        subCategoryFk: label.$2,
        date: split.date,
        pairedWith: null,
      );
    }
    aligned = split.copyWith(
      othersFk: Value(othersPk),
      splitwiseFk: Value(splitwiseFk),
      spendingFk:
          Value(await _setLeg(split.spendingFk, spendingLeg, keepLabel: true)),
    );
  }
  if (aligned != split) await _save(aligned);
  return aligned;
}

Future<(String, String?)> _labelFor(Split split, String? hint) async {
  TransactionCategory category = await guessCategory(split.description,
      amount: split.myShare, date: split.date, splitwiseCategory: hint);
  return category.mainCategoryPk == null
      ? (category.categoryPk, null)
      : (category.mainCategoryPk!, category.categoryPk);
}

/// Restores what a split changed
Future<void> _undo(Split split) async {
  Transaction? payment = await _transaction(split.paymentFk);
  if (payment != null && !split.isPayback) {
    double amount = _fromBank(split, payment);
    await database.createOrUpdateTransaction(payment.copyWith(
      amount: -amount,
      note: withPaidAmount(payment.note, null),
    ));
  } else if (payment != null) {
    TransactionCategory category =
        await fallbackCategory(isIncome: payment.income);
    await database.createOrUpdateTransaction(payment.copyWith(
      name: nameOfPayee(payment) ?? category.name,
      categoryFk: category.categoryPk,
    ));
  }
  for (String? pk in [split.othersFk, split.splitwiseFk, split.spendingFk])
    await _setLeg(pk, null);
  await (database.delete(database.splits)
        ..where((s) => s.splitPk.equals(split.splitPk)))
      .go();
}

/// Keeps the Splitwise account equal to the balance in Splitwise. What the app
/// doesn't know the expenses of, such as debts from before, is one entry.
Future<void> _reconcile() async {
  if (!isSplitwiseConnected) return;
  List<Split> splits = await getAllSplits();
  Map<String, double> wanted = {};
  for (SplitwisePerson friend in splitwiseFriends())
    friend.balances.forEach((currency, amount) =>
        wanted[currency] = (wanted[currency] ?? 0) + amount);
  Set<String> changing = {};
  for (Split split in splits) {
    if (split.isInSplitwise) {
      // Splitwise still has the version before the change
      if (split.status != SplitStatus.posted) changing.add(split.currency);
      wanted.putIfAbsent(split.currency, () => 0);
    } else if (!split.removed)
      wanted[split.currency] =
          (wanted[split.currency] ?? 0) + split.myPaid - split.myShare;
  }
  for (var MapEntry(key: currency, value: balance) in wanted.entries) {
    if (changing.contains(currency)) continue;
    TransactionWallet? wallet = await _findSplitwiseWallet(currency);
    if (wallet == null && toCents(balance) == 0) continue;
    wallet ??= await _splitwiseWallet(currency);
    List<Transaction> inWallet = await (database.select(database.transactions)
          ..where((t) => t.walletFk.equals(wallet!.walletPk)))
        .get();
    Transaction? opening =
        inWallet.where((t) => t.name == _openingTitle).firstOrNull;
    double others = inWallet
        .where((t) => t.transactionPk != opening?.transactionPk && t.paid)
        .fold(0, (sum, t) => sum + t.amount);
    await _setLeg(opening?.transactionPk, (
      amount: roundMoney(balance - others),
      walletPk: wallet.walletPk,
      title: _openingTitle,
      categoryFk: _notCounted,
      subCategoryFk: null,
      date: opening?.dateCreated ?? _connectedSince ?? DateTime.now(),
      pairedWith: null,
    ));
  }
}

/// After the user changed or deleted a transaction that belongs to a split
Future<void> alignAllSplits() => inMessageQueue(() async {
      await database.transaction(() async {
        for (Split split in await getAllSplits()) await _align(split);
        await _reconcile();
      });
    });

StreamSubscription? _transactionChanges;
Timer? _alignTimer;

/// Called when the app starts
Future<void> initSplits() async {
  _transactionChanges?.cancel();
  _transactionChanges = database
      .tableUpdates(TableUpdateQuery.onTable(database.transactions))
      .listen((_) {
    _alignTimer?.cancel();
    _alignTimer = Timer(Duration(seconds: 1), () async {
      try {
        if ((await getAllSplits()).isNotEmpty) await alignAllSplits();
      } catch (e) {
        print("Could not check splits: " + e.toString());
      }
    });
  });
  // The app was closed before Splitwise answered
  for (Split split in await getAllSplits())
    if (split.status == SplitStatus.posting)
      await _save(split.copyWith(
        status: SplitStatus.failed,
        error: Value("$globalAppName was closed while posting."),
      ));
  await _restoreOwnFriends();
  if (isSplitwiseConnected) await syncSplitwise();
}

// ---- Splitting a payment ----

/// Saves how a payment is shared. With [post] it is also sent to Splitwise.
/// Returns once it is saved, not when it was sent.
Future<Split> saveSplit({
  required String transactionPk,
  required List<SplitShare> shares,
  required int? groupId,
  required bool post,
}) async {
  Split saved = await inMessageQueue(() => database.transaction(() async {
        Transaction transaction =
            await database.getTransactionFromPk(transactionPk);
        TransactionWallet wallet =
            await database.getWalletInstance(transaction.walletFk);
        Split? existing = await getSplitOf(transactionPk);
        double cost = paidAmount(transaction);
        String description = transaction.name.trim() == ""
            ? (await database.getCategoryInstance(transaction.categoryFk)).name
            : transaction.name;
        Split split = (existing ??
                Split(
                  splitPk: uuid.v4(),
                  description: description,
                  cost: cost,
                  currency: wallet.currency ?? "inr",
                  date: transaction.dateCreated,
                  isPayback: false,
                  status: SplitStatus.notPosted,
                  sharesJson: "[]",
                  debtsJson: "[]",
                  paymentFk: transactionPk,
                  removed: false,
                  dateCreated: DateTime.now(),
                ))
            .copyWith(
          groupId: Value(groupId),
          description: description,
          sharesJson: encodeShares(shares),
          debtsJson: encodeDebts(debtsOf(shares)),
          status: post ? SplitStatus.posting : SplitStatus.notPosted,
          error: Value(null),
        );
        await _save(split);
        split = (await _align(split))!;
        await _reconcile();
        return split;
      }));
  if (post) unawaited(postSplit(saved.splitPk));
  return saved;
}

/// Counts the payment in full again. If Splitwise is connected, the expense is
/// deleted there too, so friends don't see it any more.
Future<void> removeSplit(Split split) async {
  if (split.isInSplitwise && isSplitwiseConnected)
    await _inNetworkQueue(() async {
      await (await _requireApi()).deleteExpense(split.splitwiseId!);
    });
  await inMessageQueue(() => database.transaction(() async {
        Split? current = await getSplit(split.splitPk);
        if (current != null) await _undo(current);
      }));
  if (isSplitwiseConnected) await syncSplitwise();
}

List<Company> pastCompany(List<Split> splits) => [
      for (Split split in splits)
        if (!split.isPayback)
          Company(
            friendIds: {
              for (SplitShare share in split.shares)
                if (!share.isMe && toCents(share.owed) > 0) share.id
            },
            groupId: split.groupId,
            description: split.description,
            date: split.date,
          )
    ];
