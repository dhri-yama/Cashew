import 'package:budget/struct/bankMessages/bankMessageParser.dart';
import 'package:budget/struct/bankMessages/categoryPredictor.dart' show Place;

// Recognises cab rides in the messages and notifications of cab apps, because
// the driver is often paid directly. Pure Dart, so it can be unit tested.

enum RideStage {
  /// A driver was found, or the app only shows that something is going on
  booked,
  started,
  ended,
  cancelled,
}

class RideNotice {
  const RideNotice({
    required this.service,
    required this.stage,
    required this.first,
    required this.last,
    this.fare,
    this.isGone = false,
  });
  final String service;
  final RideStage stage;

  /// From when until when it was shown
  final DateTime first;
  final DateTime last;
  final double? fare;

  /// The app took its notification away, so whatever it was is over
  final bool isGone;

  Map<String, dynamic> toJson() => {
        "service": service,
        "stage": stage.name,
        "first": first.millisecondsSinceEpoch,
        "last": last.millisecondsSinceEpoch,
        "fare": fare,
      };

  static RideNotice fromJson(Map<String, dynamic> json) => RideNotice(
        service: json["service"],
        stage: RideStage.values.byName(json["stage"]),
        first: DateTime.fromMillisecondsSinceEpoch(json["first"]),
        last: DateTime.fromMillisecondsSinceEpoch(json["last"]),
        fare: json["fare"],
      );
}

const Map<String, String> _apps = {
  "com.ubercab": "Uber",
  "com.olacabs.customer": "Ola",
  "com.rapido.passenger": "Rapido",
  "in.juspay.nammayatri": "Namma Yatri",
  "in.juspay.jatrisaathi": "Yatri Sathi",
  "sinet.startup.inDriver": "inDrive",
  "com.blusmart.rider": "BluSmart",
};

final List<(RegExp, String)> _senders = [
  (RegExp(r"^UBER(?!EA)"), "Uber"),
  (RegExp(r"^OLAC"), "Ola"),
  (RegExp(r"^RAPIDO"), "Rapido"),
  (RegExp(r"^N(?:A)?M(?:MA)?YT|^NYATRI"), "Namma Yatri"),
  (RegExp(r"^MERU"), "Meru"),
  (RegExp(r"^INDRIV"), "inDrive"),
  (RegExp(r"^BLUSM"), "BluSmart"),
];

/// The cab app a notification came from
String? rideAppOf(BankMessage message) => message.sender.startsWith("app:")
    ? _apps[message.sender.substring("app:".length)]
    : null;

final RegExp _advertising = RegExp(
  r"\d\s?% ?(?:off|cashback|discount)|\b(?:flat|upto|up to|get|save|win|extra)\s+(?:rs\.?|inr|₹|\d)"
  r"|\b(?:offers?|coupons?|promo|voucher|discount|deal|refer|subscribe|pass|book (?:now|a|an|your)|need a ride|log ?in|sign ?in|verification code)\b",
  caseSensitive: false,
);
final RegExp _cancelled = RegExp(
  r"\bcancel(?:l?ed|lation)\b|\bno (?:drivers?|captains?|cabs?|rides?|autos?)\b|\b(?:un|not )available\b|\bcould ?n[o']t find\b",
  caseSensitive: false,
);
final RegExp _searching = RegExp(
  r"\b(?:finding|searching|looking for|connecting|requesting)\b",
  caseSensitive: false,
);
const String _ride = r"(?:trip|ride|journey)";
const String _driver =
    r"(?:driver|captain|rider partner|cab|auto|bike|taxi|car|ride)";
final RegExp _ended = RegExp(
  "\\b$_ride\\b[^.\\n]{0,30}\\b(?:ended|completed?|finished|is over)\\b"
  "|\\b(?:completed|finished) (?:your|the) $_ride\\b"
  r"|\byou(?:'ve|’ve| have) (?:arrived|reached)\b"
  r"|\bthank(?:s| you) for (?:riding|travell?ing|choosing)\b"
  "|\\b(?:receipt|invoice)\\b|\\b(?:rate|how was) (?:your|the) (?:$_ride|$_driver)\\b"
  "|\\b(?:pay|paid|collect)\\b[^.\\n]{0,40}\\b(?:driver|captain|cash|upi)\\b"
  "|\\byour $_ride\\b[^.\\n]{0,60}\\bcost\\b|\\b(?:total|final) fare\\b",
  caseSensitive: false,
);
final RegExp _started = RegExp(
  "\\b$_ride\\b (?:has |is |have )?(?:now )?(?:started|begun|in progress|ongoing)\\b"
  "|\\bon (?:your|the|a) $_ride\\b|\\benjoy (?:your|the) $_ride\\b"
  r"|\b(?:heading|on (?:the|your) way|arriving|reach(?:ing)?|drop(?:-?off)?)\b[^.\n]{0,30}\b(?:destination|drop(?:-?off)?)\b",
  caseSensitive: false,
);
final RegExp _booked = RegExp(
  "\\b$_driver\\b[^\\n]{0,60}\\b(?:arriv\\w*|on (?:the|its|his|her|their) way|assigned|confirmed|accepted|booked|waiting|here|reached|away|min(?:ute)?s?)\\b"
  "|\\b(?:arriving|pick-?up|meet)\\b[^\\n]{0,40}\\b(?:$_driver|min(?:ute)?s?)\\b"
  "|\\b(?:start|begin) (?:your |the )?$_ride\\b"
  "|\\b(?:pin|otp|code)\\b[^\\n]{0,40}\\b$_driver\\b|\\b$_ride (?:otp|pin)\\b",
  caseSensitive: false,
);

