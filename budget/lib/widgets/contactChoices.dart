import 'package:budget/struct/splitwise/phoneContacts.dart';
import 'package:budget/struct/splitwise/splitwiseApi.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/splitWidgets.dart';
import 'package:flutter/material.dart';

/// The phone's contacts who aren't friends yet, below a search field
class ContactChoices extends StatefulWidget {
  const ContactChoices({
    required this.search,
    required this.friends,
    required this.onContact,
    required this.onName,
    super.key,
  });
  final String search;

  /// These are left out
  final List<SplitwisePerson> friends;
  final void Function(PhoneContact contact) onContact;

  /// For somebody who isn't a contact
  final void Function(String name) onName;

  @override
  State<ContactChoices> createState() => _ContactChoicesState();
}

class _ContactChoicesState extends State<ContactChoices> {
  static const int shown = 30;
  List<PhoneContact>? contacts;

  @override
  void initState() {
    super.initState();
    load(ask: false);
  }

  Future<void> load({required bool ask}) async {
    List<PhoneContact>? loaded;
    try {
      loaded = await loadPhoneContacts(ask: ask);
    } catch (e) {
      print("Could not read contacts: " + e.toString());
    }
    if (loaded == null && ask)
      openSnackbar(SnackbarMessage(
        title: "Contacts aren't allowed",
        description:
            "Allow them in Android's settings for this app, or type a name",
        icon: Icons.warning_rounded,
      ));
    if (mounted) setState(() => contacts = loaded);
  }

  @override
  Widget build(BuildContext context) {
    List<PhoneContact>? contacts = this.contacts;
    List<PhoneContact> fitting = contacts == null
        ? []
        : findContacts(contacts, widget.friends, widget.search);
    String typed = widget.search.trim();
    bool isTaken = [
      for (SplitwisePerson friend in widget.friends) friend.name,
      for (PhoneContact contact in fitting) contact.name
    ].any((name) => name.toLowerCase() == typed.toLowerCase());
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SplitHeading("Contacts"),
        if (contacts == null)
          SplitRow(
            title: "Choose from your contacts",
            subtitle: "They stay on this phone",
            icon: Icons.contacts_rounded,
            onTap: () => load(ask: true),
          )
        else if (fitting.isEmpty)
          SplitText(typed == ""
              ? "No other contacts."
              : "No other contact with that name."),
        for (PhoneContact contact in fitting.take(shown))
          SplitRow(
            title: contact.name,
            subtitle: contact.numbers.firstOrNull,
            icon: Icons.person_add_rounded,
            onTap: () => widget.onContact(contact),
          ),
        if (fitting.length > shown)
          SplitText("Search to see the other ${fitting.length - shown}."),
        if (typed != "" && !isTaken)
          SplitRow(
            title: "Add \"$typed\"",
            subtitle: "Without a contact",
            icon: Icons.edit_rounded,
            onTap: () => widget.onName(typed),
          ),
      ],
    );
  }
}
