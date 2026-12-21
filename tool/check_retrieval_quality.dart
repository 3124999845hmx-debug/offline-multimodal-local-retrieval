import 'dart:convert';
import 'dart:io';

import 'package:offline_multimodal_retrieval/services/file_parser_service.dart';
import 'package:offline_multimodal_retrieval/services/similarity_search_service.dart';
import 'package:offline_multimodal_retrieval/services/simple_embedding_service.dart';
import 'package:offline_multimodal_retrieval/services/text_chunking_service.dart';
import 'package:offline_multimodal_retrieval/services/text_processing_service.dart';
import 'package:offline_multimodal_retrieval/services/text_search_index.dart';
import 'package:offline_multimodal_retrieval/services/visual_library_service.dart';

// Fixed file-level relevance judgments. For image queries the source itself
// is excluded from the gallery's eligible files, as in the application.
const documentQueries = {
  '恒温传感器': ['巡检记录.pdf'],
  '库房': ['巡检记录.pdf', '交接清单.docx'],
  '折叠推车': ['交接清单.docx'],
  '防潮包装袋': ['库存盘点.xlsx'],
  '7358': ['库存盘点.xlsx'],
  'markdown': ['sample2.md'],
  'metadata extraction': ['sample1.txt', 'sample2.md'],
  '证件照': <String>[],
};
const pictureQueries = {
  '猫': ['cat.jpg', 'chelsea.png'],
  '一辆汽车': ['car.jpg'],
  '雪山': ['mountain.jpg'],
  'office': ['office.jpg'],
  'a furry dog': ['dog1.jpg'],
  '微信截图': ['微信截图.png'],
  '客机降落': <String>[],
};
const photoQueries = {
  'cat.jpg': ['chelsea.png'],
  'chelsea.png': ['cat.jpg'],
  'dog2.jpg': ['dog1.jpg'],
  'car.jpg': <String>[],
};

const gates = (precision: .90, recall: .90, f1: .90, accuracy: .95);

class Counts {
  int tp = 0, fp = 0, fn = 0, tn = 0, first = 0, positives = 0;
  int noAnswer = 0, falseAlarm = 0;

  void add(List<String> ranked, Set<String> relevant, Set<String> eligible) {
    if (!eligible.containsAll({...ranked, ...relevant})) {
      throw StateError('标注或返回结果超出检索范围');
    }
    final found = ranked.toSet();
    tp += found.intersection(relevant).length;
    fp += found.difference(relevant).length;
    fn += relevant.difference(found).length;
    tn += eligible.difference({...found, ...relevant}).length;
    if (relevant.isNotEmpty) {
      positives++;
      if (ranked.isNotEmpty && relevant.contains(ranked.first)) first++;
    } else {
      noAnswer++;
      if (found.isNotEmpty) falseAlarm++;
    }
  }

  double get precision => tp / (tp + fp);
  double get recall => tp / (tp + fn);
  double get f1 => 2 * tp / (2 * tp + fp + fn);
  double get accuracy => (tp + tn) / (tp + fp + fn + tn);
  bool get passed =>
      precision >= gates.precision &&
      recall >= gates.recall &&
      f1 >= gates.f1 &&
      accuracy >= gates.accuracy &&
      noAnswer > 0 &&
      falseAlarm / noAnswer <= .05;
}

String pct(double value) => '${(100 * value).toStringAsFixed(1)}%';
String names(Iterable<String> values) =>
    values.isEmpty ? '∅' : values.join('、');

