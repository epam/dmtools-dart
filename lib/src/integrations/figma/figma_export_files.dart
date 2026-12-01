/// Persists images exported by the Figma plugin bridge (`export_node`).
///
/// The plugin returns exported images as base64. Keeping them inline would
/// flood the caller's context, so they are written to files and the result
/// entries carry the file `path` instead.
library;

import 'dart:convert';
import 'dart:io';

/// Directory shared with Figma REST image downloads.
String get figmaExportCacheDir =>
    '${Directory.systemTemp.path}/dmtools_figma_cache';

/// Replaces `base64` in every exported-image result of a bridge response with
/// the `path` of a file holding the decoded bytes.
///
/// Responses that are not JSON objects with a `result` list, and entries
/// that carry no decodable image, are returned unchanged.
String persistExportedImages(String response, {String? dir}) {
  final decoded = _decodeResponse(response);
  final results = decoded?['result'];
  if (decoded == null || results is! List) return response;
  var changed = false;
  for (var i = 0; i < results.length; i++) {
    final entry = results[i];
    if (entry is Map<String, dynamic> && _writeExport(entry, dir)) {
      changed = true;
    }
  }
  return changed ? jsonEncode(decoded) : response;
}

Map<String, dynamic>? _decodeResponse(String response) {
  try {
    final decoded = jsonDecode(response);
    return decoded is Map<String, dynamic> ? decoded : null;
  } on FormatException {
    return null;
  }
}

/// Writes one exported image and rewrites [entry]; false when it has none or
/// the file cannot be written (the entry then keeps its `base64`).
bool _writeExport(Map<String, dynamic> entry, String? dir) {
  final base64Data = entry['base64'];
  final format = entry['format'];
  if (base64Data is! String || format is! String) return false;
  final List<int> bytes;
  try {
    bytes = base64Decode(base64Data);
  } on FormatException {
    return false;
  }
  final String path;
  try {
    path = _writeFile(entry, format, bytes, dir);
  } on FileSystemException {
    return false;
  }
  entry
    ..remove('base64')
    ..['path'] = path;
  return true;
}

String _writeFile(
  Map<String, dynamic> entry,
  String format,
  List<int> bytes,
  String? dir,
) {
  final target = Directory(dir ?? figmaExportCacheDir)
    ..createSync(recursive: true);
  final nodeId = '${entry['id']}'.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '-');
  final extension = format.toLowerCase() == 'jpg' ? 'jpg' : 'png';
  final stamp = DateTime.now().microsecondsSinceEpoch;
  final file = File('${target.path}/figma-export-$nodeId-$stamp.$extension');
  file.writeAsBytesSync(bytes);
  return file.path;
}
