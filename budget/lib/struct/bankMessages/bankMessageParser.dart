import 'package:budget/struct/bankMessages/appPaymentParser.dart';
import 'package:budget/struct/bankMessages/bankAccounts.dart';

// Turns a bank's SMS alert into a structured transaction.
// Pure Dart with no Flutter or database dependencies, so it can be unit tested.

class BankMessage {
  const BankMessage({
    required this.sender,
    required this.body,
    required this.date,
    this.threadId,
  });

  final String sender;
  final String body;
  final DateTime date;

  /// Android's number for the conversation, if the message is from the inbox
  final int? threadId;
}

/// Money that stays with the user, so it is neither spent nor earned
enum OwnMove {
  /// What was bought with the card already counts
  cardBill,
  transfer,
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
    this.account,
    this.debitCard,
    this.ownMove,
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

  /// Null for payments from a wallet app
  final BankAccount? account;

  /// The digits of a debit card, if the message also has the account it is for
  final String? debitCard;

  /// Set if the text says so. A transfer can also show from the message about
  /// its other side.
  final OwnMove? ownMove;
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
  r"\b(?:otp|one[- ]time password|verification code)\b\)?\s*(?:is\b|for\b|:|-?\s*[\d•]{4,8}(?![\d•]))|"
  r"(?<![\d•])[\d•]{4,8}\s+(?:is|as)\s+(?:the\s+|your\s+)?(?:\w+\s+)?(?:otp|one[- ]time|verification|secret)",
  caseSensitive: false,
);

// Digits after these are an amount, a date, or part of a card number
final RegExp _notACode = RegExp(
  r"(?:\bending(?: with| in)?|\bcard|\ba/?c|\bacct|\baccount|\bno\.?|\brs\.?|\binr|₹)\s*:?\s*$|[xX*,./\-]$",
  caseSensitive: false,
);

/// The text without its one-time password, which nobody needs to see again
String hideOneTimePassword(String body) {
  if (!_oneTimePassword.hasMatch(body)) return body;
  return body.replaceAllMapped(
      RegExp(r"(?<!\d)(?:\d{4,8}|\d{3}[ \-]\d{3})(?!\d)"), (match) {
    String before = body.substring(0, match.start);
    bool isCode = !_notACode.hasMatch(before) ||
        RegExp(r"\b(?:otp|password|code)\W*$", caseSensitive: false)
            .hasMatch(before);
    return isCode ? "••••••" : match.group(0)!;
  });
}

/// A payment that a one-time password was sent for. It may not have happened.
class PaymentAttempt {
  const PaymentAttempt({
    required this.amount,
    required this.payee,
    required this.account,
    required this.date,
  });
  final double amount;
  final String? payee;
  final BankAccount account;
  final DateTime date;
}

final RegExp _forPayment = RegExp(
  r"\b(?:txn|trxn|trans|transaction|purchase|payment|pay|spend)\b",
  caseSensitive: false,
);
final RegExp _otherUseOfPassword = RegExp(
  r"\b(?:log ?-?in|sign ?-?in|beneficiary|transfer|neft|imps|rtgs|register|registration|"
  r"mandate|standing instruction|auto ?-?pay|limit|withdraw\w*|cardless|loan|deposit|reset|"
  r"delivery|declined|failed|unsuccessful)\b",
  caseSensitive: false,
);

