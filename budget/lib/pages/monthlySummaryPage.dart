import 'dart:async';
import 'dart:math';

import 'package:budget/functions.dart';
import 'package:budget/pages/friendsPage.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/monthlySummary.dart';
import 'package:budget/struct/splitwise/splitMath.dart';
import 'package:budget/struct/splitwise/splitService.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/splitWidgets.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart' show DateFormat;

/// What the monthly notification opens
class MonthlySummaryPage extends StatefulWidget {
  const MonthlySummaryPage({this.month, super.key});

  /// Last month if null
  final DateTime? month;

  @override
  State<MonthlySummaryPage> createState() => _MonthlySummaryPageState();
}

class _MonthlySummaryPageState extends State<MonthlySummaryPage> {
  // This month isn't over, so there is nothing to compare yet
  final DateTime lastMonth =
      DateTime(DateTime.now().year, DateTime.now().month - 1);
  late DateTime month = widget.month ?? lastMonth;
  MonthlySummary? summary;
  StreamSubscription? changes;

  @override
  void initState() {
    super.initState();
    load();
    changes = database.tableUpdates().listen((_) => load());
    splitwiseChanged.addListener(load);
  }

  @override
  void dispose() {
    changes?.cancel();
    splitwiseChanged.removeListener(load);
    super.dispose();
  }

  Future<void> load() async {
    DateTime wanted = month;
    MonthlySummary loaded = await getMonthlySummary(wanted);
    // Another month may have been chosen in the meantime
    if (mounted && wanted == month) setState(() => summary = loaded);
  }

  void show(int monthsLater) {
    setState(() => month = DateTime(month.year, month.month + monthsLater));
    load();
  }

  @override
  Widget build(BuildContext context) {
    return PageFramework(
      dragDownToDismiss: true,
      title: "Monthly Summary",
      listWidgets: [
        Row(
          children: [
            Expanded(child: SplitHeading(DateFormat.yMMMM().format(month))),
            IconButton(
              tooltip: "Earlier month",
              onPressed: () => show(-1),
              icon: Icon(Icons.chevron_left_rounded),
            ),
            IconButton(
              tooltip: "Later month",
              onPressed: month.isBefore(lastMonth) ? () => show(1) : null,
              icon: Icon(Icons.chevron_right_rounded),
            ),
            SizedBox(width: 8),
          ],
        ),
        if (summary != null) ...content(context, summary!),
        SizedBox(height: 40),
      ],
    );
  }

  List<Widget> content(BuildContext context, MonthlySummary summary) {
    String amount(double value) => wholeMoney(value, summary.currency);
    Widget row(CategorySpending of) => SplitRow(
          title: of.category.name,
          subtitle:
              of.usual == null ? null : "Usually ${amount(max(0, of.usual!))}",
          trailing: amount(of.spent),
        );
    List<CategorySpending> rises = summary.rises;
    return [
      SplitRow(
        title: "You spent",
        subtitle: describeChange(summary),
        trailing: amount(summary.spent),
        highlighted: true,
      ),
      SplitText(summary.usual == null
          ? "There is no full month before this one to compare with."
          : summary.comparedMonths == 1
              ? "Usual is what you spent the month before."
              : "Usual is the average of ${summary.comparedMonths} months before."),
      if (summary.usual != null) ...[
        SplitHeading("What rose"),
        if (rises.isEmpty) SplitText("Nothing rose much."),
        for (CategorySpending of in rises) row(of),
      ],
      SplitHeading("Where it went"),
      if (toCents(summary.spent) == 0) SplitText("No spending this month."),
      for (CategorySpending of in summary.categories)
        if (toCents(of.spent) != 0) row(of),
      SplitHeading("Who still owes you today"),
      if (summary.owed.isEmpty) SplitText("Nobody owes you anything."),
      for (var (:friend, :amount, :currency) in summary.owed)
        SplitRow(
          title: friend.name,
          icon: Icons.person_rounded,
          trailing: money(amount, currency),
          trailingColor: balanceColor(context, amount),
          onTap: () => pushRoute(context, FriendPage(friendId: friend.id)),
        ),
    ];
  }
}
