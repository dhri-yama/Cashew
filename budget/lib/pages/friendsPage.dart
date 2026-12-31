import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addTransactionPage.dart' show SelectText;
import 'package:budget/pages/splitPage.dart';
import 'package:budget/struct/languageMap.dart';
import 'package:budget/struct/splitwise/splitMath.dart';
import 'package:budget/struct/splitwise/splitService.dart';
import 'package:budget/struct/splitwise/splitwiseApi.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/contactChoices.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/notificationsSettings.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/selectAmount.dart';
import 'package:budget/widgets/splitWidgets.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:easy_localization/easy_localization.dart' show DateFormat;
import 'package:flutter/material.dart';

/// Rebuilds when splits, friends or groups change
class SplitsBuilder extends StatefulWidget {
  const SplitsBuilder({required this.builder, super.key});
  final Widget Function(BuildContext context, List<Split> splits) builder;

  @override
  State<SplitsBuilder> createState() => _SplitsBuilderState();
}

class _SplitsBuilderState extends State<SplitsBuilder> {
  late final Stream<List<Split>> splits = watchAllSplits();

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
        valueListenable: splitwiseChanged,
        builder: (context, _, __) => StreamBuilder<List<Split>>(
          stream: splits,
          builder: (context, snapshot) =>
              widget.builder(context, snapshot.data ?? []),
        ),
      );
}

/// What friends owe the user, in total and for each month
class FriendsPage extends StatefulWidget {
  const FriendsPage({super.key});

  @override
  State<FriendsPage> createState() => _FriendsPageState();
}

class _FriendsPageState extends State<FriendsPage> {
  DateTime month = DateTime(DateTime.now().year, DateTime.now().month);
  bool refreshing = false;

  @override
  void initState() {
    super.initState();
    if (isSplitwiseConnected) refresh();
  }

  Future<void> refresh() async {
    if (refreshing) return;
    setState(() => refreshing = true);
    await syncSplitwise();
    if (mounted) setState(() => refreshing = false);
  }

