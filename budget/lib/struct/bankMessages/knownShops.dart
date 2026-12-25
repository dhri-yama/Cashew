import 'dart:math';

import 'package:budget/struct/bankMessages/knownBrands.dart';
import 'package:budget/struct/bankMessages/knownNames.dart';

// Shops that can be recognised before the user has labelled anything.

enum ShopType {
  tea,
  dining,
  groceries,
  shopping,
  transit,
  travel,
  entertainment,
  bills,
  health,
  beauty,
  investments,
  cash,
  education,
}

class KnownShop {
  const KnownShop(this.type, this.name);
  final ShopType type;

  /// Null for general words like "medical", where the payee's own name is better
  final String? name;
}

/// General words for what a shop sells, tried after the brands. The payee's own
/// name is kept. Longer words are tried first, except [_lastWords].
const Map<ShopType, String> _words = {
  ShopType.shopping: "duty free|dutyfree|xerox|photo studio|photostat|photo stat"
      "|photo state|photocopy|photo copy|digital studio|colour lab|color lab"
      "|printing press|digital print|flex print|laundry|dry clean|dryclean"
      "|electricals|electric works|steel cent|plastic cent|glass works"
      "|courier|varity store|verity store|kangan store|school uniform"
      "|school bag|uniforms|computer services|computer cent|kids world"
      "|krishi seva kendra|krishi sewa kendra|krushi seva kendra|khad beej"
      "|khad bij|tent house|battery house",
  ShopType.groceries: "pan shop|pan bidi|pan cent|pan parlo|pan house|pan palace"
      "|pan mahal|pan mandir|pan dukan|pan bhandar|pan stall|paan|beeda stall"
      "|beda stall|bida stall|bidi shop|betel shop|tender coconut|coconut water"
      "|coconut shop|coconut cent|coconut point|nariyal pani|chiken cent"
      "|chikan cent|chikan corner|chikan shop|meat shop|meat corner|meat house"
      "|matan shop|fish point|floor mill|flor mill|flour mill|dal mill"
      "|dall mill|atta chakki|gernal stor|garnal stor|genrel stor|genral stor"
      "|ganaral stor|jarnal stor|janral stor|consumers cooperative stor"
      "|fal dukan|baniya",
  ShopType.dining: "nashta|nasta |bhojnalay|bhojanalay|poori stall|soup stall"
      "|bajji stall|corn stall|gobi corner|rice corner|sev bhandar"
      "|chana bhandar|chart bhandar|pani puri|fast food|wine shop|wine cent"
      "|wine and beer|beer and wine|english wine| wines |beer shop"
      "|imfl off shop|fl off shop|state beverages|permit room|parmit room",
  ShopType.investments: "mutual fund|mutualfund|asset management|stock broking"
      "|stockbroking|stock broker|share broking| amc | sip |clearing corp"
      "|fixed deposit|recurring deposit|pension system|pension fund| ppf "
      "| demat |digital gold|digigold",
  ShopType.cash: "cash withdrawal|cash wdl|atm wdl|atm withdrawal|atm cash",
  ShopType.transit: "kisan seva kendra|kisan sewa kendra|kishan seva kendra"
      "|kishan sewa kendra|kissan seva kendra|kissan sewa kendra|service station|auto electric works|auto electric|bus stop|toll plaza|tyre works|call taxi|car wash| parking"
      "|carwash| tyres| cng",
  ShopType.travel:
      "state road transport|state transport corp|road transport corp"
          "|tours and travel|tour and travel|tours travel|tour travel| travels ",
  ShopType.entertainment:
      "zoological garden|trampoline park|zoological park|amusement park"
          "|bowling alley|gaming lounge|gaming arena|movie ticket|escape room"
          "|gaming cafe|gaming zone|planetarium|wonder park|cine world|theme park"
          "|water park|game zone|laser tag|multiplex|paintball|waterpark|cineplex"
          "|gamezone|go kart|snooker|talkies|cinema|gokart|turf",
  ShopType.bills: "life insurance|health insurance|general insurance|insurance"
      "|life assurance|assurance| emi |home loan|car loan|personal loan"
      "| loan |home finance|housing finance|finance ltd|finance limited"
      "|power distribution co|piped natural gas|internet service"
      "|gas distributor|mobile postpaid|vidyut prasaran|water authority"
      "|water works dep|cable operator|jal kal vibhag|mobile prepaid"
      "|sewerage board|telephone bill|vidyut vitaran|cable network"
      "|city gas dist|digital cable|electric bill|gramin vitrak|internet bill"
      "|postpaid bill|vidyut vitran|water charges|bijli vitran|cable vision"
      "|jal sansthan|vidyut nigam|water supply|cablevision|gas service"
      "|jal pradaya|mobile bill|water board|watersupply|bijli bill|broad band"
      "|cable bill|gas gramin|jal vibhag|water bill|fiber net|gas agenc"
      "|jal board|jal nigam|piped gas|water tax|wifi bill|cable tv|fibernet"
      "|fibrenet|landline|jal kal|jalkal|dth|lpg",
};

