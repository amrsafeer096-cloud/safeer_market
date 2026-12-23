/// Text typed on the wrong keyboard layout: Windows «Arabic (101)» vs US
/// QWERTY. `pg,hkd` is what «حلواني» looks like when typed with the English
/// layout active, and `ؤخؤش` is «coca» typed with the Arabic layout active.
///
/// Searches match the original query OR its [keyboardLayoutAlternate], so
/// real English brands still work while mistyped Arabic finds Arabic names.
library;

/// US key → Arabic (101) character, unshifted.
const Map<String, String> _latinToArabic = {
  '`': 'ذ',
  'q': 'ض',
  'w': 'ص',
  'e': 'ث',
  'r': 'ق',
  't': 'ف',
  'y': 'غ',
  'u': 'ع',
  'i': 'ه',
  'o': 'خ',
  'p': 'ح',
  '[': 'ج',
  ']': 'د',
  'a': 'ش',
  's': 'س',
  'd': 'ي',
  'f': 'ب',
  'g': 'ل',
  'h': 'ا',
  'j': 'ت',
  'k': 'ن',
  'l': 'م',
  ';': 'ك',
  "'": 'ط',
  'z': 'ئ',
  'x': 'ء',
  'c': 'ؤ',
  'v': 'ر',
  'b': 'لا',
  'n': 'ى',
  'm': 'ة',
  ',': 'و',
  '.': 'ز',
  '/': 'ظ',
};

/// Shifted keys that produce letters (the rest are harakat or punctuation,
/// so an upper-case letter falls back to its unshifted letter instead).
const Map<String, String> _latinShiftToArabic = {
  'T': 'لإ',
  'Y': 'إ',
  'G': 'لأ',
  'H': 'أ',
  'B': 'لآ',
  'N': 'آ',
  'J': 'ـ',
  'K': '،',
  '?': '؟',
};

/// Arabic character(s) → US key, longest sequences first.
final List<MapEntry<String, String>> _arabicToLatin = () {
  final out = <String, String>{
    for (final e in _latinToArabic.entries) e.value: e.key,
    'لإ': 't',
    'إ': 'y',
    'لأ': 'g',
    'أ': 'h',
    'لآ': 'b',
    'آ': 'n',
    '،': ',',
    '؟': '?',
  };
  final list = out.entries.toList()
    ..sort((a, b) => b.key.length.compareTo(a.key.length));
  return list;
}();

final RegExp _asciiLetter = RegExp('[A-Za-z]');
final RegExp _arabicLetter = RegExp('[\u0621-\u064A]');

/// [input] re-typed as if the Arabic (101) layout had been active, or null
/// when it has no Latin letters, already contains Arabic, or nothing changes.
/// Digits, spaces and unmapped symbols are kept as they are.
String? latinToArabicLayout(String input) {
  if (!_asciiLetter.hasMatch(input) || _arabicLetter.hasMatch(input)) {
    return null;
  }
  final out = StringBuffer();
  for (final ch in input.split('')) {
    final shifted = _latinShiftToArabic[ch];
    if (shifted != null) {
      out.write(shifted);
      continue;
    }
    out.write(_latinToArabic[ch.toLowerCase()] ?? ch);
  }
  final s = out.toString();
  return s == input ? null : s;
}

/// [input] re-typed as if the US layout had been active, or null when it has
/// no Arabic letters, already contains Latin letters, or nothing changes.
String? arabicToLatinLayout(String input) {
  if (!_arabicLetter.hasMatch(input) || _asciiLetter.hasMatch(input)) {
    return null;
  }
  final out = StringBuffer();
  var i = 0;
  outer:
  while (i < input.length) {
    for (final e in _arabicToLatin) {
      if (input.startsWith(e.key, i)) {
        out.write(e.value);
        i += e.key.length;
        continue outer;
      }
    }
    out.write(input[i]);
    i++;
  }
  final s = out.toString();
  return s == input ? null : s;
}

/// The same keystrokes on the other layout (Latin → Arabic or Arabic →
/// Latin), or null for numbers, barcodes, mixed text and single characters.
String? keyboardLayoutAlternate(String query) {
  final q = query.trim();
  if (q.length < 2) return null;
  return latinToArabicLayout(q) ?? arabicToLatinLayout(q);
}

/// [query] followed by its [keyboardLayoutAlternate] when there is one.
List<String> keyboardLayoutVariants(String query) {
  final alt = keyboardLayoutAlternate(query);
  return alt == null ? [query] : [query, alt];
}

/// [matches] for [query], or else for its [keyboardLayoutAlternate].
bool matchesWithLayout(String query, bool Function(String q) matches) {
  if (matches(query)) return true;
  final alt = keyboardLayoutAlternate(query);
  return alt != null && matches(alt);
}