  @override
  Widget build(BuildContext context) {
    return SplitsBuilder(builder: (context, splits) {
      bool connected = isSplitwiseConnected;
      List<SplitwisePerson> friends = splitFriends();
      List<SplitwiseGroup> groups = splitGroups();
      List<SplitwisePerson> toLink = friendsToLink();
      Set<String> currencies = {
        "inr",
        for (SplitwisePerson friend in friends) ...friend.balances.keys,
        for (Split split in splits) split.currency,
      };
      Map<String, Map<SplitwisePerson, double>> balances = {
        for (String currency in currencies)
          currency: {
            for (SplitwisePerson friend in friends)
              friend: balanceWith(friend.id, currency, splits)
          }
      };
      List<Widget> totals = [];
      for (String currency in currencies) {
        double owed = 0, owe = 0;
        for (double balance in balances[currency]!.values)
          balance > 0 ? owed += balance : owe -= balance;
        if (currency != "inr" && toCents(owed) == 0 && toCents(owe) == 0)
          continue;
        totals.add(SplitRow(
          title: "Friends owe you",
          subtitle: toCents(owe) == 0
              ? null
              : "You owe ${money(roundMoney(owe), currency)}",
          trailing: money(roundMoney(owed), currency),
          trailingColor: balanceColor(context, owed),
          highlighted: true,
        ));
      }

      double paid = 0, open = 0;
      for (SplitwisePerson friend in friends)
        for (OpenAmount<Split> entry in openWith(friend.id, "inr", splits)) {
          if (entry.entry.date.year != month.year ||
              entry.entry.date.month != month.month) continue;
          paid += entry.entry.amount;
          open += entry.open;
        }

      List<Split> questions = splits
          .where((split) =>
              !split.removed &&
              split.paymentFk == null &&
              split.question != null &&
              split.question != SplitQuestion.answered)
          .toList();
      List<Split> waiting = splits
          .where((split) =>
              connected && !split.removed && split.status != SplitStatus.posted)
          .toList();
      bool isSettled(SplitwisePerson friend) => currencies
          .every((currency) => toCents(balances[currency]![friend]!) == 0);
      friends.sort((a, b) {
        double size(SplitwisePerson friend) => currencies.fold(
            0, (sum, currency) => sum + balances[currency]![friend]!.abs());
        int bySize = size(b).compareTo(size(a));
        return bySize != 0
            ? bySize
            : a.name.toLowerCase().compareTo(b.name.toLowerCase());
      });

      DateTime now = DateTime.now();
      bool isThisMonth = month.year == now.year && month.month == now.month;
      return PageFramework(
        dragDownToDismiss: true,
        title: "Friends",
        actions: [
          if (connected)
            IconButton(
              tooltip: "Get changes from Splitwise",
              onPressed: refreshing ? null : refresh,
              icon: refreshing
                  ? SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Icon(Icons.sync_rounded),
            ),
        ],
        listWidgets: [
          if (connected && splitwiseError != null)
            SplitRow(
              title: "Splitwise isn't up to date",
              subtitle: splitwiseError,
              icon: Icons.warning_rounded,
              onTap: () => pushRoute(context, ConnectSplitwisePage()),
            ),
          ...totals,
          if (toLink.isNotEmpty) ...[
            SplitHeading("Who are they in Splitwise?"),
            SplitText(
                "Until you choose, what they owe can count twice and can't be posted."),
            for (SplitwisePerson friend in toLink)
              SplitRow(
                title: friend.name,
                icon: Icons.link_rounded,
                onTap: () => linkToSplitwise(context, friend),
              ),
          ],
          if (questions.isNotEmpty) ...[
            SplitHeading("Needs your answer"),
            for (Split split in questions) SplitEntry(split: split),
          ],
          if (waiting.isNotEmpty) ...[
            SplitHeading("Not in Splitwise"),
            for (Split split in waiting) SplitEntry(split: split),
          ],
          Row(
            children: [
              Expanded(
                child: SplitHeading(DateFormat.yMMMM().format(month)),
              ),
              IconButton(
                tooltip: "Earlier month",
                onPressed: () => setState(
                    () => month = DateTime(month.year, month.month - 1)),
                icon: Icon(Icons.chevron_left_rounded),
              ),
              IconButton(
                tooltip: "Later month",
                onPressed: isThisMonth
                    ? null
                    : () => setState(
                        () => month = DateTime(month.year, month.month + 1)),
                icon: Icon(Icons.chevron_right_rounded),
              ),
              SizedBox(width: 8),
            ],
          ),
          SplitRow(
              title: "Paid for friends",
              trailing: money(roundMoney(paid), "inr")),
          SplitRow(
              title: "Paid back so far",
              trailing: money(roundMoney(paid - open), "inr")),
          SplitRow(
            title: "Still owed",
            trailing: money(roundMoney(open), "inr"),
            trailingColor: balanceColor(context, open),
          ),
          SplitHeading("Friends"),
          if (friends.isEmpty)
            SplitText(connected
                ? "Friends you add in Splitwise show up here."
                : "Add the friends you share payments with. Then open a payment and tap Split, or tap Split in its notification."),
          for (SplitwisePerson friend in friends)
            SplitRow(
              title: friend.name,
              icon: Icons.person_rounded,
              subtitle: isSettled(friend)
                  ? null
                  : [
                      for (String currency in currencies)
                        if (toCents(balances[currency]![friend]!) != 0)
                          balances[currency]![friend]! > 0
                              ? "owes you"
                              : "you owe"
                    ].toSet().join(", "),
              trailing: isSettled(friend)
                  ? "Settled"
                  : [
                      for (String currency in currencies)
                        if (toCents(balances[currency]![friend]!) != 0)
                          describeBalance(
                              balances[currency]![friend]!, currency)
                    ].join("\n"),
              trailingColor: balanceColor(context,
                  balances.values.fold(0, (sum, of) => sum + of[friend]!)),
              onTap: () => pushRoute(context, FriendPage(friendId: friend.id)),
            ),
          if (!connected)
            SplitRow(
              title: "Add a friend",
              icon: Icons.person_add_rounded,
              onTap: () => pushRoute(context, AddFriendPage()),
            ),
          if (groups.isNotEmpty || !connected && friends.isNotEmpty)
            SplitHeading("Groups"),
          for (SplitwiseGroup group in groups)
            GroupEntry(group: group, splits: splits),
          if (!connected && friends.isNotEmpty)
            SplitRow(
              title: "New group",
              icon: Icons.group_add_rounded,
              onTap: () => pushRoute(context, EditGroupPage()),
            ),
          SplitHeading("Splitwise"),
          SplitRow(
            title: connected
                ? "Connected as ${splitwiseMe()?.name ?? ""}"
                : "Connect Splitwise",
            subtitle: !connected
                ? "Optional. Keeps both up to date by itself, but needs Splitwise Pro."
                : lastSplitwiseSync == null
                    ? null
                    : "Last checked ${getWordedDateShortMore(lastSplitwiseSync!, includeTimeIfToday: true)}",
            icon: Icons.link_rounded,
            onTap: () => pushRoute(context, ConnectSplitwisePage()),
          ),
          SizedBox(height: 40),
        ],
      );
    });
  }
}

