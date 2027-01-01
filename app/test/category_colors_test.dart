import 'package:az_budget/ui/widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Pink / magenta: hue 290..350 with real saturation.
bool _pink(Color c) {
  final hsl = HSLColor.fromColor(c);
  return hsl.saturation > 0.35 && hsl.hue >= 290 && hsl.hue <= 350;
}

void main() {
  test('derived category colours come from the site palette, never pink', () {
    final names = [for (var i = 0; i < 200; i++) 'Kategorie $i', 'Lebensmittel', 'Abos & Internet', 'Claude Code Subscription', 'Kinder'];
    for (final b in Brightness.values) {
      final colors = {for (final n in names) categoryColor(n, b)};
      expect(colors.where(_pink), isEmpty, reason: b.name);
      expect(colors.length, greaterThan(4), reason: 'still several distinct colours');
    }
    expect(categoryColor('Lebensmittel', Brightness.light), categoryColor('Lebensmittel', Brightness.light), reason: 'stable');
  });

  test('colours stored by the old palette are shown as site colours', () {
    expect(categoryColor('x', Brightness.light, hex: '#FF2E7E'), const Color(0xFFC92D17));
    expect(categoryColor('x', Brightness.light, hex: 'd6105e'), const Color(0xFF8F1F0F));
    expect(categoryColor('x', Brightness.dark, hex: '#FF2E7E'), const Color(0xFFFF765C), reason: 'red lifted on dark ground');
    expect(categoryColor('x', Brightness.dark, hex: '#15120F'), const Color(0xFFF4EFE2), reason: 'ink would vanish on dark ground');
    expect(categoryColor('x', Brightness.light, hex: '#123456'), const Color(0xFF123456), reason: 'any other chosen colour stays');
    expect(categoryColor('x', Brightness.light, hex: 'nonsense'), categoryColor('x', Brightness.light), reason: 'unreadable: derived');
  });

  test('the editor palette has no pink', () {
    expect(categoryPalette.where(_pink), isEmpty);
  });
}
