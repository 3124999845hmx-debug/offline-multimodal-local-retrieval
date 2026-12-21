import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:offline_multimodal_retrieval/models/text_chunk.dart';
import 'package:offline_multimodal_retrieval/screens/search_screen.dart';
import 'package:offline_multimodal_retrieval/services/document_semantic_search.dart';
import 'package:offline_multimodal_retrieval/services/file_parser_service.dart';
import 'package:offline_multimodal_retrieval/services/simple_embedding_service.dart';
import 'package:offline_multimodal_retrieval/services/text_search_index.dart';
import 'package:offline_multimodal_retrieval/services/visual_library_service.dart';

import 'widget_test.dart' show configureDesktopTestView, pumpUntilFoundWithIo;

class _Folders extends FileParserService {
  late String next;
  @override
  Future<String> chooseDirectory() async => next;
}

class _Gallery extends VisualLibraryService {
  final firstImage = Completer<Map<String, dynamic>>();
  bool delay = false;

  @override
  Future<Map<String, dynamic>> request(
    String action, [
    Map<String, String> parameters = const {},
  ]) async {
    if (action == 'indexHomeFolder') return {'count': 0, 'failures': []};
    if (delay && parameters['query'] == 'alpha') return firstImage.future;
    return {'hits': []};
  }
}

// Hold the first write in flight until the test explicitly releases it.
class _Worker extends LocalWorkerClient {
  _Worker() : super('', '');
  final firstWrite = Completer<void>();
  int writes = 0;
  int starts = 0;
  int cancellations = 0;
  final queries = <String>[];

  @override
  Future<Map<String, dynamic>> request(
    String action, [
    Map<String, String> parameters = const {},
  ]) async {
    switch (action) {
      case 'begin':
        starts++;
        return {'done': false, 'completed': 0, 'unique': 2};
      case 'next':
        if (++writes == 1) {
          await firstWrite.future;
          return {'done': false, 'completed': 1, 'unique': 2};
        }
        return {'done': true};
      case 'cancel':
        cancellations++;
        return {};
      case 'search':
        queries.add(parameters['query']!);
        return {'hits': []};
      default:
        throw StateError(action);
    }
  }
}

class _Semantic extends DocumentSemanticSearch {
  final _Worker _worker = _Worker();
  @override
  _Worker get worker => _worker;
}

