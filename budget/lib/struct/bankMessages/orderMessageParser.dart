import 'package:budget/struct/bankMessages/appPaymentParser.dart';
import 'package:budget/struct/bankMessages/bankMessageParser.dart';
import 'package:budget/struct/bankMessages/knownShops.dart';

// Recognises that a shop confirmed an order. Only looks at the text and who sent
// it, so it works for any source of messages.

class ShopOrder {
  const ShopOrder({
    required this.shop,
    required this.type,
    required this.amount,
    required this.reference,
    required this.sender,
    required this.date,
  });

  /// Null if the message doesn't say clearly who it is from
  final String? shop;
  final ShopType? type;

  /// Often not mentioned
  final double? amount;
  final String? reference;
  final String sender;
  final DateTime date;

  /// Delivered within hours instead of days
  bool get isQuick =>
      type == ShopType.groceries ||
      type == ShopType.dining ||
      type == ShopType.tea;
}

final RegExp _order = RegExp(
  r"\b(?:orders?|ordered|ordering|purchased?|shopping|shopped|parcel|package|items?|invoice|bill)\b",
  caseSensitive: false,
);

final RegExp _confirmed = RegExp(
  r"\b(?:placed|confirmed|received|accepted|packed|picked up|dispatched|shipped"
  r"|delivered|out for delivery|on (?:its|the) way|arriv(?:ing|ed|es?)"
  r"|being prepared|successful(?:ly)?|thank(?:s| you) for)\b",
  caseSensitive: false,
);

final RegExp _notAnOrder = RegExp(
  // It didn't go through or is undone
  r"\b(?:cancel\w*|refund\w*|return\w*|exchange|not (?:been )?(?:completed|placed|delivered|successful)"
  r"|fail(?:ed|ure)|unsuccessful|undelivered|could ?n[o']t|unable|pending|incomplete|complete your)\b|"
  // Codes, also those for the delivery person
  r"\b(?:otp|one[- ]time|verification code|passcode|delivery code|pin)\b|"
  // Advertising
  r"\d\s?% ?(?:off|cashback|discount)|\b(?:flat|upto|up to|get|extra)\s+(?:rs\.?|inr|₹|\d)"
  r"|\b(?:offers?|coupons?|promo|vouchers?|cashback|sale|deals?|discounts?|hurry|rewards?|craving|win|free)\b"
  r"|\b(?:use|apply) code\b|\b(?:shop|order|buy|book) now\b|\bnext order\b|\b(?:order|shop) (?:again|today|before)\b"
  r"|\bin your cart\b|"
  // Orders at a broker, and things from a bank
  r"\b(?:shares?|stocks?|units|nav|sip|demat|nse|bse|ipo|cheque ?book|(?:credit|debit) card (?:has|is|will))\b",
  caseSensitive: false,
);

// They deliver what was bought elsewhere, and that shop writes as well
final RegExp _courier = RegExp(
  r"delhivery|dlhvry|ekart|blue ?dart|bludrt|dtdc|ecom ?express|xpressbees|xpbees|shadowfax|shiprocket|india ?post|indpst",
  caseSensitive: false,
);

const String _name = r"([A-Za-z0-9][\w&'’.\- ]{1,30}?)";
final List<RegExp> _shopNames = [
  RegExp(
      r"\b(?:ordered|ordering|order|purchased?|shopping|shopped|bill|invoice)\b"
              r"(?:\s+(?!from\b|with\b|at\b|by\b|on\b)[#\w\-]+){0,4}\s+(?:from|with|at|on)\s+" +
          _name +
          r"(?=\s*(?:[,!:;(\n]|\.(?:\s|$)|$|\b(?:is|has|was|on|for|worth|of|will|via|and)\b|\bamount\b))",
      caseSensitive: false),
  RegExp(
      r"\b(?:your|the)\s+" + _name + r"\s+(?:order|purchase|parcel|package)\b",
      caseSensitive: false),
  RegExp(r"(?:-|–|\bteam)\s*" + _name + r"\s*[.!]?\s*$", caseSensitive: false),
  RegExp(r"^" + _name + r"\s*:\s"),
];
const Set<String> _notAName = {
  "recent", "last", "latest", "new", "online", "first", "us", "our store", //
  "our", "your", "the", "we", "team", "hi", "hello", "dear customer", "update",
  "order", "time", "home", "store", "app", "website", "complete", "entire",
};

