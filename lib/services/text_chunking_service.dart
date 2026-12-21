import '../models/searchable_document.dart';
import '../models/text_chunk.dart';

class TextChunkingService {
  List<TextChunk> chunkDocument(
      SearchableDocument document, {
        int chunkSize = 40,
      }) {
    if (chunkSize <= 0) throw ArgumentError.value(chunkSize, 'chunkSize');
    final chunks = <TextChunk>[];
    void append(String content, String? location) {
    final words = content
        .split(RegExp(r'\s+'))
        .where((word) => word.isNotEmpty)
        .toList();

    for (var start = 0; start < words.length; start += chunkSize) {
      final end = (start + chunkSize < words.length)
          ? start + chunkSize
          : words.length;

      final chunkWords = words.sublist(start, end);
      final chunkContent = chunkWords.join(' ');

      chunks.add(
        TextChunk(
          sourceFileName: document.fileName,
          sourceFilePath: document.filePath,
          chunkIndex: chunks.length,
          location: location,
          content: chunkContent,
          wordCount: chunkWords.length,
        ),
      );
    }

    }
    if (document.sections.isEmpty) {
      append(document.cleanedContent, null);
    } else {
      for (final section in document.sections) {
        append(section.text, section.location);
      }
    }
    return chunks;
  }

  List<TextChunk> chunkDocuments(
      List<SearchableDocument> documents, {
        int chunkSize = 40,
      }) {
    final allChunks = <TextChunk>[];

    for (final document in documents) {
      allChunks.addAll(
        chunkDocument(
          document,
          chunkSize: chunkSize,
        ),
      );
    }

    return allChunks;
  }
}