void main() {
  late _Folders parser;
  late _Semantic semantic;
  late _Gallery gallery;
  late Directory root;

  test(
    'real BERT cancellation and process restart reuse completed batches',
    () async {
      final temp = await Directory.systemTemp.createTemp('bert-batches-');
      final cache = '${temp.path}/cache';
      final docs = await Directory('${temp.path}/docs').create();
      final chunks = List.generate(
        36,
        (i) => TextChunk(
          sourceFileName: 'records.txt',
          sourceFilePath: '${docs.path}/records.txt',
          chunkIndex: i,
          wordCount: 1,
          content: '采购凭证编号$i',
        ),
      );
      final index = TextSearchIndex.build(chunks, SimpleEmbeddingService());
      final first = DocumentSemanticSearch(cacheDirectory: cache);
      final resumed = DocumentSemanticSearch(cacheDirectory: cache);
      addTearDown(() async {
        first.cancelIndexing();
        await first.worker.close();
        await resumed.worker.close();
        await temp.delete(recursive: true);
      });
      final saved = Completer<int>();
      first.onProgress = (progress) {
        if (progress != null && progress.completed > 0 && !saved.isCompleted) {
          first.pause();
          saved.complete(progress.completed);
        }
      };
      final query = chunks.first.content;
      final running = first.expand(query, docs.path, index, []);
      final count = await saved.future.timeout(const Duration(seconds: 45));
      expect(count, inInclusiveRange(1, 35));
      expect(first.paused, isTrue);
      first.cancelIndexing();
      expect(await running, isEmpty);
      await first.worker.close();
      final observed = <int>[];
      resumed.onProgress = (progress) {
        if (progress != null) observed.add(progress.completed);
      };
      final hits = await resumed.expand(query, docs.path, index, []);
      expect(observed.first, count);
      expect(hits.first.chunkIndex, 0);
      expect(hits.first.semantic, isTrue);
    },
    timeout: const Timeout(Duration(minutes: 2)),
    skip:
        !Platform.isWindows ||
        !File('models/bert-base-chinese-lite/layer-11.tflite').existsSync(),
  );

  Future<void> choose(WidgetTester tester, String path) async {
    parser.next = path;
    await tester.runAsync(() async {
      await tester.tap(find.text('选择搜索文件夹'));
    });
    await pumpUntilFoundWithIo(tester, find.textContaining('· $path'));
  }

  Future<void> search(WidgetTester tester, String query) async {
    await tester.enterText(find.byType(TextField), query);
    await tester.tap(find.widgetWithText(FilledButton, 'Search'));
    await tester.pump();
  }

  Future<void> waitForCompletion(WidgetTester tester) async {
    // Readability checks perform real file I/O between UI updates. Pumping
    // only the simulated clock would strand those checks and their handles.
    for (var attempt = 0; attempt < 60; attempt++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
      if (find.byType(CircularProgressIndicator).evaluate().isEmpty) return;
    }
    throw TestFailure('Search did not release its pending state');
  }

  Future<void> start(WidgetTester tester, {bool delayImages = false}) async {
    configureDesktopTestView(tester);
    parser = _Folders();
    gallery = _Gallery()..delay = delayImages;
    semantic = _Semantic();
    root = Directory.systemTemp.createTempSync('search-revision-');
    addTearDown(() async {
      if (!semantic.worker.firstWrite.isCompleted) {
        semantic.worker.firstWrite.complete();
      }
      if (!gallery.firstImage.isCompleted) {
        gallery.firstImage.complete({'hits': []});
      }
      await root.delete(recursive: true);
    });
    final folder = Directory('${root.path}/one')..createSync();
    File('${folder.path}/1.txt').writeAsStringSync('alpha');
    File('${folder.path}/2.txt').writeAsStringSync('beta');
    await tester.pumpWidget(
      MaterialApp(
        home: SearchScreen(
          fileParser: parser,
          visualService: gallery,
          semanticService: semantic,
        ),
      ),
    );
    await pumpUntilFoundWithIo(tester, find.text('Ready to search'));
    await choose(tester, folder.path);
    await tester.tap(find.text('文档语义扩展'));
    await search(tester, 'alpha');
    await pumpUntilFoundWithIo(tester, find.textContaining('0 / 2 个片段就绪'));
    expect(find.text('1.txt'), findsOneWidget);
  }

  testWidgets(
    'new searches work while paused and only the latest query reaches BERT',
    (tester) async {
      await start(tester, delayImages: true);
      await tester.tap(find.text('暂停建库'));
      semantic.worker.firstWrite.complete();
      await pumpUntilFoundWithIo(tester, find.textContaining('1 / 2 个片段就绪'));
      expect(semantic.worker.writes, 1);
      await search(tester, 'missing');
      await pumpUntilFoundWithIo(
        tester,
        find.byType(CircularProgressIndicator),
      );
      expect(find.text('No similar content found'), findsNothing);
      await search(tester, 'beta');
      await pumpUntilFoundWithIo(tester, find.text('2.txt'));
      expect(find.text('1.txt'), findsNothing);
      expect(semantic.worker.queries, isEmpty);
      gallery.firstImage.completeError(StateError('obsolete image request'));
      await tester.tap(find.text('继续建库'));
      await pumpUntilFoundWithIo(tester, find.text('2.txt'));
      await waitForCompletion(tester);
      expect(semantic.worker.starts, 1);
      expect(semantic.worker.queries, ['beta']);
      expect(find.textContaining('obsolete'), findsNothing);
      expect(find.text('1.txt'), findsNothing);
      expect(find.text('2.txt'), findsOneWidget);
    },
    skip: !Platform.isWindows,
  );

  testWidgets(
    'clearing cancels a paused sync and ignores a late batch',
    (tester) async {
      await start(tester);
      await tester.tap(find.text('暂停建库'));
      await tester.tap(find.text('Clear'));
      semantic.worker.firstWrite.complete();
      await pumpUntilFoundWithIo(tester, find.text('Ready to search'));
      expect(semantic.worker.cancellations, 1);
      expect(find.text('1.txt'), findsNothing);
      expect(find.text('继续建库'), findsNothing);
      expect(semantic.worker.queries, isEmpty);
    },
    skip: !Platform.isWindows,
  );

  testWidgets(
    'switching folders suppresses old results and failures',
    (tester) async {
      await start(tester);
      final folder = Directory('${root.path}/two')..createSync();
      File('${folder.path}/3.txt').writeAsStringSync('beta');
      await choose(tester, folder.path);
      await search(tester, 'beta');
      await pumpUntilFoundWithIo(tester, find.text('3.txt'));
      semantic.worker.firstWrite.completeError(StateError('obsolete index'));
      await pumpUntilFoundWithIo(tester, find.text('3.txt'));
      await waitForCompletion(tester);
      expect(find.textContaining('obsolete'), findsNothing);
      expect(find.text('1.txt'), findsNothing);
      expect(find.text('2.txt'), findsNothing);
      expect(semantic.worker.starts, 2);
      expect(semantic.worker.queries, ['beta']);
    },
    skip: !Platform.isWindows,
  );

  testWidgets(
    'cancel disables semantic expansion while retaining keywords',
    (tester) async {
      await start(tester);
      await tester.tap(find.text('取消建库'));
      semantic.worker.firstWrite.complete();
      await pumpUntilFoundWithIo(tester, find.text('1.txt'));
      expect(
        tester.widget<FilterChip>(find.byType(FilterChip)).selected,
        isFalse,
      );
      expect(semantic.worker.cancellations, 1);
      expect(semantic.worker.queries, isEmpty);
      expect(find.text('暂停建库'), findsNothing);
    },
    skip: !Platform.isWindows,
  );

  testWidgets(
    'selected folders group chunks and reveal documents past ten',
    (tester) async {
      await start(tester);
      semantic.worker.firstWrite.complete();
      await waitForCompletion(tester);
      final folder = Directory('${root.path}/many')..createSync();
      for (var i = 0; i < 11; i++) {
        File(
          '${folder.path}/item$i.txt',
        ).writeAsStringSync(List.filled(41, 'archive').join(' '));
      }
      await choose(tester, folder.path);
      await tester.enterText(find.byType(TextField), 'archive');
      // Each of the eleven matches requires several OS permission checks.
      await tester.runAsync(
        () => tester.tap(find.widgetWithText(FilledButton, 'Search')),
      );
      await pumpUntilFoundWithIo(tester, find.text('正文匹配文件 (11)'));
      await waitForCompletion(tester);
      expect(find.text('查看同一文件的其他 1 处匹配'), findsWidgets);
      final more = find.text('显示更多正文匹配（剩余 1 份）');
      await tester.scrollUntilVisible(
        more,
        300,
        scrollable: find
            .descendant(
              of: find.byType(ListView),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.tap(more);
      await tester.pumpAndSettle();
      expect(more, findsNothing);
      expect(
        semantic.worker.starts,
        1,
        reason: 'Full keyword results require no BERT sync',
      );
    },
    skip: !Platform.isWindows,
  );
}
