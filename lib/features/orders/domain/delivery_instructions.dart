import 'dart:convert';

/// Customer delivery instructions stored on `orders` and `addresses`.
///
/// Values are the Arabic labels shown in checkout, the driver card, and the
/// thermal receipt. «لا تطرق الجرس» and «اطرق الجرس» cannot both be selected.
abstract final class DeliveryInstructions {
  static const callOnArrival = 'اتصل عند الوصول';
  static const doNotRing = 'لا تطرق الجرس';
  static const leaveAtReception = 'اتركه بالاستقبال';
  static const ringTheBell = 'اطرق الجرس';

  static const labels = <String>[
    callOnArrival,
    doNotRing,
    leaveAtReception,
    ringTheBell,
  ];

  static const _exclusive = {doNotRing, ringTheBell};

  /// Canonical order, with the two bell options kept mutually exclusive.
  static List<String> normalize(Iterable<String> raw) {
    final seen = <String>{};
    final extras = <String>[];
    for (final item in raw) {
      final label = item.trim();
      if (label.isEmpty || seen.contains(label)) continue;
      if (_exclusive.contains(label)) {
        seen.removeWhere(_exclusive.contains);
      }
      seen.add(label);
      if (!labels.contains(label)) extras.add(label);
    }
    return [
      for (final label in labels)
        if (seen.contains(label)) label,
      ...extras,
    ];
  }

  static List<String> toggle(List<String> current, String label) {
    final next = [...current];
    if (next.contains(label)) {
      next.remove(label);
    } else {
      next.add(label);
    }
    return normalize(next);
  }

  static List<String> parse(Object? raw) => normalize(
        switch (raw) {
          final List list => list.map((item) => '$item'),
          final String text => _decodeString(text),
          _ => const <String>[],
        },
      );

  /// One compact receipt line, or null when nothing was selected.
  static String? receiptLine(Iterable<String> raw) {
    final items = normalize(raw);
    if (items.isEmpty) return null;
    return 'تعليمات التوصيل: ${items.join(' • ')}';
  }

  static Iterable<String> _decodeString(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty || trimmed == '{}' || trimmed == '[]') {
      return const [];
    }
    if (trimmed.startsWith('[')) {
      try {
        final decoded = jsonDecode(trimmed);
        if (decoded is List) {
          return decoded.map((item) => '$item');
        }
      } catch (_) {}
    }
    if (trimmed.startsWith('{') && trimmed.endsWith('}')) {
      final inner = trimmed.substring(1, trimmed.length - 1).trim();
      if (inner.isEmpty) return const [];
      return inner.split(',').map((part) => part.replaceAll('"', '').trim());
    }
    return [trimmed];
  }
}
