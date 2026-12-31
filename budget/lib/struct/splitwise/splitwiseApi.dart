import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:budget/struct/splitwise/splitMath.dart';
import 'package:http/http.dart' as http;

// Splitwise's own API: https://dev.splitwise.com

class SplitwiseException implements Exception {
  const SplitwiseException(this.message, {this.keyRejected = false});

  /// For the user
  final String message;
  final bool keyRejected;

  @override
  String toString() => message;
}

class SplitwisePerson {
  const SplitwisePerson({
    required this.id,
    required this.name,
    this.balances = const {},
    this.phones = const [],
  });
  final int id;
  final String name;

  /// Only for friends from the phone's contacts, see [phoneKey]
  final List<String> phones;

  /// By currency in lower case. Positive if this person owes the user.
  final Map<String, double> balances;

  Map<String, dynamic> toJson() => {
        "id": id,
        "name": name,
        "balances": balances,
        if (phones.isNotEmpty) "phones": phones,
      };

  static SplitwisePerson fromJson(Map<String, dynamic> json) => SplitwisePerson(
        id: json["id"],
        name: json["name"],
        balances: {
          for (MapEntry entry in (json["balances"] as Map? ?? {}).entries)
            entry.key: (entry.value as num).toDouble()
        },
        phones: [...?json["phones"]],
      );
}

class SplitwiseGroup {
  const SplitwiseGroup({
    required this.id,
    required this.name,
    required this.members,
    required this.debts,
  });
  final int id;
  final String name;

  /// With their balance in the group: positive if they get money back
  final List<SplitwisePerson> members;
  final List<(SplitDebt, String currency)> debts;

  Map<String, dynamic> toJson() => {
        "id": id,
        "name": name,
        "members": [for (SplitwisePerson member in members) member.toJson()],
        "debts": [
          for (var (debt, currency) in debts)
            {...debt.toJson(), "currency": currency}
        ],
      };

  static SplitwiseGroup fromJson(Map<String, dynamic> json) => SplitwiseGroup(
        id: json["id"],
        name: json["name"],
        members: [
          for (dynamic member in json["members"])
            SplitwisePerson.fromJson(member)
        ],
        debts: [
          for (dynamic debt in json["debts"])
            (SplitDebt.fromJson(debt), debt["currency"] as String)
        ],
      );
}

class SplitwiseExpense {
  const SplitwiseExpense({
    required this.id,
    required this.groupId,
    required this.description,
    required this.cost,
    required this.currency,
    required this.date,
    required this.createdAt,
    required this.updatedAt,
    required this.createdBy,
    required this.updatedBy,
    required this.isDeleted,
    required this.isPayback,
    required this.category,
    required this.shares,
    required this.debts,
  });
  final int id;
  final int? groupId;
  final String description;
  final double cost;

  /// In lower case
  final String currency;
  final DateTime date;
  final DateTime createdAt;
  final DateTime updatedAt;
  final int? createdBy;
  final int? updatedBy;
  final bool isDeleted;
  final bool isPayback;
  final String? category;
  final List<SplitShare> shares;
  final List<SplitDebt> debts;
}

double _amount(dynamic value) => double.tryParse(value?.toString() ?? "") ?? 0;

String _name(Map person) {
  String name = [person["first_name"], person["last_name"]]
      .where((part) => part != null && part.toString().trim() != "")
      .join(" ");
  return name == "" ? person["email"]?.toString() ?? "Unknown" : name;
}

Map<String, double> _balances(dynamic balances) => {
      for (dynamic balance in balances ?? [])
        balance["currency_code"].toString().toLowerCase():
            _amount(balance["amount"])
    };

SplitwisePerson parsePerson(Map person) => SplitwisePerson(
      id: person["id"],
      name: _name(person),
      balances: _balances(person["balance"]),
    );

