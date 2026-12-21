import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:offline_multimodal_retrieval/models/text_chunk.dart';
import 'package:offline_multimodal_retrieval/services/similarity_search_service.dart';
import 'package:offline_multimodal_retrieval/services/simple_embedding_service.dart';
import 'package:offline_multimodal_retrieval/services/text_search_index.dart';

TextChunk chunk(int index, String text) => TextChunk(
  sourceFileName: 'doc.txt',
  sourceFilePath: 'doc.txt',
  chunkIndex: index,
  content: text,
  wordCount: text.split(' ').length,
);

void main() {
  final encoder = SimpleEmbeddingService();
  final search = SimilaritySearchService();
  test(
    'index and dense reference agree on scores, ties, filtering and limits',
    () {
      final chunks = [
        chunk(0, '证件照 验证 the'),
        chunk(1, '证件 照片 verification'),
        chunk(2, 'cat cat dog'),
        chunk(3, 'cat dog dog'),
        chunk(4, '𠀀山 7358'),
        chunk(5, ''),
        for (int i = 6; i < 54; i++) chunk(i, 'the dog'),
      ];
      final dense = encoder.generateEmbeddings(chunks);
      final index = TextSearchIndex.build(chunks, encoder);
      for (final query in [
        ' a DOG ',
        'the',
        'cat dog',
        'dog missing',
        '证件照',
        '𠀀山',
        '7358',
        '无关',
        '',
        '!!!',
      ]) {
        for (final threshold in [-0.1, 0.0, 0.5, 1.0]) {
          for (final limit in [null, 0, 7]) {
            final expected = search.search(
              query: query,
              embeddings: dense,
              minimumScore: threshold,
              limit: limit,
            );
            final actual = search.searchIndex(
              query: query,
              index: index,
              minimumScore: threshold,
              limit: limit,
            );
            expect(
              actual.map((r) => r.chunkIndex),
              expected.map((r) => r.chunkIndex),
              reason: query,
            );
            expect(
              actual.map((r) => r.similarityScore),
              expected.map((r) => r.similarityScore),
              reason: query,
            );
          }
        }
      }
      final result = search
          .searchIndex(query: 'cat', index: index)
          .first
          .embeddingVector;
      expect(result.values, dense[result.chunk.chunkIndex].values);
      expect(() => result.values[0] = 1, throwsUnsupportedError);
    },
  );

  test(
    'background index can be transferred and refreshed without stale postings',
    () async {
      final first = await Isolate.run(
        () => TextSearchIndex.build([
          chunk(0, 'older'),
        ], SimpleEmbeddingService()),
      );
      final next = await Isolate.run(
        () => TextSearchIndex.build([
          chunk(0, 'newer newer'),
        ], SimpleEmbeddingService()),
      );
      expect(search.searchIndex(query: 'older', index: first), hasLength(1));
      expect(search.searchIndex(query: 'older', index: next), isEmpty);
      expect(next.storedWeights, 1);
      expect(
        search.searchIndex(query: 'newer', index: next).single.similarityScore,
        1,
      );
      final empty = TextSearchIndex.build([], encoder);
      expect(search.searchIndex(query: 'newer', index: empty), isEmpty);
    },
  );
}
