import 'package:app_settings/app_settings.dart';
import 'package:budget/struct/bankMessages/bankMessageService.dart';
import 'package:budget/struct/bankMessages/bankMessageParser.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/pages/correctPaymentsPage.dart';
import 'package:budget/pages/findSubscriptionsPage.dart';
import 'package:budget/functions.dart';
import 'package:budget/colors.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/saveBottomButton.dart';
import 'package:budget/widgets/util/showDatePicker.dart';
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
  bool useLocation = appStateSettings["bankMessagesLocation"] == true;
  bool locationDenied = false;
  String locationAccess = "always";
  bool batteryUnrestricted = true;
  bool readNotifications = false;
  bool notificationAccess = false;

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
    bool reading = await isReadingNotifications();
    bool canReadNotifications = await hasNotificationAccess();
    if (mounted)
      setState(() {
        locationAccess = access;
        batteryUnrestricted = unrestricted;
        readNotifications = reading;
        notificationAccess = canReadNotifications;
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

  Future<bool> setUseNotifications(bool value) async {
    await setReadNotifications(value);
    if (mounted) setState(() => readNotifications = value);
    if (value && !notificationAccess) await openNotificationAccess();
    return true;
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

  Future<void> openCorrections() async {
    bool granted = await requestBankMessagesPermission();
    if (!mounted) return;
    setState(() => permissionDenied = !granted);
    if (granted) pushRoute(context, CorrectPaymentsPage());
  }

  Future<void> openSubscriptions() async {
    bool granted = await requestBankMessagesPermission();
    if (!mounted) return;
    setState(() => permissionDenied = !granted);
    if (granted) pushRoute(context, FindSubscriptionsPage());
  }

  Future<void> addFromDateRange() async {
    bool granted = await requestBankMessagesPermission();
    if (!mounted) return;
    setState(() => permissionDenied = !granted);
    if (!granted) return;
    DateTimeRange? range =
        (await showCustomDateRangePicker(context, null)).dateTimeRange;
    if (range != null && mounted)
      pushRoute(context, BankMessagesRangePage(range: range));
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
            title: "Ask about orders without a payment",
            description:
                "When a shop confirms an order or your bank sends an OTP for a payment, but no message says it was paid",
            initialValue: appStateSettings["bankMessagesOrders"] != false,
            onSwitched: (value) => updateSettings("bankMessagesOrders", value,
                updateGlobalState: false),
            icon: outlined
                ? Icons.shopping_bag_outlined
                : Icons.shopping_bag_rounded,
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
        if (enabled)
          SettingsContainerSwitch(
            title: "Read notifications for transactions",
            initialValue: readNotifications,
            onSwitched: setUseNotifications,
            icon: outlined
                ? Icons.notifications_outlined
                : Icons.notifications_rounded,
          ),
        if (enabled && readNotifications && !notificationAccess)
          SettingsContainer(
            title: "Allow notification access",
            description:
                "Tap and turn it on for Kishmish. Android then shows it all notifications, but it only reads those of payment apps. If it can't be turned on, open Kishmish's app info and choose \"Allow restricted settings\" from the menu in the top corner.",
            icon: outlined ? Icons.lock_outlined : Icons.lock_rounded,
            onTap: openNotificationAccess,
          ),
        SettingsContainer(
          title: "Check how messages are read",
          description: "See the last 30 days without adding anything",
          icon: outlined ? Icons.fact_check_outlined : Icons.fact_check_rounded,
          onTap: openPreview,
        ),
        SettingsContainer(
          title: "Add from a date range",
          description:
              "Choose the days, then which payments in those messages to add",
          icon: outlined ? Icons.date_range_outlined : Icons.date_range_rounded,
          onTap: addFromDateRange,
        ),
        SettingsContainer(
          title: "Find subscriptions",
          description:
              "Look for payments that repeat, and choose which to add as subscriptions",
          icon: outlined ? Icons.event_repeat_outlined : Icons.event_repeat_rounded,
          onTap: openSubscriptions,
        ),
        SettingsContainer(
          title: "Correct earlier payments",
          description:
              "Move them to the account of their bank, and stop counting card bills and transfers between your accounts",
          icon: outlined
              ? Icons.auto_fix_high_outlined
              : Icons.auto_fix_high_rounded,
          onTap: openCorrections,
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
          Clipboard.setData(
              ClipboardData(text: hideOneTimePassword(message.body)));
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
                    ? describeSkippedMessage(message) ?? "Skipped"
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
                text:
                    message.sender.replaceFirst("app:", "Notification from ") +
                        ", " +
                        getWordedDateShort(message.date),
                fontSize: 13,
                textColor: getColor(context, "textLight"),
              ),
              SizedBox(height: 6),
              TextFont(
                  text: hideOneTimePassword(message.body),
                  fontSize: 13,
                  maxLines: 8),
            ],
          ),
        ),
      ),
    );
  }
}