/// Null if the message isn't a one-time password for paying a shop. Without an
/// amount in rupees there would be nothing to add.
PaymentAttempt? parsePaymentAttempt(BankMessage message) {
  if (isFromApp(message) || !isKnownBank(message.sender)) return null;
  String body = hideOneTimePassword(message.body.replaceAll("\r", "").trim());
  if (!_oneTimePassword.hasMatch(body) ||
      !_forPayment.hasMatch(body) && !body.contains(RegExp(r"\bat\b")) ||
      _otherUseOfPassword.hasMatch(body)) return null;
  double? amount = _parseAmount(body);
  if (amount == null || amount <= 0) return null;

  const String name = r"([A-Za-z0-9][^\n;,(]{1,60}?)"
      r"(?=\s*(?:\n|$|;|,|\(|\.\s|\.$|-\s|\b(?:on|with|using|via|from|through|for|by|is|has|valid|of|and|ending)\b))";
  String afterAmount = body.substring(
      RegExp(_currency + _number, caseSensitive: false).firstMatch(body)?.end ??
          0);
  String? payee = _firstGroup(body, [
        r"\bat\s+(?!\d{1,2}[:.]\d|\d{4,}|(?:the|your|our|any)\b)" + name,
      ]) ??
      _firstGroup(afterAmount, [
        r"\b(?:to|towards)\s+(?!\d{3,}|(?:any\w*|bank|block|the|your|report|proceed|complete|authori[sz]e|approve|confirm|a/?c|us|call|pay|verify)\b)" +
            name,
      ]);
  payee = payee?.replaceAll(RegExp(r"\s+"), " ").trim();
  _AccountMention? mention = _accountMentions(body).firstOrNull;
  if (payee == null && mention == null || isCardBillPayee(payee)) return null;

  BankAccountType type = mention?.type ??
      (RegExp(r"\bcredit card\b", caseSensitive: false).hasMatch(body)
          ? BankAccountType.creditCard
          : BankAccountType.account);
  String bank = bankFromHeader(senderHeader(message.sender)!);
  // These can come from the bank's own sender
  if (bank == "SBI" && type == BankAccountType.creditCard) bank = "SBI Card";
  return PaymentAttempt(
    amount: amount,
    payee: payee,
    account: BankAccount(
      bank: bank,
      type: bank == "SBI Card" ? BankAccountType.creditCard : type,
      ending: mention?.ending,
    ),
    date: message.date,
  );
}

/// The amount of a payment that the bank says didn't go through
double? parseFailedPayment(BankMessage message) => !isFromApp(message) &&
        isKnownBank(message.sender) &&
        RegExp(r"\b(?:declined|failed|unsuccessful|not processed|could not be processed)\b",
                caseSensitive: false)
            .hasMatch(message.body)
    ? _parseAmount(message.body)
    : null;

/// An automatic payment that the bank announces, usually a day before
class UpcomingDebit {
  const UpcomingDebit(
      {required this.amount, required this.payee, required this.date});
  final double amount;
  final String payee;
  final DateTime date;
}

final RegExp _willBeCharged = RegExp(
  r"\b(?:will|shall|to) be (?:auto[- ]?)?(?:debited|deducted|charged|paid)\b",
  caseSensitive: false,
);

/// Null if the message doesn't say who will be paid
UpcomingDebit? parseUpcomingDebit(BankMessage message) {
  if (isFromApp(message) || !isKnownBank(message.sender)) return null;
  String body = message.body.replaceAll("\r", "").trim();
  if (!_willBeCharged.hasMatch(body) || _oneTimePassword.hasMatch(body))
    return null;
  double? amount = _parseAmount(body);
  if (amount == null || amount <= 0) return null;
  const String name =
      r"(?!(?:your|the|a/?c|acct|account|rs|inr|auto|upi|e-?mandate|mandate|payment|any|more|details|sufficient)\b|₹|\d)([A-Za-z0-9][^\n;,(]{1,60}?)"
      r"(?=\s*(?:\n|$|;|,|\(|\.\s|\.$|\.\.|\b(?:on|for|via|from|through|towards|as|is|upi|umn|rrn|ref|e-?mandate|mandate|auto-?pay|autopay|subscription|standing|recurring|to|by|using)\b))";
  String? payee = _firstGroup(body, [
    r"\btowards\s+" + name,
    r"\bfor\s+" + name,
    r"\b(?:to|at)\s+(?!be\b|maintain\b|manage\b|cancel\b|stop\b|know\b)" + name,
  ])?.replaceAll(RegExp(r"\s+"), " ");
  if (payee == null || payee.length < 2) return null;
  return UpcomingDebit(
      amount: amount,
      payee: payee,
      date: _upcomingDateIn(body, message.date) ??
          message.date.add(Duration(days: 1)));
}

const List<String> _months = [
  "jan", "feb", "mar", "apr", "may", "jun", //
  "jul", "aug", "sep", "oct", "nov", "dec"
];

