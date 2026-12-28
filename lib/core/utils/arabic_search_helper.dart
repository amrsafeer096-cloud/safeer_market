import 'keyboard_layout_converter.dart';

/// Arabic / English retail search normalization shared by customer search.
///
/// Mirrors `public.normalize_arabic_search`: teh marbuta, alef variants,
/// repeated letters collapse, and digits stay intact.
abstract final class ArabicSearchHelper {
  static const _synonymGroups = <List<String>>[
    ['طعمية', 'طعميه', 'فلافل'],
    ['لبن', 'حليب', 'ميلك', 'milk'],
    ['عيش', 'خبز', 'فينو', 'توست', 'كيزر', 'بلدي', 'bread'],
    ['جبنة رومي', 'جبنة تركي', 'رومي', 'تركي'],
    ['جبنة', 'جبن', 'تشيز', 'cheese'],
    ['فراخ', 'دجاج', 'تشيكن', 'بانيه', 'صدور', 'وراك', 'chicken'],
    ['لحمة', 'لحم', 'بيف', 'كندوز', 'مفروم', 'beef', 'meat'],
    ['طماطم', 'قوطة', 'بوطة', 'صلصة', 'tomato'],
    ['بطاطس', 'بطاطا', 'بوم فريت', 'فارم فريتس', 'potato'],
    ['سمنة', 'سمن', 'مسلي', 'ghee'],
    ['زبدة', 'زبد', 'باتر', 'butter'],
    ['رز', 'ارز', 'أرز', 'rice'],
    ['مكرونة', 'معكرونة', 'باستا', 'اسباجتي', 'سباجتي', 'pasta'],
    [
      'شوكولاتة',
      'شيكولاتة',
      'شكولاتة',
      'شوكولاته',
      'شيكولاته',
      'شكولاته',
      'شوكولا',
      'chocolate',
    ],
    ['بسكوت', 'بسكويت', 'كوكيز', 'ويفر', 'biscuit', 'cookies'],
    ['مية', 'مياه', 'ماء', 'ميه', 'water'],
    ['عصير', 'جوس', 'نكتار', 'juice'],
    ['مياه غازية', 'صودا', 'كولا', 'بيبسي', 'كوكاكولا', 'soda', 'cola'],
    ['قهوة', 'بن', 'نسكافيه', 'نيسكافيه', 'كوفي', 'coffee', 'nescafe'],
    ['شاي', 'شاهي', 'تي', 'tea'],
    ['سكر', 'شوجر', 'sugar'],
    ['دقيق', 'طحين', 'flour'],
    ['بيض', 'بيضة', 'eggs'],
    ['زبادي', 'يوغرت', 'رايب', 'yogurt'],
    ['قشطة', 'قشطه', 'كريم', 'كريمة'],
    ['تونة', 'تونا', 'tuna'],
    ['سجق', 'سدق', 'نقانق', 'سوسيس', 'هوت دوج', 'sausage', 'hotdog'],
    ['لانشون', 'مرتديلا', 'luncheon'],
    ['جمبري', 'روبيان', 'shrimp'],
    ['بامية', 'باميه', 'باميا'],
    ['ملوخية', 'ملوخيه', 'ملوخيا'],
    ['لافييل', 'لافيل', 'la vieille', 'lavieille', 'la ville'],
    ['نستله', 'نستلة', 'nestle'],
    ['جهينة', 'جهينه', 'جوهينة', 'juhayna'],
    ['المراعي', 'مراعي', 'almarai'],
    ['دومتي', 'domty'],
    ['نوتيلا', 'نوتيللا', 'nutella'],
    ['شيبسي', 'شيبس', 'chipsy', 'chips'],
    ['اندومي', 'نودلز', 'indomie', 'noodles'],
  ];

