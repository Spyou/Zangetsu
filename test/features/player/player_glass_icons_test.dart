import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/features/player/player_glass_icons.dart';

void main() {
  test('all seventeen official symbols parse inside their optical grid', () {
    expect(GlassSymbol.values, hasLength(17));
    for (final symbol in GlassSymbol.values) {
      final bounds = symbol.bounds;
      expect(bounds.isEmpty, isFalse, reason: symbol.name);
      expect(bounds.left, greaterThanOrEqualTo(-0.05), reason: symbol.name);
      expect(bounds.top, greaterThanOrEqualTo(-0.05), reason: symbol.name);
      expect(bounds.right, lessThanOrEqualTo(960.05), reason: symbol.name);
      expect(bounds.bottom, lessThanOrEqualTo(960.05), reason: symbol.name);
    }
  });

  test('Android and Flutter use the same unscaled Material Symbols paths', () {
    final pathData = RegExp(r'android:pathData="([^"]+)"');
    for (final symbol in GlassSymbol.values) {
      if (symbol == GlassSymbol.groups) continue;
      final name = switch (symbol) {
        GlassSymbol.rewind10 => 'rewind_10',
        GlassSymbol.forward10 => 'forward_10',
        _ => symbol.name,
      };
      final file = File(
        'android/app/src/main/res/drawable/phone_player_glass_$name.xml',
      );
      final xml = file.readAsStringSync();
      expect(pathData.allMatches(xml).single.group(1), symbol.svgPath);
      expect(xml, contains('android:viewportWidth="960"'));
      expect(xml, contains('android:viewportHeight="960"'));
      expect(xml, contains('android:translateY="960"'));
      expect(xml, contains('android:fillColor="#FFFFFFFF"'));
      expect(xml, isNot(contains(RegExp(r'android:scale[XY]'))));
    }
  });
}
