import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:offline_multimodal_retrieval/services/document_name_search.dart';
import 'package:offline_multimodal_retrieval/services/file_parser_service.dart';

void main() {
  test('issuer and certificate directory remain searchable without a text layer', () async {
    final temp = await Directory.systemTemp.createTemp('certificate-test-');
    addTearDown(() => temp.delete(recursive: true));
    final root = await Directory('${temp.path}/求职材料').create();
    final h = await Directory('${root.path}/甲方实习证明').create();
    final other = await Directory('${root.path}/乙方实习证明').create();
    await File('${h.path}/推荐信.pdf').create();
    await File('${other.path}/证明.pdf').create();
    final files = <File>[];
    final parsed = await FileParserService().parseDocumentsFromDirectory(root.path,
        recursive: true, onDocumentFile: files.add);
    expect(parsed, isEmpty);
    final search = DocumentNameSearch(root, files);
    for (final q in ['甲方','甲方实习证明','甲方的实习证明','甲方 实习证明']) {
      expect(search.search(q).single.uri.pathSegments.last, '推荐信.pdf', reason: q);
    }
    expect(search.search('实习证明'), hasLength(2));
    expect(search.search('求职材料'), isEmpty);
    expect(search.search('陌生公司'), isEmpty);
  }, skip: !Platform.isWindows);
}