/// In the order they are tried
const List<(ShopType, String)> _lastWords = [
  (ShopType.transit, "petrol"),
  (ShopType.transit, "filling station"),
  (ShopType.transit, "fuel"),
  (ShopType.bills, "electricity"),
  (ShopType.bills, "broadband"),
  (ShopType.bills, "recharge"),
  (ShopType.health, "pharmacy"),
  (ShopType.health, "medical"),
  (ShopType.health, "hospital"),
  (ShopType.tea, "tea"),
  (ShopType.tea, "chai"),
  (ShopType.tea, "coffee"),
  (ShopType.dining, "cafe"),
  (ShopType.dining, "restaurant"),
  (ShopType.dining, " dhaba"),
  (ShopType.dining, "biryani"),
  (ShopType.dining, "bakery"),
  (ShopType.dining, "sweets"),
  (ShopType.dining, "foods"),
  (ShopType.groceries, "kirana"),
  (ShopType.groceries, "supermarket"),
  (ShopType.groceries, "provision"),
  (ShopType.beauty, "beauty"),
  (ShopType.beauty, "makeup"),
  (ShopType.beauty, "make up"),
  (ShopType.beauty, "makeover"),
  (ShopType.beauty, " salon"),
  (ShopType.beauty, " saloon"),
  (ShopType.health, "fitness"),
  (ShopType.health, " yoga"),
  (ShopType.beauty, "bridal"),
  (ShopType.travel, " hostel"),
  (ShopType.education, "vidyalaya"),
  (ShopType.education, "vidyalayam"),
  (ShopType.education, "vidyaniketan"),
  (ShopType.education, "vidya niketan"),
  (ShopType.education, "vidyapeeth"),
  (ShopType.education, "vidya mandir"),
  (ShopType.education, "vidya bhavan"),
  (ShopType.education, "gurukul"),
  (ShopType.education, "tutorial"),
  (ShopType.education, "tuition"),
  (ShopType.education, "coaching"),
  (ShopType.education, "montessori"),
  (ShopType.education, "kindergarten"),
  (ShopType.education, " convent "),
  (ShopType.education, "education"),
  (ShopType.education, " school"),
  (ShopType.education, "playschool"),
  (ShopType.education, "preschool"),
  (ShopType.education, " college"),
  (ShopType.education, "university"),
  (ShopType.education, " academy"),
  (ShopType.education, "institute of"),
  (ShopType.education, "training institute"),
  (ShopType.education, "computer institute"),
];

List<(String, KnownShop)> _expand(
    Iterable<(ShopType, String?, String)> groups) {
  List<(String, KnownShop)> texts = [
    for (var (type, name, keys) in groups)
      for (String key in keys.split("|")) (key, KnownShop(type, name)),
  ];
  // "amazon fresh" has to be tried before "amazon"
  return texts
    ..sort((a, b) {
      int longerFirst = b.$1.trim().length.compareTo(a.$1.trim().length);
      return longerFirst != 0 ? longerFirst : a.$1.compareTo(b.$1);
    });
}

