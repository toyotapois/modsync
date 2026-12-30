/// Formats a byte count for file lists: KB below 1 MB, MB from 1 MB up.
String formatFileSize(int bytes) {
  if (bytes < 0) return 'Size unknown';
  const kb = 1024.0;
  const mb = 1024.0 * 1024.0;
  if (bytes < mb) {
    final value = bytes / kb;
    return '${value.toStringAsFixed(value < 100 ? 1 : 0)} KB';
  }
  final value = bytes / mb;
  return '${value.toStringAsFixed(value < 10 ? 2 : 1)} MB';
}

/// Compact local date + time for lists, e.g. `2026-12-29 19:40`.
String formatShortDateTime(DateTime? value) {
  if (value == null) return '';
  final local = value.toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${local.year}-${two(local.month)}-${two(local.day)} '
      '${two(local.hour)}:${two(local.minute)}';
}