/// An expense or payback in a list
class SplitEntry extends StatelessWidget {
  const SplitEntry({required this.split, this.amount, this.details, super.key});
  final Split split;

  /// What it changed between the user and a friend. The user's share otherwise.
  final double? amount;
  final String? details;

  @override
  Widget build(BuildContext context) {
    bool isWaiting = isSplitwiseConnected && split.status != SplitStatus.posted;
    return SplitRow(
      title: split.isPayback ? paybackTitle(split) : split.description,
      // The reason of a failure is what matters, so it isn't cut off
      subtitle: (isWaiting ? "${statusText(split)}\n" : "") +
          [
            splitDate(split),
            if (details != null)
              details!
            else if (!split.isPayback)
              "your share of ${money(split.cost, split.currency)}",
          ].join(", "),
      icon: split.isPayback
          ? Icons.payments_rounded
          : isWaiting
              ? statusIcon(split)
              : Icons.receipt_long_rounded,
      trailing: money(
          amount?.abs() ?? (split.isPayback ? split.cost : split.myShare),
          split.currency),
      trailingColor: amount == null ? null : balanceColor(context, amount!),
      trailingWidget: isWaiting && split.status == SplitStatus.failed
          ? Button(label: "Retry", onTap: () => postSplit(split.splitPk))
          : null,
      onTap: () => pushRoute(context, SplitDetailsPage(splitPk: split.splitPk)),
    );
  }
}

/// Everything between the user and one friend
class FriendPage extends StatelessWidget {
  const FriendPage({required this.friendId, super.key});
  final int friendId;

  Future<void> record(BuildContext context, SplitwisePerson friend,
      String currency, double balance) async {
    double amount = balance.abs();
    bool byFriend = balance > 0;
    String name = friend.name.split(" ").first;
    bool? confirmed;
    await openBottomSheet(
      context,
      fullSnap: true,
      PopupFramework(
        title: byFriend ? "$name paid you back" : "You paid $name back",
        subtitle: "For cash. A payment through your bank is matched by itself.",
        hasPadding: false,
        child: SelectAmount(
          padding: EdgeInsetsDirectional.symmetric(horizontal: 18),
          currencyKey: currency,
          onlyShowCurrencyIcon: true,
          amountPassed: amount.toString(),
          setSelectedAmount: (value, _) => amount = value,
          next: () {
            confirmed = true;
            popRoute(context);
          },
          nextLabel: isSplitwiseConnected && !isOwnFriend(friend.id)
              ? "Record in Splitwise"
              : "Save",
        ),
      ),
    );
    if (confirmed != true || toCents(amount) <= 0) return;
    await recordPayback(
        friend: friend,
        amount: roundMoney(amount.abs()),
        currency: currency,
        byFriend: byFriend);
  }

