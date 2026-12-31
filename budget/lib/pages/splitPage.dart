import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/friendsPage.dart';
import 'package:budget/struct/bankMessages/bankMessageService.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/languageMap.dart';
import 'package:budget/struct/splitwise/phoneContacts.dart';
import 'package:budget/struct/splitwise/splitMath.dart';
import 'package:budget/struct/splitwise/splitService.dart';
import 'package:budget/struct/splitwise/splitwiseApi.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/contactChoices.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/selectChips.dart';
import 'package:budget/widgets/splitWidgets.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:flutter/material.dart';

/// What a notification about splits opens. Returns whether it was one.
Future<bool> openSplitPayload(BuildContext context, String payload) async {
  Uri uri = Uri.parse(payload);
  String? pk = uri.queryParameters["transactionPk"];
  if (uri.path == "openFriends") {
    pushRoute(context, FriendsPage());
    return true;
  }
  if (uri.path == "openSplit" && pk != null) {
    pushRoute(
        context, SplitDetailsPage(splitPk: pk.replaceFirst(splitPrefix, "")));
    return true;
  }
  if (uri.path == "splitTransaction" && pk != null) {
    try {
      Transaction transaction = await database.getTransactionFromPk(pk);
      if (context.mounted) await openSplitFor(context, transaction);
    } catch (e) {
      openSnackbar(SnackbarMessage(
        title: "This transaction was deleted",
        icon: Icons.warning_rounded,
      ));
    }
    return true;
  }
  return false;
}

/// To split a transaction, or to see how it is split. Returns whether it was
/// changed.
Future<bool> openSplitFor(BuildContext context, Transaction transaction) async {
  Split? split = await getSplitOf(transaction.transactionPk);
  if (!context.mounted) return false;
  return await pushRoute(
          context,
          split == null
              ? SplitPage(transaction: transaction)
              : SplitDetailsPage(splitPk: split.splitPk)) ==
      true;
}

bool canBeSplit(Transaction transaction) =>
    !transaction.income &&
    transaction.paid &&
    transaction.type == null &&
    transaction.categoryFk != "0";

enum SplitMode { equal, percent, amounts, parts }

class SplitPage extends StatefulWidget {
  const SplitPage({required this.transaction, this.split, super.key});
  final Transaction transaction;

  /// Set to change an existing split
  final Split? split;

  @override
  State<SplitPage> createState() => _SplitPageState();
}

class _SplitPageState extends State<SplitPage> {
  late final double total = paidAmount(widget.transaction);
  final SplitwisePerson me = splitMe();
  final List<SplitwisePerson> friends = splitFriends();
  final List<SplitwiseGroup> groups = splitGroups();
  final bool connected = isSplitwiseConnected;
  final Map<int, TextEditingController> amounts = {};
  final Map<int, TextEditingController> parts = {};
  final Map<int, TextEditingController> percents = {};

  /// Contacts that become friends once the split is saved
  final Map<int, PhoneContact> newFriends = {};
  int added = 0;

  String currency = "inr";
  int? groupId;
  List<SplitwisePerson> chosen = [];
  bool includeMe = true;
  SplitMode mode = SplitMode.equal;
  List<Company> usual = [];
  final TextEditingController searchField = TextEditingController();
  String search = "";
  bool saving = false;

  @override
  void initState() {
    super.initState();
    Split? split = widget.split;
    if (split != null) {
      groupId = split.groupId;
      chosen = [
        for (SplitShare share in split.shares)
          if (!share.isMe) SplitwisePerson(id: share.id, name: share.name)
      ];
      includeMe = toCents(split.myShare) > 0;
      List<double> equal =
          splitEqually(total, chosen.length + (includeMe ? 1 : 0));
      List<double> owed = [
        for (SplitShare share in split.shares)
          if (!share.isMe || includeMe) share.owed
      ]..sort();
      mode = (equal..sort()).toString() == owed.toString()
          ? SplitMode.equal
          : SplitMode.amounts;
      for (SplitShare share in split.shares)
        amounts[share.isMe ? me.id : share.id] =
            TextEditingController(text: share.owed.toStringAsFixed(2));
    }
    load();
  }

