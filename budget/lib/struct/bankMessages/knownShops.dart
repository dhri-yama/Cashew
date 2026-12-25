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

// The first match wins, so more specific names go before general ones
const Map<String, KnownShop> _shops = {
  // Services of a brand that has another category
  "bistro": KnownShop(ShopType.dining, null),
  "zepto cafe": KnownShop(ShopType.dining, "Zepto Cafe"),
  "zeptocafe": KnownShop(ShopType.dining, "Zepto Cafe"),
  "zepto pharmacy": KnownShop(ShopType.health, "Zepto Pharmacy"),
  "amazon now": KnownShop(ShopType.groceries, "Amazon Now"),
  "amazon fresh": KnownShop(ShopType.groceries, "Amazon Fresh"),
  "amazonnow": KnownShop(ShopType.groceries, "Amazon Now"),
  "flipkart minutes": KnownShop(ShopType.groceries, "Flipkart Minutes"),
  "flipkartminutes": KnownShop(ShopType.groceries, "Flipkart Minutes"),
  "instamart": KnownShop(ShopType.groceries, "Swiggy Instamart"),
  "swiggy": KnownShop(ShopType.dining, "Swiggy"),
  "zomato": KnownShop(ShopType.dining, "Zomato"),
  "eatclub": KnownShop(ShopType.dining, "EatClub"),
  "dominos": KnownShop(ShopType.dining, "Domino's"),
  // The company that runs Domino's in India
  "jubilant food": KnownShop(ShopType.dining, "Domino's"),
  "mcdonald": KnownShop(ShopType.dining, "McDonald's"),
  "burger king": KnownShop(ShopType.dining, "Burger King"),
  "starbucks": KnownShop(ShopType.dining, "Starbucks"),
  "chaayos": KnownShop(ShopType.tea, "Chaayos"),
  "chai point": KnownShop(ShopType.tea, "Chai Point"),
  "blinkit": KnownShop(ShopType.groceries, "Blinkit"),
  "grofers": KnownShop(ShopType.groceries, "Blinkit"),
  "zepto": KnownShop(ShopType.groceries, "Zepto"),
  "bigbasket": KnownShop(ShopType.groceries, "BigBasket"),
  "big basket": KnownShop(ShopType.groceries, "BigBasket"),
  "blink commerce": KnownShop(ShopType.groceries, "Blinkit"),
  "bbnow": KnownShop(ShopType.groceries, "BigBasket"),
  "bb now": KnownShop(ShopType.groceries, "BigBasket"),
  "bbdaily": KnownShop(ShopType.groceries, "BigBasket"),
  "innovative retail concept": KnownShop(ShopType.groceries, "BigBasket"),
  "supermarket grocery suppl": KnownShop(ShopType.groceries, "BigBasket"),
  "kiranakart": KnownShop(ShopType.groceries, "Zepto"),
  "firstclub": KnownShop(ShopType.groceries, "FirstClub"),
  "first club": KnownShop(ShopType.groceries, "FirstClub"),
  "apna mart": KnownShop(ShopType.groceries, "Apna Mart"),
  "apnamart": KnownShop(ShopType.groceries, "Apna Mart"),
  "vishal mega mart": KnownShop(ShopType.groceries, "Vishal Mega Mart"),
  // The space keeps "delicious" out
  " licious": KnownShop(ShopType.groceries, "Licious"),
  "delightful gourmet": KnownShop(ShopType.groceries, "Licious"),
  "freshtohome": KnownShop(ShopType.groceries, "FreshToHome"),
  "fresh to home": KnownShop(ShopType.groceries, "FreshToHome"),
  "country delight": KnownShop(ShopType.groceries, "Country Delight"),
  "countrydelight": KnownShop(ShopType.groceries, "Country Delight"),
  "milkbasket": KnownShop(ShopType.groceries, "Milkbasket"),
  " swish": KnownShop(ShopType.dining, "Swish"),
  "magicpin": KnownShop(ShopType.dining, "magicpin"),
  "dmart": KnownShop(ShopType.groceries, "DMart"),
  "avenue supermarts": KnownShop(ShopType.groceries, "DMart"),
  "jiomart": KnownShop(ShopType.groceries, "JioMart"),
  "reliance fresh": KnownShop(ShopType.groceries, "Reliance Fresh"),
  "prime video": KnownShop(ShopType.entertainment, "Prime Video"),
  "amazon": KnownShop(ShopType.shopping, "Amazon"),
  "flipkart": KnownShop(ShopType.shopping, "Flipkart"),
  "myntra": KnownShop(ShopType.shopping, "Myntra"),
  "ajio": KnownShop(ShopType.shopping, "AJIO"),
  "meesho": KnownShop(ShopType.shopping, "Meesho"),
  "nykaa": KnownShop(ShopType.shopping, "Nykaa"),
  " slikk": KnownShop(ShopType.shopping, "Slikk"),
  "knot": KnownShop(ShopType.shopping, "KNOT"),
  "zilo": KnownShop(ShopType.shopping, "ZILO"),
  "firstcry": KnownShop(ShopType.shopping, "FirstCry"),
  "supertails": KnownShop(ShopType.shopping, "Supertails"),
  "decathlon": KnownShop(ShopType.shopping, "Decathlon"),
  "croma": KnownShop(ShopType.shopping, "Croma"),
  "uber": KnownShop(ShopType.transit, "Uber"),
  "olacabs": KnownShop(ShopType.transit, "Ola"),
  "ola cabs": KnownShop(ShopType.transit, "Ola"),
  "rapido": KnownShop(ShopType.transit, "Rapido"),
  "namma yatri": KnownShop(ShopType.transit, "Namma Yatri"),
  "metro rail": KnownShop(ShopType.transit, "Metro"),
  "fastag": KnownShop(ShopType.transit, "FASTag"),
  "petrol": KnownShop(ShopType.transit, null),
  "filling station": KnownShop(ShopType.transit, null),
  "fuel": KnownShop(ShopType.transit, null),
  "irctc": KnownShop(ShopType.travel, "IRCTC"),
  "makemytrip": KnownShop(ShopType.travel, "MakeMyTrip"),
  "goibibo": KnownShop(ShopType.travel, "Goibibo"),
  "redbus": KnownShop(ShopType.travel, "redBus"),
  "indigo": KnownShop(ShopType.travel, "IndiGo"),
  "airbnb": KnownShop(ShopType.travel, "Airbnb"),
  "bookmyshow": KnownShop(ShopType.entertainment, "BookMyShow"),
  "netflix": KnownShop(ShopType.entertainment, "Netflix"),
  "spotify": KnownShop(ShopType.entertainment, "Spotify"),
  "hotstar": KnownShop(ShopType.entertainment, "Hotstar"),
  "pvr": KnownShop(ShopType.entertainment, "PVR"),
  "airtel": KnownShop(ShopType.bills, "Airtel"),
  "jio": KnownShop(ShopType.bills, "Jio"),
  "vodafone": KnownShop(ShopType.bills, "Vi"),
  "bescom": KnownShop(ShopType.bills, "BESCOM"),
  "electricity": KnownShop(ShopType.bills, null),
  "broadband": KnownShop(ShopType.bills, null),
  "recharge": KnownShop(ShopType.bills, null),
  "apollo": KnownShop(ShopType.health, "Apollo"),
  // Digits are left out when matching: this is "Tata 1mg"
  "tata mg": KnownShop(ShopType.health, "Tata 1mg"),
  "onemg": KnownShop(ShopType.health, "Tata 1mg"),
  " plazza": KnownShop(ShopType.health, "Plazza"),
  "farmako": KnownShop(ShopType.health, "Farmako"),
  "pharmeasy": KnownShop(ShopType.health, "PharmEasy"),
  "medplus": KnownShop(ShopType.health, "MedPlus"),
  "pharmacy": KnownShop(ShopType.health, null),
  "medical": KnownShop(ShopType.health, null),
  "hospital": KnownShop(ShopType.health, null),
  "tea": KnownShop(ShopType.tea, null),
  "chai": KnownShop(ShopType.tea, null),
  "coffee": KnownShop(ShopType.tea, null),
  "cafe": KnownShop(ShopType.dining, null),
  "restaurant": KnownShop(ShopType.dining, null),
  "dhaba": KnownShop(ShopType.dining, null),
  "biryani": KnownShop(ShopType.dining, null),
  "bakery": KnownShop(ShopType.dining, null),
  "sweets": KnownShop(ShopType.dining, null),
  "foods": KnownShop(ShopType.dining, null),
  "kirana": KnownShop(ShopType.groceries, null),
  "supermarket": KnownShop(ShopType.groceries, null),
  "provision": KnownShop(ShopType.groceries, null),
};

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
  for (MapEntry<String, KnownShop> shop in _shops.entries) {
    // Short words only count on their own: "steam" is not tea
    bool found = shop.key.length <= 4
        ? name.contains(" ${shop.key} ")
        : name.contains(shop.key);
    if (found) return shop.value;
  }
  return null;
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