  static String normalize(String? input) {
    final raw = (input ?? '').trim().toLowerCase();
    if (raw.isEmpty) return '';
    final mapped = StringBuffer();
    for (final rune in raw.runes) {
      var ch = String.fromCharCode(rune);
      ch = _asciiDigit(ch);
      if (_isDiacritic(rune) || ch == '\u0640') continue;
      mapped.write(switch (ch) {
        'أ' || 'إ' || 'آ' || 'ٱ' => 'ا',
        'ة' => 'ه',
        'ى' || 'ئ' => 'ي',
        'ؤ' => 'و',
        _ => ch,
      });
    }
    final spaced = mapped
        .toString()
        .replaceAll(RegExp(r'[^0-9a-z\u0600-\u06FF]+'), ' ')
        .trim();
    return _collapseLetters(spaced).replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  static String phoneticKey(String? input) {
    return normalize(input)
        .replaceAll('ط', 'ت')
        .replaceAll('ص', 'س')
        .replaceAll('ض', 'د')
        .replaceAll('ذ', 'ز')
        .replaceAll('ظ', 'ز');
  }

  /// Query plus keyboard-layout alternate, each expanded with synonyms.
  static List<String> expandedQueries(String query) {
    final out = <String>{};
    for (final variant in keyboardLayoutVariants(query)) {
      final norm = normalize(variant);
      if (norm.isEmpty) continue;
      out.add(norm);
      out.addAll(synonymsFor(norm));
    }
    return out.toList();
  }

  static List<String> synonymsFor(String query) {
    final norm = normalize(query);
    if (norm.isEmpty) return const [];
    final hits = <String>{};
    for (final group in _synonymGroups) {
      final normalized = [for (final term in group) normalize(term)];
      final matched = normalized.any(
        (term) => term == norm || norm.contains(term) || term.contains(norm),
      );
      if (!matched) continue;
      hits.addAll(normalized.where((term) => term.isNotEmpty && term != norm));
    }
    return hits.toList();
  }

  static bool matchesText(String haystack, String query) {
    final name = normalize(haystack);
    if (name.isEmpty) return false;
    for (final needle in expandedQueries(query)) {
      if (needle.isEmpty) continue;
      if (name.contains(needle)) return true;
      final tokens = needle.split(' ').where((part) => part.isNotEmpty);
      if (tokens.isNotEmpty &&
          tokens.every((token) => _tokenMatches(name, token))) {
        return true;
      }
    }
    return _fuzzy(name, normalize(query));
  }

  static bool _tokenMatches(String name, String token) {
    if (name.contains(token)) return true;
    for (final syn in synonymsFor(token)) {
      if (name.contains(syn)) return true;
    }
    return _fuzzy(name, token);
  }

  static bool _fuzzy(String name, String query) {
    if (query.length < 3) return false;
    if (_similarity(name, query) >= 0.72) return true;
    for (final word in name.split(' ')) {
      if (word.length < 3) continue;
      if (_editDistance(word, query) <= (query.length >= 6 ? 2 : 1)) {
        return true;
      }
    }
    final phoneticName = phoneticKey(name);
    final phoneticQuery = phoneticKey(query);
    return phoneticQuery.length >= 3 && phoneticName.contains(phoneticQuery);
  }

  static String _collapseLetters(String input) {
    final out = StringBuffer();
    String? prev;
    for (final rune in input.runes) {
      final ch = String.fromCharCode(rune);
      final digit = ch.compareTo('0') >= 0 && ch.compareTo('9') <= 0;
      if (ch == prev && ch != ' ' && !digit) continue;
      out.write(ch);
      prev = ch;
    }
    return out.toString();
  }

  static String _asciiDigit(String ch) {
    const eastern = '٠١٢٣٤٥٦٧٨٩';
    const persian = '۰۱۲۳۴۵۶۷۸۹';
    final east = eastern.indexOf(ch);
    if (east >= 0) return '$east';
    final west = persian.indexOf(ch);
    if (west >= 0) return '$west';
    return ch;
  }

  static bool _isDiacritic(int rune) {
    return (rune >= 0x0610 && rune <= 0x061A) ||
        (rune >= 0x064B && rune <= 0x065F) ||
        rune == 0x0670 ||
        (rune >= 0x06D6 && rune <= 0x06ED);
  }

  static double _similarity(String a, String b) {
    if (a.isEmpty || b.isEmpty) return 0;
    final distance = _editDistance(a, b);
    final longest = a.length > b.length ? a.length : b.length;
    return 1 - (distance / longest);
  }

  static int _editDistance(String a, String b) {
    if (a == b) return 0;
    if (a.isEmpty) return b.length;
    if (b.isEmpty) return a.length;
    var prev = [for (var i = 0; i <= b.length; i++) i];
    for (var i = 0; i < a.length; i++) {
      final curr = List<int>.filled(b.length + 1, 0);
      curr[0] = i + 1;
      for (var j = 0; j < b.length; j++) {
        final cost = a.codeUnitAt(i) == b.codeUnitAt(j) ? 0 : 1;
        final insert = curr[j] + 1;
        final delete = prev[j + 1] + 1;
        final replace = prev[j] + cost;
        curr[j + 1] = insert < delete
            ? (insert < replace ? insert : replace)
            : (delete < replace ? delete : replace);
      }
      prev = curr;
    }
    return prev[b.length];
  }
}