  Future<void> load() async {
    List<Split> splits = await getAllSplits();
    TransactionWallet wallet =
        await database.getWalletInstance(widget.transaction.walletFk);
    if (!mounted) return;
    setState(() {
      currency = wallet.currency ?? "inr";
      Set<int> known = {for (SplitwisePerson person in people()) person.id};
      usual = usualCompany(pastCompany(splits),
              description: widget.transaction.name,
              date: widget.transaction.dateCreated)
          .where((company) =>
              known.containsAll(company.friendIds) &&
              (company.groupId == null || groupOf(company.groupId) != null))
          .toList();
      // Those the user shares with most come first
      Map<int, int> times = {};
      for (Split split in splits)
        for (SplitShare share in split.shares)
          times[share.id] = (times[share.id] ?? 0) + 1;
      friends.sort((a, b) {
        int byTimes = (times[b.id] ?? 0).compareTo(times[a.id] ?? 0);
        return byTimes != 0
            ? byTimes
            : a.name.toLowerCase().compareTo(b.name.toLowerCase());
      });
    });
  }

  /// In a group or in Splitwise, everyone has to be added there first
  bool get canAddFriends => !connected && groupId == null;

  @override
  void dispose() {
    searchField.dispose();
    for (TextEditingController controller in [
      ...amounts.values,
      ...parts.values,
      ...percents.values
    ]) controller.dispose();
    super.dispose();
  }

  SplitwiseGroup? groupOf(int? id) =>
      groups.where((group) => group.id == id).firstOrNull;

  /// Everyone who can be chosen
  List<SplitwisePerson> people() => groupId == null
      ? {
          for (SplitwisePerson person in [
            ...friends,
            for (SplitwiseGroup group in groups) ...group.members
          ])
            if (person.id != me.id) person.id: person
        }.values.toList()
      : groupOf(groupId)
              ?.members
              .where((member) => member.id != me.id)
              .toList() ??
          chosen;

  List<SplitwisePerson> get sharing => [if (includeMe) me, ...chosen];

  double typed(Map<int, TextEditingController> fields, int id,
      {double empty = 0}) {
    String text = (fields[id]?.text ?? "").replaceAll(",", ".").trim();
    return text == "" ? empty : double.tryParse(text) ?? 0;
  }

  Map<int, double> get shares {
    List<SplitwisePerson> sharing = this.sharing;
    List<double> values = switch (mode) {
      SplitMode.equal => splitEqually(total, sharing.length),
      SplitMode.amounts => [
          for (SplitwisePerson person in sharing)
            roundMoney(typed(amounts, person.id))
        ],
      SplitMode.percent => percentLeft == 0
          // Without losing a paisa
          ? splitByParts(total, [
              for (SplitwisePerson person in sharing) typed(percents, person.id)
            ])
          : [
              for (SplitwisePerson person in sharing)
                roundMoney(total * typed(percents, person.id) / 100)
            ],
      SplitMode.parts => splitByParts(total, [
          for (SplitwisePerson person in sharing)
            typed(parts, person.id, empty: 1)
        ]),
    };
    return {
      for (var (index, person) in sharing.indexed) person.id: values[index]
    };
  }

  /// What is missing to 100%, with two digits
  double get percentLeft => roundMoney(
      100 - sharing.fold(0, (sum, person) => sum + typed(percents, person.id)));

  /// Why it can't be saved yet
  String? get problem {
    if (chosen.isEmpty) return "Pick who was there";
    double sum = shares.values.fold(0, (sum, share) => sum + share);
    if (shares.values.any((share) => share < 0)) return "Check the amounts";
    if (mode == SplitMode.percent && percentLeft != 0) {
      String percent = percentLeft
          .abs()
          .toStringAsFixed(2)
          .replaceFirst(RegExp(r"\.?0+$"), "");
      return percentLeft > 0
          ? "$percent% left to divide"
          : "$percent% too much";
    }
    if (sameMoney(sum, total)) return null;
    return sum < total
        ? "${money(roundMoney(total - sum), currency)} left to divide"
        : "${money(roundMoney(sum - total), currency)} too much";
  }

  void toggle(SplitwisePerson person) => setState(() {
        int before = chosen.length;
        chosen.removeWhere((other) => other.id == person.id);
        if (chosen.length == before) chosen.add(person);
      });

  void chooseGroup(SplitwiseGroup? group) => setState(() {
        groupId = group?.id;
        search = "";
        if (group != null)
          chosen = group.members.where((member) => member.id != me.id).toList();
      });

  void chooseCompany(Company company) => setState(() {
        groupId = company.groupId;
        chosen = people()
            .where((person) => company.friendIds.contains(person.id))
            .toList();
      });