// The first match wins
final List<(String, KnownShop)> _shops = [
  // Bistro is a service of Blinkit, which has another category
  ("bistro", const KnownShop(ShopType.dining, null)),
  ..._expand([
    for (var MapEntry(key: type, value: brands) in knownBrands.entries)
      for (var MapEntry(key: name, value: keys) in brands.entries)
        (type, name, keys),
  ]),
  ..._expand([
    for (var MapEntry(key: type, value: keys) in _words.entries)
      (type, null, keys),
  ]),
  for (var (type, word) in _lastWords) (word, KnownShop(type, null)),
];

// Words that identify the matching category, whatever the user named it.
// In order of preference.
const Map<ShopType, List<String>> _categoryWords = {
  ShopType.tea: ["tea", "chai", "coffee", "snack", "dining", "food", "eating"],
  ShopType.dining: ["dining", "food", "eating", "restaurant"],
  ShopType.groceries: ["grocer", "kirana", "food"],
  ShopType.shopping: ["shopping"],
  ShopType.transit: [
    "transit",
    "transport",
    "commute",
    "fuel",
    "cab",
    "travel"
  ],
  ShopType.travel: ["travel", "trip", "holiday"],
  ShopType.entertainment: ["entertainment", "subscription", "movie"],
  ShopType.bills: ["bill", "utilit", "recharge"],
  ShopType.health: ["health", "medic", "pharma", "doctor"],
  ShopType.beauty: ["beauty", "salon", "grooming", "personal care"],
  ShopType.investments: ["invest", "mutual", "stock", "saving"],
  ShopType.cash: ["cash", "atm"],
  ShopType.education: ["education", "school", "tuition", "course", "college"],
};

/// What to create if the user has no category that suits a type
const Map<ShopType, (String name, String emoji)> categoryForNewType = {
  ShopType.tea: ("Tea", "☕"),
  ShopType.dining: ("Dining", "🍽️"),
  ShopType.groceries: ("Groceries", "🛒"),
  ShopType.shopping: ("Shopping", "🛍️"),
  ShopType.transit: ("Transit", "🚌"),
  ShopType.travel: ("Travel", "✈️"),
  ShopType.entertainment: ("Entertainment", "🎬"),
  ShopType.bills: ("Bills", "🧾"),
  ShopType.health: ("Health", "💊"),
  ShopType.beauty: ("Beauty", "💇"),
  ShopType.investments: ("Investments", "📈"),
  ShopType.cash: ("Cash", "💵"),
  ShopType.education: ("Education", "🎓"),
};

// Too short or too common to look for inside a longer name
final Map<String, KnownShop> _wholeNames = {
  for (var MapEntry(key: type, value: names) in brandsByWholeName.entries)
    for (String name in names.split("|"))
      lettersOf(name): KnownShop(type, name),
  // Mostly charges for Google Play and subscriptions
  "google": const KnownShop(ShopType.entertainment, "Google"),
  "google services": const KnownShop(ShopType.entertainment, "Google"),
  "google digital services": const KnownShop(ShopType.entertainment, "Google"),
  "apple": const KnownShop(ShopType.entertainment, "Apple"),
  "apple services": const KnownShop(ShopType.entertainment, "Apple"),
  "h m": const KnownShop(ShopType.shopping, "H&M"),
  "h and m": const KnownShop(ShopType.shopping, "H&M"),
  "hnm": const KnownShop(ShopType.shopping, "H&M"),
  "atm": const KnownShop(ShopType.cash, "Cash withdrawal"),
};

