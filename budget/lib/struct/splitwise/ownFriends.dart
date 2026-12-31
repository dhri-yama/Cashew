part of 'splitService.dart';

// Friends and groups that the user keeps in the app itself, because Splitwise
// only gives a key to its Pro subscribers.
//
// They look like those from Splitwise, but have negative ids. Once Splitwise is
// connected, a friend can be linked to the same person there. The ids in the
// splits then change, so nothing has to be entered again or counts twice.

// Part of the settings, so that they are in the app's own backups too
const String _ownFriendsKey = "friends";
const String _ownGroupsKey = "friendGroups";

/// The user, as long as there is no Splitwise account
const SplitwisePerson _ownMe = SplitwisePerson(id: -1, name: "You");

SplitwisePerson splitMe() => splitwiseMe() ?? _ownMe;

/// Their balances are what they owed when Splitwise was disconnected. All
/// others start at zero.
List<SplitwisePerson> ownFriends() => [
      for (dynamic friend in appStateSettings[_ownFriendsKey] ?? [])
        SplitwisePerson.fromJson(Map<String, dynamic>.from(friend))
    ];

/// Without the user as a member, and without debts: see [debtsInGroup]
List<SplitwiseGroup> ownGroups() => [
      for (dynamic group in appStateSettings[_ownGroupsKey] ?? [])
        SplitwiseGroup.fromJson(Map<String, dynamic>.from(group))
    ];

bool isOwnFriend(int id) => ownFriends().any((friend) => friend.id == id);
bool isOwnGroup(int? id) => id != null && id < 0;

/// Everyone that something can be split with
List<SplitwisePerson> splitFriends() =>
    [...splitwiseFriends(), ...ownFriends()];

List<SplitwiseGroup> splitGroups() => [
      ...splitwiseGroups(),
      for (SplitwiseGroup group in ownGroups())
        SplitwiseGroup(
            id: group.id,
            name: group.name,
            members: [splitMe(), ...group.members],
            debts: []),
    ];

Future<void> _saveOwnFriends(List<SplitwisePerson> friends) => updateSettings(
    _ownFriendsKey, [for (SplitwisePerson friend in friends) friend.toJson()],
    updateGlobalState: false);

Future<void> _saveOwnGroups(List<SplitwiseGroup> groups) => updateSettings(
    _ownGroupsKey, [for (SplitwiseGroup group in groups) group.toJson()],
    updateGlobalState: false);

/// Something the user should change, such as a name that is taken
class FriendProblem implements Exception {
  const FriendProblem(this.message);
  final String message;
  @override
  String toString() => message;
}

String _checkedName(String name, Iterable<(int, String)> others, {int? id}) {
  name = name.trim().replaceAll(RegExp(r"\s+"), " ");
  if (name == "") throw FriendProblem("Type a name first.");
  if (others.any((other) =>
      other.$1 != id && other.$2.toLowerCase() == name.toLowerCase()))
    throw FriendProblem("There is already one with the name $name.");
  return name;
}

String _checkedFriendName(String name, {int? id}) => _checkedName(name,
    [for (SplitwisePerson friend in splitFriends()) (friend.id, friend.name)],
    id: id);

// ---- Changing friends ----

Future<SplitwisePerson> addFriend(String name,
    {List<String> phones = const []}) async {
  List<SplitwisePerson> friends = ownFriends();
  // Two contacts with the same name
  if (phones.isNotEmpty &&
      splitFriends().any(
          (friend) => friend.name.toLowerCase() == name.trim().toLowerCase()))
    name = "${name.trim()} (${phones.first.substring(6)})";
  name = _checkedFriendName(name);
  // Splits can still have the ids of friends that aren't in the list
  int lowest = _ownMe.id;
  for (int id in [
    for (SplitwisePerson friend in friends) friend.id,
    for (Split split in await getAllSplits())
      for (SplitShare share in split.shares) share.id
  ]) if (id < lowest) lowest = id;
  SplitwisePerson friend =
      SplitwisePerson(id: lowest - 1, name: name, phones: phones);
  await _saveOwnFriends([...friends, friend]);
  splitwiseChanged.value++;
  return friend;
}

