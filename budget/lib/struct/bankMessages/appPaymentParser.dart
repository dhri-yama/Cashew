import 'package:budget/struct/bankMessages/bankMessageParser.dart';

// Reads payments from the notifications of wallet apps, whose senders look like
// "app:in.amazon.mShop.android.shopping".

const String _prefix = "app:";

bool isFromApp(BankMessage message) => message.sender.startsWith(_prefix);

final RegExp _paid = RegExp(
  r"\b(?:paid|spent|debited|sent)\b"
  r"|\bpayment\b[^\n]{0,60}\b(?:success\w*|done|made|complete[d]?|confirmed)\b"
  r"|\b(?:success\w*|completed)\b[^\n]{0,20}\bpayment\b"
  r"|\bpayment of\b[^\n]{0,30}\b(?:to|at|for|on)\b",
  caseSensitive: false,
);

// Only if it comes first: "₹5 cashback credited" can follow a payment
final RegExp _moneyIn = RegExp(
  r"\b(?:received|credited|refund\w*|added|loaded|deposited|topped up|top-?up|cashback|paid you|sent you)\b",
  caseSensitive: false,
);

final RegExp _notPaid = RegExp(
  r"\b(?:fail(?:ed|ure)?|declined|unsuccessful|pending|not (?:completed|processed|successful)|could ?n[o']t|cancel\w*"
  r"|request(?:s|ed|ing)?|remind\w*|due|otp|will be|to be paid|pay now|scheduled|upcoming|autopay (?:set|is set))\b"
  r"|\d\s?% ?(?:off|cashback|back|discount)|\b(?:flat|upto|up to|win|get|earn)\s+(?:rs\.?|inr|₹|\d)",
  caseSensitive: false,
);

final RegExp _amount = RegExp(
    r"(?:Rs\.?|INR|₹)\s*[:.]?\s*(\d[\d,]*(?:\.\d{1,2})?)",
    caseSensitive: false);

final RegExp _payee = RegExp(
  r"\b(?:to|at|on|for|towards)\s+(?!your\b|you\b|the\b|a\b|an\b|order\b|rs\b|inr\b|₹|\d)([A-Za-z0-9][^\n,;(!]{1,50}?)"
  r"(?=\s*(?:$|\n|[,;(!]|\.(?:\s|$)|\b(?:is|was|has|using|with|via|from|through|on|for|successful\w*)\b))",
  caseSensitive: false,
);

ParsedBankMessage? parseAppPayment(BankMessage message) {
  String body = message.body.replaceAll("\r", "").trim();
  bool isRefund = isCompletedRefund(body) &&
      // The bank writes about refunds to an account or card
      RegExp(r"\b(?:balance|wallet|gift card)\b", caseSensitive: false)
          .hasMatch(body);
  RegExpMatch? paid = _paid.firstMatch(body);
  if (isRefund) {
    // Goes on below, like a payment
  } else if (paid == null || _notPaid.hasMatch(body))
    return null;
  else if (_moneyIn.firstMatch(body) case RegExpMatch moneyIn
      when moneyIn.start < paid.end) return null;

  double? amount;
  for (RegExpMatch match in _amount.allMatches(body)) {
    // "Updated balance is Rs 754.29"
    if (RegExp(r"\bbal(?:ance)?\b[^.\n]{0,15}$", caseSensitive: false)
        .hasMatch(body.substring(0, match.start))) continue;
    amount = double.tryParse(match.group(1)!.replaceAll(",", ""));
    break;
  }
  if (amount == null || amount <= 0) return null;

  String? payee = isRefund
      ? RegExp(
              r"\bfrom\s+(?!your\b)([A-Za-z][^\n,;(!.]{1,40}?)(?=\s*(?:$|[\n,;(!.]|\b(?:is|was|has|credited|to|for|on)\b))",
              caseSensitive: false)
          .firstMatch(body)
          ?.group(1)
          ?.trim()
      : _payee.firstMatch(body)?.group(1)?.trim();
  if (payee != null &&
      RegExp(r"^(?:merchant|amazon pay(?: balance)?|wallet)$",
              caseSensitive: false)
          .hasMatch(payee)) payee = null;
  if (payee != null &&
      RegExp(r"^a(?:mazon)?\.in$", caseSensitive: false).hasMatch(payee))
    payee = "Amazon";
  return ParsedBankMessage(
    amount: amount,
    isIncome: isRefund,
    isRefund: isRefund,
    payee: payee,
    reference: null,
    accountEnding: null,
    date: message.date,
  );
}
