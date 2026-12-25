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
}

// Indian SMS headers look like "VM-HDFCBK-S". Banks not matched by the generic
// "BK"/"BNK"/"BANK" part are listed by their registered header.
final RegExp _bankSender = RegExp(
  r"BNK|BANK|BK|ICICI|SBI|HDFC|AXIS|KOTAK|IDFC|INDUS|PNB|BOB|UBOI|UNIONB|"
  r"CENTB|IDBI|FEDFIB|RBL|AUSFB|PAYTM|IOB|CITI|AMEX|HSBC|SCBL|STANC|DBS|"
  r"ONECRD|ONECARD|JUPITR|JTEDGE|SLICE|AIRBNK|IPB|JIOPB|EQUTAS|UJJIVN|"
  r"SARASW|TMB|KVB|CUB",
);

/// Whether the sender looks like a bank, rather than a phone number (a common
/// source of fake "account debited" messages) or a promotional header.
bool isBankSender(String sender) {
  String header = sender.trim().toUpperCase();
  if (RegExp(r"^[+\d\s-]+$").hasMatch(header)) return false;
  if (header.endsWith("-P")) return false;
  List<String> parts = header.split("-");
  if (parts.length > 1 && parts.first.length == 2) parts = parts.sublist(1);
  return _bankSender.hasMatch(parts.first);
}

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
  r"\b(?:debited|spent|sent|withdrawn|paid|deducted|purchase|Dr\.?(?=\s+(?:from|by|for)))\b|\bDr\.",
  caseSensitive: false,
);
final RegExp _incoming = RegExp(
  r"\b(?:credited|received|deposited|refunded)\b",
  caseSensitive: false,
);

ParsedBankMessage? parseBankMessage(BankMessage message) {
  if (!isBankSender(message.sender)) return null;

  String body = message.body.replaceAll("\r", "").trim();
  if (_oneTimePassword.hasMatch(body)) return null;
  if (_notCompleted.hasMatch(body)) return null;
  if (_cardBillPayment.hasMatch(body)) return null;

  // Alerts often name both sides: "Acct XX1 debited for Rs 5; SHOP credited".
  // Whatever happened to the user's own account is mentioned first.
  RegExpMatch? outgoing = _outgoing.firstMatch(body);
  RegExpMatch? incoming = _incoming.firstMatch(body);
  if (outgoing == null && incoming == null) return null;
  bool isIncome = outgoing == null ||
      (incoming != null && incoming.start < outgoing.start);

  double? amount = _parseAmount(body);
  if (amount == null || amount <= 0) return null;

  String? accountEnding = _firstGroup(body, [
    r"\b(?:a/?c|acct|account|card)(?:\s*no\.?)?(?:\s+ending)?(?:\s+(?:with|in))?\s*[:.]?\s*[xX*.]*\s*(\d{3,6})\b",
  ]);
  String? reference = _firstGroup(body, [
    r"\bUPI/(?:P2[MAP]/)?(\d{9,})",
    r"\b(?:ref(?:erence)?|refno|rrn|utr|txn|UPI)\s*(?:no|id|number|ref)?\s*(?:no)?\s*[.:]*\s*([A-Z]{0,6}\d{6,})",
  ]);
  if (accountEnding == null && reference == null) return null;

  bool isCashWithdrawal = !isIncome &&
      RegExp(r"\bwithdrawn\b|\bATM\b", caseSensitive: false).hasMatch(body);

  return ParsedBankMessage(
    amount: amount,
    isIncome: isIncome,
    payee: isCashWithdrawal ? null : _parsePayee(body, isIncome),
    reference: reference,
    accountEnding: accountEnding,
    date: message.date,
    isCashWithdrawal: isCashWithdrawal,
  );
}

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
    r"(?=\s*(?:\n|$|;|,|\(|\bon\b|\bvia\b|\bref|\bUPI\b|\bRRN\b|\bavl|\bavail|\bnot you|\bif not|\bthru\b|\bthrough\b|\btransaction\b|\.\s|\.$|\.(?:ref|UPI|avl|not|bal)|-\s*SBI))";

String? _parsePayee(String body, bool isIncome) {
  const String name = r"([A-Za-z0-9][^\n;,(]{1,60}?)";
  String? payee;
  if (isIncome) {
    payee = _firstGroup(body, [
      r"\bfrom\s+(?:VPA\s+)?([\w.\-]+@[A-Za-z][\w.]*\w)",
      r"\bUPI/(?:P2[MAP]/)?\d{9,}/([^/\n]+)",
      r"\b(?:transfer|trf) from\s+" + name + _end,
      r"\bfrom\s+(?!a/?c\b|acct\b|account\b|your\b)" + name + _end,
      r"\bby\s+(?!Rs|INR|₹|\d|a/?c\b)" + name + _end,
    ]);
  } else {
    payee = _firstGroup(body, [
      r"\b(?:to|towards|at)\s+(?:VPA\s+)?([\w.\-]+@[A-Za-z][\w.]*\w)",
      r"\bUPI/(?:P2[MAP]/)?\d{9,}/([^/\n]+)",
      r";\s*" + name + r"\s+credited\b",
      r"\b(?:trf|transfer(?:red)?) to\s+" + name + _end,
      r"\b(?:at|towards)\s+(?!\d{1,2}[:.]\d)" + name + _end,
      r"\bto\s+(?!a/?c\b|acct\b|account\b|your\b|block\b|\d)" + name + _end,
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
    RegExpMatch? match =
        RegExp(pattern, caseSensitive: false).firstMatch(text);
    if (match != null) return match.group(1)?.trim();
  }
  return null;
}