  String companyName(Company company) {
    List<String> names = [
      for (SplitwisePerson person in [
        ...friends,
        for (SplitwiseGroup group in groups) ...group.members
      ])
        if (company.friendIds.contains(person.id)) person.name.split(" ").first
    ].toSet().toList();
    String? group = groupOf(company.groupId)?.name;
    String who =
        names.length > 3 ? "${names.length} friends" : names.join(", ");
    return group == null ? who : "$who ($group)";
  }

  /// Somebody who isn't a friend yet. Only saved together with the split.
  void addNewFriend(PhoneContact contact) => setState(() {
        // No friend has an id as low as this
        int id = -1000000000 - added++;
        newFriends[id] = contact;
        SplitwisePerson friend = SplitwisePerson(
            id: id, name: contact.name, phones: contact.numbers);
        friends.add(friend);
        chosen.add(friend);
        search = "";
        searchField.clear();
      });

  Future<void> saveNewFriends() async {
    for (SplitwisePerson person in [...chosen]) {
      PhoneContact? contact = newFriends[person.id];
      if (contact == null) continue;
      SplitwisePerson friend =
          await addFriend(contact.name, phones: contact.numbers);
      newFriends.remove(person.id);
      chosen[chosen.indexOf(person)] = friend;
      friends[friends.indexOf(person)] = friend;
      for (Map<int, TextEditingController> fields in [amounts, parts, percents])
        if (fields.remove(person.id) case TextEditingController field)
          fields[friend.id] = field;
    }
  }

  /// With [inSplitwise] the user then adds it in the Splitwise app
  Future<void> save({required bool post, bool inSplitwise = false}) async {
    if (saving || problem != null) return;
    setState(() => saving = true);
    try {
      await saveNewFriends();
      Map<int, double> shares = this.shares;
      Split saved = await saveSplit(
        transactionPk: widget.transaction.transactionPk,
        groupId: groupId,
        post: post,
        shares: [
          SplitShare(
              id: me.id,
              name: me.name,
              isMe: true,
              paid: total,
              owed: shares[me.id] ?? 0),
          for (SplitwisePerson friend in chosen)
            SplitShare(
                id: friend.id, name: friend.name, owed: shares[friend.id]!),
        ],
      );
      openSnackbar(SnackbarMessage(
        title: "Your share: ${money(saved.myShare, saved.currency)}",
        description: post ? "Posting to Splitwise" : "Saved in $globalAppName",
        icon: Icons.group_rounded,
      ));
      if (inSplitwise) await addInSplitwise(saved);
      if (mounted) popRoute(context, true);
    } catch (e) {
      openSnackbar(SnackbarMessage(
        title: "Could not save the split",
        description: e.toString(),
        icon: Icons.warning_rounded,
      ));
      if (mounted) setState(() => saving = false);
    }
  }

  Widget shareRow(SplitwisePerson person, double share) {
    bool isMe = person.id == me.id;
    Widget? field;
    if (mode != SplitMode.equal) {
      Map<int, TextEditingController> fields = switch (mode) {
        SplitMode.amounts => amounts,
        SplitMode.percent => percents,
        _ => parts,
      };
      field = SizedBox(
        width: 105,
        child: TextInput(
          key: ValueKey("${mode.name}${person.id}"),
          labelText: mode == SplitMode.parts ? "1" : "0",
          suffix: mode == SplitMode.percent ? "%" : null,
          controller: fields.putIfAbsent(
              person.id,
              () => TextEditingController(
                  text: mode == SplitMode.parts ? "1" : "")),
          numbersOnly: true,
          padding: EdgeInsetsDirectional.zero,
          textAlign: TextAlign.end,
          onChanged: (_) => setState(() {}),
        ),
      );
    }
    return SplitRow(
      title: isMe ? "My share" : person.name,
      subtitle: mode == SplitMode.parts || mode == SplitMode.percent
          ? money(share, currency)
          : null,
      icon: Icons.check_circle_rounded,
      highlighted: true,
      trailing: mode == SplitMode.equal ? money(share, currency) : null,
      trailingWidget: field,
      onTap: () => isMe ? setState(() => includeMe = false) : toggle(person),
    );
  }

