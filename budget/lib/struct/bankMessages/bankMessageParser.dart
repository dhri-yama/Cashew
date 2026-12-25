import 'package:budget/struct/bankMessages/appPaymentParser.dart';

// Turns a bank's SMS alert into a structured transaction.
// Pure Dart with no Flutter or database dependencies, so it can be unit tested.

class BankMessage {
  const BankMessage({
    required this.sender,
    required this.body,
    required this.date,
  });

  final String sender;
  final String body;
  final DateTime date;
}

class ParsedBankMessage {
  const ParsedBankMessage({
    required this.amount,
    required this.isIncome,
    required this.payee,
    required this.reference,
    required this.accountEnding,
    required this.date,
    this.isCashWithdrawal = false,
    this.isRefund = false,
  });

  /// Always positive, see [isIncome] for the direction
  final double amount;
  final bool isIncome;

  /// The shop, person or UPI ID as the bank wrote it. Null if not mentioned.
  final String? payee;
  final String? reference;

  /// The last digits of the account or card number
  final String? accountEnding;
  final DateTime date;
  final bool isCashWithdrawal;

  /// Money from an earlier payment that came back
  final bool isRefund;
}

// Indian SMS headers look like "VM-HDFCBK-S". Banks not matched by the generic
// "BK"/"BNK"/"BANK" part are listed by their registered header.
final RegExp _bankSender = RegExp(
  r"BNK|BANK|BK|ICICI|SBI|HDFC|AXIS|KOTAK|IDFC|INDUS|PNB|BOB|UBOI|UNIONB|"
  r"CENTB|IDBI|FEDFIB|RBL|AUSFB|PAYTM|IOB|CITI|AMEX|HSBC|SCBL|STANC|DBS|"
  r"ONECRD|ONECARD|JUPITR|JTEDGE|SLICE|AIRBNK|IPB|JIOPB|EQUTAS|UJJIVN|"
  r"SARASW|TMB|KVB|CUB",
);

/// The registered part of a sender: "VM-HDFCBK-S" is "HDFCBK". Before it is the
/// network and region, after it the type: S(ervice), T(ransaction),
/// G(overnment) or P(romotion).
///
/// Null for phone numbers, a common source of fake "account debited" messages,
/// and for promotions.
String? senderHeader(String sender) {
  String header = sender.trim().toUpperCase();
  if (!header.contains(RegExp(r"[A-Z]"))) return null;
  if (header.endsWith("-P")) return null;
  List<String> parts = header.split("-");
  if (parts.length > 1 && parts.first.length == 2) parts = parts.sublist(1);
  return parts.first;
}

bool isKnownBank(String sender) =>
    _bankSender.hasMatch(senderHeader(sender) ?? "");

// India has hundreds of smaller and co-operative banks. For a sender that isn't
// listed, the message has to say what happened to an account or card number.
// Shops write "payment received", but not "A/c XX1234 debited".
final RegExp _ownAccountMoved = RegExp(
  r"(?:\ba/?c|\bacct|\baccount|\bcard)[^\n]{0,25}\d{3,}[^\n]{0,30}\b(?:debited|credited|withdrawn)\b|"
  r"\b(?:debited|credited|withdrawn|spent)\b[^\n]{0,40}(?:\ba/?c|\bacct|\baccount|\bcard)[^\n]{0,25}\d{3,}",
  caseSensitive: false,
);

const String _currency = r"(?:Rs\.?|INR|₹)\s*[:.]?\s*";
const String _number = r"(\d[\d,]*(?:\.\d{1,2})?)";

final RegExp _oneTimePassword = RegExp(
  r"\b(?:otp|one[- ]time password|verification code)\b\s*(?:is|for|:)|"
  r"\b\d{4,8}\s+is\s+(?:the\s+|your\s+)?(?:\w+\s+)?(?:otp|one[- ]time|verification|secret)",
  caseSensitive: false,
);

// Messages that mention an amount although no money moved (yet)
final RegExp _notCompleted = RegExp(
  r"\bwill be (?:auto[- ]?)?(?:debited|deducted|credited|charged)\b|"
  r"\bto be (?:debited|deducted|credited)\b|"
  r"\b(?:has|have) requested\b|\brequest(?:ed|ing)? (?:money|payment)\b|"
  r"\bcollect request\b|"
  r"\b(?:declined|failed|unsuccessful|could not be processed|not processed)\b|"
  r"\b(?:is|are|payment|bill|amount|amt|emi|total|min(?:imum)?) due\b|"
  r"\bdue (?:on|date|by)\b|"
  r"\bmandate\b.{0,60}\b(?:created|registered|set up|revoked|cancelled|paused)\b|"
  r"\bpre-?approved\b|\bstatement\b.{0,40}\b(?:generated|ready|sent)\b",
  caseSensitive: false,
  dotAll: true,
);

