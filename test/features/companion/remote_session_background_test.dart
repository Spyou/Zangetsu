import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/features/companion/remote_session.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  /// Mocks the native companion bridge: a saved TV whose link is up until
  /// `pause` and back after `resume`; [playing] is the TV's reported state.
  List<String> mockBridge({bool playing = false}) {
    final calls = <String>[];
    var linkUp = true;
    messenger.setMockMethodCallHandler(RemoteSession.channel, (call) async {
      calls.add(call.method);
      switch (call.method) {
        case 'connectionState':
          return {'connected': linkUp, 'companion': linkUp, 'saved': true};
        case 'command':
          return jsonEncode({'active': playing, 'playing': playing});
        case 'pause':
          linkUp = false;
        case 'resume':
          linkUp = true;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(RemoteSession.channel, null),
    );
    return calls;
  }

  testWidgets(
    'the remote pauses after five minutes in the background and wakes on return',
    (tester) async {
      final calls = mockBridge();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final remote = RemoteSession();
      await remote.start();

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump(const Duration(minutes: 4));
      expect(calls, isNot(contains('pause')));

      await tester.pump(const Duration(minutes: 1, seconds: 1));
      expect(calls, contains('pause'));
      expect(remote.connected, isFalse);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(calls, contains('resume'));
      expect(remote.connected, isTrue);
      remote.dispose();
    },
  );

  testWidgets('the remote stays awake while the TV is playing', (tester) async {
    final calls = mockBridge(playing: true);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final remote = RemoteSession();
    await remote.start();

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump(const Duration(minutes: 6));
    expect(calls, isNot(contains('pause')));

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    remote.dispose();
  });
}