/// The first date in the text from the day it was sent up to a month later
DateTime? _upcomingDateIn(String body, DateTime sent) {
  DateTime today = DateTime(sent.year, sent.month, sent.day);
  for (RegExpMatch match in RegExp(
    r"\b(\d{1,2})(?:st|nd|rd|th)?[-/ .]?(\d{1,2}|jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*(?:[-/ .,]{0,2}(\d{4}|\d{2}))?\b",
    caseSensitive: false,
  ).allMatches(body)) {
    int month = int.tryParse(match.group(2)!) ??
        _months.indexOf(match.group(2)!.toLowerCase()) + 1;
    int year = int.tryParse(match.group(3) ?? "") ?? sent.year;
    if (year < 100) year += 2000;
    DateTime date = DateTime(year, month, int.parse(match.group(1)!), 12);
    if (match.group(3) == null && date.isBefore(today))
      date = DateTime(year + 1, month, date.day, 12);
    if (date.month == month &&
        !date.isBefore(today) &&
        date.difference(today) < Duration(days: 35)) return date;
  }
  return null;
}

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

// The card's message about its bill being paid
final RegExp _cardBillReceived = RegExp(
  r"\bpayment of\b.{0,60}\b(?:received|credited)\b.{0,60}\bcard\b|"
  r"\breceived\b.{0,60}\b(?:re)?payment\b.{0,60}\bcard\b|"
  r"\brepayment\b.{0,40}\breceived\b|"
  r"\bcredited to your\b.{0,30}\bcard\b",
  caseSensitive: false,
  dotAll: true,
);

// The bank's message about paying a card bill. "To block your credit card" and
// "thank you for using your credit card" are not that, so only words that can
// come before the card's name are allowed in between.
final RegExp _cardBillPaid = RegExp(
  r"\b(?:credit ?card|cc)[ \-_/]*(?:bill|payment|pymt|pmt|dues|outstanding|repayment|autopay)|"
  r"\b(?:towards|to|for)\s+(?:(?:the|your|my|own|payment|bill|dues|of|for|a|sbi|hdfc|icici|axis|kotak|idfc|first|rbl|yes|au|hsbc|indusind|federal|bob|citi|amex|bank|visa|rupay|mastercard|master)\s+){0,6}credit ?card\b(?!\s+(?:offer|customer care|helpline))",
  caseSensitive: false,
);

// Who takes the money when a card bill is paid from another bank
final RegExp _cardBillPayee = RegExp(
  r"^(?:cred|cred ?club|cred ?ccbp|cred ?pay|cred ?bill|sbi ?cards?|sbi ?cards? and payment.*|one ?card|american express.*|amex)$|"
  r"credit ?card|\bcc ?(?:bill|payment|pymt|pmt)\b|billdesk ?cc",
  caseSensitive: false,
);

final RegExp _ownTransfer = RegExp(
  r"\bself[ \-]?(?:transfer|trf|a/?c|acct|account)\b|"
  r"\b(?:transfer(?:red)?|trf|sent|paid) to self\b|"
  r"\b(?:neft|imps|rtgs|upi)\b[^\n]{0,40}[\s\-/]self\b|"
  r"\b(?:to|from) (?:your |my )?own (?:a/?c|acct|account|bank)|"
  r"\bbetween (?:your|my|own|your own|my own) (?:a/?c|acct|account)s?\b",
  caseSensitive: false,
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
  // CRED writes about bills that the card's bank writes about too
  if (senderHeader(message.sender)!.startsWith("CRED")) return null;
  String body = message.body.replaceAll("\r", "").trim();
  if (!isKnownBank(message.sender) && !_ownAccountMoved.hasMatch(body))
    return null;
  if (_oneTimePassword.hasMatch(body)) return null;
  bool isRefund = isCompletedRefund(body);
  // "Credited towards reversal of failed UPI txn" did happen
  if (!isRefund && _notCompleted.hasMatch(body)) return null;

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

  List<_AccountMention> mentions = _accountMentions(body);
  String? reference = _firstGroup(body, [
    r"\bUPI/(?:(?:P2[MAP]|DR|CR)/)?(\d{9,})",
    r"\b(?:ref(?:erence)?|refno|rrn|utr|txn|UPI)\s*(?:no|id|number|ref)?\s*(?:no)?\s*[.:]*\s*([A-Z]{0,6}\d{6,})",
  ]);
  if (mentions.isEmpty && reference == null) return null;

  bool isCashWithdrawal = !isIncome &&
      RegExp(r"\bwithdrawn\b|\bATM\b", caseSensitive: false).hasMatch(body);

  // The other side's account can be mentioned too: "from A/c XX1 to A/c XX2"
  List<_AccountMention> own = mentions
      .where((mention) => !(isIncome ? mention.isSource : mention.isTarget))
      .toList();
  _AccountMention? debitCard =
      own.where((m) => m.type == BankAccountType.debitCard).firstOrNull;
  _AccountMention? mention =
      own.where((m) => m.type != BankAccountType.debitCard).firstOrNull ??
          debitCard;
  String bank = bankFromHeader(senderHeader(message.sender)!);
  bool aboutCard = bank == "SBI Card" ||
      bank == "OneCard" ||
      isIncome && _cardBillReceived.hasMatch(body);
  BankAccount account = BankAccount(
    bank: bank,
    type: aboutCard
        ? BankAccountType.creditCard
        : mention?.type ?? BankAccountType.account,
    ending: mention?.ending,
  );
  String? payee =
      isCashWithdrawal ? null : _parsePayee(body, isIncome, isRefund);

  return ParsedBankMessage(
    amount: amount,
    isIncome: isIncome,
    payee: payee,
    reference: reference,
    accountEnding: mention?.ending,
    date: message.date,
    isCashWithdrawal: isCashWithdrawal,
    isRefund: isRefund,
    account: account,
    debitCard: mention == debitCard ? null : debitCard?.ending,
    ownMove: isRefund || isCashWithdrawal
        ? null
        : _findOwnMove(body, payee, account, isIncome),
  );
}

