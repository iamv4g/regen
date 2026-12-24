import 'dart:convert';

import 'package:flutter/widgets.dart';

import 'models.dart';

String describe() {
  final user = User.fromJson({'first_name': 'An', 'age': 30});
  final older = user.copyWith(age: user.age + 1);
  return '${jsonEncode(user.toJson())} $older';
}

void main() {
  debugPrint('RELOAD ${describe()}');
  runApp(const App());
}

class App extends StatelessWidget {
  const App({super.key});

  @override
  Widget build(BuildContext context) {
    // Runs again on every hot reload.
    debugPrint('RELOAD build ${describe()}');
    return Text(describe(), textDirection: TextDirection.ltr);
  }
}