Future<void> renameFriend(int id, String name) async {
  name = _checkedFriendName(name, id: id);
  await _replacePerson(id, SplitwisePerson(id: id, name: name));
  await _saveOwnFriends([
    for (SplitwisePerson friend in ownFriends())
      friend.id == id
          ? SplitwisePerson(
              id: id,
              name: name,
              balances: friend.balances,
              phones: friend.phones)
          : friend
  ]);
  splitwiseChanged.value++;
}

/// Only for friends without any splits, whose amounts would be lost otherwise
Future<void> removeFriend(int id) async {
  if ((await getAllSplits())
      .any((split) => split.shares.any((share) => share.id == id)))
    throw FriendProblem(
        "They are part of payments you split. Remove those splits first.");
  await _saveOwnFriends(
      ownFriends().where((friend) => friend.id != id).toList());
  await _saveOwnGroups([
    for (SplitwiseGroup group in ownGroups())
      _withMembers(
          group, group.members.where((member) => member.id != id).toList())
  ]);
  splitwiseChanged.value++;
}

SplitwiseGroup _withMembers(
        SplitwiseGroup group, List<SplitwisePerson> members) =>
    SplitwiseGroup(id: group.id, name: group.name, members: members, debts: []);

/// Creates a group, or changes it if there is an [id]
Future<int> saveGroup(
    {int? id,
    required String name,
    required List<SplitwisePerson> members}) async {
  List<SplitwiseGroup> groups = ownGroups();
  name = _checkedName(name,
      [for (SplitwiseGroup group in splitGroups()) (group.id, group.name)],
      id: id);
  if (members.isEmpty) throw FriendProblem("Pick who is in the group.");
  if (id == null) {
    int lowest = 0;
    for (int? other in [
      for (SplitwiseGroup group in groups) group.id,
      for (Split split in await getAllSplits()) split.groupId
    ]) if (other != null && other < lowest) lowest = other;
    id = lowest - 1;
  }
  SplitwiseGroup changed = SplitwiseGroup(id: id, name: name, members: [
    for (SplitwisePerson member in members)
      SplitwisePerson(id: member.id, name: member.name)
  ], debts: []);
  await _saveOwnGroups([
    for (SplitwiseGroup group in groups)
      if (group.id != id) group,
    changed
  ]);
  splitwiseChanged.value++;
  return id;
}

/// The expenses stay, only without a group
Future<void> removeGroup(int id) async {
  await inMessageQueue(() => database.transaction(() async {
        for (Split split in await getAllSplits())
          if (split.groupId == id)
            await _save(split.copyWith(groupId: Value(null)));
      }));
  await _saveOwnGroups(ownGroups().where((group) => group.id != id).toList());
  splitwiseChanged.value++;
}

/// Puts another person, or the same one with another name, in the place of [id]
Future<void> _replacePerson(int id, SplitwisePerson person,
    {bool isMe = false}) async {
  await inMessageQueue(() => database.transaction(() async {
        for (Split split in await getAllSplits()) {
          // What Splitwise knows has its ids already
          if (split.isInSplitwise && person.id != id) continue;
          List<SplitShare> shares = split.shares;
          if (!shares.any((share) => share.id == id && share.isMe == isMe))
            continue;
          Map<int, SplitShare> changed = {};
          for (SplitShare share in shares) {
            if (share.id == id)
              share = SplitShare(
                  id: person.id,
                  name: person.name,
                  isMe: share.isMe,
                  paid: share.paid,
                  owed: share.owed);
            SplitShare? same = changed[share.id];
            changed[share.id] = same == null
                ? share
                : SplitShare(
                    id: share.id,
                    name: person.name,
                    isMe: share.isMe,
                    paid: roundMoney(same.paid + share.paid),
                    owed: roundMoney(same.owed + share.owed));
          }
          List<SplitShare> result = changed.values.toList();
          await _saveAligned(split.copyWith(
            sharesJson: encodeShares(result),
            debtsJson: person.id == id ? null : encodeDebts(debtsOf(result)),
          ));
        }
      }));
  if (isMe) return;
  await _saveOwnGroups([
    for (SplitwiseGroup group in ownGroups())
      _withMembers(
          group,
          {
            for (SplitwisePerson member in group.members)
              if (member.id == id)
                person.id: SplitwisePerson(id: person.id, name: person.name)
              else
                member.id: member
          }.values.toList())
  ]);
}