  /// In Splitwise the friend adds this, without it the user has to
  Future<void> addPaidForMe(
      BuildContext context, SplitwisePerson friend) async {
    String name = friend.name.split(" ").first;
    String? description =
        await askForText(context, title: "What did $name pay for?");
    if (description == null || !context.mounted) return;
    double amount = 0;
    bool confirmed = false;
    await openBottomSheet(
      context,
      fullSnap: true,
      PopupFramework(
        title: "Your share",
        subtitle: "Counts as your spending, and you owe it to $name.",
        hasPadding: false,
        child: SelectAmount(
          padding: EdgeInsetsDirectional.symmetric(horizontal: 18),
          currencyKey: "inr",
          onlyShowCurrencyIcon: true,
          setSelectedAmount: (value, _) => amount = value,
          next: () {
            confirmed = true;
            popRoute(context);
          },
          nextLabel: "Save",
        ),
      ),
    );
    if (!confirmed || toCents(amount) <= 0) return;
    await addPaidByFriend(
        friend: friend,
        amount: roundMoney(amount.abs()),
        description: description);
  }

  @override
  Widget build(BuildContext context) {
    return SplitsBuilder(builder: (context, splits) {
      SplitwisePerson? friend =
          splitFriends().where((friend) => friend.id == friendId).firstOrNull;
      if (friend == null)
        return PageFramework(
          dragDownToDismiss: true,
          title: "Friend",
          listWidgets: [
            SplitText(isSplitwiseConnected
                ? "They aren't your friend in Splitwise."
                : "This friend was removed.")
          ],
        );
      List<String> currencies = {
        ...friend.balances.keys,
        for (Split split in splits)
          if (toCents(split.owedBy(friendId)) != 0) split.currency
      }.toList();
      String name = friend.name.split(" ").first;
      return PageFramework(
        dragDownToDismiss: true,
        title: friend.name,
        listWidgets: [
          if (currencies.isEmpty) SplitText("Nothing shared yet."),
          for (String currency in currencies)
            ...section(context, friend, name, currency, splits),
          if (isOwnFriend(friendId)) ...[
            SplitHeading("More"),
            SplitRow(
              title: "$name paid for me",
              subtitle: "Add your share of it",
              icon: Icons.add_card_rounded,
              onTap: () => addPaidForMe(context, friend),
            ),
            if (isSplitwiseConnected)
              SplitRow(
                title: "Link to a friend in Splitwise",
                icon: Icons.link_rounded,
                onTap: () => linkToSplitwise(context, friend),
              ),
            SplitRow(
              title: "Change the name",
              subtitle: "As the bank writes it, so paybacks are recognised",
              icon: Icons.edit_rounded,
              onTap: () => rename(context, friend),
            ),
            SplitRow(
              title: "Remove friend",
              icon: Icons.person_remove_rounded,
              onTap: () => remove(context),
            ),
          ],
          SizedBox(height: 40),
        ],
      );
    });
  }

  Future<void> rename(BuildContext context, SplitwisePerson friend) async {
    String? name = await askForText(context,
        title: "Name", text: friend.name, capitalizeWords: true);
    if (name != null) await showProblem(() => renameFriend(friendId, name));
  }

  Future<void> remove(BuildContext context) async {
    if (await showProblem(() => removeFriend(friendId)) && context.mounted)
      popRoute(context);
  }