class BankMessagesRangePage extends StatefulWidget {
  const BankMessagesRangePage({required this.range, super.key});
  final DateTimeRange range;

  @override
  State<BankMessagesRangePage> createState() => _BankMessagesRangePageState();
}

class _BankMessagesRangePageState extends State<BankMessagesRangePage> {
  List<FoundPayment>? found;
  String? error;
  final Set<FoundPayment> selected = {};
  bool adding = false;

  @override
  void initState() {
    super.initState();
    find();
  }

  Future<void> find() async {
    try {
      List<FoundPayment> result =
          await findPaymentsBetween(widget.range.start, widget.range.end);
      if (mounted)
        setState(() {
          found = result;
          selected.addAll(result
              .where((payment) => payment.status == FoundPaymentStatus.isNew));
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
      List<AddedBankTransaction> added = await addFromBankMessages(
        [for (FoundPayment payment in selected) payment.message],
        notify: false,
        // The ones added before are only selected if the user ticked them
        evenIfAdded: true,
      );
      int unlabelled = added
          .where((transaction) =>
              transaction.category.name == needsLabelCategoryName)
          .length;
      openSnackbar(SnackbarMessage(
        title: "Added ${_count(added.length, "transaction")}",
        description: unlabelled == 0
            ? null
            : "$unlabelled in \"$needsLabelCategoryName\" for you to label",
        icon: Icons.sms_rounded,
      ));
      if (mounted) popRoute(context);
    } catch (e) {
      openSnackbar(SnackbarMessage(
        title: "Could not add everything",
        description: e.toString(),
        icon: Icons.warning_rounded,
      ));
      // Shows which ones were added before it went wrong
      selected.clear();
      await find();
    } finally {
      loadingIndeterminateKey.currentState?.setVisibility(false);
      if (mounted) setState(() => adding = false);
    }
  }

  String _count(int count, String noun) =>
      "$count $noun${count == 1 ? "" : "s"}";

  String _day(DateTime date) => getWordedDateShort(date,
      showTodayTomorrow: false, includeYear: date.year != DateTime.now().year);

  String get intro {
    if (error != null) return "Could not read messages: $error";
    if (found == null) return "Reading messages...";
    if (found!.isEmpty) return "No payments in bank messages on these days.";
    return "${_count(found!.length, "payment")} found. Tap one to include it or leave it out.";
  }

  @override
  Widget build(BuildContext context) {
    List<FoundPayment> payments = found ?? [];
    return PageFramework(
      dragDownToDismiss: true,
      title: "Add Payments",
      staticOverlay: payments.isEmpty
          ? null
          : Align(
              alignment: AlignmentDirectional.bottomCenter,
              child: SaveBottomButton(
                label: adding
                    ? "Adding..."
                    : "Add ${_count(selected.length, "transaction")}",
                disabled: adding || selected.isEmpty,
                onTap: addSelected,
              ),
            ),
      slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsetsDirectional.only(
                bottom: 10, start: 20, end: 20),
            child: TextFont(
              text:
                  "${_day(widget.range.start)} to ${_day(widget.range.end)}. $intro",
              fontSize: 14,
              maxLines: 10,
            ),
          ),
        ),
        SliverList.builder(
          itemCount: payments.length,
          itemBuilder: (context, index) => FoundPaymentEntry(
            payment: payments[index],
            selected: selected.contains(payments[index]),
            onTap: () {
              if (adding) return;
              setState(() {
                if (!selected.remove(payments[index]))
                  selected.add(payments[index]);
              });
            },
          ),
        ),
        SliverToBoxAdapter(child: SizedBox(height: 90)),
      ],
    );
  }
}

class FoundPaymentEntry extends StatelessWidget {
  const FoundPaymentEntry({
    required this.payment,
    required this.selected,
    required this.onTap,
    super.key,
  });
  final FoundPayment payment;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    String? note = switch (payment.status) {
      FoundPaymentStatus.isNew => null,
      FoundPaymentStatus.added => "Already added",
      FoundPaymentStatus.maybeEntered => "You may have entered this yourself",
    };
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
                      text: describeParsedBankMessage(payment.parsed),
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                      maxLines: 2,
                      textColor: getColor(
                          context,
                          payment.parsed.isIncome
                              ? "incomeAmount"
                              : "expenseAmount"),
                    ),
                    SizedBox(height: 2),
                    TextFont(
                      text: [
                        getWordedDateShort(payment.parsed.date),
                        payment.message.sender,
                        if (note != null) note,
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
