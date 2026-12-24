import 'package:regen_examples/regen_examples.dart';

part 'models.g.dart';

@JsonCodable(fieldRename: 'snake')
@Data()
class User {
  final String firstName;
  final int age;
  final Map<String, int>? counters;
  User({required this.firstName, required this.age, this.counters});
}