final RegExp _mandate = RegExp(
  r"^(?:TP\s+)?(?:e-?)?(?:NACH|ACH|ECS)(?:[\s\-/_:]+(?:DEBIT|DR|D|CREDIT|CR|C)(?=[\s\-/_:]))?[\s\-/_:]+",
  caseSensitive: false,
);
final RegExp _mandateForFund = RegExp(r"^MUT[\s\-/_:]+", caseSensitive: false);

final RegExp _gluedEnding = RegExp(
  r"(?<=[a-z]{4})(?:(?:pvt|private)[\s.]?(?:ltd|limited)|limited|ltd|llp)\b",
  caseSensitive: false,
);

/// The payee without what banks and payment companies put around it:
/// "NACH-MUT-GROWW INVEST TECH P Kotak Bank." is "GROWW INVEST TECH P" and
/// "ACH D- BAJAJ FINANCE LTD-P400PHT8812345" is "BAJAJ FINANCE LTD"
String cleanPayee(String payee) {
  if (payee.contains("@")) return payee.trim();
  String cleaned = payee
      .trim()
      // The company that handled a card payment: "PAYU*SWIGGY"
      .replaceFirst(RegExp(r"^[A-Za-z]{2,10}\s?\*\s*(?=[A-Za-z]{2})"), "")
      .replaceFirst(RegExp(r"^www[\s.]+", caseSensitive: false), "")
      // "RentomojoPvtLtd"
      .replaceFirstMapped(_gluedEnding, (match) => " ${match.group(0)}");
  if (_mandate.hasMatch(cleaned))
    cleaned = cleaned
        .replaceFirst(_mandate, "")
        .replaceFirst(_mandateForFund, "")
        .replaceFirst(RegExp(r"[\s\-/_:]+(?=\w*\d{4})\w+[\s\-/\w]*$"), "");
  // The bank's own signature at the end of the message
  cleaned = cleaned.replaceFirst(
      RegExp(
          r"(?<=\w{3}.*)\s+-?\s*(?:Kotak(?: Mahindra)?|HDFC|ICICI|Axis|IndusInd|Yes|IDFC First|Federal|Canara|Union|Indian) Bank\.?$",
          caseSensitive: false),
      "");
  cleaned = cleaned.replaceAll(RegExp(r"^[\s\-/_:.]+|[\s\-/_:]+$"), "");
  return cleaned.length < 2 ? payee.trim() : cleaned;
}

/// The words of a name in lower case, without digits and punctuation
String lettersOf(String payee) => payee
    .toLowerCase()
    // For a UPI ID the part after @ is the payment app, not the shop
    .split("@")
    .first
    .replaceAll(RegExp(r"['’`]"), "")
    .replaceAll(RegExp(r"[^a-z]+"), " ")
    .trim();

final Set<String> _wordsAfterBrand = wordsAfterBrand.split(" ").toSet();

/// "WOODLAND NOIDA" and "ZARA INDIA PVT LTD" are the names without the rest
KnownShop? _findWholeName(String letters) {
  List<String> words = letters.split(" ");
  while (words.isNotEmpty) {
    KnownShop? shop = _wholeNames[words.join(" ")];
    if (shop != null) return shop;
    if (!_wordsAfterBrand.contains(words.removeLast())) return null;
  }
  return null;
}

KnownShop? findKnownShop(String payee) {
  bool isFund =
      _mandateForFund.hasMatch(payee.trim().replaceFirst(_mandate, "")) &&
          _mandate.hasMatch(payee.trim());
  payee = cleanPayee(payee);
  String letters = lettersOf(payee);
  KnownShop? whole = _findWholeName(letters);
  if (whole != null) return whole;
  String name = " $letters ";
  for (var (key, shop) in _shops) {
    // Short words only count on their own: "steam" is not tea
    bool found = key.length <= 4 ? name.contains(" $key ") : name.contains(key);
    if (found) return shop;
  }
  return _findSimilarBrand(payee) ??
      (isFund ? const KnownShop(ShopType.investments, null) : null);
}