  @override
  Widget build(BuildContext context) {
    Map<int, double> shares = chosen.isEmpty ? {me.id: total} : this.shares;
    String? problem = this.problem;
    Set<int> chosenIds = {for (SplitwisePerson person in chosen) person.id};
    List<SplitwisePerson> others = people()
        .where((person) =>
            !chosenIds.contains(person.id) &&
            person.name.toLowerCase().contains(search.toLowerCase()))
        .toList();
    bool isInSplitwise = widget.split?.isInSplitwise == true;
    return PageFramework(
      dragDownToDismiss: true,
      title: "Split ${money(total, currency)}",
      resizeToAvoidBottomInset: true,
      staticOverlay: Align(
        alignment: AlignmentDirectional.bottomCenter,
        child: Container(
          color: Theme.of(context).colorScheme.background,
          padding: EdgeInsetsDirectional.only(
              start: 15,
              end: 15,
              top: 8,
              bottom: 10 + MediaQuery.paddingOf(context).bottom),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Button(
                label: problem ??
                    (!connected
                        ? "Save"
                        : isInSplitwise
                            ? "Update in Splitwise"
                            : "Post to Splitwise"),
                disabled: problem != null || saving,
                expandedLayout: true,
                onTap: () => save(post: connected),
              ),
              if (!connected || !isInSplitwise) ...[
                SizedBox(height: 8),
                Button(
                  label: connected
                      ? "Save without posting"
                      : "Save and add in Splitwise",
                  disabled: problem != null || saving,
                  expandedLayout: true,
                  color: Theme.of(context).colorScheme.secondaryContainer,
                  textColor: Theme.of(context).colorScheme.onSecondaryContainer,
                  onTap: () => save(post: false, inSplitwise: !connected),
                ),
              ],
            ],
          ),
        ),
      ),
      listWidgets: [
        SplitText(widget.transaction.name),
        if (usual.isNotEmpty && widget.split == null) ...[
          SplitHeading("Usual"),
          SelectChips<Company>(
            items: usual,
            wrapped: true,
            allowMultipleSelected: false,
            extraHorizontalPadding: 13,
            getLabel: companyName,
            getSelected: (company) =>
                company.groupId == groupId &&
                company.friendIds.length == chosenIds.length &&
                company.friendIds.containsAll(chosenIds),
            onSelected: chooseCompany,
          ),
        ],
        if (groups.isNotEmpty) ...[
          SplitHeading("Group"),
          SelectChips<SplitwiseGroup?>(
            items: [null, ...groups],
            allowMultipleSelected: false,
            extraHorizontalPadding: 13,
            getLabel: (group) => group?.name ?? "No group",
            getSelected: (group) => group?.id == groupId,
            onSelected: chooseGroup,
          ),
        ],
        SplitHeading("How to split"),
        SelectChips<SplitMode>(
          items: SplitMode.values,
          wrapped: true,
          allowMultipleSelected: false,
          extraHorizontalPadding: 13,
          getLabel: (mode) => switch (mode) {
            SplitMode.equal => "Equally",
            SplitMode.percent => "Percentage",
            SplitMode.amounts => "Amount",
            SplitMode.parts => "Shares",
          },
          getSelected: (item) => item == mode,
          onSelected: (item) => setState(() => mode = item),
        ),
        SizedBox(height: 8),
        if (includeMe)
          shareRow(me, shares[me.id] ?? 0)
        else
          SplitRow(
            title: "My share",
            subtitle: "You paid only for others",
            icon: Icons.radio_button_unchecked_rounded,
            trailing: money(0, currency),
            onTap: () => setState(() => includeMe = true),
          ),
        for (SplitwisePerson person in chosen)
          shareRow(person, shares[person.id] ?? 0),
        SplitHeading(groupId == null ? "Friends" : "Others in the group"),
        if (canAddFriends || people().length > 8)
          Padding(
            padding: const EdgeInsetsDirectional.only(bottom: 8),
            child: TextInput(
              labelText:
                  canAddFriends ? "Search friends and contacts" : "Search",
              controller: searchField,
              icon: Icons.search_rounded,
              onChanged: (value) => setState(() => search = value.trim()),
            ),
          ),
        if (others.isEmpty && !canAddFriends)
          SplitText(people().isEmpty
              ? "Add friends in Splitwise first, then open this again."
              : search == ""
                  ? "Everyone is chosen."
                  : "Nobody with that name."),
        for (SplitwisePerson person in others)
          SplitRow(
            title: person.name,
            icon: Icons.radio_button_unchecked_rounded,
            onTap: () => toggle(person),
          ),
        if (canAddFriends)
          ContactChoices(
            search: search,
            friends: friends,
            onContact: addNewFriend,
            onName: (name) =>
                addNewFriend(PhoneContact(name: name, numbers: [])),
          ),
        SizedBox(height: 150),
      ],
    );
  }
}