/// Friends that are in splits but not in the list, for example because a backup
/// had no settings
Future<void> _restoreOwnFriends() async {
  if (isSplitwiseConnected) return;
  List<SplitwisePerson> friends = ownFriends();
  Set<int> known = {for (SplitwisePerson friend in friends) friend.id};
  int before = friends.length;
  for (Split split in await getAllSplits())
    for (SplitShare share in split.shares)
      if (!share.isMe && known.add(share.id))
        friends.add(SplitwisePerson(id: share.id, name: share.name));
  if (friends.length != before) await _saveOwnFriends(friends);
}

// ---- What a friend paid ----

/// Something that a friend paid for the user. In Splitwise the friend would add
/// it, without it the user does.
Future<Split> addPaidByFriend({
  required SplitwisePerson friend,
  required double amount,
  required String description,
  int? groupId,
}) =>
    inMessageQueue(() => database.transaction(() async {
          SplitwisePerson me = splitMe();
          List<SplitShare> shares = [
            SplitShare(id: me.id, name: me.name, isMe: true, owed: amount),
            SplitShare(id: friend.id, name: friend.name, paid: amount),
          ];
          Split split = (await _saveAligned(Split(
            splitPk: uuid.v4(),
            description: description,
            cost: amount,
            currency: "inr",
            date: DateTime.now(),
            groupId: groupId,
            isPayback: false,
            status: SplitStatus.notPosted,
            sharesJson: encodeShares(shares),
            debtsJson: encodeDebts(debtsOf(shares)),
            removed: false,
            dateCreated: DateTime.now(),
          )))!;
          await _reconcile();
          return split;
        }));

// ---- Groups ----

/// Who owes whom in a group that isn't in Splitwise. Paybacks usually have no
/// group, so only what is still open counts.
List<(SplitDebt, String currency)> debtsInGroup(
    SplitwiseGroup group, List<Split> splits) {
  if (!isOwnGroup(group.id)) return group.debts;
  int me = splitMe().id;
  List<Split> shared =
      splits.where((split) => split.groupId == group.id).toList();
  Set<int> people = {
    for (SplitwisePerson member in group.members) member.id,
    for (Split split in shared)
      for (SplitShare share in split.shares)
        if (!share.isMe) share.id
  }..remove(me);
  List<(SplitDebt, String)> debts = [];
  for (String currency in {for (Split split in shared) split.currency})
    for (int id in people) {
      double open = openWith(id, currency, splits)
          .where((entry) => entry.entry.source.groupId == group.id)
          .fold(0, (sum, entry) => sum + entry.open);
      if (toCents(open) > 0) {
        debts.add((SplitDebt(id, me, roundMoney(open)), currency));
        continue;
      }
      double inGroup = shared
          .where((split) => split.currency == currency)
          .fold(0, (sum, split) => sum + split.owedBy(id));
      double owe = -[inGroup, balanceWith(id, currency, splits)]
          .reduce((a, b) => a > b ? a : b);
      if (toCents(owe) > 0)
        debts.add((SplitDebt(me, id, roundMoney(owe)), currency));
    }
  return debts;
}

// ---- Adding a split in the Splitwise app ----

