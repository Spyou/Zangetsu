import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/features/home/library_filter.dart';

void main() {
  test('Watching leads by default; other tabs keep their place after', () {
    final tabs = ['all', 'status:completed', 'status:watching', 'cat:x'];
    expect(orderLibraryTabs(tabs, (t) => t), [
      'status:watching',
      'all',
      'status:completed',
      'cat:x',
    ]);
  });
}