SplitwiseGroup parseGroup(Map group) => SplitwiseGroup(
      id: group["id"],
      name: group["name"] ?? "",
      members: [
        for (dynamic member in group["members"] ?? []) parsePerson(member)
      ],
      debts: [
        for (dynamic debt in (group["simplify_by_default"] == true
                ? group["simplified_debts"]
                : group["original_debts"]) ??
            [])
          (
            SplitDebt(debt["from"], debt["to"], _amount(debt["amount"])),
            debt["currency_code"].toString().toLowerCase()
          )
      ],
    );

SplitwiseExpense parseExpense(Map expense, int me) => SplitwiseExpense(
      id: expense["id"],
      // Outside of a group Splitwise sends null or 0
      groupId: expense["group_id"] == 0 ? null : expense["group_id"],
      description: expense["description"] ?? "",
      cost: _amount(expense["cost"]),
      currency: expense["currency_code"].toString().toLowerCase(),
      date: DateTime.parse(expense["date"]).toLocal(),
      createdAt: DateTime.parse(expense["created_at"]),
      updatedAt: DateTime.parse(expense["updated_at"]),
      createdBy: expense["created_by"]?["id"],
      updatedBy: expense["updated_by"]?["id"],
      isDeleted: expense["deleted_at"] != null,
      isPayback: expense["payment"] == true,
      category: expense["category"]?["name"],
      shares: [
        for (dynamic share in expense["users"] ?? [])
          SplitShare(
            id: share["user_id"] ?? share["user"]["id"],
            name: _name(share["user"] ?? {}),
            isMe: (share["user_id"] ?? share["user"]["id"]) == me,
            paid: _amount(share["paid_share"]),
            owed: _amount(share["owed_share"]),
          )
      ],
      debts: [
        for (dynamic debt in expense["repayments"] ?? [])
          SplitDebt(debt["from"], debt["to"], _amount(debt["amount"]))
      ],
    );

class SplitwiseApi {
  SplitwiseApi(this.key, {http.Client? client})
      : _client = client ?? http.Client();
  final String key;
  final http.Client _client;

  /// Splitwise's clock when it last answered
  DateTime? serverTime;

  static const Duration _timeout = Duration(seconds: 25);
  static const int _pageSize = 100;

  Future<Map<String, dynamic>> _send(String path,
      {Map<String, String>? query, Map<String, dynamic>? body}) async {
    Uri uri = Uri.https("secure.splitwise.com", "/api/v3.0/$path", query);
    Map<String, String> headers = {
      "Authorization": "Bearer $key",
      if (body != null) "Content-Type": "application/json",
    };
    http.Response response;
    try {
      response = await (body == null
              ? _client.get(uri, headers: headers)
              : _client.post(uri, headers: headers, body: json.encode(body)))
          .timeout(_timeout);
    } on TimeoutException {
      throw SplitwiseException("Splitwise didn't answer in time.");
    } on SocketException {
      throw SplitwiseException("No internet connection.");
    } on http.ClientException {
      throw SplitwiseException("The connection to Splitwise was lost.");
    }
    if (response.headers["date"] case String date) {
      try {
        serverTime = HttpDate.parse(date);
      } catch (_) {}
    }

    dynamic answer;
    try {
      answer = json.decode(utf8.decode(response.bodyBytes));
    } catch (_) {}
    // Splitwise also answers 200 when it refused
    String? refusal = answer is Map ? _firstError(answer) : null;
    if (response.statusCode == 401)
      throw SplitwiseException("Splitwise doesn't accept the key.",
          keyRejected: true);
    if (response.statusCode == 429)
      throw SplitwiseException(
          "Splitwise says there were too many requests. Try again later.");
    if (response.statusCode != 200)
      throw SplitwiseException(
          refusal ?? "Splitwise answered with error ${response.statusCode}.");
    if (refusal != null) throw SplitwiseException(refusal);
    if (answer is! Map<String, dynamic>)
      throw SplitwiseException("Splitwise's answer could not be read.");
    return answer;
  }

