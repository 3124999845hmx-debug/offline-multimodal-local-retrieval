import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:offline_multimodal_retrieval/services/file_parser_service.dart';
import 'package:offline_multimodal_retrieval/services/result_access.dart';
import 'package:offline_multimodal_retrieval/services/similarity_search_service.dart';
import 'package:offline_multimodal_retrieval/services/simple_embedding_service.dart';
import 'package:offline_multimodal_retrieval/services/text_chunking_service.dart';
import 'package:offline_multimodal_retrieval/services/text_processing_service.dart';
import 'package:offline_multimodal_retrieval/services/text_search_index.dart';

void main() {
  test('Tika indexes DOCX headers, paragraphs and nested tables and rejects a mislabeled workbook', () async {
    final root = await Directory.systemTemp.createTemp('Word 验收-');
    addTearDown(() => root.delete(recursive: true));
    final generated = await Process.run('.venv-mobileclip/Scripts/python.exe',
        ['-X', 'utf8', 'tool/make_parser_fixtures.py', root.path, '--word']);
    expect(generated.exitCode, 0, reason: generated.stderr.toString());
    await File('data/document_acceptance/库存盘点.xlsx').copy('${root.path}/003.docx');
    final rejected = <String, String>{};
    final documents = await FileParserService().parseDocumentsFromDirectory(root.path,
        onSkipped: (name, reason) => rejected[name] = reason);
    expect(rejected.keys, ['003.docx']);
    expect(rejected['003.docx'], contains('格式不符'));
    expect(documents, hasLength(2));
    final searchable = TextProcessingService().convertToSearchableDocuments(documents);
    final index = TextSearchIndex.build(TextChunkingService().chunkDocuments(searchable), SimpleEmbeddingService());
    final search = SimilaritySearchService();
    for (final entry in {
      '蓝铜归档': '001.docx', '华为的实习证明': '001.docx', '蓝铜样品': '001.docx',
      '青石归档': '002.docx', '中航的实习证明': '002.docx', '青石样品': '002.docx',
    }.entries) {
      final hits = search.searchIndex(query: entry.key, index: index);
      expect(hits.map((hit) => hit.sourceFileName).toSet(), {entry.value}, reason: entry.key);
    }
    expect(search.searchIndex(query: '其他公司的实习证明', index: index), isEmpty);
  }, skip: !Platform.isWindows);

  test('revoked scope and removed files do not yield readable results', () async {
    final temp = await Directory.systemTemp.createTemp('scope-');
    addTearDown(() => temp.delete(recursive: true));
    final scope = await Directory('${temp.path}/sub').create();
    final inside = await File('${scope.path}/001').writeAsString('test');
    final outside = await File('${temp.path}/002').writeAsString('test');
    expect(await canReadResult(inside, root: scope), isTrue);
    expect(await canReadResult(outside, root: scope), isFalse);
    await inside.delete();
    expect(await canReadResult(inside, root: scope), isFalse);
  });

  test('selected folder finds anonymous issuer evidence and structural locations', () async {
    final root = await Directory.systemTemp.createTemp('离线 验收-');
    addTearDown(() => root.delete(recursive: true));
    final setup = await Process.run('.venv-mobileclip/Scripts/python.exe',
        ['-X', 'utf8', 'tool/make_parser_fixtures.py', root.path]);
    expect(setup.exitCode, 0, reason: setup.stderr.toString());
    final failures = <String>[];
    final docs = await FileParserService().parseDocumentsFromDirectory(root.path,
        includeImageText: true, recursive: true,
        onSkipped: (name, reason) => failures.add('$name $reason'));
    expect(failures, isEmpty);
    expect(docs, hasLength(11));
    final index = TextSearchIndex.build(TextChunkingService().chunkDocuments(
        TextProcessingService().convertToSearchableDocuments(docs)), SimpleEmbeddingService());
    final service = SimilaritySearchService();
    for (final entry in {
      '华为': {'001.png','003.pdf'},
      '华为的实习证明': {'001.png','003.pdf'},
      '中航实习证明': {'002.bmp','004.webp'},
      '不存在公司的实习证明': <String>{},
      '铜线': {'005.csv'}, '铝板': {'006.json'}, '光学镜片': {'007.html'},
      'omitscript': <String>{}, 'omitstyle': <String>{},
      '玻璃纤维': {'008.xml'}, '7721': {'009.py'}, '中文编码备注': {'010.txt'},
      '光纤连接器': {'011.pptx'},
    }.entries) {
      final hits = service.searchIndex(query: entry.key, index: index);
      expect(hits.map((r) => r.sourceFileName).toSet(), entry.value, reason: entry.key);
      for (final hit in hits) {
        if (hit.sourceFileName == '003.pdf') expect(hit.embeddingVector.chunk.location, '第 1 页 · OCR');
        if (hit.sourceFileName == '011.pptx') expect(hit.embeddingVector.chunk.location, '幻灯片 2');
      }
    }
  }, skip: !Platform.isWindows, timeout: const Timeout(Duration(minutes: 3)));
}