// A credit card bill being paid. The money only moved between own accounts.
final RegExp _cardBillPayment = RegExp(
  r"\bpayment of\b.{0,60}\b(?:received|credited)\b.{0,60}\bcard\b|"
  r"\breceived\b.{0,60}\bpayment\b.{0,60}\bcard\b|"
  r"\bcredited to your\b.{0,30}\bcard\b",
  caseSensitive: false,
  dotAll: true,
);

final RegExp _outgoing = RegExp(
  r"\b(?:debited|debit(?= of\b)|spent|sent|withdrawn|paid|deducted|purchase|(?:transaction|txn)(?=[^\n]{0,40}\bcard\b)|Dr\.?(?=\s+(?:from|by|for)))\b|\bDr\.",
  caseSensitive: false,
);
final RegExp _incoming = RegExp(
  r"\b(?:credited|received|deposited|refunded)\b",
  caseSensitive: false,
);

final RegExp _refund = RegExp(
  r"\b(?:refund(?:ed)?|reversal|reversed|charge ?back)\b",
  caseSensitive: false,
);
final RegExp _refundNotDone = RegExp(
  r"\b(?:will|shall|would|may|to) (?:be |get )*(?:refunded|reversed|credited)\b|"
  r"\bget (?:refunded|reversed)\b|\bif (?:any|debited|deducted|the amount|amount)\b|"
  r"\b(?:refund|reversal)\b[^\n]{0,60}\b(?:initiated|requested|in process|pending|rejected|declined)\b|"
  r"\b(?:within|in) \d+[^\n]{0,15}\b(?:days?|hours?|hrs)\b",
  caseSensitive: false,
);

/// Whether money from an earlier payment has come back. "For a refund, call us"
/// below a normal payment doesn't count.
bool isCompletedRefund(String body) {
  RegExpMatch? refund = _refund.firstMatch(body);
  if (refund == null || _refundNotDone.hasMatch(body)) return false;
  // "Rs 300 debited from A/c XX1234 on 24-12-26 has been reversed"
  if (RegExp(
    r"\b(?:has been|have been|is|was|been|stands)\s+(?:successfully\s+)?(?:reversed|refunded)\b",
    caseSensitive: false,
  ).hasMatch(body)) return true;
  RegExpMatch? incoming = _incoming.firstMatch(body);
  if (incoming == null) return false;
  RegExpMatch? outgoing = _outgoing.firstMatch(body);
  return outgoing == null ||
      incoming.start < outgoing.start ||
      refund.start < outgoing.start;
}

ParsedBankMessage? parseBankMessage(BankMessage message) {
  if (isFromApp(message)) return parseAppPayment(message);
  if (senderHeader(message.sender) == null) return null;
  String body = message.body.replaceAll("\r", "").trim();
  if (!isKnownBank(message.sender) && !_ownAccountMoved.hasMatch(body))
    return null;
  if (_oneTimePassword.hasMatch(body)) return null;
  bool isRefund = isCompletedRefund(body);
  // "Credited towards reversal of failed UPI txn" did happen
  if (!isRefund && _notCompleted.hasMatch(body)) return null;
  if (!isRefund && _cardBillPayment.hasMatch(body)) return null;

  // Alerts often name both sides: "Acct XX1 debited for Rs 5; SHOP credited".
  // Whatever happened to the user's own account is mentioned first.
  RegExpMatch? outgoing = _outgoing.firstMatch(body);
  RegExpMatch? incoming = _incoming.firstMatch(body);
  if (outgoing == null && incoming == null && !isRefund) return null;
  bool isIncome = isRefund ||
      outgoing == null ||
      (incoming != null && incoming.start < outgoing.start);

  double? amount = _parseAmount(body);
  if (amount == null || amount <= 0) return null;

  String? accountEnding = _firstGroup(body, [
    r"\bbank\s+[xX*]+(\d{3,6})\b",
    r"\b(?:a/?c|acct|account|(?:one)?card)(?:\s*(?:no|number)\b\.?)?(?:\s*ending)?(?:\s+(?:with|in))?\s*[:.(]?\s*[xX*.]*\s*(\d{3,6})\b",
  ]);
  String? reference = _firstGroup(body, [
    r"\bUPI/(?:(?:P2[MAP]|DR|CR)/)?(\d{9,})",
    r"\b(?:ref(?:erence)?|refno|rrn|utr|txn|UPI)\s*(?:no|id|number|ref)?\s*(?:no)?\s*[.:]*\s*([A-Z]{0,6}\d{6,})",
  ]);
  if (accountEnding == null && reference == null) return null;

  bool isCashWithdrawal = !isIncome &&
      RegExp(r"\bwithdrawn\b|\bATM\b", caseSensitive: false).hasMatch(body);

  return ParsedBankMessage(
    amount: amount,
    isIncome: isIncome,
    payee: isCashWithdrawal ? null : _parsePayee(body, isIncome, isRefund),
    reference: reference,
    accountEnding: accountEnding,
    date: message.date,
    isCashWithdrawal: isCashWithdrawal,
    isRefund: isRefund,
  );
}

