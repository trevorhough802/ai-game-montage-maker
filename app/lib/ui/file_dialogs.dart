// Thin wrapper over file_picker so the rest of the UI deals in file paths.
//
// The engine and FFmpeg work with real file paths. On desktop every pick is a
// path. On Android the system picker can hand back content:// URIs with no
// path; those are skipped for now (see docs/ROADMAP.md: Android storage).

import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

class FileDialogs {
  static Future<List<String>> pickVideos(List<String> extensions) async {
    final files = await FilePicker.pickFiles(
      dialogTitle: 'Choose gameplay recordings',
      type: FileType.custom,
      allowedExtensions: extensions,
    );
    return files.map((f) => f.path).whereType<String>().toList();
  }

  static Future<String?> pickProject() async {
    final f = await FilePicker.pickFile(
      dialogTitle: 'Open project',
      type: FileType.custom,
      allowedExtensions: ['gmmproj'],
    );
    return f?.path;
  }

  static Future<String?> pickAny(String title) async => (await FilePicker.pickFile(dialogTitle: title))?.path;

  static Future<String?> pickDirectory(String title) async {
    final uri = await FilePicker.pickDirectory(dialogTitle: title);
    return uri != null && uri.scheme == 'file' ? uri.toFilePath() : null;
  }

  /// Ask where to save a file that another process (FFmpeg, the engine) will
  /// write. On mobile there is no save dialog: files go to [initialDirectory]
  /// or the app's documents folder.
  static Future<String?> chooseSavePath({
    required String fileName,
    required String extension,
    String? initialDirectory,
    String? title,
  }) async {
    if (Platform.isAndroid || Platform.isIOS) {
      final dir = initialDirectory != null && Directory(initialDirectory).existsSync()
          ? initialDirectory
          : (await getApplicationDocumentsDirectory()).path;
      return p.join(dir, fileName);
    }
    final uri = await FilePicker.saveFile(
      dialogTitle: title,
      fileName: fileName,
      bytes: Uint8List(0),
      initialDirectory: initialDirectory,
      allowedExtensions: [extension],
    );
    if (uri == null || uri.scheme != 'file') return null;
    var path = uri.toFilePath();
    if (!path.toLowerCase().endsWith('.$extension')) path = '$path.$extension';
    return path;
  }
}
