// Local acceptance runner. Keep the labeled manifest outside version control.
import 'dart:convert';
import 'dart:io';

import 'package:offline_multimodal_retrieval/services/document_name_search.dart';
import 'package:offline_multimodal_retrieval/services/document_semantic_search.dart';
import 'package:offline_multimodal_retrieval/services/file_parser_service.dart';
import 'package:offline_multimodal_retrieval/services/result_access.dart';
import 'package:offline_multimodal_retrieval/services/simple_embedding_service.dart';
import 'package:offline_multimodal_retrieval/services/similarity_search_service.dart';
import 'package:offline_multimodal_retrieval/services/text_chunking_service.dart';
import 'package:offline_multimodal_retrieval/services/text_processing_service.dart';
import 'package:offline_multimodal_retrieval/services/text_search_index.dart';
import 'package:offline_multimodal_retrieval/services/visual_library_service.dart';

Future<void> main(List<String> args) async {
  final options = args.skip(2).toSet();
  final profile = options.contains('--profile');
  final useSemantic = !options.contains('--no-semantic');
  if (args.length < 2 || options.difference({'--profile', '--no-semantic'}).isNotEmpty) {
    throw ArgumentError('Expected local manifest and output JSON [--profile] [--no-semantic]');
  }
  final spec = jsonDecode(await File(args[0]).readAsString());
  if ((spec['files'] as List).isEmpty || (spec['queries'] as List).isEmpty) {
    throw FormatException('Expected at least one file and one query');
  }
  final source = Directory(spec['root'] as String);
  final temp = await Directory.systemTemp.createTemp('labeled-retrieval-');
  final folder = await Directory('${temp.path}/library').create();
  final semantic = DocumentSemanticSearch(
    cacheDirectory: '${temp.path}/visual/document-chroma',
  );
  final visual = VisualLibraryService(cacheDirectory: '${temp.path}/visual');
  final ids = <String, String>{};
  final sampleIds = <String>{};
  String key(String p) =>
      File(p).absolute.uri.normalizePath().toFilePath().toLowerCase();
  final records = <Map<String, Object?>>[];
  var correctQueries = 0;
  var truePositives = 0;
  var falsePositives = 0;
  var falseNegatives = 0;
  final warnings = <String>[];
  final timings = <String, int>{};
  try {
    for (final item in spec['files']) {
      final relative = item['path'] as String;
      if (relative.split(RegExp(r'[/\\]')).any((s) => s == '..' || s.isEmpty) ||
          relative.contains(':')) {
        throw FormatException('Expected relative file path');
      }
      final copy = File('${folder.path}/$relative');
      if (ids.containsKey(key(copy.path)) || !sampleIds.add(item['id'] as String)) {
        throw FormatException('Duplicate sample path or ID');
      }
      await copy.parent.create(recursive: true);
      if (item['text'] != null) {
        await copy.writeAsString(item['text']);
      } else {
        final original = File('${source.path}/$relative');
        if (!await canReadResult(original, root: source)) {
          throw StateError('Unreadable file ${item["id"]}');
        }
        await original.copy(copy.path);
      }
      ids[key(copy.path)] = item['id'] as String;
    }
    final clock = Stopwatch()..start();
    final gallery = await visual.request('indexHomeFolder', {
      'directory': folder.path,
    });
    timings['imageIndexMs'] = clock.elapsedMilliseconds;
    clock.reset();
    final files = <File>[];
    final parser = FileParserService();
    final parsed = await parser.parseDocumentsFromDirectory(
      folder.path,
      recursive: true,
      includeImageText: true,
      onDocumentFile: files.add,
      onSkipped: (name, reason) {
        // Report opaque IDs only, even when the parser includes a path in its error.
        for (final f in files.where((f) => f.uri.pathSegments.last == name)) {
          warnings.add(ids[key(f.path)]!);
        }
      },
    );
    timings['parseMs'] = clock.elapsedMilliseconds;
    clock.reset();
    final nameIndex = DocumentNameSearch(
      folder,
      files,
      parsedText: {for (final d in parsed) d.filePath: d.content},
    );
    final chunks = TextChunkingService().chunkDocuments(
      TextProcessingService().convertToSearchableDocuments(parsed),
      chunkSize: 40,
    );
    final index = TextSearchIndex.build(chunks, SimpleEmbeddingService());
    timings['textIndexMs'] = clock.elapsedMilliseconds;
    stdout.writeln('Indexed ${files.length} files, ${parsed.length} text sources, '
        '${chunks.length} chunks, ${gallery["count"]} images. $timings');
    if (profile) {
      clock.reset();
      final refreshedGallery = await visual.request('indexHomeFolder', {
        'directory': folder.path,
      });
      final refreshed = await parser.parseDocumentsFromDirectory(
        folder.path, recursive: true, includeImageText: true,
      );
      timings['refreshMs'] = clock.elapsedMilliseconds;
      if (refreshedGallery['count'] != gallery['count'] ||
          refreshed.length != parsed.length ||
          !refreshed.indexed.every((entry) => identical(entry.$2, parsed[entry.$1]))) {
        throw StateError('An unchanged folder produced a different index on refresh');
      }
      stdout.writeln('Unchanged refresh: ${timings["refreshMs"]} ms. Semantic search: $useSemantic.');
    }
    List<String> mapped(Iterable<String> paths) =>
        paths.map((p) => ids[key(p)]!).toSet().toList();
    for (final item in spec['queries']) {
      final q = item['query'] as String;
      final gold = (item['expected'] as List).cast<String>().toSet();
      if (!sampleIds.containsAll(gold)) {
        throw StateError('Unknown expected file');
      }
      final queryClock = Stopwatch()..start();
      clock.reset();
      final nameHits = nameIndex.search(q, limit: null);
      final nameUs = clock.elapsedMicroseconds;
      clock.reset();
      final lexical = SimilaritySearchService().searchIndex(
        query: q,
        index: index,
      );
      final keywordUs = clock.elapsedMicroseconds;
      final accessible = <String>{};
      Future<void> checkAccess(Iterable<String> paths) async {
        for (final path in paths.toSet()) {
          if (await canReadResult(File(path), root: folder)) accessible.add(path);
        }
      }
      final titlePaths = nameHits.map((x) => x.path);
      await checkAccess([...titlePaths, ...lexical.map((x) => x.sourceFilePath)]);
      final initialUs = queryClock.elapsedMicroseconds;
      clock.reset();
      final hits = await visual.homeHits(q, directory: folder.path);
      final visualUs = clock.elapsedMicroseconds;
      final photoPaths = hits.map((x) => x['path'] as String);
      await checkAccess(photoPaths);
      clock.reset();
      final expanded = useSemantic
          ? await semantic.expand(q, folder.path, index, lexical)
          : lexical;
      final semanticUs = clock.elapsedMicroseconds;
      final textPaths = expanded.map((x) => x.sourceFilePath);
      if (useSemantic) {
        accessible.clear();
        await checkAccess([...titlePaths, ...textPaths, ...photoPaths]);
      }
      final names = mapped(titlePaths.where(accessible.contains));
      final pictures = mapped(photoPaths.where(accessible.contains));
      final text = mapped(textPaths.where(accessible.contains));
      final ranked = <String>{...names, ...text, ...pictures};
      queryClock.stop();
      if (profile && records.isEmpty) {
        stdout.writeln('First query completed in ${queryClock.elapsedMilliseconds} ms.');
      }
      final missed = gold.difference(ranked);
      final extra = ranked.difference(gold);
      if (missed.isEmpty && extra.isEmpty) correctQueries++;
      truePositives += gold.length - missed.length;
      falsePositives += extra.length;
      falseNegatives += missed.length;
      records.add({
        'query': q,
        'group': item['group'],
        'expected': gold.toList(),
        'names': names,
        'lexical': mapped(lexical.map((x) => x.sourceFilePath)),
        'expanded': text,
        'pictures': pictures,
        'returned': ranked.toList(),
        if (profile) 'elapsedUs': {
          'name': nameUs, 'keyword': keywordUs, 'initial': initialUs,
          if (useSemantic) 'semantic': semanticUs,
          'visual': visualUs, 'total': queryClock.elapsedMicroseconds,
        },
        'missed': missed.toList(),
        'extra': extra.toList(),
        'firstCorrect': ranked.isEmpty
            ? gold.isEmpty
            : gold.contains(ranked.first),
      });
    }
    double? ratio(int numerator, int denominator) =>
        denominator == 0 ? null : numerator / denominator;
    final result = {
      'metrics': {
        'exactQueries': correctQueries,
        'tp': truePositives,
        'fp': falsePositives,
        'fn': falseNegatives,
        'precision': ratio(truePositives, truePositives + falsePositives),
        'recall': ratio(truePositives, truePositives + falseNegatives),
        'f1': ratio(
          2 * truePositives,
          2 * truePositives + falsePositives + falseNegatives,
        ),
        'pairAccuracy':
            1 -
            (falsePositives + falseNegatives) / (ids.length * records.length),
      },
      'semantic': useSemantic,
      if (profile) 'timings': timings,
      'files': ids.length,
      'discovered': mapped(files.map((f) => f.path)),
      'parsed': mapped(parsed.map((x) => x.filePath)),
      'parserWarnings': warnings.toSet().toList(),
      'images': gallery['count'],
      'imageWarnings': (gallery['failures'] as List).length,
      'chunks': chunks.length,
      'queries': records,
    };
    await File(
      args[1],
    ).writeAsString(const JsonEncoder.withIndent('  ').convert(result));
    stdout.writeln(
      '$correctQueries/${records.length} exact queries on ${ids.length} files.',
    );
    if (correctQueries != records.length) exitCode = 1;
  } finally {
    try {
      await Future.wait([semantic.worker.close(), visual.close()]);
    } finally {
      await temp.delete(recursive: true);
    }
  }
}
