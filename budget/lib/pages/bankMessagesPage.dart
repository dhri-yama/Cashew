import 'package:app_settings/app_settings.dart';
import 'package:budget/struct/bankMessages/bankMessageService.dart';
import 'package:budget/struct/bankMessages/bankMessageParser.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/functions.dart';
import 'package:budget/colors.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/notificationsSettings.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class BankMessagesPage extends StatefulWidget {
  const BankMessagesPage({super.key});

  @override
  State<BankMessagesPage> createState() => _BankMessagesPageState();
}

class _BankMessagesPageState extends State<BankMessagesPage>
    with WidgetsBindingObserver {
  bool enabled = appStateSettings["bankMessages"] == true;
  bool permissionDenied = false;
  bool scanning = false;
  bool useLocation = appStateSettings["bankMessagesLocation"] == true;
  bool locationDenied = false;
  String locationAccess = "always";
  bool batteryUnrestricted = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    checkAccess();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // The user may come back from Android's settings
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) checkAccess();
  }

  Future<void> checkAccess() async {
    String access = await getLocationAccess();
    bool unrestricted = await isBatteryUnrestricted();
    if (mounted)
      setState(() {
        locationAccess = access;
        batteryUnrestricted = unrestricted;
        if (access != "none") locationDenied = false;
      });
  }

  Future<bool> setUseLocation(bool value) async {
    if (!value) {
      await disablePaymentPlaces();
      if (mounted) setState(() => useLocation = false);
      return true;
    }
    String access = await enablePaymentPlaces();
    if (mounted)
      setState(() {
        useLocation = access != "none";
        locationDenied = access == "none";
        locationAccess = access;
      });
    return access != "none";
  }

  Future<void> forgetSavedPlaces() async {
    await forgetPlaces();
    openSnackbar(SnackbarMessage(
      title: "Saved places deleted",
      icon: Icons.location_off_rounded,
    ));
  }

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

  Future<void> openPreview() async {
    bool granted = await requestBankMessagesPermission();
    if (!mounted) return;
    setState(() => permissionDenied = !granted);
    if (granted) pushRoute(context, BankMessagesPreviewPage());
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
          SettingsContainerSwitch(
            title: "Use location",
            description:
                "Remembers where you paid, to guess the category at a spot you've paid at before. Kept on this phone only.",
            initialValue: useLocation,
            onSwitched: setUseLocation,
            icon: outlined
                ? Icons.location_on_outlined
                : Icons.location_on_rounded,
          ),
        if (enabled &&
            (locationDenied || (useLocation && locationAccess != "always")))
          SettingsContainer(
            title: "Allow location all the time",
            description:
                "Messages usually arrive while the app is closed. Tap to open the app's settings, then choose Permissions, Location, \"Allow all the time\", and keep precise location on.",
            icon: outlined ? Icons.lock_outlined : Icons.lock_rounded,
            onTap: () => AppSettings.openAppSettings(),
          ),
        if (enabled && useLocation && !batteryUnrestricted)
          SettingsContainer(
            title: "Allow background use",
            description:
                "Otherwise Android's battery saving may block the location while the app is closed",
            icon: outlined
                ? Icons.battery_alert_outlined
                : Icons.battery_alert_rounded,
            onTap: requestBatteryUnrestricted,
          ),
        if (enabled && useLocation)
          SettingsContainer(
            title: "Delete saved places",
            description: "Your transactions stay",
            icon: outlined ? Icons.delete_outlined : Icons.delete_rounded,
            onTap: forgetSavedPlaces,
          ),
        SettingsContainer(
          title: "Check how messages are read",
          description: "See the last 30 days without adding anything",
          icon: outlined ? Icons.fact_check_outlined : Icons.fact_check_rounded,
          onTap: openPreview,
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

class BankMessagesPreviewPage extends StatefulWidget {
  const BankMessagesPreviewPage({super.key});

  @override
  State<BankMessagesPreviewPage> createState() =>
      _BankMessagesPreviewPageState();
}

class _BankMessagesPreviewPageState extends State<BankMessagesPreviewPage> {
  late final Future<List<(BankMessage, ParsedBankMessage?)>> messages =
      previewBankMessages(DateTime.now().subtract(Duration(days: 30)));

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<(BankMessage, ParsedBankMessage?)>>(
      future: messages,
      builder: (context, snapshot) => PageFramework(
        dragDownToDismiss: true,
        title: "Check Messages",
        listWidgets: [
          Padding(
            padding: const EdgeInsetsDirectional.only(
                bottom: 10, start: 20, end: 20),
            child: TextFont(
              text: snapshot.hasError
                  ? "Could not read messages: ${snapshot.error}"
                  : snapshot.data?.isEmpty == true
                      ? "No bank messages in the last 30 days."
                      : "Skipped messages are normal for one-time passwords, bills and offers. If a payment was skipped or read wrongly, tap it to copy the message.",
              fontSize: 14,
              maxLines: 10,
            ),
          ),
          for (var (message, parsed)
              in snapshot.data ?? <(BankMessage, ParsedBankMessage?)>[])
            BankMessagePreviewEntry(message: message, parsed: parsed),
        ],
      ),
    );
  }
}

class BankMessagePreviewEntry extends StatelessWidget {
  const BankMessagePreviewEntry(
      {required this.message, required this.parsed, super.key});
  final BankMessage message;
  final ParsedBankMessage? parsed;

  @override
  Widget build(BuildContext context) {
    ParsedBankMessage? parsed = this.parsed;
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: 15, end: 15, bottom: 8),
      child: Tappable(
        borderRadius: 15,
        color: getColor(context, "lightDarkAccentHeavyLight"),
        onTap: () {
          Clipboard.setData(ClipboardData(text: message.body));
          openSnackbar(SnackbarMessage(
            title: "Copied message",
            icon: Icons.copy_rounded,
          ));
        },
        child: Padding(
          padding: const EdgeInsetsDirectional.symmetric(
              horizontal: 15, vertical: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextFont(
                text: parsed == null
                    ? "Skipped"
                    : describeParsedBankMessage(parsed),
                fontSize: 17,
                fontWeight: FontWeight.bold,
                maxLines: 3,
                textColor: parsed == null
                    ? getColor(context, "textLight")
                    : getColor(context,
                        parsed.isIncome ? "incomeAmount" : "expenseAmount"),
              ),
              SizedBox(height: 2),
              TextFont(
                text: message.sender + ", " + getWordedDateShort(message.date),
                fontSize: 13,
                textColor: getColor(context, "textLight"),
              ),
              SizedBox(height: 6),
              TextFont(text: message.body, fontSize: 13, maxLines: 8),
            ],
          ),
        ),
      ),
    );
  }
}
