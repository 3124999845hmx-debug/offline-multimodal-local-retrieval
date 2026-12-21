import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:offline_multimodal_retrieval/main.dart';
import 'package:offline_multimodal_retrieval/screens/search_screen.dart';
import 'package:offline_multimodal_retrieval/services/visual_library_service.dart';
import 'package:offline_multimodal_retrieval/services/document_semantic_search.dart';
import 'package:offline_multimodal_retrieval/services/text_search_index.dart';
import 'package:offline_multimodal_retrieval/models/similarity_result.dart';

class _OfflineSemantic extends DocumentSemanticSearch {
  @override
  Future<List<SimilarityResult>> expand(String query, String directory,
      TextSearchIndex index, List<SimilarityResult> lexical) async {
    throw StateError('本地模型缺失');
  }
}

class _EmptyGallery extends VisualLibraryService {
  @override
  Future<Map<String, dynamic>> request(String action,
      [Map<String, String> parameters = const {}]) async => {'hits': []};
}

class _HomeGallery extends VisualLibraryService {
  @override
  Future<Map<String, dynamic>> request(String action,
      [Map<String, String> parameters = const {}]) async {
    expect(action, 'homeSearch');
    expect(parameters['query'], '猫');
    return {'hits': [{'path': 'data/sample_images/cat.jpg', 'score': 0.24}]};
  }
}

