import 'package:budget/colors.dart';
import 'package:budget/pages/aboutPage.dart';
import 'package:budget/struct/defaultPreferences.dart';
import 'package:budget/struct/settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets("removing all data asks twice and offers an export",
      (tester) async {
    tester.view.physicalSize = Size(360, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    appStateSettings = await getDefaultPreferences();
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(extensions: [
        getAppColors(
          brightness: Brightness.light,
          themeData: ThemeData(),
          accentColor: Colors.blue,
        )
      ]),
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () => deleteAllDataFlow(context),
          child: Text("open"),
        ),
      ),
    ));
    await tester.tap(find.text("open"));
    await tester.pumpAndSettle();
    expect(find.text("Export first"), findsOneWidget);
    await tester.tap(find.text("erase"));
    await tester.pumpAndSettle();
    expect(find.text("erase-everything-warning"), findsOneWidget);
    expect(find.text("Export first"), findsNothing);
    await tester.tap(find.text("cancel"));
    await tester.pumpAndSettle();
    expect(find.text("open").hitTestable(), findsOneWidget);
  });
}
