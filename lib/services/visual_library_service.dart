import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'document_query.dart';
import 'local_runtime.dart';

/// One local model process per open visual library. Requests are sequential.
class VisualLibraryService extends LocalWorkerClient {
  VisualLibraryService({this.cacheDirectory}) : super(
    '.venv-mobileclip/Scripts/python.exe', 'tool/visual_library_worker.py',
    environment: {'VISUAL_LIBRARY_CACHE': ?cacheDirectory},
  );
  final String? cacheDirectory;

  Future<List<dynamic>> homeHits(String query, {String? directory}) async {
    // The folder index already includes image paths and OCR text. Do not
    // infer an explicit document identifier from a visually similar page.
    if (directory != null && DocumentQuery.needsTextEvidence(query)) return [];
    final response = await request('homeSearch', {
      'query': query,
      if (directory != null) 'directory': directory,
    });
    return response['hits'] as List;
  }
}

class LocalWorkerClient {
  LocalWorkerClient(this.python, this.script, {this.environment = const {}});
  final String python;
  final String script;
  final Map<String, String> environment;
  Process? _worker;
  StreamIterator<String>? _lines;
  bool _closed = false;
  bool _pending = false;
  String _lastError = '';

  Future<Map<String, dynamic>> request(
    String action, [
    Map<String, String> parameters = const {},
  ]) async {
    if (_closed || _pending) throw StateError('本地检索服务正忙或已关闭');
    _pending = true;
    try {
      if (_worker == null) {
        final root = LocalRuntime.resolve();
        final process = await Process.start(
          '${root.path}/$python',
          ['-X', 'utf8', '-u', script],
          workingDirectory: root.path,
          environment: environment,
        );
        if (_closed) {
          await process.stdin.close();
          throw StateError('本地检索服务已关闭');
        }
        _worker = process;
        _lastError = '';
        process.stderr
            .transform(const Utf8Decoder(allowMalformed: true))
            .transform(const LineSplitter())
            .listen((line) => _lastError = line);
        _lines = StreamIterator(
          process.stdout
              .transform(utf8.decoder)
              .transform(const LineSplitter()),
        );
      }
      _worker!.stdin.add(
        utf8.encode('${jsonEncode({'action': action, ...parameters})}\n'),
      );
      await _worker!.stdin.flush();
      final lines = _lines!;
      if (!await lines.moveNext()) {
        _worker = null;
        throw StateError('本地检索进程已退出。$_lastError');
      }
      final response = jsonDecode(lines.current) as Map<String, dynamic>;
      if (response['ok'] != true) throw StateError(response['error'] as String);
      return response['result'] as Map<String, dynamic>;
    } finally {
      _pending = false;
    }
  }

  Future<void>? _closing;
  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    _closed = true;
    final worker = _worker;
    if (worker != null) {
      await worker.stdin.close();
      await _lines?.cancel();
      await worker.exitCode;
    }
  }
}
