import 'package:budget/functions.dart';
import 'package:budget/struct/splitwise/splitwiseApi.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

// People from the phone's address book, to split with. They stay on the phone,
// and only those the user picks are saved.

const MethodChannel _channel =
    MethodChannel("com.budget.tracker_app/bankMessages");

class PhoneContact {
  const PhoneContact({required this.name, required this.numbers});
  final String name;

  /// Only the digits that matter, see [phoneKey]
  final List<String> numbers;
}

/// The last ten digits, so that "+91 98765 43210" and "098765 43210" are the
/// same. Null if it isn't a full number.
String? phoneKey(String number) {
  String digits = number.replaceAll(RegExp(r"\D"), "");
  return digits.length < 10 ? null : digits.substring(digits.length - 10);
}

@visibleForTesting
Future<List?> Function(bool ask) readContactRows = (ask) async {
  if (getPlatform(ignoreEmulation: true) != PlatformOS.isAndroid) return null;
  return await _channel.invokeMethod<List>("contacts", ask);
};

/// Null if the user didn't allow it. With [ask], Android asks for it.
Future<List<PhoneContact>?> loadPhoneContacts({required bool ask}) async {
  List? rows = await readContactRows(ask);
  return rows == null ? null : contactsFromRows(rows);
}

/// Every row is the id of a contact, the name and one number
List<PhoneContact> contactsFromRows(List rows) {
  Map<String, PhoneContact> contacts = {};
  for (dynamic row in rows) {
    var [id as String, name as String, number as String] = row as List;
    name = name.trim();
    // Without a name there is only the number, which says nothing in a list
    if (name == "" || !RegExp(r"\p{L}", unicode: true).hasMatch(name)) continue;
    PhoneContact contact =
        contacts.putIfAbsent(id, () => PhoneContact(name: name, numbers: []));
    String? key = phoneKey(number);
    if (key != null && !contact.numbers.contains(key)) contact.numbers.add(key);
  }
  return contacts.values.toList()
    ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
}

/// Contacts that aren't friends yet and fit what was typed. Those whose name
/// starts with it come first.
List<PhoneContact> findContacts(
    List<PhoneContact> contacts, List<SplitwisePerson> friends, String search) {
  search = search.trim().toLowerCase();
  String digits = search.replaceAll(RegExp(r"\D"), "");
  Set<String> numbers = {
    for (SplitwisePerson friend in friends) ...friend.phones
  };
  // Another person can have the same name, but then the number differs
  Set<String> names = {
    for (SplitwisePerson friend in friends)
      if (friend.phones.isEmpty) friend.name.toLowerCase()
  };
  bool isFriend(PhoneContact contact) =>
      contact.numbers.any(numbers.contains) ||
      names.contains(contact.name.toLowerCase());
  int rank(PhoneContact contact) {
    String name = contact.name.toLowerCase();
    if (name.startsWith(search)) return 0;
    if (name.contains(" " + search)) return 1;
    if (name.contains(search)) return 2;
    return digits.length > 2 &&
            contact.numbers.any((number) => number.contains(digits))
        ? 3
        : 4;
  }

  List<(int, PhoneContact)> fitting = [
    for (PhoneContact contact in contacts)
      if (!isFriend(contact))
        if (rank(contact) case int fit when fit < 4) (fit, contact)
  ];
  return [
    for (int fit = 0; fit < 4; fit++)
      for (var (other, contact) in fitting)
        if (other == fit) contact
  ];
}
