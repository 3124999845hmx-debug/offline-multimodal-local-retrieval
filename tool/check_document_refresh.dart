import 'dart:convert';
import 'dart:io';
import 'package:offline_multimodal_retrieval/services/file_parser_service.dart';

Future<void> main() async {
  final temp = await Directory.systemTemp.createTemp('mixed-refresh-');
  try {
    final files = <File>[];
    for (final source in Directory(
      'data/document_acceptance',
    ).listSync().whereType<File>()) {
      for (var i = 0; i < 5; i++) {
        files.add(
          await source.copy(
            '${temp.path}/${i}_${source.uri.pathSegments.last}',
          ),
        );
      }
    }
    final reference = <String, String>{};
    final timer = Stopwatch()..start();
    for (final file in files) {
      final result = await Process.run('.venv-mobileclip/Scripts/python.exe', [
        '-X',
        'utf8',
        'tool/document_reader.py',
        file.path,
      ], stdoutEncoding: utf8);
      if (result.exitCode != 0) throw StateError('${result.stderr}');
      reference[file.uri.pathSegments.last] = jsonDecode(result.stdout as String) as String;
    }
    final baseline = timer.elapsedMilliseconds;
    final parser = FileParserService();
    timer.reset();
    final cold = await parser.parseDocumentsFromDirectory(temp.path);
    final coldMs = timer.elapsedMilliseconds;
    timer.reset();
    final warm = await parser.parseDocumentsFromDirectory(temp.path);
    final warmMs = timer.elapsedMilliseconds;
    final originals = {for (final doc in cold) doc.filePath: doc};
    if (reference.length != 15 ||
        cold.length != reference.length ||
        warm.length != reference.length ||
        cold.any((d) => reference[d.fileName] != d.content) ||
        warm.any((d) => !identical(d, originals[d.filePath]))) {
      throw StateError('文件、正文或复用结果不一致');
    }
    stdout.writeln(
      'documents=${files.length} old_ms=$baseline batch_ms=$coldMs refresh_ms=$warmMs reused=${warm.length}',
    );
  } finally {
    await temp.delete(recursive: true);
  }
}
