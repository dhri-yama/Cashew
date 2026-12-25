import 'package:budget/colors.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/bankMessages/bankMessageParser.dart';
import 'package:budget/struct/bankMessages/bankMessageService.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/saveBottomButton.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:flutter/material.dart';

/// Shows what would change for payments that an earlier version added, and
/// changes it once the user agrees
class CorrectPaymentsPage extends StatefulWidget {
  const CorrectPaymentsPage({super.key});

  @override
  State<CorrectPaymentsPage> createState() => _CorrectPaymentsPageState();
}

class _CorrectPaymentsPageState extends State<CorrectPaymentsPage> {
  List<PaymentCorrection>? corrections;
  String? error;
  final Set<PaymentCorrection> uncounted = {};
  bool moveToAccounts = true;
  bool applying = false;

  @override
  void initState() {
    super.initState();
    find();
  }

  Future<void> find() async {
    try {
      List<PaymentCorrection> found = await findCorrections();
      if (mounted)
        setState(() {
          corrections = found;
          // What the user labelled only changes if they tick it
          uncounted.addAll(found.where((correction) =>
              correction.move != null && !correction.labelledByUser));
        });
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    }
  }

  List<PaymentCorrection> get moves =>
      (corrections ?? []).where((c) => c.move != null).toList();

  Map<String, int> get accounts {
    Map<String, int> counts = {};
    for (PaymentCorrection correction in corrections ?? [])
      if (correction.accountName != null)
        counts[correction.accountName!] =
            (counts[correction.accountName!] ?? 0) + 1;
    return counts;
  }

  Future<void> apply() async {
    if (applying) return;
    setState(() => applying = true);
    loadingIndeterminateKey.currentState?.setVisibility(true);
    try {
      await applyCorrections(corrections!,
          uncounted: uncounted, moveToAccounts: moveToAccounts);
      openSnackbar(SnackbarMessage(
        title: "Payments corrected",
        icon: Icons.auto_fix_high_rounded,
      ));
      if (mounted) popRoute(context);
    } catch (e) {
      openSnackbar(SnackbarMessage(
        title: "Could not correct everything",
        description: e.toString(),
        icon: Icons.warning_rounded,
      ));
      uncounted.clear();
      await find();
    } finally {
      loadingIndeterminateKey.currentState?.setVisibility(false);
      if (mounted) setState(() => applying = false);
    }
  }

  String get intro {
    if (error != null) return "Could not read messages: $error";
    if (corrections == null) return "Reading messages...";
    if (corrections!.isEmpty) return "Nothing to correct.";
    if (moves.isEmpty) return "Nothing is deleted.";
    return "The ticked payments below will stop counting as spending or income. They stay in their account's list. Nothing is deleted.";
  }

  @override
  Widget build(BuildContext context) {
    List<PaymentCorrection> moves = this.moves;
    Map<String, int> accounts = this.accounts;
    return PageFramework(
      dragDownToDismiss: true,
      title: "Correct Payments",
      staticOverlay: corrections?.isNotEmpty != true
          ? null
          : Align(
              alignment: AlignmentDirectional.bottomCenter,
              child: SaveBottomButton(
                label: applying ? "Correcting..." : "Correct",
                disabled: applying ||
                    uncounted.isEmpty &&
                        !(moveToAccounts && accounts.isNotEmpty),
                onTap: apply,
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
        if (accounts.isNotEmpty)
          SliverToBoxAdapter(
            child: SettingsContainerSwitch(
              title: "Move to the bank's account",
              description: [
                for (MapEntry<String, int> account in accounts.entries)
                  "${account.key} (${account.value})"
              ].join(", "),
              initialValue: moveToAccounts,
              onSwitched: (value) {
                setState(() => moveToAccounts = value);
                return true;
              },
              icon: Icons.account_balance_rounded,
            ),
          ),
        SliverList.builder(
          itemCount: moves.length,
          itemBuilder: (context, index) => CorrectionEntry(
            correction: moves[index],
            selected: uncounted.contains(moves[index]),
            onTap: () {
              if (applying) return;
              setState(() {
                if (!uncounted.remove(moves[index]))
                  uncounted.add(moves[index]);
              });
            },
          ),
        ),
        SliverToBoxAdapter(child: SizedBox(height: 90)),
      ],
    );
  }
}

class CorrectionEntry extends StatelessWidget {
  const CorrectionEntry({
    required this.correction,
    required this.selected,
    required this.onTap,
    super.key,
  });
  final PaymentCorrection correction;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    ParsedBankMessage parsed = correction.parsed;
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
                      text: describePayment(parsed),
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                      maxLines: 2,
                    ),
                    SizedBox(height: 2),
                    TextFont(
                      text: [
                        correction.move == OwnMove.cardBill
                            ? "Credit card bill"
                            : "Between your accounts",
                        getWordedDateShort(parsed.date),
                        if (parsed.account != null) parsed.account!.name,
                        if (correction.labelledByUser) "you labelled this",
                      ].join(", "),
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
