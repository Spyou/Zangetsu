import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/network/network_status.dart';

void main() {
  setUp(() {
    NetworkStatus.online.value = null;
    NetworkStatus.confirmDelay = Duration.zero;
  });

  test('first probe sets the state', () async {
    NetworkStatus.probe = () async => false;
    await NetworkStatus.refresh();
    expect(NetworkStatus.online.value, false);
  });

  test('a one-off failure after online is not believed', () async {
    NetworkStatus.online.value = true;
    final answers = [false, true];
    NetworkStatus.probe = () async => answers.removeAt(0);
    await NetworkStatus.refresh();
    expect(NetworkStatus.online.value, true);
  });

  test('a confirmed failure after online goes offline', () async {
    NetworkStatus.online.value = true;
    NetworkStatus.probe = () async => false;
    await NetworkStatus.refresh();
    expect(NetworkStatus.online.value, false);
  });

  test('a refresh asked mid-check runs once more', () async {
    var calls = 0;
    NetworkStatus.probe = () async {
      calls++;
      if (calls == 1) unawaited(NetworkStatus.refresh());
      await Future<void>.delayed(Duration.zero);
      return true;
    };
    await NetworkStatus.refresh();
    expect(calls, 2);
  });
}