RideStage? _stageOf(String body, {bool isOngoing = false}) {
  if (_advertising.hasMatch(body)) return null;
  if (_cancelled.hasMatch(body)) return RideStage.cancelled;
  if (_ended.hasMatch(body)) return RideStage.ended;
  if (_started.hasMatch(body)) return RideStage.started;
  if (_searching.hasMatch(body)) return null;
  // Apps only keep a notification up while something is going on
  return _booked.hasMatch(body) || isOngoing ? RideStage.booked : null;
}

double? _fareIn(String body) {
  List<RegExpMatch> amounts = RegExp(
          r"(?:Rs\.?|INR|₹)\s*[:.]?\s*(\d[\d,]*(?:\.\d{1,2})?)",
          caseSensitive: false)
      .allMatches(body)
      .where((match) => !RegExp(
              r"\b(?:saved?|earned|balance|fee|tip)\b[^.\n]{0,15}$",
              caseSensitive: false)
          .hasMatch(body.substring(0, match.start)))
      .toList();
  if (amounts.length != 1) return null;
  return double.tryParse(amounts.single.group(1)!.replaceAll(",", ""));
}

/// Null if this SMS isn't about a ride
RideNotice? parseRideMessage(BankMessage message) {
  String? header = senderHeader(message.sender);
  if (header == null) return null;
  String? service =
      _senders.where((sender) => sender.$1.hasMatch(header)).firstOrNull?.$2;
  RideStage? stage = service == null ? null : _stageOf(message.body);
  if (stage == null) return null;
  return RideNotice(
    service: service!,
    stage: stage,
    first: message.date,
    last: message.date,
    fare: _fareIn(message.body),
  );
}

/// Null if this notification isn't about a ride
RideNotice? parseRideNotification({
  required String app,
  required String body,
  required bool isOngoing,
  required bool isGone,
  required DateTime first,
  required DateTime last,
}) {
  String? service = _apps[app];
  RideStage? stage =
      service == null ? null : _stageOf(body, isOngoing: isOngoing);
  if (stage == null) return null;
  return RideNotice(
    service: service!,
    stage: stage,
    first: first,
    last: last,
    fare: _fareIn(body),
    isGone: isGone,
  );
}

class Ride {
  const Ride({
    required this.service,
    required this.start,
    required this.isCertain,
    this.fare,
  });
  final String service;

  /// When it was first heard of
  final DateTime start;
  final double? fare;

  /// False if a payment now could just as well be for something bought while
  /// waiting for the driver
  final bool isCertain;
}

/// How long before a ride is over, if nothing says so
const Duration _longestSilence = Duration(hours: 3);
const Duration _timeToPay = Duration(minutes: 30);
const Duration _usualWait = Duration(minutes: 8);

/// The ride whose driver could be paid at [time]
Ride? findRide(List<RideNotice> notices, DateTime time) {
  // The app and the bank may write in either order
  DateTime until = time.add(Duration(minutes: 2));
  List<RideNotice> past = notices
      .where((notice) => !notice.first.isAfter(until))
      .toList()
    ..sort((a, b) => a.last.compareTo(b.last));
  if (past.isEmpty) return null;
  RideNotice latest = past.last;
  if (latest.stage == RideStage.cancelled) return null;

  // Back to where this ride began
  List<RideNotice> ride = [latest];
  for (RideNotice notice in past.reversed.skip(1)) {
    if (notice.service != latest.service) continue;
    if (notice.stage == RideStage.cancelled ||
        notice.stage == RideStage.ended && latest.stage != RideStage.ended ||
        notice.stage == RideStage.ended && ride.last.stage != RideStage.ended ||
        ride.last.first.difference(notice.last) > _longestSilence) break;
    ride.add(notice);
  }

  bool isOver = latest.stage == RideStage.ended || latest.isGone;
  // The first word of it being over counts, receipts and reminders follow
  DateTime last = latest.last;
  if (latest.stage == RideStage.ended)
    last = ride.where((notice) => notice.stage == RideStage.ended).last.first;
  if (time.difference(last) > (isOver ? _timeToPay : _longestSilence))
    return null;

  bool wasOnTheWay = ride.any((notice) =>
      notice.stage == RideStage.started || notice.stage == RideStage.ended);
  return Ride(
    service: latest.service,
    start: ride.last.first,
    fare: ride.map((notice) => notice.fare).nonNulls.firstOrNull,
    isCertain: wasOnTheWay || time.difference(ride.last.first) >= _usualWait,
  );
}

/// Drivers round up, and tolls come on top
bool canBeFare(double amount, double? fare) => fare == null
    ? amount >= 25 && amount <= 5000
    : amount >= fare * 0.75 && amount <= fare * 1.5 + 50;

// ---- Without any word from a cab app ----

typedef PastLocation = ({Place place, double accuracy, DateTime time});

const double _movedMeters = 1000;
const double _arrivedMeters = 300;
const Duration _tripWindow = Duration(minutes: 90);
const Duration _longestStay = Duration(minutes: 15);

/// Since when the user was on the way to [here], if they arrived just before
/// [time]. Null if they were here for a while, or if that isn't known.
DateTime? findTrip(List<PastLocation> locations, Place here, DateTime time) {
  List<PastLocation> past = locations
      .where((location) =>
          !location.time.isAfter(time) &&
          time.difference(location.time) <= _tripWindow)
      .toList()
    ..sort((a, b) => b.time.compareTo(a.time));
  // Where the network puts the phone can be off by hundreds of meters
  double distance(PastLocation location) =>
      location.place.metersTo(here) - location.accuracy;
  for (PastLocation location in past) {
    if (location.place.metersTo(here) - location.accuracy <= _arrivedMeters) {
      if (time.difference(location.time) > _longestStay) return null;
    } else if (distance(location) >= _movedMeters) {
      return location.time;
    }
  }
  return null;
}
