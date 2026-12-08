import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/provider/js_engine.dart';

/// How many QuickJS engines a device gets. A low-end phone must never be worse
/// off than it was with one engine, so the weak cases all land on 1.
///
/// RAM is the kernel's MemTotal in kB, which reads lower than the box says:
/// a "3 GB" phone shows about 2.8 GB, a "4 GB" one about 3.7 GB.
void main() {
  int size({int? ramKb = 8000000, int cores = 8, bool tv = false}) =>
      jsPoolSizeFor(memTotalKb: ramKb, cores: cores, isTv: tv);

  test('a 2 GB phone gets one engine', () => expect(size(ramKb: 1900000), 1));
  test('a 3 GB phone gets one engine', () => expect(size(ramKb: 2800000), 1));
  test('a 4 GB phone gets two', () => expect(size(ramKb: 3700000), 2));
  test('a 6 GB phone gets three', () => expect(size(ramKb: 5600000), 3));
  test('an 8 GB phone gets three', () => expect(size(), 3));

  test('plenty of RAM but only 4 cores caps at two', () {
    expect(size(cores: 4), 2);
    expect(size(cores: 5), 2);
  });
  test('fewer than 4 cores gets one, whatever the RAM', () {
    expect(size(cores: 2), 1);
    expect(size(cores: 3), 1);
  });
  test('a TV never gets more than two', () => expect(size(tv: true), 2));
  test(
    'a weak TV still gets one',
    () => expect(size(ramKb: 1800000, tv: true), 1),
  );

  test('unreadable RAM falls to the middle, not the top', () {
    expect(size(ramKb: null), 2);
    expect(size(ramKb: null, cores: 3), 1);
  });
}
