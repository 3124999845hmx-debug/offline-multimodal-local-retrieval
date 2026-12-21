import 'dart:convert';
import 'dart:io';

import '../models/parsed_document.dart';
import 'local_runtime.dart';

class FileParserService {
  static const _textFormats = {
    'txt', 'md', 'py', 'java', 'c', 'h', 'cc', 'cpp', 'cxx', 'hpp', 'cs',
    'js', 'jsx', 'ts', 'tsx', 'dart', 'sql',
  };
  static const _readerFormats = {
    'pdf', 'docx', 'xlsx', 'pptx', 'csv', 'json', 'xml', 'htm', 'html',
  };
  Map<String, (ParsedDocument, String?)> _cache = {};

  Future<List<ParsedDocument>> parseDocumentsFromDirectory(
    String directoryPath, {
    void Function(String name, String reason)? onSkipped,
    void Function(File file)? onDocumentFile,
    void Function(int completed, int total, String name)? onProgress,
    bool recursive = false,
    bool includeImageText = false,
  }) async {
    final directory = Directory(directoryPath);

    if (!await directory.exists()) {
      throw Exception('Directory does not exist: $directoryPath');
    }

    final files = <File>[];
    await for (final entity in directory.list(
      recursive: recursive,
      followLinks: false,
    )) {
      if (entity is File) {
        final fileName = entity.uri.pathSegments.last;
        final fileExtension = _getFileExtension(fileName);

        final plain = _isSupportedTextFile(fileExtension);
        if (fileName.startsWith('~\$') ||
            !(plain ||
                (Platform.isWindows &&
                    (_readerFormats.contains(fileExtension) ||
                        (includeImageText && const {'jpg','jpeg','png','webp','bmp'}.contains(fileExtension)))))) {
          continue;
        }
        files.add(entity);
        onDocumentFile?.call(entity);
      }
    }

    final previous = _cache;
    final next = <String, (ParsedDocument, String?)>{};
    final batch = <File>[];
    var completed = 0;
    void progress(File file) =>
        onProgress?.call(++completed, files.length, file.uri.pathSegments.last);
    for (final file in files) {
      final name = file.uri.pathSegments.last;
      try {
        if (!_isSupportedTextFile(_getFileExtension(name))) {
          if (await file.length() == 0) throw const FormatException('空文件');
          batch.add(file);
          continue;
        }
        if (await file.length() > 8 * 1024 * 1024) {
          throw const FormatException('文本文件超过单文件读取上限（8 MiB）');
        }
        String content;
        try {
          content = await file.readAsString();
        } on FileSystemException {
          if (!Platform.isWindows) rethrow;
          batch.add(file);
          continue;
        }
        final old = previous[file.absolute.path];
        next[file.absolute.path] =
            old != null &&
                old.$1.content == content &&
                old.$1.filePath == file.path
            ? old
            : (_document(file, content), null);
      } on Exception catch (error) {
        onSkipped?.call(name, error.toString());
      }
      progress(file);
    }
    if (batch.isNotEmpty) {
      var received = 0;
      try {
        await for (final result in _readBatch(batch, previous)) {
          final file = batch[received++];
          final key = file.absolute.path;
          final warnings = result['warnings'] as List? ?? const [];
          for (final warning in warnings) {
            onSkipped?.call(file.uri.pathSegments.last, warning.toString());
          }
          if (result['error'] case final String reason) {
            onSkipped?.call(file.uri.pathSegments.last, reason);
          } else {
            final content = result['text'] as String?;
            next[key] = content == null
                ? previous[key]!
                : (_document(file, content, [
                    for (final value in result['sections'] as List? ?? const [])
                      (location: value['location'] as String, text: value['text'] as String),
                  ]), warnings.isEmpty ? result['digest'] as String : null);
          }
          progress(file);
        }
        if (received != batch.length) throw const FormatException('解析进程提前退出');
      } on Exception catch (error) {
        for (final file in batch.skip(received)) {
          onSkipped?.call(file.uri.pathSegments.last, error.toString());
          progress(file);
        }
      }
    }
    _cache = next;
    // Preserve directory enumeration order even though Office files are batched.
    return [
      for (final file in files)
        if (next[file.absolute.path] case final entry?) entry.$1,
    ];
  }

  ParsedDocument _document(File file, String content, [List<({String location, String text})> sections = const []]) {
    final name = file.uri.pathSegments.last;
    return ParsedDocument(
      fileName: name,
      filePath: file.path,
      fileExtension: _getFileExtension(name),
      content: content,
      sections: sections,
      wordCount: _countWords(content),
      parsedAt: DateTime.now(),
    );
  }

  Stream<Map<String, dynamic>> _readBatch(
    List<File> files,
    Map<String, (ParsedDocument, String?)> previous,
  ) async* {
    final root = LocalRuntime.resolve();
    final process = await Process.start('${root.path}/.venv-mobileclip/Scripts/python.exe', [
      '-X',
      'utf8',
      '-u',
      'tool/document_reader.py',
      '--batch',
    ], workingDirectory: root.path);
    final errors = process.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .join();
    try {
      process.stdin.add(
        utf8.encode(
          jsonEncode([
            for (final file in files)
              {
                'path': file.absolute.path,
                'digest': previous[file.absolute.path]?.$1.filePath == file.path
                    ? previous[file.absolute.path]?.$2
                    : null,
              },
          ]),
        ),
      );
      await process.stdin.close();
      await for (final line
          in process.stdout
              .transform(utf8.decoder)
              .transform(const LineSplitter())) {
        yield jsonDecode(line) as Map<String, dynamic>;
      }
      if (await process.exitCode != 0) throw FormatException(await errors);
    } finally {
      process.kill();
      await errors;
    }
  }

  Future<String> chooseDirectory() => _read('--pick-folder');

  Future<String> _read(String argument) async {
    final root = LocalRuntime.resolve();
    final result = await Process.run(
      '${root.path}/.venv-mobileclip/Scripts/python.exe',
      ['-X', 'utf8', 'tool/document_reader.py', argument],
      workingDirectory: root.path,
      stdoutEncoding: utf8,
      stderrEncoding: const Utf8Codec(allowMalformed: true),
    );
    if (result.exitCode != 0) {
      throw FormatException(result.stderr.toString().trim());
    }
    return jsonDecode(result.stdout as String) as String;
  }

  bool _isSupportedTextFile(String fileExtension) {
    return _textFormats.contains(fileExtension);
  }

  int _countWords(String content) {
    final trimmedContent = content.trim();

    if (trimmedContent.isEmpty) {
      return 0;
    }

    return trimmedContent
        .split(RegExp(r'\s+'))
        .where((word) => word.isNotEmpty)
        .length;
  }

  String _getFileExtension(String fileName) {
    final lastDotIndex = fileName.lastIndexOf('.');

    if (lastDotIndex == -1 || lastDotIndex == fileName.length - 1) {
      return 'unknown';
    }

    return fileName.substring(lastDotIndex + 1).toLowerCase();
  }
}