  /// {"errors": {"base": ["..."]}}, {"errors": []} or {"error": "..."}
  static String? _firstError(Map answer) {
    dynamic find(dynamic value) => switch (value) {
          String text => text.trim() == "" ? null : text,
          List list => list.map(find).nonNulls.firstOrNull,
          Map map => map.values.map(find).nonNulls.firstOrNull,
          _ => null,
        };
    return find(answer["errors"]) ?? find(answer["error"]);
  }

  Future<SplitwisePerson> currentUser() async =>
      parsePerson((await _send("get_current_user"))["user"]);

  Future<List<SplitwisePerson>> friends() async => [
        for (dynamic friend in (await _send("get_friends"))["friends"])
          parsePerson(friend)
      ];

  Future<List<SplitwiseGroup>> groups() async => [
        for (dynamic group in (await _send("get_groups"))["groups"])
          // Group 0 stands for everything outside of a group
          if (group["id"] != 0) parseGroup(group)
      ];

  /// Everything that changed since, also what was deleted
  Future<List<SplitwiseExpense>> expensesUpdatedAfter(
      DateTime since, int me) async {
    Map<int, SplitwiseExpense> expenses = {};
    for (int offset = 0;; offset += _pageSize) {
      List page = (await _send("get_expenses", query: {
        "updated_after": since.toUtc().toIso8601String(),
        "limit": "$_pageSize",
        "offset": "$offset",
      }))["expenses"];
      for (dynamic expense in page)
        expenses[expense["id"]] = parseExpense(expense, me);
      if (page.length < _pageSize) return expenses.values.toList();
    }
  }

  static Map<String, dynamic> _body({
    required String description,
    required double cost,
    required String currency,
    required DateTime date,
    required int? groupId,
    required List<SplitShare> shares,
    required bool isPayback,
  }) =>
      {
        "description": description,
        "cost": cost.toStringAsFixed(2),
        "currency_code": currency.toUpperCase(),
        "date": date.toUtc().toIso8601String(),
        "group_id": groupId ?? 0,
        if (isPayback) "payment": true,
        for (var (index, share) in shares.indexed) ...{
          "users__${index}__user_id": share.id,
          "users__${index}__paid_share": share.paid.toStringAsFixed(2),
          "users__${index}__owed_share": share.owed.toStringAsFixed(2),
        },
      };

  Future<SplitwiseExpense> createExpense({
    required String description,
    required double cost,
    required String currency,
    required DateTime date,
    required int? groupId,
    required List<SplitShare> shares,
    required bool isPayback,
    required int me,
  }) async =>
      _single(
          await _send("create_expense",
              body: _body(
                  description: description,
                  cost: cost,
                  currency: currency,
                  date: date,
                  groupId: groupId,
                  shares: shares,
                  isPayback: isPayback)),
          me);

  Future<SplitwiseExpense> updateExpense(
    int id, {
    required String description,
    required double cost,
    required String currency,
    required DateTime date,
    required int? groupId,
    required List<SplitShare> shares,
    required int me,
  }) async =>
      _single(
          await _send("update_expense/$id",
              body: _body(
                  description: description,
                  cost: cost,
                  currency: currency,
                  date: date,
                  groupId: groupId,
                  shares: shares,
                  isPayback: false)),
          me);

  static SplitwiseExpense _single(Map<String, dynamic> answer, int me) {
    dynamic expense = (answer["expenses"] as List?)?.firstOrNull;
    if (expense == null)
      throw SplitwiseException("Splitwise didn't confirm the expense.");
    return parseExpense(expense, me);
  }

  Future<void> deleteExpense(int id) async {
    Map<String, dynamic> answer = await _send("delete_expense/$id", body: {});
    if (answer["success"] == false)
      throw SplitwiseException("Splitwise didn't delete the expense.");
  }
}
