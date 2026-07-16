import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/models/terminal_resume_descriptor.dart';
import 'package:telemux/providers/terminal_resume_provider.dart';
import 'package:telemux/services/security/flutter_secure_storage_adapter.dart';
import 'package:telemux/services/security/terminal_resume_repository.dart';

void main() {
  test(
    'wires secure storage repository without starting network activity',
    () async {
      final _FakeSecureStorageClient storage = _FakeSecureStorageClient();
      final ProviderContainer container = ProviderContainer(
        overrides: [
          terminalResumeStorageClientProvider.overrideWith((Ref ref) {
            return storage;
          }),
        ],
      );
      addTearDown(container.dispose);
      final TerminalResumeRepository repository = container.read(
        terminalResumeRepositoryProvider,
      );
      final TerminalResumeDescriptor descriptor = TerminalResumeDescriptor(
        profileReference: 'connection-opaque-42',
        sessionId: r'$0',
        paneId: '%3',
      );

      await repository.save(descriptor);

      expect(await repository.load(), descriptor);
      expect(storage.networkCalls, 0);
      expect(storage.values.keys, <String>[telemuxTerminalResumeDocumentKey]);
    },
  );
}

final class _FakeSecureStorageClient implements SecureStorageClient {
  final Map<String, String> values = <String, String>{};
  int networkCalls = 0;

  @override
  Future<String?> read({required String key}) async {
    return values[key];
  }

  @override
  Future<void> write({required String key, required String value}) async {
    values[key] = value;
  }

  @override
  Future<void> delete({required String key}) async {
    values.remove(key);
  }
}