bool mentionsAmount(String body) =>
    RegExp(_currency + _number, caseSensitive: false).hasMatch(body);

double? _parseAmount(String body) {
  // The balance is never the first amount, but skip it in case the transaction
  // amount is written without a currency
  for (RegExpMatch match
      in RegExp(_currency + _number, caseSensitive: false).allMatches(body)) {
    String before =
        body.substring(match.start < 24 ? 0 : match.start - 24, match.start);
    if (RegExp(r"\b(?:bal(?:ance)?|limit|lmt|avl|avbl)\b[^.;\n]*$",
            caseSensitive: false)
        .hasMatch(before)) continue;
    return double.tryParse(match.group(1)!.replaceAll(",", ""));
  }
  // SBI: "A/C X1234 debited by 240.0 on date 24Dec26"
  String? bare = _firstGroup(
      body, [r"\b(?:debited|credited)\s+(?:by|for|with)\s+" + _number]);
  return bare == null ? null : double.tryParse(bare.replaceAll(",", ""));
}

// What can follow a name and therefore ends it
const String _end =
    r"(?=\s*(?:\n|$|;|,|\(|\d{1,2}[-/]\d{1,2}[-/]\d{2,4}|\bon\b|\bvia\b|\bref|\bUPI\b|\bRRN\b|\bavl|\bavail|\bnot you|\bif not|\bthru\b|\bthrough\b|\btransaction\b|\bfrom your\b|\.\s|\.$|\.(?:ref|UPI|avl|not|bal)|-\s*SBI))";

String? _parsePayee(String body, bool isIncome, bool isRefund) {
  const String name = r"([A-Za-z0-9][^\n;,(]{1,60}?)";
  String? payee;
  if (isIncome) {
    payee = _firstGroup(body, [
      r"\bfrom\s+(?:VPA\s+)?([\w.\-]+@[A-Za-z][A-Za-z0-9]+)",
      r"\bUPI/(?:(?:P2[MAP]|DR|CR)/)?\d{9,}/([^/\n]+)",
      r"\b(?:transfer|trf) from\s+" + name + _end,
      r"\bfrom\s+(?!a/?c\b|acct\b|account\b|your\b)" + name + _end,
      r"\bby\s+(?!Rs|INR|₹|\d|a/?c\b)" + name + _end,
      if (isRefund)
        r"\b(?:at|to)\s+(?!a/?c\b|acct\b|account\b|your\b|\d)" + name + _end,
    ]);
  } else {
    payee = _firstGroup(body, [
      // Mandates: "Info: ACH D- LIC OF INDIA-LICPREM0098123"
      r"\b((?:e-?)?(?:NACH|ACH|ECS)[\s\-/]+(?!debit\b|mandate\b)[^\n;,(]{2,60}?)" +
          _end,
      r"\b(?:to|towards|at)\s+(?:VPA\s+)?([\w.\-]+@[A-Za-z][A-Za-z0-9]+)",
      r"\bUPI/(?:(?:P2[MAP]|DR|CR)/)?\d{9,}/([^/\n]+)",
      r";\s*" + name + r"\s+credited\b",
      r"\b(?:trf|transfer(?:red)?) to\s+" + name + _end,
      r"\b(?:at|towards)\s+(?!\d{1,2}[:.]\d)" + name + _end,
      r"\bto\s+(?!a/?c\b|acct\b|account\b|your\b|block\b|\d)" + name + _end,
      // Yes Bank cards: "spent on YES BANK Card X1234 @UPI_SHOP 24-12-2026"
      r"\s@(?:UPI_)?([A-Za-z][^\n]{1,60}?)(?=\s+\d{1,2}-\d{1,2}-\d{2,4})",
      // Axis cards: the shop follows the time
      r"\d{2}:\d{2}:\d{2}\s+IST\s+" + name + _end,
      // OneCard: "You've spent Rs. 240 on SHOP from your OneCard"
      r"\bspent\s+(?:Rs\.?|INR|₹)\s*[\d,.]+\s+on\s+(?!your\b|\w+ bank\b)" +
          name +
          _end,
      // ICICI cards: "spent using ICICI Bank Card XX1234 on 24-Dec-26 on AMAZON."
      r"\bon\s+\d{1,2}[-/ ]?\w{3}[-/ ]?\d{2,4}\s+(?:on|at)\s+" + name + _end,
    ]);
  }
  payee = payee?.replaceAll(RegExp(r"\s+"), " ").trim();
  if (payee == null || payee.length < 2) return null;
  return payee;
}

String? _firstGroup(String text, List<String> patterns) {
  for (String pattern in patterns) {
    RegExpMatch? match = RegExp(pattern, caseSensitive: false).firstMatch(text);
    if (match != null) return match.group(1)?.trim();
  }
  return null;
}