final RegExp _amount = RegExp(
    r"(?:Rs\.?|INR|₹)\s*[:.]?\s*(\d[\d,]*(?:\.\d{1,2})?)",
    caseSensitive: false);

/// Null if this isn't the confirmation of an order
ShopOrder? parseOrderMessage(BankMessage message) {
  String? header = senderHeader(message.sender);
  if (header == null ||
      isFromApp(message) ||
      isKnownBank(message.sender) ||
      message.sender.trim().toUpperCase().endsWith("-G")) return null;
  // Links often contain words like "order"
  String body = message.body
      .replaceAll("\r", "")
      .replaceAll(RegExp(r"https?://\S+|\bwww\.\S+|\b[\w.\-]+/\S+"), " ")
      .trim();
  if (!_order.hasMatch(body) ||
      !_confirmed.hasMatch(body) ||
      _notAnOrder.hasMatch(body)) return null;

  var (String? shop, ShopType? type) = _findShop(body, header);
  if (shop == null && (_courier.hasMatch(header) || _courier.hasMatch(body)))
    return null;
  if (type == ShopType.investments || type == ShopType.cash) return null;

  return ShopOrder(
    shop: shop,
    type: type,
    amount: _parseOrderAmount(body),
    reference: RegExp(
            r"\border\s*(?:id|no\.?|number|ref)?\s*[:#.]*\s*#?((?=[A-Z\-]*\d)[A-Z0-9\-]{4,})",
            caseSensitive: false)
        .firstMatch(body)
        ?.group(1)
        ?.toUpperCase(),
    sender: header,
    date: message.date,
  );
}

(String?, ShopType?) _findShop(String body, String header) {
  List<String> names = [
    for (RegExp pattern in _shopNames)
      for (RegExpMatch match in pattern.allMatches(body)) match.group(1)!.trim()
  ]
      .where((name) =>
          !_notAName.contains(name.toLowerCase()) &&
          name.contains(RegExp(r"[A-Za-z]{2}")) &&
          !_courier.hasMatch(name))
      .toList();
  // A brand is more certain than any other words at the same place
  for (String name in [...names, if (header.length >= 5) header]) {
    KnownShop? known = findKnownShop(name);
    if (known?.name != null) return (known!.name, known.type);
  }
  // Only what looks like a name
  for (String name in names)
    if (name.split(" ").length <= 4 &&
        name.split(" ").every((word) => RegExp(r"^[A-Z0-9&]").hasMatch(word)))
      return (name, findKnownShop(name)?.type);
  return (null, null);
}

double? _parseOrderAmount(String body) {
  List<RegExpMatch> amounts = _amount.allMatches(body).toList();
  bool follows(RegExpMatch match, String words) =>
      RegExp(r"\b(?:" + words + r")\b[^.\n]{0,20}$", caseSensitive: false)
          .hasMatch(body.substring(0, match.start));
  amounts
      .removeWhere((match) => follows(match, "saved?|savings|balance|earned"));
  RegExpMatch? total = amounts
          .where((match) =>
              follows(match, "total|paid|pay|payable|bill|amount|amt|worth"))
          .firstOrNull ??
      (amounts.length == 1 ? amounts.single : null);
  double? value = double.tryParse(total?.group(1)?.replaceAll(",", "") ?? "");
  return value == null || value <= 0 ? null : value;
}

/// What the user typed in the notification: "249", "₹1,249.50" or "249 snacks"
({double? amount, String? category}) parseTypedPurchase(String typed) {
  RegExpMatch? match = RegExp(r"\d[\d,]*(?:\.\d{1,2})?").firstMatch(typed);
  double? amount = double.tryParse(match?.group(0)?.replaceAll(",", "") ?? "");
  String rest = typed
      .replaceFirst(match?.group(0) ?? "", " ")
      .replaceAll(
          RegExp(r"₹|\b(?:rs|inr|rupees|for|on)\b\.?|/-", caseSensitive: false),
          " ")
      .replaceAll(RegExp(r"\s+"), " ")
      .trim();
  return (
    amount: amount == null || amount <= 0 ? null : amount,
    category: rest.contains(RegExp(r"\p{L}", unicode: true)) ? rest : null,
  );
}
