import 'package:budget/colors.dart';
import 'package:budget/functions.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/struct/splitwise/splitMath.dart';
import 'package:budget/struct/splitwise/splitService.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:flutter/material.dart';

/// One line of a list: a person, an expense or something to do
class SplitRow extends StatelessWidget {
  const SplitRow({
    required this.title,
    this.subtitle,
    this.icon,
    this.trailing,
    this.trailingColor,
    this.trailingWidget,
    this.onTap,
    this.highlighted = false,
    super.key,
  });
  final String title;
  final String? subtitle;
  final IconData? icon;
  final String? trailing;
  final Color? trailingColor;
  final Widget? trailingWidget;
  final VoidCallback? onTap;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: 15, end: 15, bottom: 8),
      child: Tappable(
        borderRadius: 15,
        color: highlighted
            ? Theme.of(context).colorScheme.secondaryContainer
            : getColor(context, "lightDarkAccentHeavyLight"),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsetsDirectional.symmetric(
              horizontal: 15, vertical: 12),
          child: Row(
            children: [
              if (icon != null) ...[
                Icon(icon,
                    color: highlighted
                        ? Theme.of(context).colorScheme.primary
                        : getColor(context, "textLight")),
                SizedBox(width: 12),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TextFont(text: title, fontSize: 16, maxLines: 2),
                    if (subtitle != null && subtitle != "") ...[
                      SizedBox(height: 2),
                      TextFont(
                        text: subtitle!,
                        fontSize: 13,
                        maxLines: 4,
                        textColor: getColor(context, "textLight"),
                      ),
                    ],
                  ],
                ),
              ),
              if (trailing != null) ...[
                SizedBox(width: 10),
                TextFont(
                  text: trailing!,
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                  textColor: trailingColor,
                ),
              ],
              if (trailingWidget != null) ...[
                SizedBox(width: 10),
                trailingWidget!,
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class SplitHeading extends StatelessWidget {
  const SplitHeading(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsetsDirectional.only(
            start: 20, end: 20, top: 14, bottom: 8),
        child: TextFont(
          text: text,
          fontSize: 14,
          fontWeight: FontWeight.bold,
          textColor: getColor(context, "textLight"),
        ),
      );
}

class SplitText extends StatelessWidget {
  const SplitText(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsetsDirectional.only(
            start: 20, end: 20, top: 2, bottom: 10),
        child: TextFont(text: text, fontSize: 14, maxLines: 20),
      );
}

/// The amount, in green if the user gets it and red if the user owes it
Color? balanceColor(BuildContext context, double balance) =>
    toCents(balance) == 0
        ? getColor(context, "textLight")
        : balance > 0
            ? getColor(context, "incomeAmount")
            : getColor(context, "expenseAmount");

String describeBalance(double balance, String currency) =>
    toCents(balance) == 0 ? "Settled" : money(balance.abs(), currency);

String statusText(Split split) => switch (split.status) {
      SplitStatus.notPosted => "Not in Splitwise",
      SplitStatus.posting => "Posting...",
      SplitStatus.posted => "In Splitwise",
      SplitStatus.failed => "Not posted: ${split.error ?? "unknown problem"}",
    };

IconData statusIcon(Split split) => switch (split.status) {
      SplitStatus.notPosted => Icons.cloud_off_rounded,
      SplitStatus.posting => Icons.cloud_upload_rounded,
      SplitStatus.posted => Icons.cloud_done_rounded,
      SplitStatus.failed => Icons.error_rounded,
    };

String splitDate(Split split) =>
    getWordedDateShort(split.date, includeYear: false);