/// Copies what has to be typed, and opens Splitwise. An expense can't be filled
/// in there from another app.
Future<void> addInSplitwise(Split split) async {
  copyToClipboard(describeForSplitwise(split), showSnackbar: false);
  openSnackbar(SnackbarMessage(
    title: "Copied",
    description: "Add it in Splitwise with these amounts",
    icon: Icons.copy_rounded,
  ));
  if (!await openSplitwiseApp()) openUrl("https://secure.splitwise.com/");
}

/// Who owes what of one expense, and whether it is in Splitwise
class SplitDetailsPage extends StatefulWidget {
  const SplitDetailsPage({required this.splitPk, super.key});
  final String splitPk;

  @override
  State<SplitDetailsPage> createState() => _SplitDetailsPageState();
}

class _SplitDetailsPageState extends State<SplitDetailsPage> {
  late final Stream<List<Split>> splits = watchAllSplits();
  List<Transaction>? possible;
  bool isAsking = false;

  Future<void> findPossible(Split split) async {
    if (isAsking) return;
    isAsking = true;
    List<Transaction> found = await findPaymentsForSplit(split);
    if (mounted) setState(() => possible = found);
  }

  Future<void> answer(Split split, Transaction? payment) async {
    await answerWhichPayment(split, payment);
    openSnackbar(SnackbarMessage(
      title: payment == null ? "Saved" : "Matched to your payment",
      icon: Icons.check_rounded,
    ));
  }

  Future<void> openPayment(Split split) async {
    Transaction payment = await database.getTransactionFromPk(split.paymentFk!);
    if (mounted)
      pushRoute(
        context,
        AddTransactionPage(
          transaction: payment,
          routesToPopAfterDelete: RoutesToPopAfterDelete.One,
        ),
      );
  }

  Future<void> edit(Split split) async {
    Transaction payment = await database.getTransactionFromPk(split.paymentFk!);
    if (!mounted) return;
    pushRoute(context, SplitPage(transaction: payment, split: split));
  }

  void remove(Split split) {
    openPopup(
      context,
      icon: Icons.group_off_rounded,
      title: "Remove this split?",
      description: [
        if (split.paymentFk != null)
          "Your payment counts in full again."
        else
          "Your share no longer counts as spending.",
        if (split.isInSplitwise)
          isSplitwiseConnected
              ? "It is also deleted in Splitwise, for everyone."
              : "It stays in Splitwise.",
      ].join(" "),
      onCancelLabel: "Cancel",
      onCancel: () => popRoute(context),
      onSubmitLabel: "Remove",
      onSubmit: () async {
        popRoute(context);
        try {
          await removeSplit(split);
          if (mounted) popRoute(context, true);
        } catch (e) {
          openSnackbar(SnackbarMessage(
            title: "Could not remove it",
            description: e.toString(),
            icon: Icons.warning_rounded,
          ));
        }
      },
    );
  }

