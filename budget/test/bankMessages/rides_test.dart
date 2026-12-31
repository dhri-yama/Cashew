import 'package:budget/database/tables.dart';
import 'package:budget/struct/bankMessages/bankMessageParser.dart';
import 'package:budget/struct/bankMessages/bankMessageService.dart';
import 'package:budget/struct/bankMessages/categoryPredictor.dart' show Place;
import 'package:budget/struct/bankMessages/rideParser.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/settings.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

final DateTime now = DateTime.now();
DateTime ago(num minutes) =>
    now.subtract(Duration(seconds: (minutes * 60).round()));
const Place home = Place(12.97160, 77.59460);
const Place besideHome = Place(12.97250, 77.59460); // 100 m
const Place far = Place(12.93520, 77.62450); // 5 km

BankMessage ride(String body, num minutesAgo,
        {String sender = "VM-UBERIN-S"}) =>
    BankMessage(sender: sender, body: body, date: ago(minutesAgo));

RideStage? shown(String body, {bool ongoing = false}) => parseRideNotification(
      app: "com.ubercab",
      body: body,
      isOngoing: ongoing,
      isGone: false,
      first: now,
      last: now,
    )?.stage;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test("what cab apps write", () {
    // In the style of such notifications, I haven't seen the real ones
    for (var (body, stage) in [
      (
        "Driver arriving\nRamesh, White Swift KA 01 AB 1234, 4 min away",
        RideStage.booked
      ),
      ("Share PIN •••• to start your trip", RideStage.booked),
      ("Your captain has accepted the ride", RideStage.booked),
      ("Heading to your destination", RideStage.started),
      ("Your trip has started", RideStage.started),
      ("Your trip has ended. Please pay ₹243 to the driver", RideStage.ended),
      ("How was your trip with Ramesh?", RideStage.ended),
      ("Your trip was cancelled", RideStage.cancelled),
      ("No drivers available", RideStage.cancelled),
      ("Get 50% off your next 3 trips", null),
      ("Need a ride? Book now", null),
      ("Finding your driver", null),
      ("4821 is your Uber verification code", null),
    ]) expect(shown(body), stage, reason: body);
    expect(shown("", ongoing: true), RideStage.booked);
    expect(
        parseRideMessage(ride("Your trip has ended. Total fare Rs. 243.50", 0))!
            .fare,
        243.5);
    expect(
        parseRideMessage(
            ride("Your trip has ended.", 0, sender: "+919876543210")),
        isNull);
  });

  test("which ride a payment can be for", () {
    RideNotice notice(RideStage stage, num from, num to) => RideNotice(
        service: "Uber", stage: stage, first: ago(from), last: ago(to));
    Ride? find(List<RideNotice> notices) => findRide(notices, now);
    expect(find([]), isNull);
    expect(find([notice(RideStage.booked, 30, 25)])!.isCertain, true);
    expect(find([notice(RideStage.booked, 3, 1)])!.isCertain, false);
    expect(find([notice(RideStage.ended, 3, 1)])!.isCertain, true);
    expect(
        find([notice(RideStage.ended, 50, 50), notice(RideStage.ended, 5, 5)]),
        isNull);
    expect(
        find([
          notice(RideStage.booked, 30, 25),
          notice(RideStage.cancelled, 20, 20)
        ]),
        isNull);
    expect(find([notice(RideStage.booked, 400, 390)]), isNull);
  });

  test("whether the user just arrived", () {
    PastLocation at(Place place, num minutes, [double accuracy = 50]) =>
        (place: place, accuracy: accuracy, time: ago(minutes));
    DateTime? trip(List<PastLocation> locations) =>
        findTrip(locations, home, now);
    expect(trip([at(far, 25)]), ago(25));
    expect(trip([at(far, 25), at(besideHome, 5)]), ago(25));
    expect(trip([at(far, 60), at(besideHome, 40)]), isNull);
    expect(trip([at(far, 200)]), isNull);
    expect(trip([at(besideHome, 25, 500)]), isNull);
    expect(trip([]), isNull);
  });

  group("payments", () {
    List<List<Object>> locations = [];
    Place? here = home;
    int reference = 500000000000;

    setUp(() async {
      locations = [];
      here = home;
      SharedPreferences.setMockInitialValues({});
      sharedPreferences = await SharedPreferences.getInstance();
      appStateSettings = {
        "sharedBudgets": false,
        "selectedWalletPk": "0",
        "bankMessagesLocation": true
      };
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        ..setMockMethodCallHandler(
            MethodChannel("com.budget.tracker_app/bankMessages"),
            (call) async => switch (call.method) {
                  "findPlace" => here == null
                      ? null
                      : {
                          "latitude": here!.latitude,
                          "longitude": here!.longitude
                        },
                  "recentLocations" => locations,
                  "rideNotifications" => [],
                  _ => null,
                });
      database = FinanceDatabase(NativeDatabase.memory());
      await database.into(database.wallets).insert(WalletsCompanion.insert(
          walletPk: Value("0"),
          name: "Main",
          currency: Value("inr"),
          order: 0));
      for (var (pk, name) in [("1", "Dining"), ("2", "Transit"), ("3", "Tea")])
        await database.into(database.categories).insert(
            CategoriesCompanion.insert(
                categoryPk: Value(pk), name: name, order: int.parse(pk)));
    });
    tearDown(() => database.close());

    void cameFrom(Place place, num minutes) => locations.add([
          place.latitude,
          place.longitude,
          40.0,
          ago(minutes).millisecondsSinceEpoch
        ]);
    Future<AddedBankTransaction> pay(
            String payee, double amount, num minutesAgo) async =>
        (await addFromBankMessages([
          BankMessage(
            sender: "VM-HDFCBK-S",
            body:
                "Sent Rs.${amount.toStringAsFixed(2)}\nFrom HDFC Bank A/C *1234\n"
                "To $payee\nOn 24/12/26\nRef ${reference++}",
            date: ago(minutesAgo),
          )
        ]))
            .single;

    test("someone new after moving is a driver", () async {
      cameFrom(far, 25);
      AddedBankTransaction added = await pay("SURESH KUMAR", 243, 1);
      expect(added.category.name, "Transit");
      expect(added.transaction.name, "Cab ride");
      expect(describeAdded(added).title, "₹243 added as Cab ride (Transit)");
      // Dinner at the same spot isn't a second driver
      expect((await pay("MAHESH GOWDA", 180, 0.5)).prediction, isNull);
    });

    test("the driver isn't remembered", () async {
      cameFrom(far, 25);
      await pay("SURESH KUMAR", 243, 1);
      locations.clear();
      expect((await pay("SURESH KUMAR", 243, 0)).prediction, isNull);
    });

    test("nothing is guessed without moving, or for shops", () async {
      expect((await pay("SURESH KUMAR", 243, 1)).prediction, isNull);
      cameFrom(far, 25);
      expect((await pay("SWIGGY", 243, 1)).category.name, "Dining");
      // Too little for a fare
      expect((await pay("RAMESH", 10, 1)).category.name, isNot("Transit"));
    });

    test("without location, a ride message is enough", () async {
      here = null;
      await addFromBankMessages(
          [ride("Your Uber driver is arriving in 4 min", 40)]);
      expect((await pay("SURESH KUMAR", 243, 2)).transaction.name, "Uber ride");
      expect((await pay("MAHESH GOWDA", 180, 1)).prediction, isNull);
    });

    test("a corrected label is remembered", () async {
      cameFrom(far, 25);
      AddedBankTransaction added = await pay("SURESH KUMAR", 60, 1);
      await handleNotificationAction(
          added.transaction.transactionPk, "category:3", null);
      expect((await pay("SURESH KUMAR", 60, 0)).category.name, "Tea");
    });
  });
}
