// Who owes what, without the database or Splitwise itself. Pure Dart, so it can
// be unit tested.

import 'dart:convert';
import 'dart:math';

/// What one person paid for an expense and what part of it is theirs
class SplitShare {
  const SplitShare({
    required this.id,
    required this.name,
    this.isMe = false,
    this.paid = 0,
    this.owed = 0,
  });

  /// In Splitwise
  final int id;
  final String name;
  final bool isMe;
  final double paid;
  final double owed;

  Map<String, dynamic> toJson() => {
        "id": id,
        "name": name,
        if (isMe) "me": true,
        "paid": paid,
        "owed": owed,
      };

  static SplitShare fromJson(Map<String, dynamic> json) => SplitShare(
        id: json["id"],
        name: json["name"],
        isMe: json["me"] == true,
        paid: (json["paid"] as num).toDouble(),
        owed: (json["owed"] as num).toDouble(),
      );
}

/// Who has to give money to whom because of one expense
class SplitDebt {
  const SplitDebt(this.from, this.to, this.amount);
  final int from;
  final int to;
  final double amount;

  Map<String, dynamic> toJson() => {"from": from, "to": to, "amount": amount};

  static SplitDebt fromJson(Map<String, dynamic> json) =>
      SplitDebt(json["from"], json["to"], (json["amount"] as num).toDouble());
}

String encodeShares(List<SplitShare> shares) =>
    json.encode([for (SplitShare share in shares) share.toJson()]);
List<SplitShare> decodeShares(String shares) =>
    [for (dynamic share in json.decode(shares)) SplitShare.fromJson(share)];
String encodeDebts(List<SplitDebt> debts) =>
    json.encode([for (SplitDebt debt in debts) debt.toJson()]);
List<SplitDebt> decodeDebts(String debts) =>
    [for (dynamic debt in json.decode(debts)) SplitDebt.fromJson(debt)];

int toCents(double amount) => (amount * 100).round();
bool sameMoney(double a, double b) => toCents(a) == toCents(b);
double roundMoney(double amount) => toCents(amount) / 100;

/// Splits [total] in proportion to [parts]. Always adds up to the total: what
/// can't be divided goes to the first ones.
List<double> splitByParts(double total, List<double> parts) {
  double sum = parts.fold(0, (sum, part) => sum + part);
  if (sum <= 0) return [for (double _ in parts) 0];
  int cents = toCents(total);
  List<int> shares = [for (double part in parts) (cents * part / sum).floor()];
  int left = cents - shares.fold(0, (sum, share) => sum + share);
  for (int i = 0; left > 0; i = (i + 1) % parts.length) {
    if (parts[i] <= 0) continue;
    shares[i]++;
    left--;
  }
  return [for (int share in shares) share / 100];
}

List<double> splitEqually(double total, int people) =>
    splitByParts(total, List.filled(people, 1));

/// Everyone who paid too little gives it to those who paid too much
List<SplitDebt> debtsOf(List<SplitShare> shares) {
  Map<int, int> net = {
    for (SplitShare share in shares) share.id: toCents(share.paid - share.owed)
  };
  List<SplitDebt> debts = [];
  for (SplitShare from in shares)
    for (SplitShare to in shares) {
      int amount = min(-net[from.id]!, net[to.id]!);
      if (amount <= 0) continue;
      debts.add(SplitDebt(from.id, to.id, amount / 100));
      net[from.id] = net[from.id]! + amount;
      net[to.id] = net[to.id]! - amount;
    }
  return debts;
}

/// An expense or payback, as far as it is between the user and one friend
class FriendEntry<T> {
  const FriendEntry({
    required this.source,
    required this.date,
    required this.amount,
    required this.isPayback,
  });
  final T source;
  final DateTime date;

  /// Positive if the friend has to give it to the user
  final double amount;
  final bool isPayback;
}

class OpenAmount<T> {
  OpenAmount(this.entry, this.open);
  final FriendEntry<T> entry;

  /// What of it the friend still owes
  double open;
}

class FriendLedger<T> {
  const FriendLedger(this.owedToMe, this.fromBefore);

  /// Every expense that the friend had to give something for, oldest first
  final List<OpenAmount<T>> owedToMe;

  /// The part of the balance that no expense in the app explains, for example
  /// because it is older. Negative if the user owes it.
  final double fromBefore;
}

