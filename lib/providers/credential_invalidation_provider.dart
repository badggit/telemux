import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:telemux/models/connection_profile.dart';
import 'package:telemux/providers/connection_profiles_provider.dart';
import 'package:telemux/providers/credential_enrollment_provider.dart';
import 'package:telemux/providers/sensitive_value_store_provider.dart';
import 'package:telemux/services/connections/connection_profile_repository.dart';
import 'package:telemux/services/security/biometric_dek_manager.dart';
import 'package:telemux/services/security/flutter_secure_storage_adapter.dart';
import 'package:telemux/services/security/sensitive_value_store.dart';

// Raw-store key holding the "saved data was cleared" notice flag. It lives in
// the plain secure store (never the DEK-decorated one) so it survives the very
// wipe that raises it: the KEK is destroyed, but this flag is not a secret and
// must outlast regeneration to keep showing the banner until dismissed.
const String credentialsInvalidatedNoticeStoreKey =
    'telemux.credentials_invalidated_notice.v1';

const String _noticeFlagValue = '1';

// Raw secure store for the notice flag, kept separate from the DEK-decorated
// SSH-secret store and override-friendly for tests.
final Provider<SensitiveValueStore> credentialsInvalidatedNoticeStoreProvider =
    Provider<SensitiveValueStore>((Ref ref) {
  return const FlutterSecureSensitiveValueStore();
});

final AsyncNotifierProvider<CredentialInvalidationController,
        CredentialInvalidationState> credentialInvalidationProvider =
    AsyncNotifierProvider<CredentialInvalidationController,
        CredentialInvalidationState>(CredentialInvalidationController.new);

final class CredentialInvalidationState {
  const CredentialInvalidationState({required this.noticeActive});

  final bool noticeActive;
}

// Detects a biometric-enrollment invalidation of the credential KEK and, when it
// finds one, wipes the now-undecryptable saved profiles + credentials and raises
// a persistent notice for the connections screen. Detection never prompts: it
// runs a non-authenticating probe. Only the connections screen watches this, so
// build() runs post-gate.
final class CredentialInvalidationController
    extends AsyncNotifier<CredentialInvalidationState> {
  @override
  Future<CredentialInvalidationState> build() async {
    final SensitiveValueStore noticeStore = ref.read(
      credentialsInvalidatedNoticeStoreProvider,
    );

    if (await _readNoticeFlag(noticeStore)) {
      return const CredentialInvalidationState(noticeActive: true);
    }

    if (!_isInvalidated(await _probeSafely())) {
      return const CredentialInvalidationState(noticeActive: false);
    }

    await _wipeDeadState(noticeStore);
    return const CredentialInvalidationState(noticeActive: true);
  }

  Future<void> dismiss() async {
    final SensitiveValueStore noticeStore = ref.read(
      credentialsInvalidatedNoticeStoreProvider,
    );
    try {
      await noticeStore.delete(credentialsInvalidatedNoticeStoreKey);
    } on Object {
      // Best-effort: a failed clear simply reappears as the same notice on the
      // next launch, which is a harmless, self-correcting outcome.
    }
    state = const AsyncData<CredentialInvalidationState>(
      CredentialInvalidationState(noticeActive: false),
    );
  }

  bool _isInvalidated(DekInvalidationProbe probe) {
    // `unavailable`/`valid`/`noStoredData` all leave data intact: only a
    // definitively dead key (invalidated or missing) justifies a destructive
    // wipe, so an ambiguous probe never triggers one.
    return probe == DekInvalidationProbe.invalidated ||
        probe == DekInvalidationProbe.missing;
  }

  // Any probe failure is treated as "cannot tell right now", which never wipes:
  // detection must fail safe so a transient error can never destroy recoverable
  // secrets.
  Future<DekInvalidationProbe> _probeSafely() async {
    try {
      return await ref.read(biometricDekManagerProvider).probeInvalidation();
    } on Object {
      return DekInvalidationProbe.unavailable;
    }
  }

  Future<void> _wipeDeadState(SensitiveValueStore noticeStore) async {
    await _wipeCredentialsAndProfiles();
    await _wipeDek();
    await _writeNoticeFlag(noticeStore);
    // Refresh the now-empty list so the screen drops the dead profiles.
    ref.invalidate(connectionProfilesProvider);
  }

  Future<void> _wipeCredentialsAndProfiles() async {
    final ConnectionProfileRepository repository = ref.read(
      connectionProfileRepositoryProvider,
    );
    final CredentialEnrollmentService passwordEnrollment = ref.read(
      credentialEnrollmentProvider,
    );
    final PrivateKeyCredentialEnrollmentService privateKeyEnrollment = ref.read(
      privateKeyCredentialEnrollmentProvider,
    );

    final List<ConnectionProfile> profiles = await _loadProfilesSafely(
      repository,
    );
    for (final ConnectionProfile profile in profiles) {
      await _deleteCredentialSafely(
        profile,
        passwordEnrollment,
        privateKeyEnrollment,
      );
      await _deleteProfileSafely(repository, profile.id);
    }
  }

  Future<List<ConnectionProfile>> _loadProfilesSafely(
    ConnectionProfileRepository repository,
  ) async {
    try {
      return await repository.loadProfiles();
    } on Object {
      return const <ConnectionProfile>[];
    }
  }

  // Deletes a profile's credential material (and, for private keys, the derived
  // passphrase) via the storage-only enrollment deletes: no crypto, no prompt.
  Future<void> _deleteCredentialSafely(
    ConnectionProfile profile,
    CredentialEnrollmentService passwordEnrollment,
    PrivateKeyCredentialEnrollmentService privateKeyEnrollment,
  ) async {
    final String? reference = profile.credentialReference;
    if (reference == null || reference.trim().isEmpty) {
      return;
    }
    try {
      switch (profile.authMethod) {
        case ConnectionProfileAuthMethod.password:
          await passwordEnrollment.deletePasswordCredential(reference);
        case ConnectionProfileAuthMethod.privateKey:
          await privateKeyEnrollment.deletePrivateKeyCredential(reference);
      }
    } on Object {
      return;
    }
  }

  Future<void> _deleteProfileSafely(
    ConnectionProfileRepository repository,
    String id,
  ) async {
    try {
      await repository.deleteProfile(id);
    } on Object {
      return;
    }
  }

  Future<void> _wipeDek() async {
    try {
      await ref.read(biometricDekManagerProvider).reset();
    } on Object {
      // Best-effort: the blob is discarded before the KEK, so even a partial
      // failure leaves nothing that could silently decrypt again.
    }
  }

  Future<bool> _readNoticeFlag(SensitiveValueStore store) async {
    try {
      final String? value = await store.read(
        credentialsInvalidatedNoticeStoreKey,
      );
      return value == _noticeFlagValue;
    } on Object {
      return false;
    }
  }

  Future<void> _writeNoticeFlag(SensitiveValueStore store) async {
    try {
      await store.write(credentialsInvalidatedNoticeStoreKey, _noticeFlagValue);
    } on Object {
      return;
    }
  }
}
