import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:telemux/models/quick_command.dart';
import 'package:telemux/services/quick_commands/quick_command_codec.dart';
import 'package:telemux/services/quick_commands/quick_command_repository.dart';
import 'package:telemux/services/security/flutter_secure_storage_adapter.dart';

final Provider<SecureStorageClient> quickCommandStorageClientProvider =
    Provider<SecureStorageClient>((Ref ref) {
  return const FlutterSecureStorageClient();
});

final Provider<QuickCommandCodec> quickCommandCodecProvider =
    Provider<QuickCommandCodec>((Ref ref) {
  return const JsonQuickCommandCodec();
});

final Provider<QuickCommandRepository> quickCommandRepositoryProvider =
    Provider<QuickCommandRepository>((Ref ref) {
  return SecureQuickCommandRepository(
    storage: ref.watch(quickCommandStorageClientProvider),
    codec: ref.watch(quickCommandCodecProvider),
  );
});

final AsyncNotifierProvider<QuickCommandsController, List<QuickCommand>>
    quickCommandsProvider =
    AsyncNotifierProvider<QuickCommandsController, List<QuickCommand>>(
  QuickCommandsController.new,
);

final class QuickCommandsController extends AsyncNotifier<List<QuickCommand>> {
  @override
  Future<List<QuickCommand>> build() {
    return ref.watch(quickCommandRepositoryProvider).loadCommands();
  }

  Future<void> saveCommand(QuickCommand command) async {
    final QuickCommandRepository repository = ref.read(
      quickCommandRepositoryProvider,
    );
    await repository.saveCommand(command);
    state = AsyncData<List<QuickCommand>>(await repository.loadCommands());
  }
}
