import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../models/similarity_result.dart';
import 'text_search_index.dart';
import 'document_query.dart';
import 'visual_library_service.dart';

typedef IndexProgress = ({int completed, int total});

class DocumentSemanticSearch {
  DocumentSemanticSearch({String? cacheDirectory})
    : worker = LocalWorkerClient(
        'models/semantic-runtime/Scripts/python.exe',
        'tool/document_semantic_worker.py',
        environment: {'DOCUMENT_SEMANTIC_CACHE': ?cacheDirectory},
      );

  final LocalWorkerClient worker;
  TextSearchIndex? _indexed;
  String? _directory;
  void Function(IndexProgress?)? onProgress;
  Future<void> _tail = Future.value();
  Completer<void>? _pause;
  int _generation = 0;
  int _latest = 0;

  bool get paused => _pause != null;

  void pause() => _pause ??= Completer<void>();

  void resume() {
    _pause?.complete();
    _pause = null;
  }

  void cancelIndexing() {
    _generation++;
    resume();
  }

  Future<List<SimilarityResult>> expand(
    String query,
    String directory,
    TextSearchIndex index,
    List<SimilarityResult> lexical,
  ) async {
    final request = ++_latest;
    if (lexical.length >= 10 || index.length == 0) return lexical;
    // One worker owns one Chroma snapshot. Finish a shared sync, but skip
    // obsolete queries before sending them to the model.
    final generation = _generation;
    final previous = _tail;
    final release = Completer<void>();
    _tail = release.future;
    await previous;
    final root = Directory(directory).absolute.path;
    try {
      if (generation != _generation || request != _latest) return lexical;
      if (_indexed != index || _directory != root) {
        _indexed = null;
        var step = await worker.request('begin', {
          'directory': root,
          'chunks': jsonEncode(index.contents.toList()),
        });
        while (step['done'] == false) {
          if (generation == _generation) {
            onProgress?.call((
              completed: step['completed'] as int,
              total: step['unique'] as int,
            ));
          }
          while (paused) {
            await _pause!.future;
          }
          if (generation != _generation) {
            await worker.request('cancel');
            return lexical;
          }
          step = await worker.request('next');
        }
        if (step['done'] != true) throw StateError('语义索引未完成');
        _directory = root;
        _indexed = index;
      }
      if (generation != _generation || request != _latest) return lexical;
      final reply = await worker.request('search', {'query': query});
      return merge(query, index, lexical, (reply['hits'] as List).cast<Map>());
    } catch (_) {
      _indexed = null;
      rethrow;
    } finally {
      resume();
      release.complete();
      if (generation == _generation) onProgress?.call(null);
    }
  }

  static List<SimilarityResult> merge(
    String query,
    TextSearchIndex index,
    List<SimilarityResult> lexical,
    List<Map> hits,
  ) {
    final results = [...lexical];
    final seen = {for (final result in lexical) result.embeddingVector};
    final terms = query.trim().toLowerCase();
    final matchesIds = DocumentQuery.identifierFilter(terms);
    final document = DocumentQuery.parse(terms);
    final requireTitle = document == null && DocumentQuery.isRecordTitle(terms);
    final certificate = RegExp(r'(实习证明|工作证明|在职证明|离职证明)').firstMatch(terms);
    for (final hit in hits) {
      if (results.length >= 10) break;
      final row = index.rowAt(hit['row'] as int);
      final score = (hit['score'] as num).toDouble();
      if (!score.isFinite || score < 0.80 || seen.contains(row)) continue;
      final content = row.chunk.content.toLowerCase();
      if (!matchesIds(content)) continue;
      if ((terms.runes.length <= 3 || requireTitle) && !content.contains(terms)) {
        continue;
      }
      if (document != null && !document.matches(content)) continue;
      if (document == null && certificate != null) {
        final qualifiers = terms
            .replaceRange(certificate.start, certificate.end, ' ')
            .split(RegExp(r'[的\s]+'))
            .where((s) => s.isNotEmpty);
        if (!content.contains(certificate[0]!) ||
            !qualifiers.every(content.contains)) {
          continue;
        }
      }
      seen.add(row);
      results.add(
        SimilarityResult(
          embeddingVector: row,
          query: query,
          similarityScore: score,
          searchedAt: DateTime.now(),
          semantic: true,
        ),
      );
    }
    return results;
  }
}
