import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:telemux/models/connection_profile.dart';
import 'package:telemux/services/connections/connection_profile_codec.dart';
import 'package:telemux/services/connections/connection_profile_repository.dart';
import 'package:telemux/services/connections/connection_profile_validator.dart';
import 'package:telemux/services/connections/secure_connection_profile_repository.dart';
import 'package:telemux/services/security/flutter_secure_storage_adapter.dart';

final Provider<SecureStorageClient> connectionProfileStorageClientProvider =
    Provider<SecureStorageClient>((Ref ref) {
  return const FlutterSecureStorageClient();
});

final Provider<ConnectionProfileCodec> connectionProfileCodecProvider =
    Provider<ConnectionProfileCodec>((Ref ref) {
  return const JsonConnectionProfileCodec();
});

final Provider<ConnectionProfileIdGenerator>
    connectionProfileIdGeneratorProvider =
    Provider<ConnectionProfileIdGenerator>((Ref ref) {
  final RandomConnectionProfileIdGenerator generator =
      RandomConnectionProfileIdGenerator();

  return generator.call;
});

final Provider<ConnectionProfileRepository>
    connectionProfileRepositoryProvider =
    Provider<ConnectionProfileRepository>((Ref ref) {
  return SecureConnectionProfileRepository(
    storage: ref.watch(connectionProfileStorageClientProvider),
    codec: ref.watch(connectionProfileCodecProvider),
    idGenerator: ref.watch(connectionProfileIdGeneratorProvider),
  );
});

final AsyncNotifierProvider<ConnectionProfilesController,
        List<ConnectionProfile>> connectionProfilesProvider =
    AsyncNotifierProvider<ConnectionProfilesController,
        List<ConnectionProfile>>(ConnectionProfilesController.new);

sealed class ConnectionProfileSubmissionResult {
  const ConnectionProfileSubmissionResult();
}

final class ConnectionProfileSubmissionSaved
    extends ConnectionProfileSubmissionResult {
  const ConnectionProfileSubmissionSaved(this.profile);

  final ConnectionProfile profile;
}

final class ConnectionProfileSubmissionInvalid
    extends ConnectionProfileSubmissionResult {
  ConnectionProfileSubmissionInvalid({
    required List<ConnectionProfileValidationError> errors,
  }) : errors = List<ConnectionProfileValidationError>.unmodifiable(errors);

  final List<ConnectionProfileValidationError> errors;
}

final class ConnectionProfilesController
    extends AsyncNotifier<List<ConnectionProfile>> {
  @override
  Future<List<ConnectionProfile>> build() {
    return ref.watch(connectionProfileRepositoryProvider).loadProfiles();
  }

  Future<ConnectionProfileSubmissionResult> saveDraft(
    ConnectionProfileDraft draft,
  ) async {
    final ConnectionProfileRepository repository = ref.read(
      connectionProfileRepositoryProvider,
    );

    try {
      final ConnectionProfile profile = await repository.saveDraft(draft);
      state = AsyncData<List<ConnectionProfile>>(
        await repository.loadProfiles(),
      );

      return ConnectionProfileSubmissionSaved(profile);
    } on ConnectionProfileValidationException catch (error) {
      return ConnectionProfileSubmissionInvalid(errors: error.errors);
    }
  }

  Future<void> deleteProfile(String id) async {
    final ConnectionProfileRepository repository = ref.read(
      connectionProfileRepositoryProvider,
    );
    await repository.deleteProfile(id);
    state = AsyncData<List<ConnectionProfile>>(
      await repository.loadProfiles(),
    );
  }
}

final class RandomConnectionProfileIdGenerator {
  RandomConnectionProfileIdGenerator({
    Random? random,
    DateTime Function()? clock,
  })  : _random = random ?? Random.secure(),
        _clock = clock ?? DateTime.now;

  final Random _random;
  final DateTime Function() _clock;

  String call() {
    final int timestamp = _clock().microsecondsSinceEpoch;
    final String entropy = _random.nextInt(0x3fffffff).toRadixString(36);

    return 'connection-$timestamp-$entropy';
  }
}
