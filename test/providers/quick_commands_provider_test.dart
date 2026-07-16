import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/models/quick_command.dart';
import 'package:telemux/providers/quick_commands_provider.dart';
import 'package:telemux/services/quick_commands/quick_command_repository.dart';

void main() {
  group('QuickCommandsController', () {
    test('builds four empty slots from the repository', () async {
      final InMemoryQuickCommandRepository repository =
          InMemoryQuickCommandRepository();
      final ProviderContainer container = _container(repository);
      addTearDown(container.dispose);

      final List<QuickCommand> commands = await container.read(
        quickCommandsProvider.future,
      );

      expect(commands, hasLength(4));
      expect(commands.every((QuickCommand command) => command.isEmpty), isTrue);
    });

    test('saveCommand updates only the targeted slot', () async {
      final InMemoryQuickCommandRepository repository =
          InMemoryQuickCommandRepository();
      final ProviderContainer container = _container(repository);
      addTearDown(container.dispose);

      await container.read(quickCommandsProvider.future);
      await container.read(quickCommandsProvider.notifier).saveCommand(
            const QuickCommand(slot: 3, text: 'echo hi', label: 'Hi'),
          );

      final List<QuickCommand> commands =
          container.read(quickCommandsProvider).value ?? <QuickCommand>[];
      expect(commands[2].text, 'echo hi');
      expect(commands[0].isEmpty, isTrue);
      expect(commands[1].isEmpty, isTrue);
      expect(commands[3].isEmpty, isTrue);
      expect((await repository.loadCommands())[2].text, 'echo hi');
    });
  });
}

ProviderContainer _container(QuickCommandRepository repository) {
  return ProviderContainer(
    overrides: [
      quickCommandRepositoryProvider.overrideWith((Ref ref) {
        return repository;
      }),
    ],
  );
}
