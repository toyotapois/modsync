import 'package:flutter_test/flutter_test.dart';
import 'package:modsync/utils/optional_mods_helper.dart';

void main() {
  group('optional / client-side mod hints', () {
    test('matches known client-side mods case-insensitively', () {
      for (final name in <String>[
        'AppleSkin-1.20.1-forge-2.5.1.jar',
        'jei-1.20.1-forge-15.2.0.27.jar',
        'Jade-1.20.1-Forge-11.6.1.jar',
        'waila-1.5.10.jar',
        'Hwyla-1.8.26.jar',
        'MouseTweaks-2.25.jar',
        'FullBright-1.0.jar',
        'OptiFine_1.20.1_HD_U_I6.jar',
        'iris-1.6.5.jar',
        'sodium-fabric-0.5.3.jar',
        'Rubidium-0.6.5.jar',
        'embeddium-0.3.1.jar',
        'EntityCulling-1.6.4.jar',
        'ferritecore-6.0.0.jar',
        'journeymap-1.20.1-5.9.18.jar',
        'XaeroMinimap_23.9.5.jar',
      ]) {
        expect(isKnownOptionalMod(name), isTrue, reason: name);
      }
    });

    test('ignores unrelated gameplay mods', () {
      for (final name in <String>[
        'create-1.20.1-0.5.1.jar',
        'farmersdelight-1.20.1-1.2.4.jar',
        'terrablender-forge-1.20.1-2.0.0.169.jar',
        'biomesoplenty-1.20.1-18.0.0.592.jar',
        'my-random-mod.jar',
        '',
      ]) {
        expect(isKnownOptionalMod(name), isFalse, reason: name);
      }
    });

    test('filters names preserving order', () {
      const names = <String>[
        'create.jar',
        'jei.jar',
        'alpha.jar',
        'Sodium.jar',
      ];
      expect(optionalClientMods(names), <String>['jei.jar', 'Sodium.jar']);
      expect(hasOptionalClientMod(names), isTrue);
      expect(hasOptionalClientMod(const <String>['create.jar']), isFalse);
    });
  });
}
