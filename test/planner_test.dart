// Classification is conservative about dependencies shared with the host.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_update_kit/pack.dart';

void main() {
  test('service contracts preserve argument names and require every registered function', () async {
    const source =
        'int price(int amount) => amount * 2; bool allowed(int x) => x < 3;';
    const names = {'price', 'allowed'};
    final generated = generateServiceBinding(source, 'Pricing', names);
    expect(
      generated,
      generateServiceBinding(source, 'Pricing', {'allowed', 'price'}),
    );
    expect(generated, contains("invokeFunction<int>"));
    expect(generated, contains("required bool Function(int) allowed"));
    for (final invalid in [
      {'missing'},
      {'toString'},
      <String>{},
    ]) {
      expect(
        () => generateServiceBinding(source, 'Pricing', invalid),
        throwsFormatException,
      );
    }
    final root = await Directory.systemTemp.createTemp();
    addTearDown(() => root.delete(recursive: true));
    final base = await root.createTemp('base');
    final next = await root.createTemp('next');
    await File('${base.path}/price.dart').writeAsString(source);
    final code = File('${next.path}/price.dart');
    Future<Plan> build() =>
        plan(base, next, entry: 'price.dart', serviceFunctions: names);
    await code.writeAsString(source.replaceFirst('* 2', '* 4'));
    expect((await build()).delivery, Delivery.logic);
    await code.writeAsString(source.replaceAll('amount', 'subtotal'));
    expect((await build()).delivery, Delivery.native);
    await code.writeAsString("${source.split(';').first};");
    expect((await build()).delivery, Delivery.native);
  });

  test('planner follows relative imports, validates signatures and restores assets', () async {
    final root = await Directory.systemTemp.createTemp();
    addTearDown(() => root.delete(recursive: true));
    final base = await root.createTemp();
    final next = await root.createTemp();
    for (final d in [base, next]) {
      await File('${d.path}/view.dart')
          .writeAsString("import 'rule.dart'; int main(int x) => apply(x);");
      await File('${d.path}/rule.dart')
          .writeAsString("int apply(int x) => x+${d == base ? 1 : 2};");
    }
    final ready = await plan(base, next, entry: 'view.dart');
    expect(ready.delivery, Delivery.logic, reason: ready.reason);
    expect(ready.changes, ['rule.dart']);
    expect(
      await (await pack(ready, next, await root.createTemp()))!.length(),
      greaterThan(0),
    );
    final main = File('${next.path}/view.dart');
    await main.writeAsString("import 'rule.dart'; int main() => apply(3);");
    expect(
      (await plan(base, next, entry: 'view.dart')).reason,
      'Entrypoint contract changed',
    );
    await main.writeAsString("import 'dart:io'; int main(int x) => x;");
    expect(
      (await plan(base, next, entry: 'view.dart')).delivery,
      Delivery.native,
    );
    final reset = await plan(
      base,
      base,
      restoreAssets: true,
      assets: {'assets/text.arb'},
    );
    expect(
      await (await pack(reset, base, await root.createTemp()))!.readAsString(),
      '{}',
    );
  });
}
