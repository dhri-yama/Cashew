import 'package:app_settings/app_settings.dart';
import 'package:budget/struct/bankMessages/bankMessageService.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/notificationsSettings.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:flutter/material.dart';

class BankMessagesPage extends StatefulWidget {
  const BankMessagesPage({super.key});

  @override
  State<BankMessagesPage> createState() => _BankMessagesPageState();
}

class _BankMessagesPageState extends State<BankMessagesPage> {
  bool enabled = appStateSettings["bankMessages"] == true;
  bool permissionDenied = false;
  bool scanning = false;

  Future<bool> setEnabled(bool value) async {
    if (value) {
      bool granted = await enableBankMessages();
      if (granted) await checkNotificationsPermissionAll();
      if (mounted)
        setState(() {
          enabled = granted;
          permissionDenied = !granted;
        });
      return granted;
    }
    await disableBankMessages();
    if (mounted) setState(() => enabled = false);
    return true;
  }

  Future<void> scanLastMonth() async {
    if (scanning) return;
    scanning = true;
    loadingIndeterminateKey.currentState?.setVisibility(true);
    try {
      int added = await scanBankMessages(
        DateTime.now().subtract(Duration(days: 30)),
        notify: false,
      );
      openSnackbar(SnackbarMessage(
        title: added == 1 ? "Added 1 transaction" : "Added $added transactions",
        icon: Icons.sms_rounded,
      ));
    } catch (e) {
      openSnackbar(SnackbarMessage(
        title: "Could not read messages",
        description: e.toString(),
        icon: Icons.warning_rounded,
      ));
    } finally {
      scanning = false;
      loadingIndeterminateKey.currentState?.setVisibility(false);
    }
  }

  @override
  Widget build(BuildContext context) {
    bool outlined = appStateSettings["outlinedIcons"] == true;
    return PageFramework(
      dragDownToDismiss: true,
      title: "Bank Messages",
      listWidgets: [
        Padding(
          padding:
              const EdgeInsetsDirectional.only(bottom: 10, start: 20, end: 20),
          child: TextFont(
            text:
                "Transactions are added from your bank's SMS alerts and labelled from what you chose before. Change a transaction's category or title and the next payment to the same payee follows it. Messages stay on this phone.",
            fontSize: 14,
            maxLines: 10,
          ),
        ),
        SettingsContainerSwitch(
          title: "Add from bank messages",
          description: "Get a notification each time one is added",
          initialValue: enabled,
          onSwitched: setEnabled,
          icon: outlined ? Icons.sms_outlined : Icons.sms_rounded,
        ),
        if (permissionDenied)
          SettingsContainer(
            title: "Allow SMS access",
            description:
                "Android blocked it. Tap to open the app's settings, then choose Permissions, SMS. If SMS can't be selected, first choose \"Allow restricted settings\" from the menu in the top corner.",
            icon: outlined ? Icons.lock_outlined : Icons.lock_rounded,
            onTap: () => AppSettings.openAppSettings(),
          ),
        if (enabled)
          SettingsContainer(
            title: "Add the last 30 days",
            description:
                "Transactions you already entered by hand will appear twice",
            icon: outlined ? Icons.history_outlined : Icons.history_rounded,
            onTap: scanLastMonth,
          ),
      ],
    );
  }
}