Future<void> main() async {
  final temp = await Directory.systemTemp.createTemp('retrieval-eval-');
  final folder = await Directory('${temp.path}/corpus').create();
  final service = VisualLibraryService(cacheDirectory: '${temp.path}/index');
  final details = <String>[];
  final judgments = <Map<String, Object>>[];
  final groups = <String, Counts>{};
  void record(
    String group,
    String query,
    List<String> expected,
    List<String> ranked,
    Set<String> universe,
  ) {
    final relevant = expected.toSet();
    groups.putIfAbsent(group, Counts.new).add(ranked, relevant, universe);
    judgments.add({
      'group': group, 'query': query,
      'relevance': {for (final file in relevant) file: 1},
      'ranked': ranked.toSet().toList(),
    });
    details.add(
      '| $group | $query | ${names(expected)} | ${names(ranked)} | '
      '${names(ranked.toSet().difference(relevant))} | ${names(relevant.difference(ranked.toSet()))} |',
    );
  }

  try {
    final images = <String>{};
    for (final file in [
      ...Directory('data/document_acceptance').listSync().whereType<File>(),
      File('data/sample_documents/sample1.txt'),
      File('data/sample_documents/sample2.md'),
      ...Directory('data/sample_images').listSync().whereType<File>().where(
        (f) => const {
          'cat.jpg',
          'car.jpg',
          'office.jpg',
          'mountain.jpg',
          '微信截图.png',
        }.contains(f.uri.pathSegments.last),
      ),
      File('build/visual-fixtures/chelsea.png'),
      File('build/visual-fixtures/dog1.jpg'),
    ]) {
      final name = file.uri.pathSegments.last;
      await file.copy('${folder.path}/$name');
      if (RegExp(r'\.(jpg|png)$').hasMatch(name)) images.add(name);
    }
    final docs = await FileParserService().parseDocumentsFromDirectory(
      folder.path,
    );
    final docNames = docs.map((d) => d.fileName).toSet();
    if (docNames.length != 5 || images.length != 7) throw StateError('语料不完整');
    final chunks = TextChunkingService().chunkDocuments(
      TextProcessingService().convertToSearchableDocuments(docs),
    );
    final encoder = SimpleEmbeddingService();
    final textIndex = TextSearchIndex.build(chunks, encoder);
    final search = SimilaritySearchService();
    for (final action in ['indexHomeFolder', 'refresh']) {
      final r = await service.request(action, {'directory': folder.path});
      if (r['count'] != images.length || r['failures'].isNotEmpty) {
        throw StateError('图片索引不完整');
      }
    }
    for (final entry in {...documentQueries, ...pictureQueries}.entries) {
      final documents = search
          .searchIndex(query: entry.key, index: textIndex, limit: 10)
          .map((hit) => hit.sourceFileName)
          .toSet()
          .toList();
      final result = await service.request('homeSearch', {
        'query': entry.key,
        'directory': folder.path,
      });
      final pictures = fileNames(result);
      record(
        '首页文档',
        entry.key,
        entry.value.where(docNames.contains).toList(),
        documents,
        docNames,
      );
      record(
        '首页图片',
        entry.key,
        entry.value.where(images.contains).toList(),
        pictures,
        images,
      );
      record(
        '首页合并',
        entry.key,
        entry.value,
        [...documents, ...pictures],
        {...docNames, ...images},
      );
    }
    for (final entry in photoQueries.entries) {
      final internal = images.contains(entry.key);
      final path = internal
          ? '${folder.path}/${entry.key}'
          : 'build/visual-fixtures/${entry.key}';
      final result = await service.request('search', {'photo': path});
      record(
        '以图搜图',
        entry.key,
        entry.value,
        fileNames(result),
        images.difference({entry.key}),
      );
    }
    // Unseen files, anonymized image names, frozen queries, same decision rules.
    for (final blind in [false, true]) {
      final label = blind ? '旧盲测复测' : '验证';
      final holdout = await Directory('${temp.path}/$label').create();
      final photos = blind
          ? {
              'moon.png': '01.png',
              'coins.png': '02.png',
              'horse.png': '03.png',
              'hubble_deep_field.jpg': '04.jpg',
            }
          : {
              'astronaut.png': '01.png',
              'coffee.png': '02.png',
              'camera.png': '03.png',
              'rocket.jpg': '04.jpg',
            };
      for (final pair in photos.entries) {
        await File(
          'build/quality-holdout/${pair.key}',
        ).copy('${holdout.path}/${pair.value}');
      }
      await File(
        '${holdout.path}/甲.txt',
      ).writeAsString(blind ? '交接记录注明电缆已签收。' : '档案室将显微镜移交实验室。');
      await File(
        '${holdout.path}/乙.md',
      ).writeAsString(blind ? '交接记录包括防水布清单。' : '实验室本周完成手套盘点。');
      final independentDocs = await FileParserService()
          .parseDocumentsFromDirectory(holdout.path);
      final independentIndex = TextSearchIndex.build(
        TextChunkingService().chunkDocuments(
          TextProcessingService().convertToSearchableDocuments(independentDocs),
        ),
        encoder,
      );
      final photoNames = photos.values.toSet();
      final heldDocs = {'甲.txt', '乙.md'};
      for (final action in ['indexHomeFolder', 'refresh']) {
        final indexed = await service.request(action, {
          'directory': holdout.path,
        });
        if (indexed['count'] != 4 || indexed['failures'].isNotEmpty) {
          throw StateError('独立图库不完整');
        }
      }
      final queries = blind
          ? {
              '月球表面': ['01.png'],
              'a collection of coins': ['02.png'],
              'a silhouette of a horse': ['03.png'],
              '星系': ['04.jpg'],
              '交接记录': ['甲.txt', '乙.md'],
              '电缆': ['甲.txt'],
              '防水布': ['乙.md'],
              '厨房里的冰箱': <String>[],
              '投标汇款凭据': <String>[],
            }
          : {
              '宇航员': ['01.png'],
              'a cup of coffee': ['02.png'],
              'a person with a camera': ['03.png'],
              '一枚火箭': ['04.jpg'],
              '实验室': ['甲.txt', '乙.md'],
              '显微镜': ['甲.txt'],
              '手套盘点': ['乙.md'],
              '一头大象': <String>[],
              '证件照冲印订单': <String>[],
            };
      for (final entry in queries.entries) {
        final docsFound = search
            .searchIndex(query: entry.key, index: independentIndex, limit: 10)
            .map((hit) => hit.sourceFileName)
            .toSet()
            .toList();
        final picsFound = fileNames(
          await service.request('homeSearch', {
            'query': entry.key,
            'directory': holdout.path,
          }),
        );
        record(
          '$label文档',
          entry.key,
          entry.value.where(heldDocs.contains).toList(),
          docsFound,
          heldDocs,
        );
        record(
          '$label图片',
          entry.key,
          entry.value.where(photoNames.contains).toList(),
          picsFound,
          photoNames,
        );
        record(
          '$label首页',
          entry.key,
          entry.value,
          [...docsFound, ...picsFound],
          {...heldDocs, ...photoNames},
        );
      }
      for (final name in photoNames) {
        final cropped = '${temp.path}/crop.png';
        final proc = await Process.run('.venv-mobileclip/Scripts/python.exe', [
          '-c',
          'from PIL import Image; import sys; im=Image.open(sys.argv[1]); w,h=im.size; im.crop((w//8,h//8,w-w//8,h-h//8)).save(sys.argv[2])',
          '${holdout.path}/$name',
          cropped,
        ]);
        if (proc.exitCode != 0) throw StateError('无法生成裁剪查询图');
        record(
          '$label以图搜图',
          '裁剪 $name',
          [name],
          fileNames(await service.request('search', {'photo': cropped})),
          photoNames,
        );
      }
      record(
        '$label以图搜图',
        '库外狗照片',
        [],
        fileNames(
          await service.request('search', {
            'photo': 'build/visual-fixtures/dog2.jpg',
          }),
        ),
        photoNames,
      );
    }
    // These judgments are fixed before running the new abstention rule.
    final fresh = await Directory('${temp.path}/fresh').create();
    final freshNames = {
      'motorcycle_left.png': '01.png',
      'brick.png': '02.png',
      'grass.png': '03.png',
      'page.png': '04.png',
    };
    for (final entry in freshNames.entries) {
      await File(
        'build/quality-holdout/${entry.key}',
      ).copy('${fresh.path}/${entry.value}');
    }
    final freshIndex = await service.request('indexHomeFolder', {
      'directory': fresh.path,
    });
    if (freshIndex['count'] != freshNames.length ||
        freshIndex['failures'].isNotEmpty) {
      throw StateError('新盲测图库不完整');
    }
    final freshQueries = {
      '一辆摩托车': ['01.png'],
      'a brick wall': ['02.png'],
      '草地': ['03.png'],
      'a page of printed text': ['04.png'],
      for (final negative in [
        '借款合同签章',
        '手写收据',
        '证件照',
        'a passenger airplane',
        '一只小狗',
        '一张雪山照片',
        ' a cup of tea',
        '自行车道标志',
        '两辆公共汽车',
        'a bowl of fruit',
        '黑板上的粉笔字',
        '玻璃幕墙',
        '足球比赛',
        '红色护照',
        'a railway platform',
        '婴儿推车',
        '酒店预订单',
        'a mountain waterfall',
        'a kitchen sink',
        '蓝牙耳机',
      ])
        negative.trim(): <String>[],
    };
    final previous = Counts();
    for (final entry in freshQueries.entries) {
      final result = await service.request('homeSearch', {
        'query': entry.key,
        'directory': fresh.path,
      });
      // Replay the previous display rule on exactly the same four scores.
      final all = [
        ...result['hits'],
        ...result['low_hits'],
      ]..sort((a, b) => (b['score'] as double).compareTo(a['score'] as double));
      final top = all.first['score'] as double;
      var oldCutoff = (0.80 * top).clamp(0.21, 1.0);
      if (top >= 0.15 &&
          top - (all[1]['score'] as double) >= 0.05 &&
          top < oldCutoff) {
        oldCutoff = top;
      }
      previous.add(
        [
          for (final hit in all)
            if (hit['named'] == true || hit['score'] >= oldCutoff)
              File(hit['path']).uri.pathSegments.last,
        ],
        entry.value.toSet(),
        freshNames.values.toSet(),
      );
      record(
        '印刷页回归',
        entry.key,
        entry.value,
        fileNames(result),
        freshNames.values.toSet(),
      );
    }
    final paper = await Directory('${temp.path}/paper').create();
    final rendered = await Process.run('.venv-mobileclip/Scripts/python.exe', [
      'tool/make_document_photo_fixtures.py',
      paper.path,
    ]);
    if (rendered.exitCode != 0) {
      throw StateError('文书测试图片生成失败：${rendered.stderr}');
    }
    final paperIndex = await service.request('indexHomeFolder', {
      'directory': paper.path,
    });
    if (paperIndex['count'] != 2 || paperIndex['failures'].isNotEmpty) {
      throw StateError('文书测试图库不完整');
    }
    const paperQueries = {
      'a printed grocery receipt': ['11.png'],
      '购物小票': ['11.png'],
      'a page of prose from a book': ['12.png'],
      'an airplane boarding pass': <String>[],
      '护照': <String>[],
      'a handwritten signature': <String>[],
      '一张公交车的照片': <String>[],
      'a photo of a cat': <String>[],
    };
    for (final entry in paperQueries.entries) {
      final result = await service.request('homeSearch', {
        'query': entry.key,
        'directory': paper.path,
      });
      record('独立合成文书', entry.key, entry.value, fileNames(result), {
        '11.png',
        '12.png',
      });
    }
    final report = StringBuffer('# Windows 本地检索质量报告\n\n')
      ..writeln('实测时间（本机） ${DateTime.now().toIso8601String().split(".").first}')
      ..writeln(
        '\n印刷页组使用同库同查询回放最初规则，无答案误报 ${previous.falseAlarm}/${previous.noAnswer}，精确率 ${pct(previous.precision)}，召回率 ${pct(previous.recall)}。第一轮抑制后仍把普通印刷页返回给“借款合同签章”和“手写收据”，见[当时的盲测记录](retrieval_quality_first_abstention.md)。此组现用于回归。',
      )
      ..writeln(
        '\n本轮对中英文常见特定文书查询增加比较：候选图与查询的相似度还须高于它与“普通印刷文字页面”的相似度。直接名称命中单独保留。另用两张新生成的匿名图片（虚构商店的小票、园艺散文）与事先固定的 8 个查询检查误报与漏报。该组两条查询共用同一张小票；尚未验证真实扫描件上的总体效果。',
      )
      ..writeln(
        '\n原始小样本用于校准。第一批独立运行发现火箭与宇航员混淆，随后转为验证集。[首次验证报告](retrieval_quality_validation.md)。最终规则增加相对过滤：画面匹配分须达到最高画面分的 80%。另用 moon.png、coins.png、horse.png、hubble_deep_field.jpg 及两份新文档做上一轮盲测，本轮作为已知回归集。复跑须将这四张图也放入 build/quality-holdout。',
      )
      ..writeln(
        '\n旧盲测和验证集各包含 2 份文档和 4 张匿名图片。固定规则后测试 9 个首页查询和 5 个图片查询；后者包含 4 次跨裁剪同图查找和 1 次无匹配查询。同类不同照片检索另见原图库猫、狗用例。图片取自 [scikit-image v0.24.0](https://github.com/scikit-image/scikit-image/tree/v0.24.0/skimage/data)，将 astronaut.png、coffee.png、camera.png、rocket.jpg 放入 build/quality-holdout 后可离线重跑。',
      )
      ..writeln(
        '\n固定语料为 5 份文档和 7 张图片。首页 15 个查询同时检索两类文件；以图搜图 4 个查询，其中 dog2.jpg 来自库外。运行使用临时目录和真实本地模型。',
      )
      ..writeln(
        '\n文档按每 40 个空白分隔项分块，以词频向量计算余弦相似度，多字中文串须在片段中连续出现。首页选定目录中的图片按文件名、子目录名和 MobileCLIP2-S0 画面向量检索，中文描述经本地翻译。默认示例模式另有标签检索，本表评估选择文件夹后的模式。',
      )
      ..writeln(
        '\n按文件去重。文档取首页前 10 个片段，图片取最多 20 个候选中的默认可见项。文字搜图展示线为 0.23；弱首项需达到 0.175、领先次名至少 0.06，并经照片描述模板再次编码达到 0.18 才显示。名称命中可直接显示。以图搜图展示线为 0.40，排除查询原图。合并排名沿用首页先文档后图片的顺序。[调整前实测](retrieval_quality_baseline.md)',
      )
      ..writeln(
        '\n先累加各查询的文件判断再计算指标。精确率 P=TP/(TP+FP)，召回率 R=TP/(TP+FN)，F1=2TP/(2TP+FP+FN)，准确率 A=(TP+TN)/(TP+FP+FN+TN)。首位命中按有相关文件的查询计算。',
      )
      ..writeln(
        '\n本阶段暂定 P、R、F1 ≥90%，A ≥95%，逐组判定；任务简报另列核心模块单测覆盖率 ≥90%。这是已知本地样例的回归基准，正式 NQ、COCO 验证集及真实用户图库的独立评测仍待完成。',
      )
      ..writeln(
        '\n无答案误报率是没有相关文件却返回至少一个默认匹配的查询占比，暂定上限 5%。印刷页回归包含匿名化摩托车、砖墙、草地、印刷页面，及 4 个有答案查询和 20 个无答案查询。按观测值判定；即使 0/20 误报，独立同分布假设下的单侧 95% 精确上界也约为 13.9%。本报告只评价检索误报，翻译忠实度未单独标注。[抑制前报告](retrieval_quality_before_abstention.md)\n\n| 范围 | TP | FP | FN | TN | 精确率 | 召回率 | F1 | 准确率 | 首位命中 | 无答案误报/无答案查询 | 判定 |',
      )
      ..writeln('|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|');
    for (final e in groups.entries) {
      final c = e.value;
      report.writeln(
        '| ${e.key} | ${c.tp} | ${c.fp} | ${c.fn} | ${c.tn} | '
        '${pct(c.precision)} | ${pct(c.recall)} | ${pct(c.f1)} | ${pct(c.accuracy)} | '
        '${c.first}/${c.positives} | ${c.falseAlarm}/${c.noAnswer} | ${c.passed ? "通过" : "未达标"} |',
      );
    }
    report
      ..writeln('\n| 范围 | 查询 | 预期相关 | 实际返回（有序） | 误检 | 漏检 |')
      ..writeln('|---|---|---|---|---|---|')
      ..writeAll(details, '\n')
      ..writeln(
        '\n\n测试素材缺失时先执行 tool/prepare_quality_fixtures.ps1。在项目根目录执行 `dart run tool/check_retrieval_quality.dart` 重建本报告。环境沿用 Windows 开发版及 tool/visual_deployment.md 中的三张外部测试图片。指标未达标时进程返回 1。',
      );
    await File('docs/retrieval_quality.md').writeAsString(report.toString());
    final evidence = File('build/quality/rankings.json');
    await evidence.parent.create(recursive: true);
    await evidence.writeAsString(jsonEncode(judgments));
    stdout.writeln(report.toString().split('| 范围 | 查询').first);
    if (groups.values.any((c) => !c.passed)) exitCode = 1;
  } finally {
    await service.close();
    await temp.delete(recursive: true);
  }
}

List<String> fileNames(Map<String, dynamic> result) => [
  for (final hit in result['hits'] as List)
    File(hit['path']).uri.pathSegments.last,
];
