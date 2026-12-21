import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:offline_multimodal_retrieval/screens/visual_library_screen.dart';
import 'package:offline_multimodal_retrieval/services/visual_library_service.dart';

class _TestService extends VisualLibraryService {
  final actions = <String>[];
  @override
  Future<Map<String, dynamic>> request(
    String action, [
    Map<String, String> parameters = const {},
  ]) async {
    actions.add(action);
    return switch (action) {
      'status' => {'root': '', 'count': 0},
      'pickFolder' => {'path': 'photos'},
      'refresh' => {
        'root': 'photos',
        'count': 2,
        'encoded': 2,
        'reused': 0,
        'removed': 0,
        'failures': [],
      },
      'search' => {'translation': 'a cat', 'hits': []},
      'pickPhoto' => {'path': ''},
      _ => throw StateError(action),
    };
  }
}

void main() {
  testWidgets('choose a library, search, and cancel an image query', (
    tester,
  ) async {
    final service = _TestService();
    await tester.pumpWidget(
      MaterialApp(home: VisualLibraryScreen(service: service)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('选择图片文件夹'));
    await tester.pumpAndSettle();
    expect(find.textContaining('2 张图片'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '一只猫');
    await tester.tap(find.text('按描述搜索'));
    await tester.pumpAndSettle();
    expect(find.textContaining('英文译文：a cat'), findsOneWidget);
    await tester.tap(find.text('以图搜图'));
    await tester.pumpAndSettle();
    expect(service.actions, [
      'status',
      'pickFolder',
      'refresh',
      'search',
      'pickPhoto',
    ]);
  });
}
