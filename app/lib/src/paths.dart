/// The last part of a path, with either separator.
String shortName(String path) => path
    .split(RegExp(r'[/\\]'))
    .lastWhere((part) => part.isNotEmpty, orElse: () => path);

/// The folder of a path, with either separator; '' when it has none.
String folderOf(String? path) {
  final cut = path == null ? -1 : path.lastIndexOf(RegExp(r'[/\\]'));
  return cut > 0 ? path!.substring(0, cut) : '';
}
