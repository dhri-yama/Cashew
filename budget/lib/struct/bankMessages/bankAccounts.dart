// Which bank and account a message is about, and how that fits the accounts in
// the app. Pure Dart, so it can be unit tested.

enum BankAccountType { account, creditCard, debitCard }

/// The user's own account or card that a message is about
class BankAccount {
  const BankAccount({required this.bank, required this.type, this.ending});

  /// "HDFC Bank", or the sender's header for a bank that isn't listed
  final String bank;
  final BankAccountType type;

  /// The last digits, as many as the bank shows
  final String? ending;

  bool get isCard => type == BankAccountType.creditCard;

  /// What the account is called in the app
  String get name => [
        bank,
        if (isCard && !bank.toLowerCase().endsWith("card")) "card",
        if (ending != null) ending,
      ].join(" ");
}

// The name, and what the bank's registered sender contains. In the order they
// are tried, because "SBICRD" also contains "SBI".
const List<(String, String)> _banks = [
  ("SBI Card", r"SBICRD|SBICARD"),
  ("OneCard", r"ONECRD|ONECARD"),
  ("Karnataka Bank", r"KTKB|KBLBNK"),
  ("Central Bank", r"CENTB|CBOI"),
  ("Airtel Payments Bank", r"AIRBNK|AIRBK"),
  ("India Post Bank", r"IPB"),
  ("Jio Payments Bank", r"JIOPB"),
  ("South Indian Bank", r"SIBBNK|SIBSMS|SIBLTD"),
  ("Indian Overseas Bank", r"IOB"),
  ("Indian Bank", r"INDBNK|INDBK"),
  ("IndusInd Bank", r"INDUS"),
  ("Bank of Maharashtra", r"MAHABK|MAHABNK|BOMAH"),
  ("Bank of Baroda", r"BOB|BARB"),
  ("Union Bank", r"UBOI|UNIONB|UNBNK"),
  ("Bank of India", r"BOI"),
  ("HDFC Bank", r"HDFC"),
  ("ICICI Bank", r"ICICI"),
  ("SBI", r"SBI"),
  ("Axis Bank", r"AXIS"),
  ("Kotak Bank", r"KOTAK"),
  ("IDFC First Bank", r"IDFC"),
  ("Punjab National Bank", r"PNB"),
  ("Canara Bank", r"CANBNK|CANBK|CANARA"),
  ("IDBI Bank", r"IDBI"),
  ("Federal Bank", r"FEDBNK|FEDFIB|FEDBK"),
  ("RBL Bank", r"RBL"),
  ("AU Bank", r"AUSFB|AUBANK|AUBNK"),
  ("Paytm Bank", r"PAYTM|PYTM"),
  ("Citibank", r"CITI"),
  ("American Express", r"AMEX"),
  ("HSBC", r"HSBC"),
  ("Standard Chartered", r"SCBL|STANC"),
  ("DBS Bank", r"DBS"),
  ("Jupiter", r"JUPITR|JTEDGE"),
  ("Slice", r"SLICE"),
  ("Equitas Bank", r"EQUTAS"),
  ("Ujjivan Bank", r"UJJIVN"),
  ("Saraswat Bank", r"SARASW"),
  ("Tamilnad Mercantile Bank", r"TMB"),
  ("Karur Vysya Bank", r"KVB"),
  ("City Union Bank", r"CUB"),
  ("Yes Bank", r"YESB"),
  ("Bandhan Bank", r"BANDHN|BDNBNK"),
  ("UCO Bank", r"UCOB"),
  ("DCB Bank", r"DCB"),
  ("CSB Bank", r"CSB"),
];

final List<(String, RegExp)> _bankHeaders = [
  for (var (name, header) in _banks) (name, RegExp(header)),
];

/// From the sender only: the text can also name the bank of whoever was paid
String bankFromHeader(String header) =>
    _bankHeaders.where((bank) => bank.$2.hasMatch(header)).firstOrNull?.$1 ??
    header;

String _words(String text) =>
    " ${text.toLowerCase().replaceAll(RegExp(r"[^a-z0-9]+"), " ").trim()} ";

/// "HDFC Bank" is also found in "My HDFC salary"
bool _mentions(String accountName, String bank) => _words(accountName)
    .contains(_words(bank.replaceFirst(RegExp(r" (?:Bank|Card)$"), "")));

bool _isCardName(String name) =>
    RegExp(r"\b(?:credit|card|cc)\b|onecard", caseSensitive: false)
        .hasMatch(name);

/// Banks show between three and six digits of the same number
bool sameEnding(String a, String b) => a.endsWith(b) || b.endsWith(a);

enum AccountFit { none, sameBank, sameNumber }

/// Whether an account in the app, going by its name, can be [account]
AccountFit fitOfName(String name, BankAccount account) {
  List<String> numbers = [
    for (RegExpMatch match in RegExp(r"\d{3,}").allMatches(name))
      match.group(0)!
  ];
  bool sameBank = _mentions(name, account.bank);
  if (numbers.isNotEmpty) {
    if (account.ending == null ||
        !numbers.any((number) => sameEnding(number, account.ending!)))
      return AccountFit.none;
    bool otherBank =
        !sameBank && _banks.any((bank) => _mentions(name, bank.$1));
    return otherBank ? AccountFit.none : AccountFit.sameNumber;
  }
  return sameBank && _isCardName(name) == account.isCard
      ? AccountFit.sameBank
      : AccountFit.none;
}