/// By the first letters, because those have to be right
final Map<String, List<(String key, String joined, KnownShop shop)>>
    _brandKeys = () {
  Map<String, List<(String, String, KnownShop)>> byStart = {};
  for (var MapEntry(key: type, value: brands) in knownBrands.entries)
    for (var MapEntry(key: name, value: keys) in brands.entries)
      for (String key in keys.split("|").map((key) => key.trim())) {
        String joined = key.replaceAll(" ", "");
        if (joined.length < 6) continue;
        byStart
            .putIfAbsent(joined.substring(0, 4), () => [])
            .add((key, joined, KnownShop(type, name)));
      }
  return byStart;
}();

/// Banks cut names off, add numbers, run words together and leave out letters:
/// "MAKEMYTR9875011" is MakeMyTrip and "HENNESNMAURITZ" is H&M. Only if a single
/// brand comes close.
KnownShop? _findSimilarBrand(String payee) {
  List<String> words =
      lettersOf(payee.trim().split(RegExp(r"(?<=[A-Za-z])\d")).first)
          .split(" ");
  String start = words.join();
  if (start.length < 6) return null;
  // What follows the name may be a city or "Pvt Ltd"
  List<String> starts = [
    for (int count = 1; count <= words.length; count++) words.take(count).join()
  ];

  KnownShop? cutOff;
  bool isCutOff = false, isAmbiguous = false;
  KnownShop? similar;
  int fewestMistakes = 99;
  for (var (key, joined, shop) in _brandKeys[start.substring(0, 4)] ??
      const <(String, String, KnownShop)>[]) {
    if (joined.length >= 7 &&
        (words.length == 1
            ? start.startsWith(joined)
            : starts.contains(joined))) return shop;
    if (joined.startsWith(start)) {
      if (cutOff != null && cutOff.name != shop.name) isAmbiguous = true;
      cutOff = shop;
      // "Reliance" could be anything, so it has to stop inside a word
      if (start.length >= joined.length * 0.7 &&
          (start.length == joined.length || !_endsAtWord(key, start.length)))
        isCutOff = true;
    }
    if (joined.length < 10) continue;
    int allowed = joined.length < 14 ? 1 : 2;
    for (String text in starts) {
      if (text.length < 9) continue;
      int mistakes = _mistakes(text, joined, allowed);
      if (mistakes > allowed || mistakes >= fewestMistakes) continue;
      similar = shop;
      fewestMistakes = mistakes;
    }
  }
  if (isCutOff && !isAmbiguous) return cutOff;
  return similar;
}

/// How many letters to add, leave out or change. Anything above [limit] only
/// means that it is more than that.
int _mistakes(String a, String b, int limit) {
  if ((a.length - b.length).abs() > limit) return limit + 1;
  List<int> row = List.generate(b.length + 1, (i) => i);
  for (int i = 1; i <= a.length; i++) {
    int diagonal = row[0];
    row[0] = i;
    int lowest = i;
    for (int j = 1; j <= b.length; j++) {
      int changed = diagonal + (a[i - 1] == b[j - 1] ? 0 : 1);
      diagonal = row[j];
      row[j] = min(changed, min(row[j], row[j - 1]) + 1);
      lowest = min(lowest, row[j]);
    }
    if (lowest > limit) return limit + 1;
  }
  return row.last;
}

/// Whether the first letters of the name, not counting spaces, are whole words
bool _endsAtWord(String name, int letters) {
  int count = 0;
  for (String word in name.split(" ")) {
    count += word.length;
    if (count >= letters) return count == letters;
  }
  return true;
}

/// The index in [categoryNames] that suits this type of shop, or null
int? findCategoryForShop(ShopType type, List<String> categoryNames) {
  for (String word in _categoryWords[type]!) {
    int index = categoryNames.indexWhere((name) =>
        // Longer words may be the start of a word: "grocer" fits "Groceries"
        RegExp(r"\b" + word + (word.length <= 4 ? r"s?\b" : ""),
                caseSensitive: false)
            .hasMatch(name));
    if (index != -1) return index;
  }
  return null;
}
