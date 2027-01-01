import 'package:budget/colors.dart';
import 'package:budget/struct/bankMessages/bankMessageService.dart';
import 'package:budget/struct/bankMessages/subscriptionFinder.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/functions.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/saveBottomButton.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:flutter/material.dart';

/// Shows payments that repeat in the bank's messages, and adds the chosen ones as
/// subscriptions
class FindSubscriptionsPage extends StatefulWidget {
  const FindSubscriptionsPage({super.key});

  @override
  State<FindSubscriptionsPage> createState() => _FindSubscriptionsPageState();
}

class _FindSubscriptionsPageState extends State<FindSubscriptionsPage> {
  List<FoundSubscription>? found;
  String? error;
  final Set<FoundSubscription> selected = {};
  bool adding = false;

  @override
  void initState() {
    super.initState();
    find();
  }

  Future<void> find() async {
    try {
      List<FoundSubscription> result = await findSubscriptionsInMessages();
      if (mounted)
        setState(() {
          found = result;
          selected.addAll(result.where((found) => found.isCertain));
        });
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    }
  }

  Future<void> addSelected() async {
    if (adding || selected.isEmpty) return;
    setState(() => adding = true);
    loadingIndeterminateKey.currentState?.setVisibility(true);
    try {
      int count = selected.length;
      await addFoundSubscriptions(selected.toList());
      openSnackbar(SnackbarMessage(
        title: "Added $count subscription${count == 1 ? "" : "s"}",
        icon: Icons.event_repeat_rounded,
      ));
      if (mounted) popRoute(context);
    } catch (e) {
      openSnackbar(SnackbarMessage(
        title: "Could not add everything",
        description: e.toString(),
        icon: Icons.warning_rounded,
      ));
      // Without the ones added before it went wrong
      selected.clear();
      await find();
    } finally {
      loadingIndeterminateKey.currentState?.setVisibility(false);
      if (mounted) setState(() => adding = false);
    }
  }

  String get intro {
    if (error != null) return "Could not read messages: $error";
    if (found == null) return "Reading messages...";
    if (found!.isEmpty) return "No other repeating payments found.";
    return "These payments repeat. Tick the ones to add as subscriptions. Their next payment moves on by itself when the bank's message arrives, and you're told if the price goes up.";
  }

  @override
  Widget build(BuildContext context) {
    List<FoundSubscription> subscriptions = found ?? [];
    return PageFramework(
      dragDownToDismiss: true,
      title: "Find Subscriptions",
      staticOverlay: subscriptions.isEmpty
          ? null
          : Align(
              alignment: AlignmentDirectional.bottomCenter,
              child: SaveBottomButton(
                label: adding
                    ? "Adding..."
                    : "Add ${selected.length} subscription${selected.length == 1 ? "" : "s"}",
                disabled: adding || selected.isEmpty,
                onTap: addSelected,
              ),
            ),
      slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsetsDirectional.only(
                bottom: 10, start: 20, end: 20),
            child: TextFont(text: intro, fontSize: 14, maxLines: 10),
          ),
        ),
        SliverList.builder(
          itemCount: subscriptions.length,
          itemBuilder: (context, index) => FoundSubscriptionEntry(
            subscription: subscriptions[index],
            selected: selected.contains(subscriptions[index]),
            onTap: () {
              if (adding) return;
              setState(() {
                if (!selected.remove(subscriptions[index]))
                  selected.add(subscriptions[index]);
              });
            },
          ),
        ),
        SliverToBoxAdapter(child: SizedBox(height: 90)),
      ],
    );
  }
}

class FoundSubscriptionEntry extends StatelessWidget {
  const FoundSubscriptionEntry({
    required this.subscription,
    required this.selected,
    required this.onTap,
    super.key,
  });
  final FoundSubscription subscription;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    var (:title, :body) = describeFoundSubscription(subscription);
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: 15, end: 15, bottom: 8),
      child: Tappable(
        borderRadius: 15,
        color: getColor(context, "lightDarkAccentHeavyLight"),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsetsDirectional.symmetric(
              horizontal: 15, vertical: 12),
          child: Row(
            children: [
              Icon(
                selected
                    ? Icons.check_circle_rounded
                    : Icons.radio_button_unchecked_rounded,
                color: selected
                    ? Theme.of(context).colorScheme.primary
                    : getColor(context, "textLight"),
              ),
              SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TextFont(
                      text: title,
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                      maxLines: 2,
                    ),
                    SizedBox(height: 2),
                    TextFont(
                      text: body,
                      fontSize: 13,
                      maxLines: 2,
                      textColor: getColor(context, "textLight"),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
