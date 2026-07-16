import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:telemux/services/security/flutter_secure_storage_adapter.dart';
import 'package:telemux/services/security/terminal_resume_descriptor_codec.dart';
import 'package:telemux/services/security/terminal_resume_repository.dart';

final Provider<SecureStorageClient> terminalResumeStorageClientProvider =
    Provider<SecureStorageClient>((Ref ref) {
      return const FlutterSecureStorageClient();
    });

final Provider<TerminalResumeDescriptorCodec> terminalResumeCodecProvider =
    Provider<TerminalResumeDescriptorCodec>((Ref ref) {
      return const JsonTerminalResumeDescriptorCodec();
    });

final Provider<TerminalResumeRepository> terminalResumeRepositoryProvider =
    Provider<TerminalResumeRepository>((Ref ref) {
      return SecureTerminalResumeRepository(
        storage: ref.watch(terminalResumeStorageClientProvider),
        codec: ref.watch(terminalResumeCodecProvider),
      );
    });
