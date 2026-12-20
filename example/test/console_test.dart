// The example must be usable without credentials, a store or an installer.
import 'package:flutter_test/flutter_test.dart';
import 'package:update_kit_example/main.dart';

void main() {
  testWidgets('provider example keeps the page available after one approval', (
    tester,
  ) async {
    await tester.pumpWidget(const App(useProvider: true));
    await tester.pumpAndSettle();
    expect(find.text('Update'), findsOneWidget);
    await tester.tap(find.text('Update'));
    await tester.pumpAndSettle();
    expect(find.text('Ready to work'), findsOneWidget);
    expect(find.text('Update'), findsNothing);
  });
  testWidgets('local preview completes without a platform handoff', (
    tester,
  ) async {
    await tester.pumpWidget(const App());
    await tester.pumpAndSettle();
    expect(find.text('Update available'), findsOneWidget);
    await tester.tap(find.text('Simulate update'));
    await tester.pumpAndSettle();
    expect(find.text('Installed  1.1.0'), findsOneWidget);
    expect(find.text('Check again'), findsOneWidget);
  });
}
