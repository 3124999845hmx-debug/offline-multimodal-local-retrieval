import 'dart:collection';
import 'dart:math';

import '../models/embedding_vector.dart';
import '../models/text_chunk.dart';
import 'simple_embedding_service.dart';

/// A read-only term-frequency vector. Existing result consumers can still
/// index the values by vocabulary position without allocating all the zeros.
class _SparseWeights extends ListBase<double> {
  _SparseWeights(this.length, this.weights);
  @override
  final int length;
  final Map<int, double> weights;

  @override
  double operator [](int index) {
    RangeError.checkValidIndex(index, this);
    return weights[index] ?? 0.0;
  }

  @override
  void operator []=(int index, double value) =>
      throw UnsupportedError('read only');
  @override
  set length(int value) => throw UnsupportedError('read only');
}

class TextSearchIndex {
  final List<EmbeddingVector> _rows = [];
  final List<double> _norms = [];
  final Map<String, int> _positions;
  final List<List<int>> _postings;
  final SimpleEmbeddingService _encoder;
  int get length => _rows.length;
  EmbeddingVector rowAt(int row) => _rows[row];
  Iterable<String> get contents => _rows.map((row) => row.chunk.content);
  int get vocabularySize => _positions.length;
  int get storedWeights => _postings.fold(0, (sum, rows) => sum + rows.length);

  TextSearchIndex._(this._encoder, List<String> vocabulary)
    : _positions = {
        for (var i = 0; i < vocabulary.length; i++) vocabulary[i]: i,
      },
      _postings = List.generate(vocabulary.length, (_) => []);

  factory TextSearchIndex.build(
    List<TextChunk> chunks,
    SimpleEmbeddingService encoder,
  ) {
    final vocabulary = List<String>.unmodifiable(
      encoder.buildVocabulary(chunks),
    );
    final index = TextSearchIndex._(encoder, vocabulary);
    for (final chunk in chunks) {
      final weights = index._termWeights(chunk.content);
      var squaredNorm = 0.0;
      for (final entry in weights.entries) {
        squaredNorm += entry.value * entry.value;
        index._postings[entry.key].add(index.length);
      }
      index._norms.add(sqrt(squaredNorm));
      index._rows.add(
        EmbeddingVector(
          chunk: chunk,
          vocabulary: vocabulary,
          values: _SparseWeights(vocabulary.length, weights),
          generatedAt: DateTime.now(),
        ),
      );
    }
    return index;
  }

  Map<int, double> _termWeights(String text) {
    final tokens = _encoder.tokenize(text);
    final counts = <int, int>{};
    for (final token in tokens) {
      final position = _positions[token];
      if (position != null) {
        counts.update(position, (n) => n + 1, ifAbsent: () => 1);
      }
    }
    // Match the original summation order, including for tied scores.
    return {
      for (final key in counts.keys.toList()..sort())
        key: counts[key]! / tokens.length,
    };
  }

  Iterable<(EmbeddingVector, double)> scores(
    String query, {
    required bool includeZero,
  }) sync* {
    final weights = _termWeights(query);
    if (weights.isEmpty) return;
    final dots = <int, double>{};
    var squaredNorm = 0.0;
    for (final entry in weights.entries) {
      squaredNorm += entry.value * entry.value;
      for (final row in _postings[entry.key]) {
        final product = _rows[row].values[entry.key] * entry.value;
        dots[row] = (dots[row] ?? 0) + product;
      }
    }
    final queryNorm = sqrt(squaredNorm);
    final rows = includeZero
        ? Iterable<int>.generate(length)
        : (dots.keys.toList()..sort());
    for (final row in rows) {
      final dot = dots[row];
      final score = dot == null
          ? 0.0
          : (dot / (queryNorm * _norms[row])).clamp(0.0, 1.0).toDouble();
      yield (_rows[row], score);
    }
  }
}
