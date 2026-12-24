import 'package:regen_examples/regen_examples.dart';

part 'a.g.dart';

class NoJson {}

@JsonCodable()
@Data()
class A {
  final int n;
  final NoJson bad;
  A(this.n, this.bad);
}