  List<Widget> section(BuildContext context, SplitwisePerson friend,
      String name, String currency, List<Split> splits) {
    double balance = balanceWith(friendId, currency, splits);
    FriendLedger<Split> ledger = ledgerWith(friendId, currency, splits);
    Map<String, double> open = {
      for (OpenAmount<Split> entry in ledger.owedToMe)
        entry.entry.source.splitPk: entry.open
    };
    List<Split> shared = splits
        .where((split) =>
            split.currency == currency && toCents(split.owedBy(friendId)) != 0)
        .toList();
    return [
      SplitRow(
        title: toCents(balance) == 0
            ? "Settled"
            : balance > 0
                ? "$name owes you"
                : "You owe $name",
        trailing: toCents(balance) == 0 ? null : money(balance.abs(), currency),
        trailingColor: balanceColor(context, balance),
        highlighted: true,
      ),
      if (toCents(balance) != 0)
        SplitRow(
          title: balance > 0 ? "$name paid in cash" : "I paid in cash",
          icon: Icons.payments_rounded,
          onTap: () => record(context, friend, currency, balance),
        ),
      if (shared.isNotEmpty || toCents(ledger.fromBefore) != 0)
        SplitHeading("Payments"),
      for (Split split in shared)
        SplitEntry(
          split: split,
          amount: split.owedBy(friendId),
          details: split.isPayback
              ? groupName(split.groupId)
              : [
                  if (open[split.splitPk] case double left)
                    toCents(left) == 0
                        ? "paid back"
                        : sameMoney(left, split.owedBy(friendId))
                            ? "open"
                            : "${money(left, currency)} open"
                  else
                    "your share",
                  if (groupName(split.groupId) case String group) group,
                ].join(", "),
        ),
      if (toCents(ledger.fromBefore) != 0)
        SplitRow(
          title: "Not from expenses in $globalAppName",
          subtitle:
              "Older expenses, or debts that Splitwise moved between friends",
          icon: Icons.history_rounded,
          trailing: money(ledger.fromBefore.abs(), currency),
          trailingColor: balanceColor(context, ledger.fromBefore),
        ),
    ];
  }
}

class GroupEntry extends StatelessWidget {
  const GroupEntry({required this.group, required this.splits, super.key});
  final SplitwiseGroup group;
  final List<Split> splits;

  @override
  Widget build(BuildContext context) {
    SplitwisePerson? me =
        group.members.where((member) => member.id == splitMe().id).firstOrNull;
    Map<String, double> balances = {...?me?.balances};
    if (isOwnGroup(group.id))
      for (var (debt, currency) in debtsInGroup(group, splits))
        balances[currency] = roundMoney((balances[currency] ?? 0) +
            (debt.to == me?.id ? debt.amount : -debt.amount));
    balances.removeWhere((currency, balance) => toCents(balance) == 0);
    return SplitRow(
      title: group.name,
      subtitle: "${group.members.length} members",
      icon: Icons.group_rounded,
      trailing: balances.isEmpty
          ? "Settled"
          : [
              for (MapEntry<String, double> balance in balances.entries)
                describeBalance(balance.value, balance.key)
            ].join("\n"),
      trailingColor: balanceColor(
          context, balances.values.fold(0, (sum, balance) => sum + balance)),
      onTap: () => pushRoute(context, GroupPage(groupId: group.id)),
    );
  }
}

/// A group: what it cost the user and who owes whom
class GroupPage extends StatelessWidget {
  const GroupPage({required this.groupId, super.key});
  final int groupId;

