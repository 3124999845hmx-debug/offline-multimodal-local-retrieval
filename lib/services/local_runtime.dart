import 'dart:io';

/// Installed workers must be next to the executable. Development builds have
/// one known layout; never search the user's current folder or its ancestors.
class LocalRuntime {
  static Directory resolve() {
    final executable = File(Platform.resolvedExecutable);
    final bin = executable.parent;
    final candidates = [bin];
    final parts = bin.uri.pathSegments.where((s) => s.isNotEmpty).toList();
    if (parts.length >= 5) {
      final layout = parts.sublist(parts.length - 5).join('/').toLowerCase();
      if (RegExp(r'^build/windows/(x64|arm64)/runner/(debug|profile|release)$').hasMatch(layout)) {
        candidates.add(bin.parent.parent.parent.parent.parent);
      }
    }
    // SDK commands and flutter_test explicitly run inside the developer checkout.
    const hosts = {'dart.exe', 'dartvm.exe', 'dartaotruntime.exe', 'flutter_tester.exe'};
    if (hosts.contains(executable.uri.pathSegments.last.toLowerCase())) {
      candidates.add(Directory.current);
    }
    for (final root in candidates) {
      if (File('${root.path}/.venv-mobileclip/Scripts/python.exe').existsSync() &&
          File('${root.path}/tool/document_reader.py').existsSync() &&
          File('${root.path}/tool/visual_library_worker.py').existsSync()) {
        return root;
      }
    }
    throw StateError('应用目录缺少本地检索运行环境');
  }
}
