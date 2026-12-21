import 'dart:io';
import 'package:offline_multimodal_retrieval/services/visual_library_service.dart';

void check(bool ok, String message) {
  if (!ok) throw StateError(message);
  stdout.writeln('PASS $message');
}

Future<void> main() async {
  final temp = await Directory.systemTemp.createTemp('visual-library-check-');
  final gallery = await Directory('${temp.path}/图库').create();
  final nested = await Directory('${gallery.path}/子目录').create();
  final cache = '${temp.path}/cache';
  var service = VisualLibraryService(cacheDirectory: cache);
  try {
    for (final entry in {'猫': 'cat.jpg', '车': 'car.jpg', '雪山': 'mountain.jpg'}.entries) {
      final result = await service.request('homeSearch', {'query': entry.key});
      final hits = result['hits'] as List;
      check(hits.length == 1 && File(hits.single['path']).uri.pathSegments.last == entry.value,
          'home search: ${entry.key} -> ${entry.value}, low scores hidden');
    }
    final sampleSelf = await service.request('search', {'photo': 'data/sample_images/cat.jpg'});
    check(sampleSelf['hits'].isEmpty && sampleSelf['low_hits'].length == 4,
        'sample cat as query: no clear match, four low-score candidates');
    final cat = await File(
      'data/sample_images/cat.jpg',
    ).copy('${nested.path}/001.jpg');
    final car = await File(
      'data/sample_images/car.jpg',
    ).copy('${gallery.path}/002.jpg');
    await service.request('indexHomeFolder', {'directory': nested.path});
    final scoped = await service.request('homeSearch', {'query': '001', 'directory': nested.path});
    check(scoped['hits'].length == 1 && scoped['hits'][0]['named'] == true &&
        FileSystemEntity.identicalSync(scoped['hits'][0]['path'], cat.path),
        'folder search matches local filename without sample images');
    check((await service.request('status'))['count'] == 5, 'standalone gallery retained');
    await File(
      '${gallery.path}/broken.png',
    ).writeAsString('unsupported image bytes');
    Future<Map<String, dynamic>> refresh() =>
        service.request('refresh', {'directory': gallery.path});
    final first = await refresh();
    check(
      first['encoded'] == 2 &&
          first['count'] == 2 &&
          first['failures'].length == 1,
      'recursive indexing and corrupt file isolation',
    );
    for (final text in ['a cat', '一辆汽车']) {
      final result = await service.request('search', {'query': text});
      final expected = text == 'a cat' ? cat : car;
      final firstPath = result['hits'][0]['path'] as String;
      check(
        FileSystemEntity.identicalSync(firstPath, expected.path),
        'anonymous files, query $text, translation=${result['translation']}, top=$firstPath',
      );
    }
    final image = await service.request('search', {
      'photo': 'build/visual-fixtures/chelsea.png',
    });
    check(
      FileSystemEntity.identicalSync(image['hits'][0]['path'], cat.path),
      'independent cat query',
    );
    final self = await service.request('search', {'photo': cat.path});
    check(self['hits'].isEmpty && self['low_hits'].length == 1 &&
        FileSystemEntity.identicalSync(self['low_hits'][0]['path'], car.path),
        'exclude query file and hide unrelated car');
    final home = await service.request('homeSearch', {'query': '猫'});
    check(FileSystemEntity.identicalSync(home['hits'][0]['path'], cat.path),
        'home searches the selected library');
    await service.close();
    service = VisualLibraryService(cacheDirectory: cache);
    check(
      (await service.request('status'))['count'] == 2 &&
          (await refresh())['reused'] == 2,
      'restart and reuse persisted vectors',
    );
    await car.delete();
    await File('data/sample_images/office.jpg').copy(cat.path);
    final stale = await service.request('search', {'query': 'a cat'});
    check((stale['hits'] as List).isEmpty && (stale['low_hits'] as List).isEmpty,
        'changed and deleted photos are hidden before refresh');
    await File(
      'data/sample_images/mountain.jpg',
    ).copy('${gallery.path}/003.jpg');
    final changed = await refresh();
    check(
      changed['encoded'] == 2 &&
          changed['removed'] == 1 &&
          changed['count'] == 2,
      'incremental add, modify, delete',
    );
    final office = await service.request('search', {
      'query': 'a computer office',
    });
    check(
      FileSystemEntity.identicalSync(office['hits'][0]['path'], cat.path),
      'updated file searchable',
    );
    final docs = await Directory('${temp.path}/证书测试').create();
    final issuer = await Directory('${docs.path}/甲方实习证明').create();
    await cat.copy('${issuer.path}/001.jpg');
    await service.request('indexHomeFolder', {'directory': docs.path});
    for (final query in ['实习证明', '甲方的实习证明', '乙方的实习证明']) {
      final result = await service.request('homeSearch', {'query': query, 'directory': docs.path});
      final hits = result['hits'] as List;
      check(query.startsWith('乙方') ? hits.isEmpty : hits.single['named'] == true,
          'issuer qualification: $query');
    }
  } finally {
    await service.close();
    // Windows may briefly retain the SQLite handle after process termination.
    for (var i = 0; i < 20; i++) {
      try {
        await temp.delete(recursive: true);
        break;
      } on FileSystemException {
        if (i == 19) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
  }
}
