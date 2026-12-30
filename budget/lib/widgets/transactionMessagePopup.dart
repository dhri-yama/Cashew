import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/bankMessages/bankMessageParser.dart';
import 'package:budget/struct/bankMessages/bankMessageService.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/outlinedButtonStacked.dart';
import 'package:flutter/material.dart';

/// Shows the message a transaction was added from
Future<void> openMessageOfTransaction(
    BuildContext context, Transaction transaction) async {
  BankMessage? message;
  String problem = "It isn't in this phone's messages any more.";
  if (await requestBankMessagesPermission()) {
    try {
      message = await findMessageOf(transaction);
    } catch (e) {
      problem = "The messages could not be read: $e";
    }
  } else {
    problem = "Allow SMS access for this app in Android's settings to see it.";
  }
  if (!context.mounted) return;
  await openBottomSheet(
    context,
    // The page below has a sheet controller of its own
    useCustomController: true,
    reAssignBottomSheetControllerGlobal: false,
    PopupFramework(
      title: message == null ? "Message not found" : "Bank Message",
      subtitle: message == null
          ? problem
          : message.sender.replaceFirst("app:", "Notification from ") +
              ", " +
              getWordedDateShortMore(message.date,
                  includeTime: true, includeYear: true),
      child: TransactionMessage(transaction: transaction, message: message),
    ),
  );
}

class TransactionMessage extends StatelessWidget {
  const TransactionMessage(
      {required this.transaction, required this.message, super.key});
  final Transaction transaction;
  final BankMessage? message;

  Widget button(String text, IconData icon, VoidCallback onTap) => Padding(
        padding: const EdgeInsetsDirectional.only(top: 13),
        child: Row(
          children: [
            Expanded(
              child: OutlinedButtonStacked(
                filled: false,
                alignStart: true,
                alignBeside: true,
                padding: EdgeInsetsDirectional.symmetric(
                    horizontal: 20, vertical: 15),
                text: text,
                iconData: icon,
                onTap: onTap,
              ),
            ),
          ],
        ),
      );

  @override
  Widget build(BuildContext context) {
    bool outlined = appStateSettings["outlinedIcons"] == true;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (message != null)
          SelectableText(
            hideOneTimePassword(message!.body),
            style: TextStyle(
              fontSize: 16,
              color: getColor(context, "black"),
              fontFamily: appStateSettings["font"],
            ),
          ),
        if (message?.threadId != null)
          button("Open in Messages",
              outlined ? Icons.forum_outlined : Icons.forum_rounded, () async {
            if (!await openConversation(message!))
              openSnackbar(SnackbarMessage(
                title: "No messaging app found",
                icon: Icons.warning_rounded,
              ));
          }),
        if (!isOwnMove(transaction))
          button("Transfer between my accounts",
              outlined ? Icons.swap_horiz_outlined : Icons.swap_horiz_rounded,
              () async {
            await markAsOwnTransfer(transaction);
            if (!context.mounted) return;
            // Also the page behind it, which still has the old category
            Navigator.of(context)
              ..pop()
              ..pop();
            openSnackbar(SnackbarMessage(
              title: "No longer counted",
              description: "Not spending or income, also for this payee later",
              icon: Icons.swap_horiz_rounded,
            ));
          }),
      ],
    );
  }
}
