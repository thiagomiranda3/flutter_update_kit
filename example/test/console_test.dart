// The example must be usable without credentials, a store or an installer.
import 'package:flutter_test/flutter_test.dart';
import 'package:update_kit_example/main.dart';

void main() {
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
