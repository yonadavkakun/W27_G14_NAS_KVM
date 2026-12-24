import 'package:flutter_test/flutter_test.dart';
import 'package:home_nas/core/firebase_service.dart';
import 'package:home_nas/features/home/home_screen.dart';
import 'package:material_ui/material_ui.dart';
import 'package:package_info_plus/package_info_plus.dart';

void main() {
  testWidgets('home header shows the installed version and build number', (tester) async {
    PackageInfo.setMockInitialValues(
      appName: 'Home NAS',
      packageName: 'home_nas',
      version: '1.0.12',
      buildNumber: '7',
      buildSignature: '',
    );
    await tester.pumpWidget(MaterialApp(
      home: HomeScreen(firebase: FirebaseService(), onOpen: (_) {}, onSettings: () {}),
    ));
    await tester.pumpAndSettle();
    expect(find.descendant(of: find.byType(AppBar), matching: find.text('version 01.00.12.07')), findsOneWidget);
  });
}
