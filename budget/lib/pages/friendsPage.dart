import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/splitPage.dart';
import 'package:budget/struct/languageMap.dart';
import 'package:budget/struct/splitwise/splitMath.dart';
import 'package:budget/struct/splitwise/splitService.dart';
import 'package:budget/struct/splitwise/splitwiseApi.dart';
import 'package:budget/widgets/button.dart';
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
      if (!isSplitwiseConnected) return ConnectSplitwisePage();
      List<SplitwisePerson> friends = splitwiseFriends();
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
          .where(
              (split) => !split.removed && split.status != SplitStatus.posted)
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
          if (splitwiseError != null)
            SplitRow(
              title: "Splitwise isn't up to date",
              subtitle: splitwiseError,
              icon: Icons.warning_rounded,
              onTap: () => pushRoute(context, ConnectSplitwisePage()),
            ),
          ...totals,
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
            SplitText("Friends you add in Splitwise show up here."),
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
          if (splitwiseGroups().isNotEmpty) SplitHeading("Groups"),
          for (SplitwiseGroup group in splitwiseGroups())
            GroupEntry(group: group),
          SplitHeading("Splitwise"),
          SplitRow(
            title: "Connected as ${splitwiseMe()?.name ?? ""}",
            subtitle: lastSplitwiseSync == null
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
    bool isWaiting = split.status != SplitStatus.posted;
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
      trailingWidget: split.status == SplitStatus.failed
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
          nextLabel: "Record in Splitwise",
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

  @override
  Widget build(BuildContext context) {
    return SplitsBuilder(builder: (context, splits) {
      SplitwisePerson? friend = splitwiseFriends()
          .where((friend) => friend.id == friendId)
          .firstOrNull;
      if (friend == null)
        return PageFramework(
          dragDownToDismiss: true,
          title: "Friend",
          listWidgets: [SplitText("They aren't your friend in Splitwise.")],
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
          SizedBox(height: 40),
        ],
      );
    });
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
  const GroupEntry({required this.group, super.key});
  final SplitwiseGroup group;

  @override
  Widget build(BuildContext context) {
    SplitwisePerson? me = group.members
        .where((member) => member.id == splitwiseMe()?.id)
        .firstOrNull;
    Map<String, double> balances = {
      for (MapEntry<String, double> balance
          in (me?.balances ?? <String, double>{}).entries)
        if (toCents(balance.value) != 0) balance.key: balance.value
    };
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

/// A group in Splitwise: what it cost the user and who owes whom
class GroupPage extends StatelessWidget {
  const GroupPage({required this.groupId, super.key});
  final int groupId;

  @override
  Widget build(BuildContext context) {
    return SplitsBuilder(builder: (context, splits) {
      SplitwiseGroup? group =
          splitwiseGroups().where((group) => group.id == groupId).firstOrNull;
      if (group == null)
        return PageFramework(
          dragDownToDismiss: true,
          title: "Group",
          listWidgets: [SplitText("This group isn't in Splitwise any more.")],
        );
      int? me = splitwiseMe()?.id;
      Map<int, String> names = {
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
          if (group.debts.isEmpty) SplitText("Everyone is settled."),
          for (var (debt, currency) in group.debts)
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
          SplitText(names.values.join(", ")),
          SplitHeading("Your expenses"),
          if (shared.isEmpty)
            SplitText(
                "Expenses with your share that are added from now on show up here."),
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
      if (mounted) {
        // Not a page of its own if it stands in for the list of friends
        if (context.findAncestorWidgetOfExactType<FriendsPage>() == null)
          popRoute(context);
        else
          setState(() => connecting = false);
      }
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
          "What was added stays. New shares and paybacks no longer arrive until you connect again.",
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
            : "Connect your Splitwise account to split payments with your friends and groups. Only your own share then counts as spending."),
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
