import 'dart:io';
import 'document_query.dart';

/// Searches only the part of the path inside the selected directory.
class DocumentNameSearch {
  final List<(File, String, String)> _entries;
  final Map<String, String> _parsedText;

  DocumentNameSearch(
    Directory root,
    Iterable<File> files, {
    this._parsedText = const {},
  }) : _entries = [
         for (final file in files)
           (
             file,
             file.uri.pathSegments.last.toLowerCase(),
             root.absolute.uri.relativizeFile(file),
           ),
       ];

  List<File> search(String query, {int? limit = 20}) {
    final text = query.trim().toLowerCase();
    if (text.isEmpty) return [];
    final terms = text.split(
      RegExp(r'\s+|(?<=[\u3400-\u9fff])的(?=[\u3400-\u9fff])'),
    );
    final matches = <(int, File)>[];
    final document = DocumentQuery.parse(text);
    final matchesIds = DocumentQuery.identifierFilter(text);
    for (final (file, name, relative) in _entries) {
      if (!matchesIds(relative)) continue;
      if (document != null) {
        final body = _parsedText[file.path];
        final titleMatches = name.contains(document.kind);
        if (body != null &&
            DocumentQuery.kinds.hasMatch(name) &&
            !titleMatches) {
          continue;
        }
        if (!document.matches(
          relative,
          fallbackYearText: titleMatches ? body : null,
        )) {
          continue;
        }
      } else if (!terms.every(relative.contains)) {
        continue;
      }
      final rank = name.contains(text)
          ? 0
          : terms.every(name.contains)
          ? 1
          : relative.contains(text)
          ? 2
          : 3;
      matches.add((rank, file));
    }
    matches.sort((a, b) {
      final order = a.$1.compareTo(b.$1);
      return order == 0 ? a.$2.path.compareTo(b.$2.path) : order;
    });
    final ranked = limit == null ? matches : matches.take(limit);
    return ranked.map((item) => item.$2).toList();
  }
}

extension on Uri {
  String relativizeFile(File file) => file.absolute.uri.pathSegments
      .skip(pathSegments.where((part) => part.isNotEmpty).length)
      .join('/')
      .toLowerCase();
}