OwnMove? _findOwnMove(
    String body, String? payee, BankAccount account, bool isIncome) {
  if (isIncome) {
    if (_cardBillReceived.hasMatch(body)) return OwnMove.cardBill;
  } else if (!account.isCard &&
      !RegExp(r"\bspent\b", caseSensitive: false).hasMatch(body)) {
    if (_cardBillPaid.hasMatch(body) || isCardBillPayee(payee))
      return OwnMove.cardBill;
  }
  return _ownTransfer.hasMatch(body) ? OwnMove.transfer : null;
}

/// Also for a payee that was saved without its message
bool isCardBillPayee(String? payee) =>
    payee != null &&
    _cardBillPayee.hasMatch(
        payee.split("@").first.replaceAll(RegExp(r"[^A-Za-z]+"), " ").trim());

class _AccountMention {
  const _AccountMention(this.ending, this.type,
      {required this.isSource, required this.isTarget});
  final String ending;
  final BankAccountType type;

  /// "from A/c XX1234", which for money coming in is the sender's
  final bool isSource;

  /// "to A/c XX1234", which for money going out is the receiver's
  final bool isTarget;
}

final RegExp _accountNumber = RegExp(
  r"\bbank\s+[xX*]+(\d{3,6})\b|"
  r"\b((?:one)?card|a/?c|acct|account)(?:\s*(?:no|number)\b\.?)?(?:\s*ending)?(?:\s+(?:with|in))?\s*[:.(]?\s*[xX*.]*\s*(\d{3,6})\b",
  caseSensitive: false,
);

List<_AccountMention> _accountMentions(String body) {
  bool aboutDebitCard =
      RegExp(r"\bdebit card\b", caseSensitive: false).hasMatch(body);
  return [
    for (RegExpMatch match in _accountNumber.allMatches(body))
      if (body.substring(0, match.start).split("\n").last case String before)
        _AccountMention(
          match.group(1) ?? match.group(3)!,
          !(match.group(2) ?? "").toLowerCase().endsWith("card")
              ? BankAccountType.account
              : RegExp(r"\bdebit\s*$", caseSensitive: false).hasMatch(before) ||
                      aboutDebitCard &&
                          !RegExp(r"\bcredit\s*$", caseSensitive: false)
                              .hasMatch(before)
                  ? BankAccountType.debitCard
                  : BankAccountType.creditCard,
          isSource: RegExp(
                  r"\b(?:from|by)\s+(?:(?!your\b|to\b|in\b)\w+\s+){0,3}$",
                  caseSensitive: false)
              .hasMatch(before),
          isTarget: RegExp(
                  r"\b(?:to|towards|credited(?: to| in)?|beneficiary)\s+(?:(?!your\b)\w+\s+){0,4}$",
                  caseSensitive: false)
              .hasMatch(before),
        )
  ];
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