/// Configures the widget test viewport to represent a Windows desktop window.
///
/// Flutter widget tests use a relatively small default viewport. The actual
/// application is designed for a desktop window, so the tests should use a
/// realistic desktop size to avoid artificial RenderFlex overflow errors.
void configureDesktopTestView(WidgetTester tester) {
  tester.view.physicalSize = const Size(1280, 900);
  tester.view.devicePixelRatio = 1.0;

  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

/// Waits for a widget while allowing real asynchronous operations,
/// including local directory access and file reading, to complete.
///
/// Widget tests normally use a controlled clock. The application performs
/// real file-system I/O during retrieval-pipeline initialisation, so
/// tester.runAsync() is required.
Future<void> pumpUntilFoundWithIo(
    WidgetTester tester,
    Finder finder, {
      int maximumAttempts = 30,
      Duration interval = const Duration(milliseconds: 100),
    }) async {
  for (var attempt = 0; attempt < maximumAttempts; attempt++) {
    await tester.runAsync(() async {
      await Future<void>.delayed(interval);
    });

    await tester.pump();

    if (finder.evaluate().isNotEmpty) {
      return;
    }
  }

  throw TestFailure(
    'The expected widget was not found after '
        '$maximumAttempts attempts: $finder',
  );
}

void main() {
  testWidgets('keyword matches survive a missing semantic model', (tester) async {
    configureDesktopTestView(tester);
    await tester.pumpWidget(MaterialApp(home: SearchScreen(
        visualService: _EmptyGallery(), semanticService: _OfflineSemantic())));
    await pumpUntilFoundWithIo(tester, find.text('文档语义扩展'));
    await tester.tap(find.text('文档语义扩展'));
    await tester.enterText(find.byType(TextField), 'metadata');
    await tester.tap(find.widgetWithText(FilledButton, 'Search'));
    await pumpUntilFoundWithIo(tester, find.text('sample1.txt'));
    expect(find.textContaining('文档语义扩展暂不可用'), findsOneWidget);
  }, skip: !Platform.isWindows);

  testWidgets('Windows homepage searches its real local BERT index', (tester) async {
    configureDesktopTestView(tester);
    final cache = Directory.systemTemp.createTempSync('bert-widget-');
    final service = DocumentSemanticSearch(cacheDirectory: cache.path);
    addTearDown(() async {
      await service.worker.close();
      await cache.delete(recursive: true);
    });
    await tester.pumpWidget(MaterialApp(home: SearchScreen(
        visualService: _EmptyGallery(), semanticService: service)));
    await pumpUntilFoundWithIo(tester, find.text('文档语义扩展'));
    await tester.tap(find.text('文档语义扩展'));
    await tester.enterText(find.byType(TextField), 'metadata');
    // Start native process and pipe operations on the real event loop.
    await tester.runAsync(() async {
      await tester.tap(find.widgetWithText(FilledButton, 'Search'));
    });
    await pumpUntilFoundWithIo(tester, find.text('sample1.txt'), maximumAttempts: 250);
    expect(find.textContaining('文档语义扩展暂不可用'), findsNothing);
    expect(cache.listSync(recursive: true).whereType<File>()
        .any((f) => f.path.endsWith('chroma.sqlite3')), isTrue);
  }, skip: !Platform.isWindows || !File('models/bert-base-chinese-lite/layer-11.tflite').existsSync());
  testWidgets('Chinese home query displays a visual image result', (tester) async {
    configureDesktopTestView(tester);
    await tester.pumpWidget(MaterialApp(home: SearchScreen(visualService: _HomeGallery())));
    await pumpUntilFoundWithIo(tester, find.text('Search local content'));
    await tester.enterText(find.byType(TextField), '猫');
    await tester.tap(find.widgetWithText(FilledButton, 'Search'));
    await pumpUntilFoundWithIo(tester, find.text('cat.jpg'));
    expect(find.text('cat.jpg'), findsOneWidget);
  }, skip: !Platform.isWindows);
  testWidgets(
    'Application starts and displays the retrieval interface',
        (WidgetTester tester) async {
      configureDesktopTestView(tester);

      await tester.pumpWidget(const MyApp());

      expect(
        find.text('Offline Multimodal Local Retrieval'),
        findsOneWidget,
      );

      expect(
        find.text(
          'Loading and indexing local documents and images...',
        ),
        findsOneWidget,
      );

      await pumpUntilFoundWithIo(
        tester,
        find.text('Search local content'),
      );

      expect(
        find.text('Search local content'),
        findsOneWidget,
      );

      expect(
        find.byType(TextField),
        findsOneWidget,
      );

      expect(
        find.widgetWithText(
          FilledButton,
          'Search',
        ),
        findsOneWidget,
      );

      expect(
        find.widgetWithText(
          OutlinedButton,
          'Clear',
        ),
        findsOneWidget,
      );

      expect(
        find.textContaining('Documents:'),
        findsOneWidget,
      );

      expect(
        find.textContaining('Text chunks:'),
        findsOneWidget,
      );

      expect(
        find.textContaining('Vocabulary:'),
        findsOneWidget,
      );

      expect(
        find.textContaining('Text vectors:'),
        findsOneWidget,
      );

      expect(
        find.textContaining('Images:'),
        findsOneWidget,
      );

      expect(
        find.text('Ready to search'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'Empty search query displays a validation message',
        (WidgetTester tester) async {
      configureDesktopTestView(tester);

      await tester.pumpWidget(const MyApp());

      await pumpUntilFoundWithIo(
        tester,
        find.text('Search local content'),
      );

      await tester.tap(
        find.widgetWithText(
          FilledButton,
          'Search',
        ),
      );

      await tester.pump();

      expect(
        find.text('Please enter a search query.'),
        findsOneWidget,
      );

      expect(
        tester.takeException(),
        isNull,
      );
    },
  );

  testWidgets(
    'Clear button removes the current search query',
        (WidgetTester tester) async {
      configureDesktopTestView(tester);

      await tester.pumpWidget(const MyApp());

      await pumpUntilFoundWithIo(
        tester,
        find.text('Search local content'),
      );

      final searchField = find.byType(TextField);

      await tester.enterText(
        searchField,
        'metadata extraction',
      );

      await tester.pump();

      expect(
        find.text('metadata extraction'),
        findsOneWidget,
      );

      await tester.tap(
        find.widgetWithText(
          OutlinedButton,
          'Clear',
        ),
      );

      await tester.pump();

      final textField =
      tester.widget<TextField>(searchField);

      expect(
        textField.controller?.text,
        isEmpty,
      );

      expect(
        find.text('Ready to search'),
        findsOneWidget,
      );
    },
  );
}
