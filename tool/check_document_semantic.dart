// Exercises the same parser, search index, Python worker and merge as the Windows homepage.
import 'dart:convert';
import 'dart:io';

import 'package:offline_multimodal_retrieval/services/document_semantic_search.dart';
import 'package:offline_multimodal_retrieval/services/file_parser_service.dart';
import 'package:offline_multimodal_retrieval/services/similarity_search_service.dart';
import 'package:offline_multimodal_retrieval/services/simple_embedding_service.dart';
import 'package:offline_multimodal_retrieval/services/text_chunking_service.dart';
import 'package:offline_multimodal_retrieval/services/text_processing_service.dart';
import 'package:offline_multimodal_retrieval/services/text_search_index.dart';

Future<void> main(List<String> args) async {
  final holdout = args.contains('--holdout');
  final temp = await Directory.systemTemp.createTemp('bert-home-test-');
  final docs = await Directory('${temp.path}/docs').create();
  final fixtures = holdout ? {
    '11.txt': '海风医疗器械公司 工作证明 李明在本单位担任产品经理。',
    '12.txt': '金桥科技有限公司 工作证明 王芳在本单位负责客户培训。',
    '13.txt': '公寓厨房水管漏水，应立即关闭总阀门并联系维修人员。',
    '14.txt': '市图书馆借阅图书到期前可以在线申请续借。',
    '15.txt': '银行账户密码连续输错三次后需要本人持证前往柜台解锁。',
  } : {
    '01.txt': '华为技术有限公司 实习证明 软件开发岗位。',
    '02.txt': '中航工业 实习证明 飞机装配岗位。',
    '03.txt': '仓库盘点记录，核对货架上剩余的商品数量。',
    '04.txt': '火车票改签需要携带身份证前往车站窗口。',
    '05.txt': '白色的小猫趴在窗台上晒太阳。',
  };
  final queries = holdout ? <String, String?>{
    '海风医疗器械公司工作证明': '11.txt',
    '金桥科技有限公司的工作证明': '12.txt',
    '厨房的水管在漏水怎么办': '13.txt',
    '借的书快到期了怎么续借': '14.txt',
    '银行密码输错导致账户被锁': '15.txt',
    '远山物流公司的工作证明': null,
    '赤道地区的降雨量': null,
    '宠物疫苗接种时间': null,
  } : <String, String?>{
    '华为': '01.txt',
    '华为的实习证明': '01.txt',
    '中航实习证明': '02.txt',
    '清点仓库库存': '03.txt',
    '如何更改铁路车票的日期': '04.txt',
    '在窗边晒太阳的小猫': '05.txt',
    '腾讯的实习证明': null,
    '足球比赛的最终比分': null,
  };
  var service = DocumentSemanticSearch(cacheDirectory: '${temp.path}/cache');
  try {
    for (final item in fixtures.entries) {
      await File('${docs.path}/${item.key}').writeAsString(item.value);
    }
    final parsed = await FileParserService().parseDocumentsFromDirectory(docs.path);
    final chunks = TextChunkingService().chunkDocuments(
      TextProcessingService().convertToSearchableDocuments(parsed), chunkSize: 40);
    final index = TextSearchIndex.build(chunks, SimpleEmbeddingService());
    final reports = <Map<String, Object?>>[];
    final counters = {
      for (final mode in ['lexical', 'hybrid']) mode: [0, 0, 0, 0],
    };
    for (final entry in queries.entries) {
      final exact = SimilaritySearchService().searchIndex(query: entry.key, index: index, limit: 10);
      final hybrid = await service.expand(entry.key, docs.path, index, exact);
      final modes = {'lexical': exact, 'hybrid': hybrid};
      for (final item in modes.entries) {
        final actual = item.value.map((h) => h.sourceFileName).toSet();
        final expected = entry.value;
        final hit = expected != null && actual.contains(expected);
        final counts = counters[item.key]!;
        counts[0] += hit ? 1 : 0;
        counts[1] += actual.length - (hit ? 1 : 0);
        counts[2] += expected != null && !hit ? 1 : 0;
        counts[3] += expected == null ? (actual.isEmpty ? 1 : 0) :
            (actual.isNotEmpty && actual.first == expected ? 1 : 0);
        reports.add({'query': entry.key, 'mode': item.key, 'expected': expected,
          'files': actual.toList(), 'scores': item.value.map((h) => h.similarityScore).toList()});
      }
      if (entry.key.endsWith('证明') &&
          (hybrid.length != (entry.value == null ? 0 : 1) ||
          hybrid.any((h) => h.sourceFileName != entry.value))) {
        throw StateError('签发单位误报 · ${entry.key}');
      }
    }
    await service.worker.close();
    service = DocumentSemanticSearch(cacheDirectory: '${temp.path}/cache');
    final reuse = await service.worker.request('sync', {
      'directory': docs.path, 'chunks': jsonEncode(index.contents.toList()),
    });
    if (reuse['encoded'] != 0 || reuse['unique'] != fixtures.length) {
      throw StateError('重启后的索引复用失败 · $reuse');
    }
    final metrics = {
      for (final e in counters.entries) e.key: {
        'tp': e.value[0], 'fp': e.value[1], 'fn': e.value[2],
        'micro_precision': e.value[0] / (e.value[0] + e.value[1]),
        'micro_recall': e.value[0] / (e.value[0] + e.value[2]),
        'micro_f1': 2 * e.value[0] / (2 * e.value[0] + e.value[1] + e.value[2]),
        'pair_accuracy': 1 - (e.value[1] + e.value[2]) / (queries.length * fixtures.length),
        'correct_top1_or_empty': e.value[3] / queries.length,
      },
    };
    final report = File('build/rc-audit/${holdout ? "bert-holdout" : "bert-home"}.json');
    await report.parent.create(recursive: true);
    await report.writeAsString(const JsonEncoder.withIndent('  ').convert({
      'queries': reports, 'metrics': metrics, 'after_restart': reuse,
    }));
    stdout.writeln(jsonEncode(metrics));
  } finally {
    await service.worker.close();
    await temp.delete(recursive: true);
  }
}
