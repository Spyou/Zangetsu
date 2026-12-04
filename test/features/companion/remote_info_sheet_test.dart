import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/features/companion/remote_info_sheet.dart';

void main() {
  test('reads the Info rows the TV sends, in order', () {
    final rows = remoteInfoRows({
      'info': [
        {'label': 'Source', 'value': 'Anikoto'},
        {'label': 'Server', 'value': 'HD1'},
        {'label': 'Broken'},
        {'label': 'Audio', 'value': 'Sub'},
      ],
    });
    expect(rows.map((r) => '${r.label}=${r.value}'), [
      'Source=Anikoto',
      'Server=HD1',
      'Audio=Sub',
    ]);
  });

  test('no Info rows from a TV that sends none', () {
    expect(remoteInfoRows({}), isEmpty);
    expect(remoteInfoRows({'info': 'nope'}), isEmpty);
  });
}
