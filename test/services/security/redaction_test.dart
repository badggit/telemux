import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/services/security/redaction.dart';

void main() {
  group('redactSecret', () {
    test('leaves empty values empty', () {
      expect(redactSecret(''), '');
    });

    test('masks very short values', () {
      expect(redactSecret('a'), '*');
      expect(redactSecret('ab'), '**');
      expect(redactSecret('abc'), '***');
      expect(redactSecret('*'), '[redacted]');
    });

    test('masks values with four to six characters', () {
      expect(redactSecret('abcd'), '****');
      expect(redactSecret('abcde'), '*****');
      expect(redactSecret('abcdef'), '******');
      expect(redactSecret('******'), '[redacted]');
    });

    test('truncates longer values to first and last three characters', () {
      expect(redactSecret('abcdefg'), 'abc...efg');
      expect(redactSecret('sample-secret-value'), 'sam...lue');
      expect(redactSecret('abc...xyz'), 'abc...[redacted]...xyz');
    });
  });
}
