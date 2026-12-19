// Local screen demo. The parent State survives module replacement.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_update_kit/screens.dart';

void main() => runApp(const MaterialApp(home: Demo()));

class Demo extends StatefulWidget {
  const Demo({super.key});
  @override
  State<Demo> createState() => _DemoState();
}

class _DemoState extends State<Demo> {
  int swaps = 0;
  @override
  Widget build(BuildContext context) => ModuleScreen.parse(
    {
      'title': swaps.isEven ? 'Inbox' : 'Release notes',
      'items': [
        {'type': 'text', 'text': 'Screens changed: $swaps'},
        {'type': 'button', 'text': 'Swap screen', 'action': 'swap'},
      ],
    },
    {'swap': () => setState(() => swaps++)},
  );
}