  @override
  Widget build(BuildContext context) {
    return SplitsBuilder(builder: (context, splits) {
      SplitwiseGroup? group =
          splitGroups().where((group) => group.id == groupId).firstOrNull;
      if (group == null)
        return PageFramework(
          dragDownToDismiss: true,
          title: "Group",
          listWidgets: [
            SplitText(isOwnGroup(groupId)
                ? "This group was removed."
                : "This group isn't in Splitwise any more.")
          ],
        );
      int me = splitMe().id;
      bool isOwn = isOwnGroup(groupId);
      List<(SplitDebt, String)> debts = debtsInGroup(group, splits);
      Map<int, String> names = {
        // Those who left can still owe something
        for (Split split in splits)
          if (isOwn && split.groupId == groupId)
            for (SplitShare share in split.shares) share.id: share.name,
        for (SplitwisePerson member in group.members)
          member.id: member.id == me ? "You" : member.name
      };
      List<Split> shared =
          splits.where((split) => split.groupId == groupId).toList();
      Map<String, double> spent = {};
      for (Split split in shared)
        if (!split.isPayback && !split.removed)
          spent[split.currency] = (spent[split.currency] ?? 0) + split.myShare;
      return PageFramework(
        dragDownToDismiss: true,
        title: group.name,
        listWidgets: [
          SplitRow(
            title: "Your spending",
            subtitle: "Your shares of the expenses below",
            trailing: spent.isEmpty
                ? money(0, "inr")
                : [
                    for (MapEntry<String, double> amount in spent.entries)
                      money(roundMoney(amount.value), amount.key)
                  ].join("\n"),
            highlighted: true,
          ),
          SplitHeading("Who owes whom"),
          if (debts.isEmpty)
            SplitText(isOwn
                ? "Nobody owes you anything here."
                : "Everyone is settled."),
          for (var (debt, currency) in debts)
            SplitRow(
              title: debt.from == me
                  ? "You owe ${names[debt.to] ?? "a former member"}"
                  : "${names[debt.from] ?? "A former member"} owes "
                      "${debt.to == me ? "you" : names[debt.to] ?? "a former member"}",
              icon: Icons.arrow_forward_rounded,
              trailing: money(debt.amount, currency),
              trailingColor: debt.to == me
                  ? balanceColor(context, 1)
                  : debt.from == me
                      ? balanceColor(context, -1)
                      : null,
            ),
          SplitHeading("Members"),
          SplitText([
            for (SplitwisePerson member in group.members) names[member.id]!
          ].join(", ")),
          if (isOwn)
            SplitRow(
              title: "Change the group",
              icon: Icons.edit_rounded,
              onTap: () => pushRoute(context, EditGroupPage(group: group)),
            ),
          SplitHeading("Your expenses"),
          if (shared.isEmpty)
            SplitText(isOwn
                ? "Choose this group when you split a payment, then it shows up here."
                : "Expenses with your share that are added from now on show up here."),
          for (Split split in shared)
            SplitEntry(
              split: split,
              details: split.isPayback
                  ? null
                  : "your share of ${money(split.cost, split.currency)}",
            ),
          SizedBox(height: 40),
        ],
      );
    });
  }
}

Future<String?> askForText(BuildContext context,
    {required String title, String? text, bool capitalizeWords = false}) async {
  dynamic answer = await openBottomSheet(
    context,
    popupWithKeyboard: true,
    PopupFramework(
      title: title,
      child: SelectText(
        buttonLabel: "Save",
        setSelectedText: (_) {},
        selectedText: text,
        labelText: title,
        icon: Icons.edit_rounded,
        textCapitalization: capitalizeWords
            ? TextCapitalization.words
            : TextCapitalization.sentences,
        requestLateAutoFocus: true,
        autoFocus: false,
      ),
    ),
  );
  return answer is String && answer.trim() != "" ? answer.trim() : null;
}

/// Tells the user why something wasn't possible. Returns whether it was.
Future<bool> showProblem(Future<void> Function() action) async {
  try {
    await action();
    return true;
  } on FriendProblem catch (e) {
    openSnackbar(
        SnackbarMessage(title: e.message, icon: Icons.warning_rounded));
    return false;
  }
}

/// Picks a contact or types a name. Pops with the new friend.
class AddFriendPage extends StatefulWidget {
  const AddFriendPage({super.key});

  @override
  State<AddFriendPage> createState() => _AddFriendPageState();
}

class _AddFriendPageState extends State<AddFriendPage> {
  String search = "";

  Future<void> add(String name, List<String> phones) async {
    SplitwisePerson? friend;
    await showProblem(
        () async => friend = await addFriend(name, phones: phones));
    if (friend != null && mounted) popRoute(context, friend);
  }

