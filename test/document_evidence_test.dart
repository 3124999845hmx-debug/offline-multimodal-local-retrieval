import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:offline_multimodal_retrieval/services/document_name_search.dart';
import 'package:offline_multimodal_retrieval/services/document_query.dart';

void main() {
  test('numbered revisions cannot match a longer version or similar scene', () {
    const query = '上海 实习 week7.2';
    final matches = DocumentQuery.identifierFilter(query);
    expect(matches('上海实习WEEK7.2.xlsx'), isTrue);
    for (final other in ['week7.21', 'week7.2.3', 'week7.2a', 'workweek7.2']) {
      expect(matches(other), isFalse, reason: other);
    }
    expect(DocumentQuery.needsTextEvidence(query), isTrue);
    expect(DocumentQuery.needsTextEvidence('研究院推荐信 2024'), isTrue);
    expect(DocumentQuery.needsTextEvidence('雪山'), isFalse);
    final target = File('sample/上海实习week7.2.xlsx');
    final names = DocumentNameSearch(Directory('sample'), [
      target,
      File('sample/上海实习week7.21.xlsx'),
    ]);
    expect(names.search(query), [target]);
  });

  test('a selected directory can retrieve all matching filenames', () {
    final files = List.generate(39, (i) => File('sample/测试资料$i.pdf'));
    final index = DocumentNameSearch(Directory('sample'), files);
    expect(index.search('测试资料'), hasLength(20));
    expect(index.search('测试资料', limit: null), unorderedEquals(files));
  });

  test('issuer, document type and year can be separated in the evidence', () {
    const evidence = '某某研究院出具工作证明。入职日期 2023 年。';
    for (final query in [
      '某某研究院2023年工作证明',
      '2023年某某研究院的工作证明',
      '某某研究院的工作证明 2023',
      '某某研究院的2023年工作证明',
    ]) {
      expect(
        DocumentQuery.parse(query)!.matches(evidence),
        isTrue,
        reason: query,
      );
    }
    for (final query in ['某某研究院2022年工作证明', '另一研究院2023年工作证明', '某某研究院2023年推荐信']) {
      expect(
        DocumentQuery.parse(query)!.matches(evidence),
        isFalse,
        reason: query,
      );
    }
    expect(DocumentQuery.parse('2023年工作证明')!.matches('工作证明编号1202300'), isFalse);
  });

  test(
    'an explicit file type takes priority over a conflicting parent folder',
    () {
      final root = Directory('sample');
      final letter = File('sample/研究院工作证明/推荐信.pdf');
      final certificate = File('sample/研究院工作证明/材料.pdf');
      final index = DocumentNameSearch(
        root,
        [letter, certificate],
        parsedText: {
          letter.path: 'Letter of recommendation, 2023',
          certificate.path: '工作证明',
        },
      );
      expect(index.search('研究院的工作证明'), [certificate]);
      expect(index.search('研究院推荐信'), [letter]);
      expect(index.search('2023年研究院推荐信'), [letter]);
      expect(index.search('研究院推荐信 2024'), isEmpty);
      expect(index.search('2023年研究院工作证明'), isEmpty);
      expect(index.search('研究院'), containsAll([letter, certificate]));
    },
  );

  test('a year in a title takes priority over dates mentioned in the body', () {
    final query = DocumentQuery.parse('研究院推荐信 2024')!;
    expect(query.matches('研究院2022年推荐信', fallbackYearText: '截至2024年'), isFalse);
    expect(query.matches('研究院推荐信', fallbackYearText: '编号1202400'), isFalse);
  });
}