/// Everything that has to be typed in Splitwise
String describeForSplitwise(Split split) {
  String amount(double value) => money(value, split.currency);
  if (split.isPayback)
    return "${paybackTitle(split)}: ${amount(split.cost)}, "
        "${DateFormat("d MMM yyyy").format(split.date)}";
  String who(SplitShare share) => share.isMe ? "Me" : share.name;
  return [
    split.description,
    "${amount(split.cost)}, ${DateFormat("d MMM yyyy").format(split.date)}",
    "Paid by ${split.shares.where((share) => toCents(share.paid) > 0).map(who).join(", ")}",
    if (groupName(split.groupId) case String group) "Group: $group",
    "",
    for (SplitShare share in split.shares)
      if (toCents(share.owed) > 0) "${who(share)}: ${amount(share.owed)}",
  ].join("\n");
}

// ---- After connecting to Splitwise ----

/// Friends the user added here that aren't linked to somebody in Splitwise yet
List<SplitwisePerson> friendsToLink() => !isSplitwiseConnected
    ? []
    : ownFriends().where((friend) => friend.id < 0).toList();

/// Makes a friend added here the same person as one in Splitwise
Future<void> linkFriend(int id, SplitwisePerson person) async {
  await _link(id, person);
  await _lookForAddedByHand();
  splitwiseChanged.value++;
  await syncSplitwise();
}

Future<void> _link(int id, SplitwisePerson person) async {
  await _replacePerson(id, person);
  await sharedPreferences.setString(
      _payeesKey,
      json.encode({
        for (MapEntry<String, dynamic> payee in _friendPayees().entries)
          payee.key: payee.value == id ? person.id : payee.value
      }));
  await _saveOwnFriends(
      ownFriends().where((friend) => friend.id != id).toList());
}

/// The next sync also looks at older expenses, because the user may have added
/// these splits in Splitwise as well
Future<void> _lookForAddedByHand() async {
  DateTime? updated =
      DateTime.tryParse(sharedPreferences.getString(_updatedKey) ?? "");
  for (Split split in await getAllSplits()) {
    if (split.isInSplitwise || split.removed) continue;
    DateTime from = split.date.subtract(_paybackWindow).toUtc();
    if (updated == null || from.isBefore(updated)) updated = from;
  }
  if (updated != null)
    await sharedPreferences.setString(
        _updatedKey, updated.toUtc().toIso8601String());
}

/// What was split so far now belongs to the account that was just connected
Future<void> _moveToSplitwise(
    SplitwisePerson me, List<SplitwisePerson> friends) async {
  for (int id in {
    for (Split split in await getAllSplits())
      if (!split.isInSplitwise && split.mine != null && split.mine!.id != me.id)
        split.mine!.id
  }) await _replacePerson(id, me, isMe: true);
  // These came from Splitwise in the first place
  await _saveOwnFriends(ownFriends()
      .where((own) => !friends.any((friend) => friend.id == own.id))
      .toList());
  for (SplitwisePerson own in ownFriends()) {
    List<SplitwisePerson> same = friends
        .where((friend) => friend.name.toLowerCase() == own.name.toLowerCase())
        .toList();
    if (own.id < 0 && same.length == 1) await _link(own.id, same.single);
  }
  await _lookForAddedByHand();
}

/// Friends stay with what they owe when there is no Splitwise any more
Future<void> _keepSplitwiseFriends() async {
  List<Split> splits = await getAllSplits();
  List<SplitwisePerson> own = ownFriends();
  for (SplitwisePerson friend in splitwiseFriends()) {
    if (own.any((other) => other.id == friend.id)) continue;
    // From now on the balance is the sum of all splits, so only the rest of it
    // has to be kept
    Map<String, double> rest = {...friend.balances};
    for (Split split in splits)
      if (split.isInSplitwise && !split.removed)
        rest[split.currency] =
            roundMoney((rest[split.currency] ?? 0) - split.owedBy(friend.id));
    rest.removeWhere((currency, amount) => toCents(amount) == 0);
    own.add(SplitwisePerson(id: friend.id, name: friend.name, balances: rest));
  }
  await _saveOwnFriends(own);
}