  @override
  Widget build(BuildContext context) {
    return PageFramework(
      dragDownToDismiss: true,
      title: "Add a friend",
      resizeToAvoidBottomInset: true,
      listWidgets: [
        TextInput(
          labelText: "Search contacts or type a name",
          icon: Icons.search_rounded,
          textCapitalization: TextCapitalization.words,
          onChanged: (value) => setState(() => search = value),
        ),
        ContactChoices(
          search: search,
          friends: splitFriends(),
          onContact: (contact) => add(contact.name, contact.numbers),
          onName: (name) => add(name, []),
        ),
        SizedBox(height: 40),
      ],
    );
  }
}

Future<void> linkToSplitwise(
    BuildContext context, SplitwisePerson friend) async {
  dynamic chosen = await openBottomSheet(
    context,
    PopupFramework(
      title: "Who is ${friend.name}?",
      hasPadding: false,
      child: Column(
        children: [
          for (SplitwisePerson person in splitwiseFriends())
            SplitRow(
              title: person.name,
              icon: Icons.person_rounded,
              onTap: () => popRoute(context, person),
            ),
        ],
      ),
    ),
  );
  if (chosen is SplitwisePerson) await linkFriend(friend.id, chosen);
}

/// For a group that only exists in the app
class EditGroupPage extends StatefulWidget {
  const EditGroupPage({this.group, super.key});
  final SplitwiseGroup? group;

  @override
  State<EditGroupPage> createState() => _EditGroupPageState();
}

class _EditGroupPageState extends State<EditGroupPage> {
  late final TextEditingController name =
      TextEditingController(text: widget.group?.name);
  late final Set<int> chosen = {
    for (SplitwisePerson member in widget.group?.members ?? [])
      if (member.id != splitMe().id) member.id
  };

  @override
  void dispose() {
    name.dispose();
    super.dispose();
  }

  Future<void> save() async {
    bool saved = await showProblem(() => saveGroup(
          id: widget.group?.id,
          name: name.text,
          members: splitFriends()
              .where((friend) => chosen.contains(friend.id))
              .toList(),
        ));
    if (saved && mounted) popRoute(context);
  }

  void remove() {
    openPopup(
      context,
      icon: Icons.group_off_rounded,
      title: "Remove this group?",
      description: "Its payments and what friends owe you stay.",
      onCancelLabel: "Cancel",
      onCancel: () => popRoute(context),
      onSubmitLabel: "Remove",
      onSubmit: () async {
        popRoute(context);
        await removeGroup(widget.group!.id);
        if (mounted) popRoute(context);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return PageFramework(
      dragDownToDismiss: true,
      title: widget.group == null ? "New group" : "Change the group",
      resizeToAvoidBottomInset: true,
      listWidgets: [
        TextInput(
          labelText: "Name, such as Goa trip",
          controller: name,
          icon: Icons.group_rounded,
          textCapitalization: TextCapitalization.sentences,
        ),
        SplitHeading("Who is in it"),
        for (SplitwisePerson friend in splitFriends())
          SplitRow(
            title: friend.name,
            icon: chosen.contains(friend.id)
                ? Icons.check_circle_rounded
                : Icons.radio_button_unchecked_rounded,
            highlighted: chosen.contains(friend.id),
            onTap: () => setState(() => chosen.contains(friend.id)
                ? chosen.remove(friend.id)
                : chosen.add(friend.id)),
          ),
        SplitRow(
          title: "Add a friend",
          icon: Icons.person_add_rounded,
          onTap: () async {
            dynamic friend = await pushRoute(context, AddFriendPage());
            if (friend is SplitwisePerson && mounted)
              setState(() => chosen.add(friend.id));
          },
        ),
        SizedBox(height: 10),
        Padding(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 18),
          child: Button(label: "Save", expandedLayout: true, onTap: save),
        ),
        SizedBox(height: 15),
        if (widget.group != null)
          SplitRow(
            title: "Remove group",
            icon: Icons.group_off_rounded,
            onTap: remove,
          ),
        SizedBox(height: 40),
      ],
    );
  }
}

/// For the key that lets the app read and write the user's Splitwise account
class ConnectSplitwisePage extends StatefulWidget {
  const ConnectSplitwisePage({super.key});

