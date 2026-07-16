String redactSecret(String value) {
  if (value.isEmpty) {
    return '';
  }

  if (value.length <= 6) {
    final String masked = List<String>.filled(value.length, '*').join();

    return masked == value ? '[redacted]' : masked;
  }

  final String redacted = '${value.substring(0, 3)}...'
      '${value.substring(value.length - 3)}';

  if (redacted == value) {
    return '${value.substring(0, 3)}...[redacted]...'
        '${value.substring(value.length - 3)}';
  }

  return redacted;
}
