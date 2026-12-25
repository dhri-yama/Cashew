import 'package:budget/struct/bankMessages/knownBrands.dart';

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
  ShopType.shopping: "duty free|dutyfree",
  ShopType.transit:
      "service station|toll plaza|tyre works|call taxi|car wash| parking"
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
  ShopType.bills: "power distribution co|piped natural gas|internet service"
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
};

/// The words of a name in lower case, without digits and punctuation
String lettersOf(String payee) => payee
    .toLowerCase()
    // For a UPI ID the part after @ is the payment app, not the shop
    .split("@")
    .first
    .replaceAll(RegExp(r"['’`]"), "")
    .replaceAll(RegExp(r"[^a-z]+"), " ")
    .trim();

KnownShop? findKnownShop(String payee) {
  String name = " ${lettersOf(payee)} ";
  for (var (key, shop) in _shops) {
    // Short words only count on their own: "steam" is not tea
    bool found = key.length <= 4 ? name.contains(" $key ") : name.contains(key);
    if (found) return shop;
  }
  return _findShortenedBrand(payee);
}

final List<(String, KnownShop)> _brandKeys = [
  for (var MapEntry(key: type, value: brands) in knownBrands.entries)
    for (var MapEntry(key: name, value: keys) in brands.entries)
      for (String key in keys.split("|")) (key.trim(), KnownShop(type, name)),
];

/// Banks cut names off and add numbers: "MAKEMYTR9875011" is MakeMyTrip. Only
/// if most of the name is there, it stops inside a word ("Reliance" could be
/// anything) and no other brand starts the same way.
KnownShop? _findShortenedBrand(String payee) {
  String start = lettersOf(payee.trim().split(RegExp(r"(?<=[A-Za-z])\d")).first)
      .replaceAll(" ", "");
  if (start.length < 6) return null;
  KnownShop? found;
  bool isClear = false;
  for (var (key, shop) in _brandKeys) {
    String joined = key.replaceAll(" ", "");
    if (!joined.startsWith(start)) continue;
    if (found != null && found.name != shop.name) return null;
    found = shop;
    if (start.length < joined.length * 0.7 ||
        (start.length < joined.length && _endsAtWord(key, start.length)))
      continue;
    isClear = true;
  }
  return isClear ? found : null;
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