  @override
  State<ConnectSplitwisePage> createState() => _ConnectSplitwisePageState();
}

class _ConnectSplitwisePageState extends State<ConnectSplitwisePage> {
  final TextEditingController key = TextEditingController();
  bool connecting = false;
  String? problem;

  @override
  void dispose() {
    key.dispose();
    super.dispose();
  }

  Future<void> connect() async {
    if (connecting || key.text.trim() == "") return;
    minimizeKeyboard(context);
    setState(() {
      connecting = true;
      problem = null;
    });
    try {
      await connectSplitwise(key.text);
      await checkNotificationsPermissionAll();
      openSnackbar(SnackbarMessage(
        title: "Connected to Splitwise",
        icon: Icons.link_rounded,
      ));
      if (mounted) popRoute(context);
    } catch (e) {
      if (mounted)
        setState(() {
          connecting = false;
          problem = e.toString();
        });
    }
  }

  void disconnect() {
    openPopup(
      context,
      icon: Icons.link_off_rounded,
      title: "Disconnect Splitwise?",
      description:
          "What was added stays. Your friends stay here with what they owe, but new shares and paybacks from Splitwise no longer arrive.",
      onCancelLabel: "Cancel",
      onCancel: () => popRoute(context),
      onSubmitLabel: "Disconnect",
      onSubmit: () async {
        popRoute(context);
        await disconnectSplitwise();
        if (mounted) setState(() {});
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    bool connected = isSplitwiseConnected;
    return PageFramework(
      dragDownToDismiss: true,
      title: "Splitwise",
      resizeToAvoidBottomInset: true,
      listWidgets: [
        SplitText(connected
            ? "Connected as ${splitwiseMe()?.name}. Your share of what friends add in Splitwise is counted here, and what you split here can be posted there."
            : "This is optional: splitting works without it. Connected, shares and paybacks that friends add in Splitwise arrive here, and your splits can be posted there."),
        if (!connected)
          SplitRow(
            title: "You need Splitwise Pro",
            subtitle:
                "Splitwise only gives a key to people with an active Pro subscription.",
            icon: Icons.info_rounded,
          ),
        SplitHeading(connected ? "Use another key" : "How to get your key"),
        SplitRow(
          title: "1. Open Splitwise's page and sign in",
          subtitle: "secure.splitwise.com/apps",
          icon: Icons.open_in_new_rounded,
          onTap: () => openUrl("https://secure.splitwise.com/apps"),
        ),
        SplitText("2. Choose to register an application.\n\n"
            "3. Fill in the form. Kishmish is fine as the name and the description. For the homepage, use https://www.splitwise.com. Leave the rest empty.\n\n"
            "4. Accept the terms and tap \"Register and get API key\".\n\n"
            "5. Copy the API key. If there is none yet, tap \"Create API key\" first. The consumer key and consumer secret on that page are something else.\n\n"
            "6. Paste it here and tap Connect."),
        TextInput(
          labelText: "API key",
          controller: key,
          obscureText: true,
          autocorrect: false,
          icon: Icons.key_rounded,
          onSubmitted: (_) => connect(),
        ),
        SizedBox(height: 10),
        Padding(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 18),
          child: Button(
            label: connecting ? "Connecting..." : "Connect",
            disabled: connecting,
            expandedLayout: true,
            onTap: connect,
          ),
        ),
        if (problem != null) ...[
          SizedBox(height: 10),
          SplitRow(
            title: "Could not connect",
            subtitle: problem,
            icon: Icons.warning_rounded,
          ),
        ],
        SizedBox(height: 10),
        SplitText(
            "The key stays on this phone, encrypted and left out of backups. Expenses from before today aren't added. What friends owe you now is the starting balance of the new Splitwise account."),
        if (connected)
          SplitRow(
            title: "Disconnect",
            icon: Icons.link_off_rounded,
            onTap: disconnect,
          ),
        SizedBox(height: 40),
      ],
    );
  }
}
