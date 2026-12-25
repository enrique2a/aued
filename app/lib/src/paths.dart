/// The last part of a path, with either separator.
String shortName(String path) => path
    .split(RegExp(r'[/\\]'))
    .lastWhere((part) => part.isNotEmpty, orElse: () => path);

/// The folder of a path, with either separator; '' when it has none.
String folderOf(String? path) {
  final cut = path == null ? -1 : path.lastIndexOf(RegExp(r'[/\\]'));
  return cut > 0 ? path!.substring(0, cut) : '';
}

/// `path` named as an age file: as is if it already ends in `.age` (any
/// case, as the core reads it), else with `.age` added.
String withAge(String path) =>
    path.toLowerCase().endsWith('.age') && shortName(path).length > 4
    ? path
    : '$path.age';

/// The name to export the file `name` as HTML under: `.age` and then its
/// own extension dropped, `.html` added (`notes.txt.age` → `notes.html`).
String htmlName(String name) {
  var stem = withoutAge(shortName(name));
  final dot = stem.lastIndexOf('.');
  if (dot > 0) stem = stem.substring(0, dot);
  return '$stem.html';
}

/// `name` without a final `.age` (any case), as an encrypted image's
/// name is saved decrypted: `shot.png.age` is `shot.png`.
String withoutAge(String name) =>
    name.length > 4 && name.toLowerCase().endsWith('.age')
    ? name.substring(0, name.length - 4)
    : name;