  List<Widget> question(Split split) {
    if (split.question == null ||
        split.question == SplitQuestion.answered ||
        split.paymentFk != null) return [];
    findPossible(split);
    return [
      SplitHeading(split.isPayback
          ? "Which payment was this?"
          : "Which of your payments was this?"),
      for (Transaction payment in possible ?? <Transaction>[])
        SplitRow(
          title: payment.name == ""
              ? nameOfPayee(payment) ?? "Payment"
              : payment.name,
          subtitle: getWordedDateShortMore(payment.dateCreated),
          icon: Icons.account_balance_rounded,
          trailing: money(paidAmount(payment), split.currency),
          onTap: () => answer(split, payment),
        ),
      SplitRow(
        title: possible?.isEmpty == true
            ? "No payment with this amount was found"
            : "None of these",
        subtitle: "It was cash, or isn't in $globalAppName",
        icon: Icons.payments_rounded,
        onTap: () => answer(split, null),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<Split>>(
      stream: splits,
      builder: (context, snapshot) {
        List<Split> all = snapshot.data ?? [];
        Split? split =
            all.where((split) => split.splitPk == widget.splitPk).firstOrNull;
        if (split == null)
          return PageFramework(
            dragDownToDismiss: true,
            title: "Split",
            listWidgets: [
              if (snapshot.hasData) SplitText("This split was removed.")
            ],
          );
        String? group = groupName(split.groupId);
        List<SplitShare> payers =
            split.shares.where((share) => toCents(share.paid) > 0).toList();
        bool iPaidAll = payers.length == 1 && payers.single.isMe;
        return PageFramework(
          dragDownToDismiss: true,
          title: split.isPayback ? paybackTitle(split) : split.description,
          listWidgets: [
            SplitText([
              if (split.isPayback)
                money(split.cost, split.currency)
              else
                "${money(split.cost, split.currency)} paid by "
                    "${payers.map((share) => share.isMe ? "you" : share.name).join(", ")}",
              splitDate(split),
              if (group != null) "in $group",
            ].join(", ")),
            if (!isSplitwiseConnected && !split.isInSplitwise)
              SplitRow(
                title: "Add in Splitwise",
                subtitle: "Copies the amounts and opens Splitwise",
                icon: Icons.copy_rounded,
                onTap: () => addInSplitwise(split),
              )
            else
              SplitRow(
                title: statusText(split),
                icon: statusIcon(split),
                trailingWidget: split.removed || !isSplitwiseConnected
                    ? null
                    : switch (split.status) {
                        SplitStatus.notPosted => Button(
                            label: "Post to Splitwise",
                            onTap: () => postSplit(split.splitPk),
                          ),
                        SplitStatus.failed => Button(
                            label: "Retry",
                            onTap: () => postSplit(split.splitPk),
                          ),
                        SplitStatus.posting => SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                        SplitStatus.posted => null,
                      },
              ),
            if (split.removed)
              SplitText(
                  "You deleted this payment here, so it doesn't count. It is still in Splitwise."),
            ...question(split),
            if (!split.isPayback) ...[
              SplitHeading("Shares"),
              for (SplitShare share in split.shares)
                if (toCents(share.owed) > 0 || share.isMe)
                  SplitRow(
                    title: share.isMe ? "My share" : share.name,
                    subtitle: share.isMe
                        ? "Counts as your spending"
                        : paidBack(split, share, all),
                    icon: share.isMe
                        ? Icons.person_rounded
                        : Icons.person_outline_rounded,
                    trailing: money(share.owed, split.currency),
                    onTap: share.isMe
                        ? null
                        : () =>
                            pushRoute(context, FriendPage(friendId: share.id)),
                  ),
            ],
            SplitHeading("More"),
            if (split.paymentFk != null)
              SplitRow(
                title: "Open the payment",
                icon: Icons.receipt_long_rounded,
                onTap: () => openPayment(split),
              ),
            if (split.isInSplitwise)
              SplitRow(
                title: "Open Splitwise",
                icon: Icons.open_in_new_rounded,
                onTap: () => openUrl("https://secure.splitwise.com/"),
              ),
            if (!split.isPayback &&
                iPaidAll &&
                split.paymentFk != null &&
                split.status != SplitStatus.posting)
              SplitRow(
                title: "Change the split",
                icon: Icons.edit_rounded,
                onTap: () => edit(split),
              ),
            if (split.isPayback && split.paymentFk != null)
              SplitRow(
                title: "Not a payback",
                subtitle: toCents(split.myPaid) == 0
                    ? "Count this money as income"
                    : "Count this money as spending",
                icon: Icons.undo_rounded,
                onTap: () async {
                  await undoPayback(split);
                  if (context.mounted) popRoute(context, true);
                },
              )
            else if (split.status != SplitStatus.posting && !split.removed)
              SplitRow(
                title: split.isPayback ? "Remove payback" : "Remove split",
                icon: Icons.group_off_rounded,
                onTap: () => remove(split),
              ),
            SizedBox(height: 40),
          ],
        );
      },
    );
  }

  String? paidBack(Split split, SplitShare share, List<Split> all) {
    if (toCents(split.owedBy(share.id)) <= 0) return null;
    OpenAmount<Split>? entry = openWith(share.id, split.currency, all)
        .where((entry) => entry.entry.source.splitPk == split.splitPk)
        .firstOrNull;
    if (entry == null) return null;
    if (toCents(entry.open) == 0) return "Paid back";
    return sameMoney(entry.open, entry.entry.amount)
        ? "Owes you"
        : "Still owes you ${money(entry.open, split.currency)}";
  }
}
