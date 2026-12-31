part of 'bankMessageService.dart';

// Cab drivers are often paid directly, which looks like a payment to a stranger.
// A ride just before it tells what it was for. See rideParser.dart, and
// RideNotifications.kt for the notifications of cab apps. Often there are none,
// but then the phone was somewhere else just before. See Movement.kt.

const String _ridesKey = "bankMessagesRides";
const String _rideLine = "\nRide: ";

Future<void> _rememberRide(BankMessage message) async {
  RideNotice? notice = parseRideMessage(message);
  if (notice == null) return;
  List<RideNotice> known = _ridesFromMessages();
  // Read again from the inbox
  if (known.any((other) =>
      other.service == notice.service &&
      other.stage == notice.stage &&
      other.first.difference(notice.first).abs() < Duration(seconds: 30)))
    return;
  await sharedPreferences.setStringList(_ridesKey, [
    for (RideNotice notice in [notice, ...known].take(40))
      json.encode(notice.toJson())
  ]);
}

List<RideNotice> _ridesFromMessages() => [
      for (String notice in sharedPreferences.getStringList(_ridesKey) ?? [])
        RideNotice.fromJson(json.decode(notice))
    ];

Future<List<dynamic>> _rideNotifications() async {
  try {
    return await _channel.invokeMethod<List<dynamic>>("rideNotifications") ??
        [];
  } catch (e) {
    print("Could not read rides: " + e.toString());
    return [];
  }
}

RideNotice? _parseRideNotification(dynamic notice) => parseRideNotification(
      app: notice["app"],
      body: notice["body"],
      isOngoing: notice["ongoing"] == true,
      isGone: notice["removed"] == true,
      first: DateTime.fromMillisecondsSinceEpoch(notice["first"]),
      last: DateTime.fromMillisecondsSinceEpoch(notice["last"]),
    );

/// The ride whose driver this payment may have gone to. Only for someone the
/// app doesn't know.
Future<Ride?> _findRideFor({
  required double amount,
  required DateTime date,
  required BankAccount? account,
  String? exceptPk,
}) async {
  // Nobody pays a person with a card
  if (account != null && account.type != BankAccountType.account) return null;
  Ride? ride = findRide([
    ..._ridesFromMessages(),
    for (dynamic notice in await _rideNotifications())
      if (_parseRideNotification(notice) case RideNotice ride) ride,
  ], date);
  if (ride == null || !canBeFare(amount, ride.fare)) return null;

  // One ride is paid once, to the driver or in the cab app
  List<Transaction> since = await (database.select(database.transactions)
        ..where((t) =>
            t.income.equals(false) &
            t.note.like(_notePrefix + "%") &
            t.dateCreated.isBiggerOrEqualValue(ride.start) &
            t.dateCreated.isSmallerOrEqualValue(date)))
      .get();
  bool isPaid = since.any((transaction) =>
      transaction.transactionPk != exceptPk &&
      (_isForRide(transaction) || _shopNameOf(transaction) == ride.service));
  return isPaid ? null : ride;
}

Future<List<PastLocation>> _recentLocations() async {
  try {
    return [
      for (dynamic location
          in await _channel.invokeMethod<List<dynamic>>("recentLocations") ??
              [])
        (
          place: Place(location[0], location[1]),
          accuracy: location[2],
          time: DateTime.fromMillisecondsSinceEpoch(location[3]),
        )
    ];
  } catch (e) {
    print("Could not read locations: " + e.toString());
    return [];
  }
}

/// Whether the user arrived at [place] just before paying someone the app
/// doesn't know, and paid nobody for the trip yet
Future<bool> _isAfterTrip({
  required double amount,
  required DateTime date,
  required BankAccount? account,
  required Place? place,
}) async {
  if (place == null || !canBeFare(amount, null)) return false;
  if (account != null && account.type != BankAccountType.account) return false;
  Map<String, dynamic> places = await _loadPlaces();
  List<Transaction> payments = await (database.select(database.transactions)
        ..where((t) =>
            t.income.equals(false) &
            t.note.like(_notePrefix + "%") &
            t.dateCreated
                .isBiggerOrEqualValue(date.subtract(Duration(hours: 2))) &
            t.dateCreated.isSmallerOrEqualValue(date)))
      .get();
  DateTime? start = findTrip([
    ...await _recentLocations(),
    // Where something was paid is known as well
    for (Transaction payment in payments)
      if (_decodePlace(places[payment.transactionPk]) case Place paidAt)
        (place: paidAt, accuracy: 0, time: payment.dateCreated),
  ], place, date);
  return start != null &&
      !payments.any((payment) =>
          !payment.dateCreated.isBefore(start) &&
          (_isForRide(payment) ||
              findKnownShop(_payeeFromNote(payment.note) ?? "")?.type ==
                  ShopType.transit));
}

/// Still labelled because of a ride, and not something else by now
bool _isForRide(Transaction transaction) =>
    transaction.note.contains(_rideLine) && _hasAutomaticLabel(transaction);

/// Whether a ride that hasn't gone far enough to be sure, such as while waiting
/// for the driver, makes transport worth suggesting
Future<bool> _mayBeForRide(Transaction transaction) async {
  String? payee = payeeOf(transaction);
  if (transaction.income || payee == null || findKnownShop(payee) != null)
    return false;
  return await _findRideFor(
        amount: transaction.amount.abs(),
        date: transaction.dateCreated,
        account: null,
        exceptPk: transaction.transactionPk,
      ) !=
      null;
}
