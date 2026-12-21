/// Explicit evidence requested when looking for a particular document.
class DocumentQuery {
  // A version or period must match as a whole, including all its digits.
  static final _identifier = RegExp(
    r'(?<![a-z0-9])(?:[a-z]+)?[0-9]+(?:\.[0-9]+)+(?![a-z0-9]|\.[0-9])',
    caseSensitive: false,
  );

  static bool Function(String) identifierFilter(String query) {
    final requiredIds = _identifier.allMatches(query).map((m) => RegExp(
      r'(?<![a-z0-9])' + RegExp.escape(m[0]!) + r'(?![a-z0-9]|\.[0-9])',
      caseSensitive: false,
    )).toList();
    return (text) => requiredIds.every((id) => id.hasMatch(text));
  }

  static bool isRecordTitle(String query) =>
      RegExp(r'^[\u3400-\u9fff]{2,}(?:报告|学籍|学历|证明|通知书|登记表|成绩单)$')
          .hasMatch(query.trim());

  /// A scene embedding alone cannot verify a date, issuer or record identifier.
  static bool needsTextEvidence(String query) {
    final document = parse(query);
    return _identifier.hasMatch(query) ||
        (document != null && (document.qualifiers.isNotEmpty || document.years.isNotEmpty)) ||
        isRecordTitle(query);
  }

  static final kinds = RegExp(r'实习证明|在职证明|工作证明|离职证明|实践证明|推荐信|录用通知书');
  static final _year = RegExp(r'(?<![0-9])((?:19|20)[0-9]{2})(?![0-9])\s*年?');
  final String kind;
  final List<String> qualifiers;
  final List<String> years;
  DocumentQuery._(this.kind, this.qualifiers, this.years);

  static DocumentQuery? parse(String query) {
    final value = query.trim().toLowerCase();
    final years = _year.allMatches(value).map((m) => m[1]!).toList();
    final words = value.replaceAll(_year, ' ').trim();
    final type = kinds.allMatches(words).lastOrNull;
    if (type == null || type.end != words.length) return null;
    final qualifiers = words
        .substring(0, type.start)
        .trim()
        .replaceFirst(RegExp(r'的$'), '')
        .trim()
        .split(RegExp(r'\s+'))
        .where((s) => s.isNotEmpty)
        .toList();
    return DocumentQuery._(type[0]!, qualifiers, years);
  }

  bool matches(String evidence, {String? fallbackYearText}) {
    if (!evidence.contains(kind) || !qualifiers.every(evidence.contains)) {
      return false;
    }
    if (years.isEmpty) return true;
    // Only supplement an undated title. An explicit date takes precedence.
    final datedText = fallbackYearText != null && !_year.hasMatch(evidence)
        ? fallbackYearText
        : evidence;
    final found = _year.allMatches(datedText).map((match) => match[1]!).toSet();
    return years.every(found.contains);
  }
}
