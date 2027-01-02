import 'package:material_ui/material_ui.dart';
import 'package:ping_notes/components/toolbar/color_bar.dart';
import 'package:ping_notes/data/prefs.dart';

/// Adds [color] to Saber's recent colors, shown by its color bar. Same rules
/// as Saber's editor (`updateColorBar`), kept here so Saber's files stay
/// untouched; tolerant of recent-color lists that are out of sync.
void addRecentColor(Color color) {
  if (stows.recentColorsDontSavePresets.value &&
      ColorBar.colorPresets.any((preset) => preset.color == color)) {
    return;
  }
  final value = color.toARGB32().toString();
  final chronological = stows.recentColorsChronological;
  final positioned = stows.recentColorsPositioned;
  if (stows.pinnedColors.value.contains(value)) return;

  if (positioned.value.contains(value)) {
    // Already recent: move it to the newest.
    chronological.value
      ..remove(value)
      ..add(value);
    chronological.notifyListeners();
    return;
  }
  if (positioned.value.length >= stows.recentColorsLength.value &&
      chronological.value.isNotEmpty) {
    // Full: the oldest color's slot takes the new one.
    final oldest = chronological.value.removeAt(0);
    final slot = positioned.value.indexOf(oldest);
    if (slot == -1) {
      // The lists disagree: rebuild instead of failing.
      positioned.value.remove(oldest);
      positioned.value.insert(0, value);
      if (positioned.value.length > stows.recentColorsLength.value) {
        positioned.value.removeLast();
      }
    } else {
      positioned.value[slot] = value;
    }
  } else {
    positioned.value.insert(0, value);
  }
  chronological.value.add(value);
  chronological.notifyListeners();
  positioned.notifyListeners();
}
