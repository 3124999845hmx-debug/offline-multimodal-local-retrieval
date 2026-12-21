import 'dart:io';

/// Recheck the current user's access before displaying cached names or excerpts.
Future<bool> canReadResult(File file, {Directory? root}) async {
  try {
    String normalized(FileSystemEntity entity) {
      final path = entity.absolute.uri.normalizePath().toFilePath();
      return Platform.isWindows ? path.toLowerCase() : path;
    }
    final actual = normalized(File(await file.resolveSymbolicLinks()));
    if (normalized(file) != actual) return false;
    if (root != null) {
      final folder = normalized(root);
      final prefix = folder.endsWith(Platform.pathSeparator)
          ? folder : '$folder${Platform.pathSeparator}';
      if (!actual.startsWith(prefix)) return false;
    }
    final handle = await file.open();
    try {
      await handle.readByte();
      return true;
    } finally {
      await handle.close();
    }
  } on FileSystemException {
    return false;
  }
}