/// Splitwise only knows how much is owed in total. This says for which expenses:
/// a payback of exactly one share clears that one, everything else the oldest.
FriendLedger<T> buildLedger<T>(List<FriendEntry<T>> entries, double balance) {
  List<FriendEntry<T>> sorted = [...entries]
    ..sort((a, b) => a.date.compareTo(b.date));
  int known =
      sorted.fold(0, (sum, entry) => sum + toCents(entry.amount.toDouble()));
  int before = toCents(balance) - known;

  List<FriendEntry<T>> owed = [
    for (FriendEntry<T> entry in sorted)
      if (!entry.isPayback && toCents(entry.amount) > 0) entry
  ];
  List<int> open = [for (FriendEntry<T> entry in owed) toCents(entry.amount)];
  int openBefore = max(0, before);
  // Also what the user owes the friend is set against what the friend owes
  int credit = max(0, -before);
  for (FriendEntry<T> entry in sorted) {
    int amount = -toCents(entry.amount);
    if (amount <= 0) continue;
    int exact = !entry.isPayback
        ? -1
        : List.generate(owed.length, (i) => i).indexWhere(
            (i) => open[i] == amount && !owed[i].date.isAfter(entry.date));
    if (exact != -1)
      open[exact] = 0;
    else
      credit += amount;
  }
  int used = min(credit, openBefore);
  openBefore -= used;
  credit -= used;
  for (int i = 0; i < open.length; i++) {
    used = min(credit, open[i]);
    open[i] -= used;
    credit -= used;
  }
  return FriendLedger(
    [for (int i = 0; i < owed.length; i++) OpenAmount(owed[i], open[i] / 100)],
    before / 100,
  );
}

enum NameFit { none, firstName, fullName }

List<String> _nameWords(String name) => name
    .toLowerCase()
    .replaceAll(RegExp(r"^(?:mr|mrs|ms|dr|shri|smt)\.?\s+"), "")
    .split(RegExp(r"[^\p{L}]+", unicode: true))
    .where((word) => word != "")
    .toList();

/// Whether the name in a bank message can be this friend. Banks write
/// "RAHUL SHARMA", "Mr RAHUL S", "SHARMA RAHUL" or "rahul.sharma@okaxis", and
/// cut long names off.
NameFit fitOfPerson(String payee, String friend) {
  // The part after @ is the payment app
  List<String> written = _nameWords(payee.split("@").first);
  List<String> name = _nameWords(friend);
  if (written.isEmpty || name.isEmpty || name.first.length < 3)
    return NameFit.none;
  // "rahulsharma92@ybl"
  String joined = written.join();
  if (name.length > 1 && joined.contains(name.join())) return NameFit.fullName;
  if (!written.contains(name.first)) return NameFit.none;
  List<String> rest = [...written]..remove(name.first);
  if (name.length == 1 || rest.isEmpty) return NameFit.firstName;
  String last = name.last;
  for (String word in rest) {
    if (word == last || word.length >= 4 && last.startsWith(word))
      return NameFit.fullName;
    if (word.length == 1 && last.startsWith(word) ||
        last.length == 1 && word.startsWith(last)) return NameFit.firstName;
  }
  // Another person with the same first name
  return NameFit.none;
}

/// Friends that the user shared an expense with before
class Company {
  const Company({
    required this.friendIds,
    required this.groupId,
    required this.description,
    required this.date,
  });
  final Set<int> friendIds;
  final int? groupId;
  final String description;
  final DateTime date;
}

/// The likeliest people for a payment, best first: those at the same shop, at
/// this time of the week, and those the user shares with most.
List<Company> usualCompany(List<Company> past,
    {required String description, required DateTime date, int limit = 3}) {
  Map<String, (double, Company)> scores = {};
  for (Company company in past) {
    if (company.friendIds.isEmpty) continue;
    List<int> ids = company.friendIds.toList()..sort();
    double age = date.difference(company.date).inDays.abs() / 60;
    double score = 1 / (1 + age);
    if (company.description.trim().toLowerCase() ==
        description.trim().toLowerCase()) score += 3;
    int hours = (date.hour - company.date.hour).abs();
    if (min(hours, 24 - hours) <= 2)
      score += date.weekday == company.date.weekday ? 1 : 0.3;
    String key = "${company.groupId}:${ids.join(",")}";
    scores[key] = ((scores[key]?.$1 ?? 0) + score, company);
  }
  List<(double, Company)> sorted = scores.values.toList()
    ..sort((a, b) => b.$1.compareTo(a.$1));
  return [for (var (_, company) in sorted.take(limit)) company];
}
