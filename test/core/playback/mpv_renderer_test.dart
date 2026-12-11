import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/playback/mpv_renderer.dart';

String pick({
  String choice = 'auto',
  String shader = 'off',
  bool android = true,
  bool weak = false,
}) => pickMpvRenderer(
  choice: choice,
  shaderStyle: shader,
  isAndroid: android,
  weakDevice: weak,
);

void main() {
  test('auto: weak phones draw with gpu, others with gpu-next', () {
    expect(pick(weak: true), 'gpu');
    expect(pick(weak: false), 'gpu-next');
  });

  test('an explicit choice wins over the device', () {
    expect(pick(choice: 'gpu-next', weak: true), 'gpu-next');
    expect(pick(choice: 'gpu', weak: false), 'gpu');
  });

  test('Anime4K keeps gpu-next on auto, even on a weak phone', () {
    expect(pick(shader: 'a', weak: true), 'gpu-next');
  });

  test('other platforms never leave gpu-next', () {
    expect(pick(android: false, weak: true, choice: 'gpu'), 'gpu-next');
  });

  test(
    'weak device: low-RAM flag, ~4 GB or less, or a MediaTek Helio chip',
    () {
      expect(
        isWeakForGpuNext(lowRamFlag: true, ramMb: 8000, hardware: 'x'),
        true,
      );
      expect(
        isWeakForGpuNext(lowRamFlag: false, ramMb: 3800, hardware: 'x'),
        true,
      );
      expect(
        isWeakForGpuNext(lowRamFlag: false, ramMb: 6000, hardware: 'mt6769z'),
        true,
      );
      expect(
        isWeakForGpuNext(lowRamFlag: false, ramMb: 8000, hardware: 'qcom'),
        false,
      );
      expect(
        isWeakForGpuNext(lowRamFlag: false, ramMb: 0, hardware: ''),
        false,
      );
    },
  );
}
