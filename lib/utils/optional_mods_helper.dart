/// Lightweight hints for well-known client-side / optional Minecraft mods.
///
/// These mods are usually optional on a friend's client (performance, UI,
/// minimaps...). Matching is a case-insensitive substring check against the
/// mod file name so version and loader suffixes are ignored.
library;

/// Canonical lowercase substrings that identify common client-side/optional
/// mods.
const List<String> knownOptionalModKeywords = <String>[
  'appleskin',
  'jei',
  'jade',
  'waila',
  'hwyla',
  'mousetweaks',
  'fullbright',
  'optifine',
  'iris',
  'sodium',
  'rubidium',
  'embeddium',
  'entityculling',
  'ferritecore',
  'journeymap',
  'xaero',
];

/// Alias with a shorter name for callers/tests.
const List<String> knownOptionalMods = knownOptionalModKeywords;

/// True when [filename] matches a known client-side / optional mod name
/// (case-insensitive substring match).
bool isKnownOptionalMod(String filename) {
  final lower = filename.toLowerCase();
  for (final keyword in knownOptionalModKeywords) {
    if (lower.contains(keyword)) return true;
  }
  return false;
}

/// Alias for [isKnownOptionalMod].
bool isOptionalClientMod(String filename) => isKnownOptionalMod(filename);

/// Returns the entries of [names] that match [isKnownOptionalMod], preserving
/// their original order and spelling.
List<String> optionalClientMods(Iterable<String> names) {
  return <String>[
    for (final name in names)
      if (isKnownOptionalMod(name)) name,
  ];
}

/// Returns true when at least one entry of [names] is a known optional mod.
bool hasOptionalClientMod(Iterable<String> names) {
  return names.any(isKnownOptionalMod);
}
