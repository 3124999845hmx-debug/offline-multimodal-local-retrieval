import 'dart:io';
import 'dart:isolate';

import 'package:offline_multimodal_retrieval/models/similarity_result.dart';
import 'package:offline_multimodal_retrieval/models/text_chunk.dart';
import 'package:offline_multimodal_retrieval/services/file_parser_service.dart';
import 'package:offline_multimodal_retrieval/services/similarity_search_service.dart';
import 'package:offline_multimodal_retrieval/services/simple_embedding_service.dart';
import 'package:offline_multimodal_retrieval/services/text_chunking_service.dart';
import 'package:offline_multimodal_retrieval/services/text_processing_service.dart';
import 'package:offline_multimodal_retrieval/services/text_search_index.dart';

List<TextChunk> corpus(int rows, int terms) {
  final texts = List.generate(
    rows,
    (i) => ['archive', if (i.isEven) 'catalog', if (i % 31 == 0) '证件照'],
  );
  for (var i = 0; i < terms - 7; i++) {
    texts[i % rows].add('item$i');
  }
  return [
    for (var i = 0; i < rows; i++)
      TextChunk(
        sourceFileName: 'doc${i % 141}.txt',
        sourceFilePath: 'doc${i % 141}.txt',
        chunkIndex: i,
        wordCount: texts[i].length,
        content: texts[i].join(' '),
      ),
  ];
}

const queries = [
  'item19',
  'item107 item203',
  'archive',
  '证件照',
  '完全无关',
  'catalog item13',
  'missing',
];
typedef Lookup = List<SimilarityResult> Function(String);

(double, double) latency(Lookup lookup) {
  final micros = <int>[];
  for (var pass = 0; pass < 11; pass++) {
    for (final query in queries) {
      final timer = Stopwatch()..start();
      lookup(query);
      timer.stop();
      if (pass > 0) micros.add(timer.elapsedMicroseconds);
    }
  }
  micros.sort();
  double percentile(double p) => micros[(p * micros.length).ceil() - 1] / 1000;
  return (percentile(.5), percentile(.95));
}

void require(bool value, String message) {
  if (!value) throw StateError(message);
}

Future<int> checkFolder() async {
  final root = await Directory.systemTemp.createTemp('text-index-scale-');
  try {
    final nested = await Directory('${root.path}/nested').create();
    final files = <String, StringBuffer>{};
    for (final chunk in corpus(2347, 47361)) {
      final file = files.putIfAbsent(chunk.sourceFileName, StringBuffer.new);
      file.writeln(
        [
          chunk.content,
          ...List.filled(40 - chunk.wordCount, 'archive'),
        ].join(' '),
      );
    }
    for (final entry in files.entries) {
      await File(
        '${nested.path}/${entry.key}',
      ).writeAsString(entry.value.toString());
    }
    final elapsed = Stopwatch()..start();
    final docs = await FileParserService().parseDocumentsFromDirectory(
      root.path,
      recursive: true,
    );
    final chunks = TextChunkingService().chunkDocuments(
      TextProcessingService().convertToSearchableDocuments(docs),
    );
    final index = await Isolate.run(
      () => TextSearchIndex.build(chunks, SimpleEmbeddingService()),
    );
    final search = SimilaritySearchService();
    final target = search.searchIndex(query: 'item19', index: index).single;
    require(
      docs.length == 141 &&
          index.length == 2347 &&
          index.vocabularySize == 47361,
      '端到端索引尺寸不符',
    );
    require(
      FileSystemEntity.identicalSync(
        target.sourceFilePath,
        '${nested.path}/doc19.txt',
      ),
      '返回的文件路径错误',
    );
    require(
      search.searchIndex(query: '不存在的词条', index: index).isEmpty,
      '无匹配检索出现误报',
    );
    return elapsed.elapsedMilliseconds;
  } finally {
    await root.delete(recursive: true);
  }
}

Future<void> main() async {
  final report = StringBuffer('# Windows 文档索引规模测试\n\n')
    ..writeln(
      '实测时间 ${DateTime.now().toIso8601String()}。使用由脚本生成的文本片段，包含高频词、单篇独有词、中英文和无匹配查询。大组的片段数与词表大小取自先前首页截图。',
    )
    ..writeln('\n| 索引 | 片段数 | 词项数 | 实际保存的权重数 | 构建 ms | 查询 P50 ms | 查询 P95 ms |')
    ..writeln('|---|---:|---:|---:|---:|---:|---:|');
  final encoder = SimpleEmbeddingService();
  final search = SimilaritySearchService();
  for (final (rows, terms) in [(320, 6400), (2347, 47361)]) {
    final chunks = corpus(rows, terms);
    final watch = Stopwatch()..start();
    final index = TextSearchIndex.build(chunks, encoder);
    final build = watch.elapsedMilliseconds;
    require(index.length == rows && index.vocabularySize == terms, '语料尺寸不符');
    List<SimilarityResult> indexed(String q) =>
        search.searchIndex(query: q, index: index, limit: 10);
    final (p50, p95) = latency(indexed);
    report.writeln(
      '| 倒排 | $rows | $terms | ${index.storedWeights} | $build | $p50 | $p95 |',
    );
    if (rows == 320) {
      watch.reset();
      final dense = encoder.generateEmbeddings(chunks);
      final denseBuild = watch.elapsedMilliseconds;
      List<SimilarityResult> original(String q) =>
          search.search(query: q, embeddings: dense, limit: 10);
      final (oldP50, oldP95) = latency(original);
      report.writeln(
        '| 原稠密 | $rows | $terms | ${rows * terms} | $denseBuild | $oldP50 | $oldP95 |',
      );
      for (final q in queries) {
        final old = original(q), current = indexed(q);
        require(current.length == old.length, '结果数变化 $q');
        for (var i = 0; i < old.length; i++) {
          require(
            current[i].chunkIndex == old[i].chunkIndex &&
                current[i].similarityScore == old[i].similarityScore,
            '排序或分数变化 $q',
          );
        }
      }
    }
    require(
      indexed('item19').single.chunkIndex == 19 && indexed('完全无关').isEmpty,
      '命中或拒绝检查失败',
    );
    require(index.storedWeights < rows * terms ~/ 100, '存储项数量未达到预期');
  }
  report.writeln(
    '\n两个规模均通过已知目标与无匹配查询检查。小组逐项核对 7 个查询的前 10 项、排序及分数。大组的原实现需要 ${2347 * 47361} 个稠密分数位置（按尺寸计算，未运行大组稠密实现）。权重数不含词表、倒排表和运行时对象开销。',
  );
  report.writeln(
    '\n每种实现先预热 7 个查询，再各执行 10 轮，计时覆盖查询处理、相似度计算和排序。构建及查询均为本机 Dart 进程内计时，文件读取、界面、图片模型和进程间传递时间另计。',
  );
  final folderMs = await checkFolder();
  report.writeln(
    '\n另在临时子目录写入 141 份 TXT，形成同尺寸大组。从递归读取文件、清洗、分块、后台建索引，到返回正确路径和一次无匹配查询，共 $folderMs ms。此计时不含样本生成、图片模型和界面渲染。',
  );
  report.writeln('\n复跑命令：`dart run tool/check_text_index_scale.dart`。');
  await File('docs/text_index_scale.md').writeAsString(report.toString());
  stdout.write(report);
}
