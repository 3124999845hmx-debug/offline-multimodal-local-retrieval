import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:offline_multimodal_retrieval/services/file_parser_service.dart';
import 'package:offline_multimodal_retrieval/services/similarity_search_service.dart';
import 'package:offline_multimodal_retrieval/services/simple_embedding_service.dart';
import 'package:offline_multimodal_retrieval/services/text_chunking_service.dart';
import 'package:offline_multimodal_retrieval/services/text_processing_service.dart';

void main() {
  test(
    'refresh verifies content, isolates damage and forgets removed files',
    () async {
      final root = await Directory.systemTemp.createTemp('refresh-state-');
      addTearDown(() => root.delete(recursive: true));
      final pdf = await File(
        'data/document_acceptance/巡检记录.pdf',
      ).copy('${root.path}/检查.pdf');
      final txt = await File('${root.path}/notes.txt').writeAsString('first');
      final parser = FileParserService();
      final progress = <int>[];
      final first = await parser.parseDocumentsFromDirectory(
        root.path,
        onProgress: (n, total, _) {
          expect(total, 2);
          progress.add(n);
        },
      );
      expect(progress, [1, 2]);
      final old = first.singleWhere((d) => d.fileExtension == 'pdf');
      final warm = await parser.parseDocumentsFromDirectory(root.path);
      expect(
        identical(warm.singleWhere((d) => d.fileExtension == 'pdf'), old),
        isTrue,
      );
      final bytes = await pdf.readAsBytes();
      final stamp = await pdf.lastModified();
      await pdf.writeAsBytes(List<int>.filled(bytes.length, 0));
      await pdf.setLastModified(stamp);
      await txt.writeAsString('other');
      final skipped = <String>[];
      final changed = await parser.parseDocumentsFromDirectory(
        root.path,
        onSkipped: (name, _) => skipped.add(name),
      );
      expect(changed.single.content, 'other');
      expect(skipped, ['检查.pdf']);
      await pdf.writeAsBytes(bytes);
      await txt.delete();
      final fixed = await parser.parseDocumentsFromDirectory(root.path);
      expect(fixed.single.content, old.content);
      expect(identical(fixed.single, old), isFalse);
    },
    skip: !Platform.isWindows,
  );
  test(
    'index mixed documents and find Chinese keywords from document bodies',
    () async {
      final root = await Directory.systemTemp.createTemp('document-retrieval-');
      addTearDown(() => root.delete(recursive: true));
      final nested = await Directory('${root.path}/子目录').create();
      await for (final file in Directory('data/document_acceptance').list()) {
        await (file as File).copy(
          '${nested.path}/${file.uri.pathSegments.last}',
        );
      }
      await File(
        '${root.path}/old.txt',
      ).writeAsString('previous plaintext 短信验证 软件开发');
      await File(
        '${root.path}/old.md',
      ).writeAsString('# Original markdown 请上传证件照');
      await File('${root.path}/broken.PDF').writeAsString('invalid');
      final skipped = <String>[];
      final docs = await FileParserService().parseDocumentsFromDirectory(
        root.path,
        recursive: true,
        onSkipped: (name, reason) => skipped.add(name),
      );
      expect(skipped, ['broken.PDF']);
      expect(docs.length, 5);
      final searchable = TextProcessingService().convertToSearchableDocuments(
        docs,
      );
      final chunks = TextChunkingService().chunkDocuments(searchable);
      final embeddings = SimpleEmbeddingService().generateEmbeddings(chunks);
      final search = SimilaritySearchService();
      for (final entry in {
        '恒温传感器': '巡检记录.pdf',
        '折叠推车': '交接清单.docx',
        '防潮包装袋': '库存盘点.xlsx',
        '7358': '库存盘点.xlsx',
        'plaintext': 'old.txt',
        'markdown': 'old.md',
        '证件照': 'old.md',
      }.entries) {
        final hits = search.search(query: entry.key, embeddings: embeddings);
        expect(hits.first.sourceFileName, entry.value, reason: entry.key);
        expect(hits.first.content, contains(entry.key));
        if (entry.key == '证件照') expect(hits, hasLength(1));
      }
    },
    skip: !Platform.isWindows,
  );
}
